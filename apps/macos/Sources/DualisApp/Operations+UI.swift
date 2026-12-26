import AppKit
import DualisKit
import PaneCore
import ServiceAPI

extension MainWindowController {
    /// The one place a copy or move is started from: F5/F6 and every drop end here, so each gets the same question
    /// and the conflict rule is always chosen before the job runs.
    func confirmTransfer(move: Bool, sources: [VFSPath], destination: VFSPath, started: @escaping () -> Void = {}) {
        guard let window, !sources.isEmpty else { return }
        let what = sources.count == 1 ? "“\(sources[0].lastComponent)”" : "\(sources.count) items"
        let alert = NSAlert()
        alert.messageText = "\(move ? "Move" : "Copy") \(what)"
        alert.informativeText = "to \(paneLabel(for: destination))\nRuns in the background; both panes stay usable."
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        popup.addItems(withTitles: ["Skip files that already exist", "Overwrite files that already exist", "Keep both (rename the new one)"])
        alert.accessoryView = popup
        alert.addButton(withTitle: move ? "Move" : "Copy")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            defer { self?.focusActive() }
            guard response == .alertFirstButtonReturn, let self else { return }
            let policy = ConflictPolicy.allCases[popup.indexOfSelectedItem]
            let request = JobRequest(kind: move ? .move : .copy, sources: sources, destination: destination, conflict: policy)
            started()
            Task { await self.service.submit(request) }
        }
    }

    /// A drop on a sidebar row or a pane. Nothing is copied before the user has confirmed the sheet.
    func paneDropped(_ payload: DragPayload, on destination: VFSPath, move: Bool) {
        Task { @MainActor [weak self] in
            let sources = await payload.resolved()
            self?.window?.makeKeyAndOrderFront(nil)
            self?.transfer(sources, to: destination, move: move)
        }
    }

    private func isOffline(_ volumes: some Sequence<String>) -> Bool {
        Set(volumes).contains { id in self.volumes.first { $0.id == id }.map { !$0.state.isOnline } ?? false }
    }

    private static let offlineNote = "This volume is offline. It reconnects on its own when the server is reachable."

    /// Copy or move started from anywhere but F5/F6: checks what a pane's own state checks there, then asks.
    func transfer(_ sources: [VFSPath], to destination: VFSPath, move: Bool, started: @escaping () -> Void = {}) {
        if let refusal = DropRules.refusal(sources: sources, destination: destination) { return activePane.flash(refusal.message) }
        if destination.archiveFile != nil { return activePane.flash("Archives are read-only.") }
        // Same rule as F5 on a pale pane: no queue of failures against an unreachable server.
        if isOffline(sources.map(\.volume) + [destination.volume]) { return activePane.flash(Self.offlineNote) }
        // Nothing can be taken out of an archive, so a move from one is a copy.
        let canMove = move && !sources.contains { $0.archiveFile != nil }
        confirmTransfer(move: canMove, sources: sources, destination: destination) { [weak self] in
            self?.panes.forEach { $0.clearMarks() }
            started()
        }
    }

    // MARK: Clipboard

    /// Cut items that are still on the pasteboard. Empty as soon as anything else has been copied, here or elsewhere.
    var cutPaths: Set<VFSPath> {
        guard let cut = cutState, Clipboard.isMove(cutAt: cut.changeCount, now: NSPasteboard.general.changeCount) else { return [] }
        return cut.paths
    }

    func paneClipboard(_ pane: PaneViewController, cut: Bool) {
        let sources = pane.targetNames.map(pane.current.appending)
        guard !sources.isEmpty else { return pane.flash("Nothing selected.") }
        if pane.pale { return pane.flash(Self.offlineNote) }
        if cut, pane.current.archiveFile != nil { return pane.flash("Archives are read-only.") }
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects(sources.map(DragPayload.item))
        cutState = cut ? (Set(sources), board.changeCount) : nil
        panes.forEach { $0.refreshRows() }
        let what = sources.count == 1 ? "“\(sources[0].lastComponent)”" : "\(sources.count) items"
        pane.flash(cut ? "Cut \(what) · ⌘V in the target folder moves \(sources.count == 1 ? "it" : "them")" : "Copied \(what) · ⌘V pastes")
    }

    /// Paste ends in the same confirmation sheet as F5/F6 and a drop; nothing is written before that.
    func panePaste(_ pane: PaneViewController, forceMove: Bool) {
        let board = NSPasteboard.general
        let payload = DragPayload(board)
        guard !payload.isEmpty else { return pane.flash("Nothing to paste.") }
        // ⌥⌘V moves what was merely copied, as "Move Item Here" does in Finder.
        let move = forceMove || Clipboard.isMove(cutAt: cutState?.changeCount, now: board.changeCount)
        let destination = pane.current
        Task { @MainActor [weak self] in
            let sources = await payload.resolved()
            self?.transfer(sources, to: destination, move: move) {
                guard move, let self else { return }
                // The cut items are about to leave their folder; a second paste must not try to move them again.
                board.clearContents()
                self.cutState = nil
                self.panes.forEach { $0.refreshRows() }
            }
        }
    }

    /// ⌘D: a copy of each item beside its original. No question is asked because nothing can be replaced.
    func paneDuplicate(_ pane: PaneViewController) {
        let here = pane.current
        let sources = pane.targetNames.map(here.appending)
        guard !sources.isEmpty else { return pane.flash("Nothing selected.") }
        if pane.pale { return pane.flash(Self.offlineNote) }
        if here.archiveFile != nil { return pane.flash("Archives are read-only.") }
        pane.clearMarks()
        pane.flash(sources.count == 1 ? "Duplicating “\(sources[0].lastComponent)”…" : "Duplicating \(sources.count) items…")
        // "Keep both" gives every copy a free name in the folder it came from.
        Task { await self.service.submit(JobRequest(kind: .copy, sources: sources, destination: here, conflict: .keepBoth)) }
    }

    /// Rename typed in place in a pane. The same checks as the Rename sheet, without the sheet.
    func paneRename(_ item: VFSPath, to typed: String) {
        let name = typed.trimmingCharacters(in: .whitespaces), old = item.lastComponent, folder = item.parent
        guard name != old else { return }
        if let problem = FileNames.problem(name) { return activePane.flash(problem) }
        guard !item.isRoot, item.archiveFile == nil else { return activePane.flash("This cannot be renamed.") }
        if isOffline([item.volume]) { return activePane.flash(Self.offlineNote) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Renaming onto an existing name would replace that item on some servers without a word.
            let siblings = ((try? await self.service.list(folder))?.entries ?? []).map(\.name)
            if FileNames.clashes(name, with: siblings, renaming: old) { return self.activePane.flash("“\(name)” already exists in that folder.") }
            await self.applyRename(item, to: name)
        }
    }

    private func applyRename(_ item: VFSPath, to name: String) async {
        let folder = item.parent, old = item.lastComponent
        let failures = await service.renameItems(in: folder, [RenameProposal(oldName: old, newName: name)])
        if let first = failures.first { return activePane.flash("Rename: \(first)") }
        sidebars.forEach { $0.renamed(item, to: folder.appending(name)) }
        for pane in panes {
            if pane.current == folder {
                pane.reload(select: name)
            } else if pane.current == item || DropRules.isInside(pane.current, item) {
                // The pane was showing the renamed folder or something below it: follow it to the new name.
                pane.navigate(to: VFSPath(volume: item.volume, path: folder.appending(name).path + pane.current.path.dropFirst(item.path.count)))
            }
        }
    }

    private func askName(title: String, detail: String, value: String, button: String, siblingsOf folder: VFSPath, renaming old: String? = nil,
                         accepted: @escaping (String) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "Name"
        field.stringValue = value
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return self?.focusActive() ?? () }
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if let problem = FileNames.problem(name) {
                self.focusActive()
                return self.activePane.flash(problem)
            }
            Task { @MainActor in
                // Renaming onto an existing name would replace that item on some servers without a word.
                let siblings = ((try? await self.service.list(folder))?.entries ?? []).map(\.name)
                if FileNames.clashes(name, with: siblings, renaming: old) {
                    self.activePane.flash("“\(name)” already exists in that folder.")
                } else {
                    accepted(name)
                }
                self.focusActive()
            }
        }
    }

    func promptNewFolder(in folder: VFSPath, created: @escaping (String) -> Void = { _ in }) {
        if folder.archiveFile != nil { return activePane.flash("Archives are read-only.") }
        if isOffline([folder.volume]) { return activePane.flash(Self.offlineNote) }
        askName(title: "New folder", detail: "in \(paneLabel(for: folder))", value: "", button: "Create", siblingsOf: folder) { [weak self] name in
            Task { @MainActor in
                guard let self else { return }
                do {
                    try await self.service.makeDirectory(folder.appending(name))
                    created(name)
                    self.sidebars.forEach { $0.refresh([folder]) }
                } catch {
                    self.activePane.flash("New folder: \((error as? VFSError)?.message ?? error.localizedDescription)")
                }
            }
        }
    }

    func promptRename(_ item: VFSPath) {
        guard !item.isRoot, item.archiveFile == nil else { return activePane.flash("This cannot be renamed.") }
        if isOffline([item.volume]) { return activePane.flash(Self.offlineNote) }
        let folder = item.parent, old = item.lastComponent
        askName(title: "Rename “\(old)”", detail: "in \(paneLabel(for: folder))", value: old, button: "Rename", siblingsOf: folder, renaming: old) { [weak self] name in
            guard name != old else { return }
            Task { @MainActor in await self?.applyRename(item, to: name) }
        }
    }

    func confirmDelete(_ sources: [VFSPath], permanent wantsPermanent: Bool, started: @escaping () -> Void = {}) {
        guard let window, !sources.isEmpty else { return }
        if sources.contains(where: { $0.archiveFile != nil }) { return activePane.flash("Archives are read-only.") }
        if isOffline(sources.map(\.volume)) { return activePane.flash(Self.offlineNote) }
        // Remote volumes have no Trash, so deleting there is always permanent and says so.
        let permanent = wantsPermanent || sources.contains { $0.volume != VFSPath.localVolume }
        let what = sources.count == 1 ? "“\(sources[0].lastComponent)”" : "\(sources.count) items"
        let alert = NSAlert()
        alert.messageText = permanent ? "Delete \(what) permanently?" : "Move \(what) to the Trash?"
        alert.informativeText = permanent ? "This cannot be undone." : "You can restore it from the Trash. Hold ⇧ with F8 to delete permanently."
        alert.alertStyle = permanent ? .critical : .warning
        alert.addButton(withTitle: permanent ? "Delete" : "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            defer { self?.focusActive() }
            guard response == .alertFirstButtonReturn, let self else { return }
            started()
            Task { await self.service.submit(JobRequest(kind: .delete(toTrash: !permanent), sources: sources)) }
        }
    }

    func pane(_ pane: PaneViewController, wants action: PaneAction) {
        guard let window, let index = panes.firstIndex(of: pane) else { return }
        let other = panes[1 - index]
        let names = pane.targetNames
        let here = pane.current
        // An offline pane shows a cached listing; acting on it would only produce a queue of failures.
        if pane.pale || other.pale {
            switch action {
            case .view where !pane.pale: break
            default: return pane.flash("This volume is offline. It reconnects on its own when the server is reachable.")
            }
        }
        let sources = names.map(here.appending)
        let what = names.count == 1 ? "“\(names[0])”" : "\(names.count) items"

        switch action {
        case .newFolder:
            promptNewFolder(in: here) { [weak self] name in
                self?.panes.filter { $0.current == here }.forEach { $0.reload(select: $0 === pane ? name : nil) }
            }

        case .copy, .move:
            guard !sources.isEmpty else { return pane.flash("Nothing selected.") }
            let isMove: Bool = { if case .move = action { return true } else { return false } }()
            confirmTransfer(move: isMove, sources: sources, destination: other.current) { pane.clearMarks() }

        case .delete(let wantsPermanent):
            guard !sources.isEmpty else { return pane.flash("Nothing selected.") }
            confirmDelete(sources, permanent: wantsPermanent) { pane.clearMarks() }

        case .view:
            guard let entry = pane.cursorEntry, !entry.isDirectory else { return pane.flash("F3 views files. Put the cursor on a file.") }
            ListerWindowController.open(here.appending(entry.name), service: service)

        case .edit:
            guard let entry = pane.cursorEntry, !entry.isDirectory else { return pane.flash("F4 edits files. Put the cursor on a file.") }
            guard pane.isLocal else { return pane.flash("Editing remote files in place arrives later. Copy the file to a local folder first.") }
            let url = URL(fileURLWithPath: here.appending(entry.name).path)
            let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// One background job: bar, what it is doing and how fast, and its two buttons.
private final class JobRowView: NSView {
    var onPause: ((UInt64, Bool) -> Void)?
    var onCancel: ((UInt64, Bool) -> Void)?

    private let text = label(font: .systemFont(ofSize: 12), color: Palette.fg1)
    private let speed = label(font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium), color: Palette.accent)
    private let bar = NSProgressIndicator()
    private let pauseButton = NSButton(title: "Pause", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var job: JobSnapshot

    init(_ job: JobSnapshot) {
        self.job = job
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.controlSize = .small
        bar.translatesAutoresizingMaskIntoConstraints = false
        for b in [pauseButton, cancelButton] {
            b.bezelStyle = .recessed
            b.controlSize = .small
            b.target = self
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        pauseButton.action = #selector(pauseTapped)
        cancelButton.action = #selector(cancelTapped)
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        speed.alignment = .right
        speed.setContentCompressionResistancePriority(.required, for: .horizontal)
        speed.setContentHuggingPriority(.required, for: .horizontal)
        [bar, text, speed, pauseButton, cancelButton].forEach(addSubview)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), bar.widthAnchor.constraint(equalToConstant: 160),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 12), text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: speed.leadingAnchor, constant: -12),
            speed.trailingAnchor.constraint(equalTo: pauseButton.leadingAnchor, constant: -12), speed.centerYAnchor.constraint(equalTo: centerYAnchor),
            // Both buttons keep their place when Pause is hidden, so the speeds of all rows stay in one column.
            pauseButton.widthAnchor.constraint(equalToConstant: 64), cancelButton.widthAnchor.constraint(equalToConstant: 64),
            cancelButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), cancelButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            pauseButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -8), pauseButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        render(job)
    }

    required init?(coder: NSCoder) { fatalError() }

    func render(_ job: JobSnapshot) {
        self.job = job
        // A full bar reads as success; a job that ended with problems or was cancelled keeps what it reached.
        bar.doubleValue = job.isActive || !job.errors.isEmpty || job.state == .cancelled ? job.fraction : 1
        bar.isHidden = !job.isActive && !job.errors.isEmpty
        pauseButton.isHidden = !(job.state == .running || job.state == .paused) || job.cancelling
        cancelButton.isEnabled = !job.cancelling
        pauseButton.title = job.state == .paused ? "Resume" : "Pause"
        cancelButton.title = job.isActive ? "Cancel" : "Dismiss"
        text.font = Fonts.ui(delta: -1)

        var parts = [job.title]
        switch job.state {
        case .queued: parts.append("waiting")
        case .running, .paused:
            if job.cancelling { parts.append("cancelling") } else if job.state == .paused { parts.append("paused") }
            if job.bytesTotal > 0 {
                parts.append("\(Int(job.fraction * 100))%")
                if job.filesTotal > 1 { parts.append("\(job.filesDone) of \(job.filesTotal)") }
                parts.append("\(Format.size(job.bytesDone)) of \(Format.size(job.bytesTotal))")
            } else if job.removed > 0 {
                parts.append("\(job.removed) removed")
            } else if job.filesTotal > 0 && job.filesDone > 0 {
                parts.append("\(job.filesDone) of \(job.filesTotal)")
            } else {
                parts.append("preparing")
            }
            if let left = job.secondsLeft, !job.cancelling { parts.append(Format.timeLeft(left)) }
            if !job.current.isEmpty { parts.append(job.current) }
        case .finished: parts.append(job.errors.isEmpty ? "done" : "ended with problems")
        case .cancelled: parts.append("cancelled")
        }
        if job.skipped > 0 { parts.append("\(job.skipped) skipped") }
        if let first = job.errors.first {
            parts.append(job.errors.count == 1 ? first : "\(job.errors.count) problems, first: \(first)")
        }
        text.stringValue = parts.joined(separator: " · ")
        text.toolTip = text.stringValue
        text.textColor = job.errors.isEmpty && job.skipped == 0 ? Palette.fg1 : Palette.mark

        speed.stringValue = JobsPanel.pace(job)
        // Zero while it should be moving is the one thing the user must not miss.
        speed.textColor = job.state == .running && job.bytesTotal > 0 && job.bytesPerSecond < 1 && job.itemsPerSecond <= 0 ? Palette.mark : Palette.accent
    }

    @objc private func pauseTapped() { onPause?(job.id, job.state == .paused) }
    @objc private func cancelTapped() { onCancel?(job.id, job.isActive) }
}

