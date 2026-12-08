import AppKit
import DualisKit
import ServiceAPI
import SwiftUI

private func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

private let stampFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f
}()

private func stamp(_ t: Double) -> String { t > 0 ? stampFormat.string(from: Date(timeIntervalSince1970: t)) : "" }

private func message(_ error: Error) -> String { (error as? VFSError)?.message ?? error.localizedDescription }

extension MainWindowController {
    /// Hosts a SwiftUI view as a sheet on the main window and hands the view a way to close it.
    fileprivate func presentSheet<V: View>(_ build: (@escaping () -> Void) -> V) {
        guard let window else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let close: () -> Void = { [weak self] in
            window.endSheet(sheet)
            self?.focusActive()
        }
        sheet.contentViewController = NSHostingController(rootView: build(close))
        window.beginSheet(sheet)
    }

    private var otherPane: PaneViewController { panes[1 - (panes.firstIndex(of: activePane) ?? 0)] }

    func showFind() {
        let pane = activePane
        guard !pane.pale else { return pane.flash("This volume is offline.") }
        presentSheet { close in
            FindView(service: service, root: pane.current, rootLabel: paneLabel(for: pane.current), onGoTo: { hit in
                close()
                pane.navigate(to: hit.path.parent, select: hit.path.lastComponent)
            }, onClose: close)
        }
    }

    func showMultiRename() {
        let pane = activePane
        let entries = pane.targetEntries
        guard !pane.pale, !entries.isEmpty else { return pane.flash("Mark the files to rename first (Space), or put the cursor on one.") }
        guard pane.current.archiveFile == nil else { return pane.flash("Archives are read-only.") }
        presentSheet { close in
            RenameView(service: service, folder: pane.current, entries: entries, siblings: pane.siblingNames) { [weak self] renamed in
                close()
                if renamed {
                    pane.clearMarks()
                    self?.panes.filter { $0.current == pane.current }.forEach { $0.reload() }
                }
            }
        }
    }

    func showSync() {
        guard let left = panes.first, let right = panes.last, left !== right else { return }
        guard !left.pale, !right.pale else { return activePane.flash("One of the volumes is offline.") }
        guard left.current != right.current else { return activePane.flash("Both panes show the same folder; open the folder to compare in the other pane.") }
        presentSheet { close in
            SyncView(service: service, left: left.current, right: right.current, leftLabel: paneLabel(for: left.current),
                     rightLabel: paneLabel(for: right.current), rightIsReadOnly: right.current.archiveFile != nil,
                     leftIsReadOnly: left.current.archiveFile != nil, onClose: close)
        }
    }

    func compareByContent() {
        let pane = activePane, other = otherPane
        guard let a = pane.cursorEntry, a.kind == .file else { return pane.flash("Put the cursor on a file to compare.") }
        // The natural partner is the file of the same name on the other side; failing that, whatever the cursor is on there.
        let partner = other.siblingNames.contains(a.name) ? a.name : other.cursorEntry.flatMap { $0.kind == .file ? $0.name : nil }
        guard let b = partner else { return pane.flash("No file to compare with in the other pane.") }
        let pa = pane.current.appending(a.name), pb = other.current.appending(b)
        pane.flash("Comparing “\(a.name)” with “\(b)”…")
        Task { @MainActor [weak self] in
            guard let self, let window = self.window else { return }
            let alert = NSAlert()
            do {
                if let offset = try await self.service.firstDifference(pa, pb) {
                    alert.messageText = "The files differ"
                    alert.informativeText = "First difference at byte \(offset).\n\n\(self.paneLabel(for: pa))\n\(self.paneLabel(for: pb))"
                } else {
                    alert.messageText = "The files are identical"
                    alert.informativeText = "\(self.paneLabel(for: pa))\n\(self.paneLabel(for: pb))"
                }
            } catch {
                alert.messageText = "Could not compare"
                alert.informativeText = message(error)
            }
            pane.flash("")
            alert.beginSheetModal(for: window) { [weak self] _ in self?.focusActive() }
        }
    }

    func showChecksums() {
        let pane = activePane
        guard let e = pane.cursorEntry, e.kind == .file else { return pane.flash("Put the cursor on a file.") }
        let path = pane.current.appending(e.name)
        presentSheet { close in ChecksumView(service: service, path: path, name: e.name, size: e.size, onClose: close) }
    }
}

