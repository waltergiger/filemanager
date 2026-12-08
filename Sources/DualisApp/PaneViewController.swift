import AppKit
import DualisKit
import PaneCore
import ServiceAPI

enum PaneAction {
    case view, edit, copy, move, newFolder
    case delete(permanent: Bool)
}

protocol PaneHost: AnyObject {
    func pane(_ pane: PaneViewController, wants action: PaneAction)
    func paneLabel(for path: VFSPath) -> String
    func paneOpenShell(volume: String)
    func paneBecameActive(_ pane: PaneViewController)
    func paneWantsSwitch(_ pane: PaneViewController)
    func paneSessionChanged()
    func paneDropped(_ payload: DragPayload, on destination: VFSPath, move: Bool)
}

final class FileTableView: NSTableView {
    var keyHandler: ((NSEvent) -> Bool)?
    var onFocus: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) != true { super.keyDown(with: event) }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }
}

final class CursorRowView: NSTableRowView {
    var paneActive = false

    override func drawSelection(in dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        if paneActive {
            Palette.cursor.setFill()
            rect.fill()
        }
        (paneActive ? Palette.accent : Palette.line).setStroke()
        NSBezierPath(rect: rect).stroke()
    }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}

final class PaneViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private static let parentName = ".."
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    let service: DualisService
    weak var host: PaneHost?
    private(set) var session: PaneSession

    private var entries: [Entry] = []
    private var marked = Set<String>()
    private var sort = SortSpec()
    private var generation = 0
    private var notice: String?

    let table = FileTableView()
    private let tabBar = TabBarView()
    private let pathBar = ColorView(Palette.bg1, bottomLine: true)
    private let pathLabel = label(font: .systemFont(ofSize: 12), color: Palette.fg0)
    private let statusBar = ColorView(Palette.bg2)
    private let statusLabel = label(font: .systemFont(ofSize: 11), color: Palette.dim)

    var isActivePane = false {
        didSet {
            pathLabel.textColor = isActivePane ? Palette.fg0 : Palette.dim
            table.enumerateAvailableRowViews { row, _ in
                (row as? CursorRowView)?.paneActive = isActivePane
                row.needsDisplay = true
            }
        }
    }

    var currentPath: String { session.tabs[session.active].path }
    var current: VFSPath { VFSPath(volume: session.tabs[session.active].volume, path: currentPath) }
    var isLocal: Bool { current.volume == VFSPath.localVolume }
    /// Set while the volume is offline: the last known listing is shown pale and read-only.
    private(set) var pale = false

    init(service: DualisService, session: PaneSession) {
        self.service = service
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ColorView(Palette.bg1)

        pathBar.addSubview(pathLabel)
        statusBar.addSubview(statusLabel)
        // Long remote paths must truncate inside the pane rather than push the window wider.
        pathLabel.lineBreakMode = .byTruncatingHead
        for l in [pathLabel, statusLabel] { l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }

        let columns: [(String, String, CGFloat, SortSpec.Key?)] = [
            ("name", "Name", 220, .name), ("ext", "Ext", 56, .ext), ("size", "Size", 72, .size),
            ("modified", "Modified", 136, .modified), ("attr", "Attr", 96, nil),
        ]
        for (id, title, width, key) in columns {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = width
            c.minWidth = 40
            c.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            if let key { c.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: true) }
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.style = .plain
        table.backgroundColor = Palette.bg1
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.allowsTypeSelect = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.target = self
        table.registerForDraggedTypes(DragPayload.accepted)
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        // Other apps may take a copy; moving files out of a pane stays a deliberate F6.
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.doubleAction = #selector(openCursor)
        table.keyHandler = { [weak self] in self?.handleKey($0) ?? false }
        table.onFocus = { [weak self] in
            guard let self else { return }
            self.host?.paneBecameActive(self)
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [tabBar, pathBar, scroll, statusBar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tabBar.widthAnchor.constraint(equalTo: stack.widthAnchor), pathBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor), statusBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pathBar.heightAnchor.constraint(equalToConstant: 28), statusBar.heightAnchor.constraint(equalToConstant: 24),
            pathLabel.leadingAnchor.constraint(equalTo: pathBar.leadingAnchor, constant: 10),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: pathBar.trailingAnchor, constant: -10),
            pathLabel.centerYAnchor.constraint(equalTo: pathBar.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusBar.trailingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
        ])

        tabBar.onSelect = { [weak self] in self?.selectTab($0) }
        tabBar.onClose = { [weak self] in self?.closeTab($0) }
        tabBar.onTogglePin = { [weak self] in self?.togglePin($0) }
        tabBar.onNew = { [weak self] in self?.newTab() }
        tabBar.titleForVolume = { [weak self] id in
            guard let self else { return nil }
            if let file = VFSPath(volume: id, path: "/").archiveFile { return VFSPath(path: file).lastComponent }
            return self.host?.paneLabel(for: VFSPath(volume: id, path: "/")).replacingOccurrences(of: ":/", with: "")
        }
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        table.sizeToFit()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        applySettings()
        reload()
    }

    func applySettings() {
        table.rowHeight = CGFloat(SettingsStore.shared.value.rowHeight)
        pathLabel.font = Fonts.list()
        statusLabel.font = Fonts.ui(delta: -1.5)
        tabBar.render(session)
        rearrangeKeepingCursor()
    }

    // MARK: Navigation

    func navigateLocal(_ path: String) {
        navigate(to: VFSPath(path: path))
    }

    func navigate(to target: VFSPath, select name: String? = nil) {
        session.tabs[session.active].volume = target.volume
        session.tabs[session.active].path = target.path
        marked.removeAll()
        tabBar.render(session)
        host?.paneSessionChanged()
        reload(select: name)
    }

    private var raw: [Entry] = []

    func reload(select name: String? = nil) {
        generation += 1
        let gen = generation
        let path = current
        let keep = name ?? cursorEntry?.name
        pathLabel.stringValue = host?.paneLabel(for: path) ?? path.path
        Task { [service, sort] in
            let showHidden = SettingsStore.shared.value.showHidden
            do {
                let contents = try await service.list(path)
                let listed = contents.entries
                let arranged = await Task.detached(priority: .userInitiated) {
                    Listing.arrange(listed, sort: sort, showHidden: showHidden)
                }.value
                // A newer navigation supersedes this result; dropping it keeps slow folders from overwriting fast ones.
                guard gen == self.generation else { return }
                self.raw = listed
                self.pale = contents.stale
                self.show(arranged, notice: contents.stale ? "Offline · showing the last known listing" : nil, select: keep)
            } catch {
                guard gen == self.generation else { return }
                self.raw = []
                self.pale = (error as? VFSError) == .offline || (error as? VFSError) == .timeout
                let text = (error as? VFSError)?.message ?? error.localizedDescription
                self.show([], notice: text, select: nil)
            }
        }
    }

    private func rearrangeKeepingCursor() {
        let arranged = Listing.arrange(raw, sort: sort, showHidden: SettingsStore.shared.value.showHidden)
        show(arranged, notice: notice, select: cursorEntry?.name)
    }

    private func show(_ arranged: [Entry], notice: String?, select name: String?) {
        self.notice = notice
        // The top of an archive still has a way out: back to the folder the archive file is in.
        let parent = currentPath == "/" && current.archiveFile == nil ? [] : [Entry(name: Self.parentName, kind: .directory)]
        entries = parent + arranged
        table.reloadData()
        let row = name.flatMap { n in entries.firstIndex { $0.name == n } } ?? 0
        if !entries.isEmpty {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        updateStatus()
    }

    private func updateStatus(_ transient: String? = nil) {
        // Problems are reported in place, pale, never as a dialog.
        if let text = transient ?? notice {
            statusLabel.stringValue = text
            statusLabel.textColor = Palette.off
        } else {
            let shown = entries.filter { $0.name != Self.parentName }
            statusLabel.stringValue = Listing.summary(entries: shown, marked: marked)
            statusLabel.textColor = marked.isEmpty ? Palette.dim : Palette.mark
        }
    }

    func flash(_ text: String) { updateStatus(text) }

    var cursorEntry: Entry? {
        entries.indices.contains(table.selectedRow) ? entries[table.selectedRow] : nil
    }

    /// The folder a "here" action applies to: the folder under the cursor, else the pane's folder.
    var contextFolder: VFSPath {
        if let e = cursorEntry, e.isDirectory, e.name != Self.parentName { return current.appending(e.name) }
        return current
    }

    /// Marked entries if any, otherwise the entry under the cursor, as in Total Commander.
    var targetNames: [String] {
        if !marked.isEmpty { return entries.map(\.name).filter(marked.contains) }
        if let e = cursorEntry, e.name != Self.parentName { return [e.name] }
        return []
    }

    var targetEntries: [Entry] {
        let names = Set(targetNames)
        return entries.filter { names.contains($0.name) }
    }

    var siblingNames: Set<String> { Set(entries.map(\.name)).subtracting([Self.parentName]) }

    func clearMarks() {
        marked.removeAll()
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<entries.count), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
        updateStatus()
    }

    func goParent() {
        let here = current
        if here.isRoot, let file = here.archiveFile {
            let outer = VFSPath(path: file)
            return navigate(to: outer.parent, select: outer.lastComponent)
        }
        guard !here.isRoot else { return }
        navigate(to: here.parent, select: here.lastComponent)
    }

    @objc func openCursor() {
        guard let e = cursorEntry else { return }
        if e.name == Self.parentName { return goParent() }
        let target = current.appending(e.name)
        if e.isDirectory {
            navigate(to: target)
        } else if isLocal && VFSPath.isArchiveName(e.name) {
            navigate(to: VFSPath.archive(target.path))
        } else if isLocal {
            NSWorkspace.shared.open(URL(fileURLWithPath: target.path))
        } else {
            flash(current.archiveFile != nil ? "Inside an archive: F3 views the file, F5 unpacks it to the other pane." : "Remote file: F3 views it, F5 copies it to the other pane.")
        }
    }

    // MARK: Tabs

    func newTab() {
        session.tabs.append(TabSession(volume: current.volume, path: currentPath))
        selectTab(session.tabs.count - 1)
    }

    func selectTab(_ index: Int) {
        guard session.tabs.indices.contains(index) else { return }
        session.active = index
        marked.removeAll()
        tabBar.render(session)
        host?.paneSessionChanged()
        reload()
    }

    func closeTab(_ index: Int? = nil) {
        let i = index ?? session.active
        guard session.canClose(i) else {
            flash(session.tabs[i].pinned ? "Pinned tabs stay open. Unpin the tab to close it." : "The last tab stays open.")
            return
        }
        session.close(i)
        selectTab(session.active)
    }

    func togglePin(_ index: Int? = nil) {
        let i = index ?? session.active
        session.tabs[i].pinned.toggle()
        tabBar.render(session)
        host?.paneSessionChanged()
    }

    // MARK: Keys

    private func handleKey(_ event: NSEvent) -> Bool {
        let cmd = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 36, 76: openCursor()
        case 51: goParent()
        case 126 where cmd: goParent()
        case 125 where cmd: openCursor()
        case 48: host?.paneWantsSwitch(self)
        case 49: toggleMark()
        case 101: openTerminal()
        case 99: host?.pane(self, wants: .view)
        case 118: host?.pane(self, wants: .edit)
        case 96: host?.pane(self, wants: .copy)
        case 97: host?.pane(self, wants: .move)
        case 98: host?.pane(self, wants: .newFolder)
        case 100: host?.pane(self, wants: .delete(permanent: event.modifierFlags.contains(.shift)))
        default: return false
        }
        return true
    }

    func openTerminal() {
        let folder = contextFolder
        if folder.volume != VFSPath.localVolume {
            host?.paneOpenShell(volume: folder.volume)
        } else if !TerminalLauncher.open(path: folder.path) {
            flash("No terminal app found.")
        }
    }

    private func toggleMark() {
        let row = table.selectedRow
        guard let e = cursorEntry, e.name != Self.parentName else { return }
        if !marked.insert(e.name).inserted { marked.remove(e.name) }
        table.reloadData(forRowIndexes: [row], columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
        if row + 1 < entries.count {
            table.selectRowIndexes([row + 1], byExtendingSelection: false)
            table.scrollRowToVisible(row + 1)
        }
        updateStatus()
    }

    // MARK: Drag and drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard !pale, entries.indices.contains(row), entries[row].name != Self.parentName else { return nil }
        return DragPayload.item(for: current.appending(entries[row].name))
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        // Dragging a marked row takes all marked rows along; an unmarked row travels alone.
        guard let row = rowIndexes.first, entries.indices.contains(row), marked.contains(entries[row].name), marked.count > 1 else { return }
        let here = current
        session.draggingPasteboard.clearContents()
        session.draggingPasteboard.writeObjects(entries.map(\.name).filter(marked.contains).map { DragPayload.item(for: here.appending($0)) })
    }

    private func dropFolder(row: Int, operation: NSTableView.DropOperation) -> VFSPath? {
        guard !pale, current.archiveFile == nil else { return nil }
        if operation == .on, entries.indices.contains(row), entries[row].isDirectory, entries[row].name != Self.parentName {
            return current.appending(entries[row].name)
        }
        return current
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard let folder = dropFolder(row: row, operation: dropOperation) else { return [] }
        let payload = DragPayload(info.draggingPasteboard)
        guard !payload.isEmpty else { return [] }
        if payload.foreignURLs.isEmpty, DropRules.refusal(sources: payload.paths, destination: folder) != nil { return [] }
        // Anywhere but on a folder row means "into the folder this pane shows".
        if folder == current { tableView.setDropRow(-1, dropOperation: .on) }
        return DragPayload.operation(for: info)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let folder = row < 0 ? dropFolder(row: -1, operation: .above) : dropFolder(row: row, operation: dropOperation) else { return false }
        let payload = DragPayload(info.draggingPasteboard)
        guard !payload.isEmpty else { return false }
        host?.paneDropped(payload, on: folder, move: DragPayload.isMove(info))
        return true
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? CursorRowView ?? CursorRowView()
        view.identifier = id
        view.paneActive = isActivePane
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn else { return nil }
        let e = entries[row]
        let isParent = e.name == Self.parentName
        let isMarked = marked.contains(e.name)
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? FileCell ?? FileCell(id: column.identifier)
        let text: String
        var color = pale ? Palette.off : isMarked ? Palette.mark : Palette.dim
        var font = Fonts.list()
        switch column.identifier.rawValue {
        case "name":
            text = e.isDirectory ? e.name : e.stem
            color = pale ? Palette.off : isMarked ? Palette.mark : e.isDirectory ? Palette.fg0 : Palette.fg2
            if e.isDirectory { font = Fonts.list(bold: true) }
            cell.setIcon(e.isDirectory ? (e.isLink ? "folder.badge.gearshape" : "folder.fill") : (e.isLink ? "link" : "doc"),
                         tint: e.isDirectory && !pale ? Palette.link : Palette.off)
        case "ext": text = e.ext
        case "size": text = e.isDirectory ? "<DIR>" : Format.size(e.size)
        case "modified": text = isParent || e.modified == 0 ? "" : Self.dateFormatter.string(from: Date(timeIntervalSince1970: e.modified))
        default: text = isParent ? "" : Format.permissions(mode: e.mode, isDirectory: e.isDirectory, isLink: e.isLink)
        }
        cell.field.stringValue = text
        cell.field.textColor = color
        cell.field.font = font
        cell.field.alignment = column.identifier.rawValue == "size" ? .right : .left
        cell.field.lineBreakMode = column.identifier.rawValue == "name" ? .byTruncatingMiddle : .byClipping
        return cell
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        entries[row].name
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let d = tableView.sortDescriptors.first, let key = d.key.flatMap(SortSpec.Key.init(rawValue:)) else { return }
        sort = SortSpec(key: key, ascending: d.ascending)
        rearrangeKeepingCursor()
    }
}

final class FileCell: NSTableCellView {
    let field = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var leading: NSLayoutConstraint!
    private static var symbols: [String: NSImage] = [:]

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        field.lineBreakMode = .byTruncatingMiddle
        field.translatesAutoresizingMaskIntoConstraints = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.isHidden = true
        addSubview(icon)
        addSubview(field)
        textField = field
        leading = field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            leading, field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setIcon(_ name: String, tint: NSColor) {
        if Self.symbols[name] == nil {
            Self.symbols[name] = NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
        }
        icon.image = Self.symbols[name]
        icon.contentTintColor = tint
        icon.isHidden = false
        leading.constant = 30
    }
}