/// The background jobs above the function keys. A header that is always there while jobs exist, and one row per
/// job below it. Collapsed, the header alone says how many run, how fast and how far, and its dot keeps pulsing.
final class JobsPanel: ColorView {
    var onPause: ((UInt64, Bool) -> Void)?
    var onCancel: ((UInt64, Bool) -> Void)?
    var onClear: (([UInt64]) -> Void)?

    private static let collapsedKey = "jobsCollapsed"
    private static let mostRows = 6

    private let chevron = NSImageView()
    private let dot = ColorView(Palette.accent)
    private let summary = label(font: .systemFont(ofSize: 12, weight: .medium), color: Palette.fg1)
    private let overall = NSProgressIndicator()
    private let clearButton = NSButton(title: "Clear finished", target: nil, action: nil)
    private let header = NSView()
    private let rows = NSStackView()
    private var rowViews: [UInt64: JobRowView] = [:]
    private var jobs: [JobSnapshot] = []
    private var pulsing = false
    private var summaryText = ""
    private var attention = ""
    private let topLine = ColorView(Palette.line)
    private var collapsed = UserDefaults.standard.bool(forKey: JobsPanel.collapsedKey)

    init() {
        super.init(Palette.bg1)
        header.translatesAutoresizingMaskIntoConstraints = false
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.contentTintColor = Palette.dim
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.layer?.cornerRadius = 4
        overall.isIndeterminate = false
        overall.minValue = 0
        overall.maxValue = 1
        overall.controlSize = .small
        overall.translatesAutoresizingMaskIntoConstraints = false
        clearButton.bezelStyle = .recessed
        clearButton.controlSize = .small
        clearButton.target = self
        clearButton.action = #selector(clearTapped)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        [chevron, dot, summary, overall, clearButton].forEach(header.addSubview)
        topLine.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(topLine)
        header.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(toggle)))
        header.setAccessibilityElement(true)
        header.setAccessibilityRole(.disclosureTriangle)
        header.setAccessibilityLabel("Background jobs")

        rows.orientation = .vertical
        rows.spacing = 0
        rows.alignment = .leading
        rows.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: [header, rows])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor), rows.widthAnchor.constraint(equalTo: stack.widthAnchor),
            header.heightAnchor.constraint(equalToConstant: 26),
            topLine.topAnchor.constraint(equalTo: header.topAnchor), topLine.heightAnchor.constraint(equalToConstant: 1),
            topLine.leadingAnchor.constraint(equalTo: header.leadingAnchor), topLine.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            chevron.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10), chevron.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),
            dot.leadingAnchor.constraint(equalTo: chevron.trailingAnchor, constant: 8), dot.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8),
            summary.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8), summary.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            overall.leadingAnchor.constraint(equalTo: summary.trailingAnchor, constant: 12), overall.widthAnchor.constraint(equalToConstant: 140),
            overall.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            overall.trailingAnchor.constraint(lessThanOrEqualTo: clearButton.leadingAnchor, constant: -12),
            clearButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12), clearButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What a job is doing per second, or nothing when it has no pace to show.
    static func pace(_ job: JobSnapshot) -> String {
        guard job.state == .running, !job.cancelling else { return "" }
        // Many small files on a slow volume move in items, not in bytes worth showing.
        if job.bytesTotal > 0, job.bytesPerSecond >= 1024 || job.itemsPerSecond <= 0 { return Format.rate(job.bytesPerSecond) }
        if job.itemsPerSecond >= 10 { return "\(Int(job.itemsPerSecond.rounded())) items/s" }
        if job.itemsPerSecond > 0 { return String(format: "%.1f items/s", job.itemsPerSecond) }
        return ""
    }

    func render(_ jobs: [JobSnapshot]) {
        self.jobs = jobs
        isHidden = jobs.isEmpty
        guard !jobs.isEmpty else {
            rowViews.values.forEach { $0.removeFromSuperview() }
            rowViews = [:]
            return setPulsing(false)
        }

        let running = jobs.filter { $0.state == .running && !$0.cancelling }
        let cancelling = jobs.filter { $0.isActive && $0.cancelling }.count
        let paused = jobs.filter { $0.state == .paused }.count
        let waiting = jobs.filter { $0.state == .queued }.count
        let finished = jobs.filter { !$0.isActive }
        let troubled = finished.filter { !$0.errors.isEmpty || $0.skipped > 0 }.count

        var parts: [String] = []
        if !running.isEmpty { parts.append(running.count == 1 ? "1 job running" : "\(running.count) jobs running") }
        if cancelling > 0 { parts.append("\(cancelling) cancelling") }
        if paused > 0 { parts.append("\(paused) paused") }
        if waiting > 0 { parts.append("\(waiting) waiting") }
        let bytesPerSecond = running.reduce(0) { $0 + $1.bytesPerSecond }
        if running.contains(where: { $0.bytesTotal > 0 }) { parts.append(Format.rate(bytesPerSecond)) }
        let active = jobs.filter(\.isActive)
        let total = active.reduce(Int64(0)) { $0 + $1.bytesTotal }
        let done = active.reduce(Int64(0)) { $0 + $1.bytesDone }
        let fraction = total > 0 ? Double(done) / Double(total) : (active.isEmpty ? 1 : active.map(\.fraction).reduce(0, +) / Double(active.count))
        if !active.isEmpty { parts.append("\(Int(fraction * 100))%") }
        if total > 0, bytesPerSecond >= 1, total > done { parts.append(Format.timeLeft(Double(total - done) / bytesPerSecond)) }
        if finished.count - troubled > 0 { parts.append("\(finished.count - troubled) done") }
        summary.font = Fonts.ui(.medium, delta: -1)
        summaryText = parts.joined(separator: " · ")
        attention = troubled == 0 ? "" : troubled == 1 ? "1 needs a look" : "\(troubled) need a look"

        overall.doubleValue = fraction
        overall.isHidden = active.isEmpty
        clearButton.isHidden = finished.isEmpty
        dot.color = !running.isEmpty ? Palette.accent : troubled > 0 ? Palette.mark : paused + waiting > 0 ? Palette.off : Palette.ok
        setPulsing(!running.isEmpty)
        chevron.image = NSImage(systemSymbolName: collapsed ? "chevron.right" : "chevron.down", accessibilityDescription: collapsed ? "Show jobs" : "Hide jobs")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        header.toolTip = collapsed ? "Show the jobs" : "Hide the jobs; this line stays"

        // Work in progress first, then what waits, then results that still need to be read.
        let order: (JobSnapshot) -> Int = { $0.state == .running || $0.state == .paused ? 0 : $0.state == .queued ? 1 : 2 }
        let shown = collapsed ? [] : Array(jobs.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element).prefix(Self.mostRows))
        let ids = Set(shown.map(\.id))
        for (id, view) in rowViews where !ids.contains(id) {
            view.removeFromSuperview()
            rowViews[id] = nil
        }
        for (index, job) in shown.enumerated() {
            let view = rowViews[job.id] ?? {
                let v = JobRowView(job)
                v.onPause = { [weak self] id, paused in self?.onPause?(id, paused) }
                v.onCancel = { [weak self] id, active in self?.onCancel?(id, active) }
                rowViews[job.id] = v
                return v
            }()
            view.render(job)
            if rows.arrangedSubviews.firstIndex(of: view) != index {
                let isNew = view.superview == nil
                if !isNew {
                    rows.removeArrangedSubview(view)
                    view.removeFromSuperview()
                }
                rows.insertArrangedSubview(view, at: min(index, rows.arrangedSubviews.count))
                if isNew { view.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true }
            }
        }
        rows.isHidden = shown.isEmpty
        if !collapsed, jobs.count > shown.count { summaryText += " · \(jobs.count - shown.count) more not shown" }
        // Only the part about trouble is coloured: jobs that run fine must not look alarming because another failed.
        let line = NSMutableAttributedString(string: summaryText, attributes: [.foregroundColor: Palette.fg1])
        if !attention.isEmpty {
            line.append(NSAttributedString(string: (summaryText.isEmpty ? "" : " · ") + attention, attributes: [.foregroundColor: Palette.mark]))
        }
        summary.attributedStringValue = line
    }

    /// A slow pulse: enough to see at a glance that something runs, without drawing the eye all the time.
    private func setPulsing(_ on: Bool) {
        guard on != pulsing, let layer = dot.layer else { return }
        pulsing = on
        layer.removeAnimation(forKey: "pulse")
        guard on, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.4
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        layer.add(pulse, forKey: "pulse")
    }

    @objc private func toggle() {
        collapsed.toggle()
        UserDefaults.standard.set(collapsed, forKey: Self.collapsedKey)
        render(jobs)
    }

    @objc private func clearTapped() {
        onClear?(jobs.filter { !$0.isActive }.map(\.id))
    }
}