// MARK: Find files

private struct FindView: View {
    let service: DualisService
    let root: VFSPath
    let rootLabel: String
    let onGoTo: (SearchHit) -> Void
    let onClose: () -> Void

    @State private var query = SearchQuery()
    @State private var subfolders = true
    @State private var hits: [SearchHit] = []
    @State private var selection: SearchHit.ID?
    @State private var status = "Type a name or some text and press Return."
    @State private var task: Task<Void, Never>?
    @State private var running = false

    private func relative(_ hit: SearchHit) -> String {
        let p = hit.path.path
        return p.hasPrefix(root.path) && root.path != "/" ? String(p.dropFirst(root.path.count + 1)) : p
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Find files").font(.headline)
                Spacer()
                Text("in \(rootLabel)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Name")
                    TextField("*.pdf;*.docx  ·  or part of a name", text: $query.name).onSubmit(start)
                    Toggle("Regex", isOn: $query.nameIsRegex)
                }
                GridRow {
                    Text("Containing")
                    TextField("text inside the file (optional)", text: $query.text).onSubmit(start)
                    Toggle("Match case", isOn: $query.caseSensitive)
                }
            }
            .textFieldStyle(.roundedBorder)
            HStack(spacing: 16) {
                Picker("Find", selection: $query.kinds) {
                    Text("Files and folders").tag(SearchQuery.Kinds.both)
                    Text("Files").tag(SearchQuery.Kinds.files)
                    Text("Folders").tag(SearchQuery.Kinds.folders)
                }
                .frame(width: 220)
                Toggle("Subfolders", isOn: $subfolders)
                Toggle("Hidden", isOn: $query.includeHidden)
                Spacer()
            }
            Table(hits, selection: $selection) {
                TableColumn("Name") { Text($0.entry.name).fontWeight($0.entry.isDirectory ? .semibold : .regular) }
                TableColumn("Folder") { Text((relative($0) as NSString).deletingLastPathComponent).foregroundStyle(.secondary).truncationMode(.head) }
                TableColumn("Size") { Text($0.entry.isDirectory ? "" : bytes($0.entry.size)).monospacedDigit() }.width(80)
                TableColumn("Modified") { Text(stamp($0.entry.modified)).monospacedDigit() }.width(130)
            }
            .frame(minHeight: 280)
            .contextMenu(forSelectionType: SearchHit.ID.self, menu: { _ in }, primaryAction: { ids in
                if let hit = hits.first(where: { ids.contains($0.id) }) { onGoTo(hit) }
            })
            HStack {
                if running { ProgressView().controlSize(.small) }
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Close") { task?.cancel(); onClose() }.keyboardShortcut(.cancelAction)
                Button("Go to file") { if let hit = hits.first(where: { $0.id == selection }) { task?.cancel(); onGoTo(hit) } }.disabled(selection == nil)
                Button(running ? "Stop" : "Search") { running ? task?.cancel() : start() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 760, minHeight: 520)
    }

    private func start() {
        task?.cancel()
        hits = []
        selection = nil
        running = true
        var q = query
        q.maxDepth = subfolders ? nil : 0
        task = Task { @MainActor in
            var folders = 0, skipped = 0
            // Results arrive faster than a table should redraw; they are collected and shown a few times a second.
            var pending: [SearchHit] = []
            var lastFlush = ContinuousClock.now
            do {
                for try await event in await service.findFiles(in: root, query: q) {
                    switch event {
                    case .hit(let hit): pending.append(hit)
                    case .progress(let n, let current):
                        folders = n
                        status = "\(hits.count + pending.count) found · \(n) folders · \(current)"
                    case .skipped(let n): skipped = n
                    }
                    if ContinuousClock.now - lastFlush > .milliseconds(150) || hits.isEmpty && !pending.isEmpty {
                        hits.append(contentsOf: pending)
                        pending = []
                        lastFlush = .now
                    }
                    // A runaway search must not eat the machine; the first results are what matter.
                    if hits.count + pending.count >= 20_000 { break }
                }
                hits.append(contentsOf: pending)
                status = "\(hits.count) found in \(folders) folders" + (skipped > 0 ? " · \(skipped) folders could not be read" : "")
                    + (hits.count >= 20_000 ? " · stopped at 20 000 results" : "")
            } catch is CancellationError {
                hits.append(contentsOf: pending)
                status = "Stopped · \(hits.count) found"
            } catch {
                hits.append(contentsOf: pending)
                status = Task.isCancelled ? "Stopped · \(hits.count) found" : message(error)
            }
            running = false
        }
    }
}

