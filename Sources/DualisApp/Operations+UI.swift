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
            guard let self else { return }
            if let refusal = DropRules.refusal(sources: sources, destination: destination) { return self.activePane.flash(refusal.message) }
            if destination.archiveFile != nil { return self.activePane.flash("Archives are read-only.") }
            let offline = Set(sources.map(\.volume) + [destination.volume]).contains { id in
                self.volumes.first { $0.id == id }.map { !$0.state.isOnline } ?? false
            }
            // Same rule as F5 on a pale pane: no queue of failures against an unreachable server.
            if offline { return self.activePane.flash("This volume is offline. It reconnects on its own when the server is reachable.") }
            // Nothing can be taken out of an archive, so a move from one is a copy.
            let canMove = move && !sources.contains { $0.archiveFile != nil }
            self.window?.makeKeyAndOrderFront(nil)
            self.confirmTransfer(move: canMove, sources: sources, destination: destination) { [weak self] in
                self?.panes.forEach { $0.clearMarks() }
            }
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
            let alert = NSAlert()
            alert.messageText = "New folder"
            alert.informativeText = "in \(pane.currentPath)"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            field.placeholderString = "Folder name"
            alert.accessoryView = field
            alert.addButton(withTitle: "Create")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            alert.beginSheetModal(for: window) { [weak self] response in
                let name = field.stringValue.trimmingCharacters(in: .whitespaces)
                // A slash would silently create or address a different folder than the one typed.
                guard response == .alertFirstButtonReturn, !name.isEmpty, !name.contains("/") else { return self?.focusActive() ?? () }
                Task { @MainActor in
                    do {
                        try await self?.service.makeDirectory(here.appending(name))
                        self?.panes.filter { $0.current == pane.current }.forEach { $0.reload(select: $0 === pane ? name : nil) }
                    } catch {
                        pane.flash("New folder: \((error as? VFSError)?.message ?? error.localizedDescription)")
                    }
                    self?.focusActive()
                }
            }

        case .copy, .move:
            guard !sources.isEmpty else { return pane.flash("Nothing selected.") }
            let isMove: Bool = { if case .move = action { return true } else { return false } }()
            confirmTransfer(move: isMove, sources: sources, destination: other.current) { pane.clearMarks() }

        case .delete(let wantsPermanent):
            // Remote volumes have no Trash, so deleting there is always permanent and says so.
            let permanent = wantsPermanent || !pane.isLocal
            guard !sources.isEmpty else { return pane.flash("Nothing selected.") }
            let alert = NSAlert()
            alert.messageText = permanent ? "Delete \(what) permanently?" : "Move \(what) to the Trash?"
            alert.informativeText = permanent ? "This cannot be undone." : "You can restore it from the Trash. Hold ⇧ with F8 to delete permanently."
            alert.alertStyle = permanent ? .critical : .warning
            alert.addButton(withTitle: permanent ? "Delete" : "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                defer { self?.focusActive() }
                guard response == .alertFirstButtonReturn, let self else { return }
                pane.clearMarks()
                Task { await self.service.submit(JobRequest(kind: .delete(toTrash: !permanent), sources: sources)) }
            }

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

final class TransfersView: ColorView {
    var onPause: ((UInt64, Bool) -> Void)?
    var onCancel: ((UInt64, Bool) -> Void)?

    private let text = label(font: .systemFont(ofSize: 12), color: Palette.fg1)
    private let bar = NSProgressIndicator()
    private let pauseButton = NSButton(title: "Pause", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var shown: JobSnapshot?

    init() {
        super.init(Palette.bg1)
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
        [text, bar, pauseButton, cancelButton].forEach(addSubview)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), bar.widthAnchor.constraint(equalToConstant: 180),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 12), text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: pauseButton.leadingAnchor, constant: -12),
            cancelButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), cancelButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            pauseButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -8), pauseButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func render(_ jobs: [JobSnapshot]) {
        // Running work first; otherwise the most recent result that still needs to be read.
        shown = jobs.first { $0.state == .running || $0.state == .paused } ?? jobs.first { $0.isActive } ?? jobs.last
        guard let job = shown else {
            isHidden = true
            return
        }
        isHidden = false
        bar.doubleValue = job.isActive ? job.fraction : 1
        pauseButton.isHidden = !(job.state == .running || job.state == .paused)
        pauseButton.title = job.state == .paused ? "Resume" : "Pause"
        cancelButton.title = job.isActive ? "Cancel" : "Dismiss"
        text.font = Fonts.ui(delta: -1)

        var parts = [job.title]
        switch job.state {
        case .queued: parts.append("queued")
        case .running, .paused:
            if job.state == .paused { parts.append("paused") }
            parts.append("\(Int(job.fraction * 100))%")
            parts.append("\(job.filesDone) of \(job.filesTotal)")
            if job.bytesTotal > 0 { parts.append("\(Format.size(job.bytesDone)) of \(Format.size(job.bytesTotal))") }
            if !job.current.isEmpty { parts.append(job.current) }
        case .finished: parts.append("done")
        case .cancelled: parts.append("cancelled")
        }
        if job.skipped > 0 { parts.append("\(job.skipped) skipped") }
        if let first = job.errors.first {
            parts.append(job.errors.count == 1 ? first : "\(job.errors.count) problems, first: \(first)")
        }
        let others = jobs.filter(\.isActive).count - (job.isActive ? 1 : 0)
        if others > 0 { parts.append("+\(others) more") }
        text.stringValue = parts.joined(separator: " · ")
        text.textColor = job.errors.isEmpty && job.skipped == 0 ? Palette.fg1 : Palette.mark
    }

    @objc private func pauseTapped() {
        if let job = shown { onPause?(job.id, job.state == .paused) }
    }

    @objc private func cancelTapped() {
        if let job = shown { onCancel?(job.id, job.isActive) }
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