/// F3 viewer: shows the head of a file as text, or as a hex dump when it is not text.
final class ListerWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [ListerWindowController] = []
    private static let limit = 2 << 20

    private let textView = NSTextView()
    private let mode = NSSegmentedControl(labels: ["Text", "Hex"], trackingMode: .selectOne, target: nil, action: nil)
    private var data = Data()

    static func open(_ path: VFSPath, service: DualisService) {
        let controller = ListerWindowController(path: path)
        open.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        Task { @MainActor in
            do {
                controller.data = try await service.readHead(path, maxBytes: limit)
                controller.mode.selectedSegment = String(data: controller.data, encoding: .utf8) == nil ? 1 : 0
                controller.render()
            } catch {
                controller.textView.string = (error as? VFSError)?.message ?? error.localizedDescription
            }
        }
    }

    private init(path: VFSPath) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Lister — \(path.path)"
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = textView
        scroll.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.backgroundColor = Palette.bg1
        textView.textColor = Palette.fg1
        mode.target = self
        mode.action = #selector(render)
        mode.selectedSegment = 0
        mode.translatesAutoresizingMaskIntoConstraints = false

        let content = ColorView(Palette.bg2)
        content.addSubview(mode)
        content.addSubview(scroll)
        window.contentView = content
        NSLayoutConstraint.activate([
            mode.topAnchor.constraint(equalTo: content.topAnchor, constant: 8), mode.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            scroll.topAnchor.constraint(equalTo: mode.bottomAnchor, constant: 8), scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func render() {
        textView.font = Fonts.list()
        let truncated = data.count >= Self.limit ? "\n\n[Showing the first \(Format.size(Int64(Self.limit))) only]" : ""
        if mode.selectedSegment == 0 {
            textView.string = (String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)) + truncated
        } else {
            textView.string = Self.hex(data.prefix(256 * 1024)) + (data.count > 256 * 1024 ? "\n\n[Hex view shows the first 256 K]" : "")
        }
    }

    private static func hex(_ data: Data) -> String {
        var out = ""
        out.reserveCapacity(data.count * 4)
        let bytes = [UInt8](data)
        for start in stride(from: 0, to: bytes.count, by: 16) {
            let line = bytes[start..<min(start + 16, bytes.count)]
            out += String(format: "%08x  ", start)
            out += line.map { String(format: "%02x", $0) }.joined(separator: " ").padding(toLength: 49, withPad: " ", startingAt: 0)
            out += " " + String(line.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "." }) + "\n"
        }
        return out
    }

    override func cancelOperation(_ sender: Any?) { close() }

    func windowWillClose(_ notification: Notification) {
        Self.open.removeAll { $0 === self }
    }
}