// MARK: Multi-rename

private struct RenameView: View {
    let service: DualisService
    let folder: VFSPath
    let entries: [Entry]
    let siblings: Set<String>
    let onDone: (Bool) -> Void

    @State private var rule = RenameRule()
    @State private var failures: [String] = []
    @State private var working = false

    private var plan: [RenameProposal] { MultiRename.plan(entries, rule: rule, siblings: siblings) }

    var body: some View {
        let plan = plan
        let changing = plan.filter(\.changes).count
        let problems = plan.filter { $0.problem != nil }.count
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Multi-rename").font(.headline)
                Spacer()
                Text("\(entries.count) item\(entries.count == 1 ? "" : "s") in \(folder.path)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Name")
                    TextField("[N]", text: $rule.nameMask).font(.system(.body, design: .monospaced))
                    Text("Extension")
                    TextField("[E]", text: $rule.extMask).font(.system(.body, design: .monospaced)).frame(width: 110)
                }
                GridRow {
                    Text("Search")
                    TextField("text to replace", text: $rule.search)
                    Text("Replace")
                    TextField("with", text: $rule.replace).frame(width: 110)
                }
                GridRow {
                    Text("Counter")
                    HStack(spacing: 8) {
                        Stepper("start \(rule.counterStart)", value: $rule.counterStart, in: 0...99_999)
                        Stepper("step \(rule.counterStep)", value: $rule.counterStep, in: 1...1000)
                        Stepper("digits \(rule.counterDigits)", value: $rule.counterDigits, in: 1...8)
                    }
                    Text("Case")
                    Picker("", selection: $rule.casing) {
                        Text("Unchanged").tag(RenameRule.Casing.unchanged)
                        Text("lowercase").tag(RenameRule.Casing.lower)
                        Text("UPPERCASE").tag(RenameRule.Casing.upper)
                        Text("Title Case").tag(RenameRule.Casing.title)
                    }
                    .labelsHidden().frame(width: 110)
                }
            }
            .textFieldStyle(.roundedBorder)
            HStack(spacing: 16) {
                Toggle("Regular expression", isOn: $rule.useRegex)
                Toggle("Match case", isOn: $rule.caseSensitive)
                Spacer()
                Text("[N] name · [N2-5] part · [E] ext · [C] counter · [Y][M][D] [h][m][s] date").font(.caption).foregroundStyle(.secondary)
            }
            Table(plan) {
                TableColumn("Current name") { Text($0.oldName).foregroundStyle(.secondary) }
                TableColumn("New name") { p in
                    Text(p.newName).foregroundStyle(p.problem != nil ? Color.orange : p.changes ? Color.primary : Color.secondary)
                }
                TableColumn("") { Text($0.problem ?? "").foregroundStyle(.orange) }
            }
            .frame(minHeight: 260)
            if !failures.isEmpty {
                Text(failures.prefix(3).joined(separator: "\n") + (failures.count > 3 ? "\n… and \(failures.count - 3) more" : ""))
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Text(problems > 0 ? "\(problems) name\(problems == 1 ? "" : "s") cannot be used. Nothing is renamed until all are fine."
                     : changing == 0 ? "Nothing changes yet." : "\(changing) of \(plan.count) will be renamed.")
                    .font(.caption).foregroundStyle(problems > 0 ? Color.orange : Color.secondary)
                Spacer()
                Button(failures.isEmpty ? "Cancel" : "Close") { onDone(!failures.isEmpty) }.keyboardShortcut(.cancelAction)
                Button(working ? "Renaming…" : "Rename") {
                    working = true
                    Task { @MainActor in
                        failures = await service.renameItems(in: folder, plan)
                        working = false
                        if failures.isEmpty { onDone(true) }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(working || changing == 0 || problems > 0)
            }
        }
        .padding(20)
        .frame(minWidth: 760, minHeight: 540)
    }
}

// MARK: Synchronize folders

private struct SyncView: View {
    let service: DualisService
    let left: VFSPath
    let right: VFSPath
    let leftLabel: String
    let rightLabel: String
    let rightIsReadOnly: Bool
    let leftIsReadOnly: Bool
    let onClose: () -> Void

    @State private var options = SyncOptions()
    @State private var mode = SyncMode.both
    @State private var items: [SyncItem] = []
    @State private var scanned = false
    @State private var scanning = false
    @State private var showEqual = false
    @State private var status = "Choose how to compare, then press Compare."
    @State private var task: Task<Void, Never>?

    private static func symbol(_ a: SyncItem.Action) -> String {
        switch a {
        case .none: return "="
        case .copyRight: return "→"
        case .copyLeft: return "←"
        case .deleteRight: return "✕ right"
        case .deleteLeft: return "✕ left"
        }
    }

    private static func describe(_ s: SyncItem.State) -> String {
        switch s {
        case .equal: return "equal"
        case .leftOnly: return "only left"
        case .rightOnly: return "only right"
        case .leftNewer: return "left newer"
        case .rightNewer: return "right newer"
        case .different: return "different"
        }
    }

    private func info(_ e: Entry?) -> String {
        guard let e else { return "—" }
        return e.isDirectory ? "folder" : "\(bytes(e.size)) · \(stamp(e.modified))"
    }

    private func allowed(_ item: SyncItem) -> [SyncItem.Action] {
        item.possibleActions.filter { a in
            switch a {
            case .copyRight, .deleteRight: return !rightIsReadOnly
            case .copyLeft, .deleteLeft: return !leftIsReadOnly
            case .none: return true
            }
        }
    }

    var body: some View {
        let shown = items.filter { showEqual || $0.state != .equal }
        let copies = items.filter { $0.action == .copyRight || $0.action == .copyLeft }.count
        let deletes = items.filter { $0.action == .deleteRight || $0.action == .deleteLeft }.count
        VStack(alignment: .leading, spacing: 12) {
            Text("Synchronize folders").font(.headline)
            HStack(alignment: .top) {
                VStack(alignment: .leading) { Text("Left").font(.caption).foregroundStyle(.secondary); Text(leftLabel).lineLimit(1).truncationMode(.head) }
                Spacer()
                VStack(alignment: .trailing) { Text("Right").font(.caption).foregroundStyle(.secondary); Text(rightLabel).lineLimit(1).truncationMode(.head) }
            }
            .font(.system(.body, design: .monospaced))
            HStack(spacing: 14) {
                Picker("Compare", selection: $options.compare) {
                    Text("Size and date").tag(SyncOptions.Compare.sizeAndTime)
                    Text("Size only").tag(SyncOptions.Compare.sizeOnly)
                    Text("Content (slow)").tag(SyncOptions.Compare.content)
                }
                .frame(width: 230)
                Picker("Direction", selection: $mode) {
                    Text("Both ways, newer wins").tag(SyncMode.both)
                    Text("Update right from left").tag(SyncMode.updateRight)
                    Text("Mirror left to right (deletes)").tag(SyncMode.mirrorRight)
                }
                .frame(width: 300)
                .onChange(of: mode) { _, new in items = restrict(SyncPlanner.assign(items, mode: new)) }
                Toggle("Subfolders", isOn: $options.includeSubfolders)
                Toggle("Hidden", isOn: $options.includeHidden)
            }
            Table(shown) {
                TableColumn("Left") { Text(info($0.left)).foregroundStyle(.secondary).monospacedDigit() }.width(170)
                TableColumn("Path") { item in
                    Text(item.relativePath + (item.isDirectory ? "/" : "")).fontWeight(item.isDirectory ? .semibold : .regular).truncationMode(.head)
                }
                TableColumn("Status") { Text(Self.describe($0.state)).foregroundStyle($0.state == .different ? Color.orange : Color.secondary) }.width(90)
                TableColumn("Action") { item in
                    // Click cycles through what makes sense for this row.
                    Button(Self.symbol(item.action)) { cycle(item) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(item.action == .deleteLeft || item.action == .deleteRight ? Color.red : item.action == .none ? Color.secondary : Color.accentColor)
                        .disabled(allowed(item).count < 2)
                }
                .width(70)
                TableColumn("Right") { Text(info($0.right)).foregroundStyle(.secondary).monospacedDigit() }.width(170)
            }
            .frame(minHeight: 300)
            if deletes > 0 {
                Label("\(deletes) item\(deletes == 1 ? "" : "s") will be deleted. Local deletions go to the Trash; on servers they are permanent.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                if scanning { ProgressView().controlSize(.small) }
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Toggle("Show equal", isOn: $showEqual).font(.caption)
                Spacer()
                Button("Close") { task?.cancel(); onClose() }.keyboardShortcut(.cancelAction)
                Button(scanning ? "Stop" : "Compare") { scanning ? task?.cancel() : scan() }
                Button("Synchronize") { apply() }.keyboardShortcut(.defaultAction).disabled(!scanned || scanning || copies + deletes == 0)
            }
        }
        .padding(20)
        .frame(minWidth: 900, minHeight: 580)
    }

    private func restrict(_ list: [SyncItem]) -> [SyncItem] {
        list.map { item in
            var out = item
            if !allowed(item).contains(item.action) { out.action = .none }
            return out
        }
    }

    private func cycle(_ item: SyncItem) {
        let choices = allowed(item)
        guard let index = items.firstIndex(where: { $0.id == item.id }), let at = choices.firstIndex(of: item.action) else { return }
        items[index].action = choices[(at + 1) % choices.count]
    }

    private func scan() {
        task?.cancel()
        scanning = true
        scanned = false
        items = []
        status = "Comparing…"
        let o = options, m = mode
        task = Task { @MainActor in
            do {
                let found = try await service.scanSync(left: left, right: right, options: o)
                items = restrict(SyncPlanner.assign(found, mode: m))
                scanned = true
                let differing = items.filter { $0.state != .equal }.count
                status = differing == 0 ? "Both folders are the same (\(items.count) items compared)." : "\(differing) of \(items.count) items differ."
            } catch {
                status = Task.isCancelled ? "Stopped." : message(error)
            }
            scanning = false
        }
    }

    private func apply() {
        let chosen = items
        Task { @MainActor in
            _ = await service.applySync(chosen, left: left, right: right)
            onClose()
        }
    }
}

// MARK: Checksums

private struct ChecksumView: View {
    let service: DualisService
    let path: VFSPath
    let name: String
    let size: Int64
    let onClose: () -> Void

    @State private var sums: [ChecksumAlgorithm: String] = [:]
    @State private var expected = ""
    @State private var failure: String?

    private var verdict: (text: String, ok: Bool)? {
        let want = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !want.isEmpty else { return nil }
        if let hit = sums.first(where: { $0.value == want }) { return ("Matches \(hit.key.rawValue)", true) }
        return sums.count == ChecksumAlgorithm.allCases.count ? ("Does not match any checksum of this file", false) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Checksums").font(.headline)
                Spacer()
                Text("\(name) · \(bytes(size))").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(ChecksumAlgorithm.allCases, id: \.self) { algorithm in
                    GridRow {
                        Text(algorithm.rawValue)
                        if let sum = sums[algorithm] {
                            Text(sum).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(sum, forType: .string)
                            }
                            .controlSize(.small)
                        } else {
                            ProgressView().controlSize(.small)
                            Text("")
                        }
                    }
                }
                GridRow {
                    Text("Expected")
                    TextField("paste a published checksum to verify", text: $expected).textFieldStyle(.roundedBorder).font(.system(.caption, design: .monospaced))
                    Text("")
                }
            }
            if let verdict {
                Label(verdict.text, systemImage: verdict.ok ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundStyle(verdict.ok ? Color.green : Color.red)
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
            Text("MD5 and SHA-1 only show that a file arrived intact; use SHA-256 to rule out tampering.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Close", action: onClose).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 720)
        .task {
            for algorithm in ChecksumAlgorithm.allCases {
                do {
                    sums[algorithm] = try await service.checksum(path, algorithm: algorithm)
                } catch {
                    failure = message(error)
                    return
                }
            }
        }
    }
}
