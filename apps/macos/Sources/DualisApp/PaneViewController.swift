import AppKit
import DualisKit
import PaneCore
import Quartz
import ServiceAPI

/// Finder's commands on files. They reach a pane through the responder chain, so their shortcuts (⌘⌫, ⌘D, …) only
/// fire while a file list has the focus and keep their usual meaning in a text field.
enum PaneCommand {
    case open, info, duplicate, quickLook, trash, deleteNow, pasteMove, copyPaths
}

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
    func paneClipboard(_ pane: PaneViewController, cut: Bool)
    func panePaste(_ pane: PaneViewController, forceMove: Bool)
    func paneDuplicate(_ pane: PaneViewController)
    func paneRename(_ item: VFSPath, to name: String)
    var cutPaths: Set<VFSPath> { get }
    func paneTabDropped(from source: TabBarView, tab: Int, onto pane: PaneViewController, slot: Int)
    func paneOpenRemote(_ file: VFSPath, from pane: PaneViewController)
    func paneIsFavorite(_ folder: VFSPath) -> Bool
    func paneSetFavorite(_ folder: VFSPath, _ on: Bool)
}

final class FileTableView: NSTableView {
    var keyHandler: ((NSEvent) -> Bool)?
    var onFocus: (() -> Void)?
    /// Row under the pointer, or -1 for the empty area below the list.
    var menuProvider: ((Int) -> NSMenu?)?
    var onSlowClick: ((Int) -> Void)?
    var onClipboard: ((Selector) -> Void)?
    /// A click with ⇧ (true: a range) or ⌘ (false: one row in or out) on a row; it marks instead of moving a selection.
    var onMarkClick: ((Int, Bool) -> Void)?

    private var lastClick: (row: Int, time: TimeInterval)?
    private var renameTimer: Timer?

    override func menu(for event: NSEvent) -> NSMenu? {
        renameTimer?.invalidate()
        window?.makeFirstResponder(self)
        return menuProvider?(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseDown(with event: NSEvent) {
        renameTimer?.invalidate()
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point), column = self.column(at: point)
        let held = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if row >= 0, held == .shift || held == .command {
            window?.makeFirstResponder(self)
            onMarkClick?(row, held == .shift)
            return
        }
        let candidate = row >= 0 && SlowClick.startsRename(
            onCursorRow: row == selectedRow, paneHadFocus: window?.firstResponder === self,
            onName: column >= 0 && tableColumns[column].identifier.rawValue == "name",
            clickCount: event.clickCount, modifiers: !event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
            sinceLastClick: lastClick.flatMap { $0.row == row ? event.timestamp - $0.time : nil },
            doubleClickInterval: NSEvent.doubleClickInterval)
        lastClick = (row, event.timestamp)
        super.mouseDown(with: event)
        // super returns once the button is up or a drag has begun; a pointer that travelled was a drag, not a click.
        guard candidate, selectedRow == row, let now = window?.mouseLocationOutsideOfEventStream else { return }
        guard hypot(now.x - event.locationInWindow.x, now.y - event.locationInWindow.y) < 4 else { return }
        // Waiting out the double-click interval lets a second quick click open the item instead.
        renameTimer = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.selectedRow == row, self.window?.firstResponder === self else { return }
                self.onSlowClick?(row)
            }
        }
    }

    @objc func cut(_ sender: Any?) { onClipboard?(#selector(cut(_:))) }
    @objc func copy(_ sender: Any?) { onClipboard?(#selector(copy(_:))) }
    @objc func paste(_ sender: Any?) { onClipboard?(#selector(paste(_:))) }
    /// The list has one cursor row; "select all" means marking, which is what the F-keys act on.
    var onMarkAll: ((Bool) -> Void)?
    override func selectAll(_ sender: Any?) { onMarkAll?(true) }
    override func deselectAll(_ sender: Any?) { onMarkAll?(false) }
    /// NSTableView switches both menu items off for a list with a single selection, which this one is.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(selectAll(_:)) || item.action == #selector(deselectAll(_:)) { return true }
        let commands = [#selector(openItems(_:)), #selector(getInfo(_:)), #selector(duplicateItems(_:)), #selector(quickLook(_:)),
                        #selector(moveToTrash(_:)), #selector(deleteImmediately(_:)), #selector(pasteAsMove(_:)), #selector(copyPaths(_:))]
        if let action = item.action, commands.contains(action) { return true }
        return super.validateUserInterfaceItem(item)
    }

    var onCommand: ((PaneCommand) -> Void)?
    @objc func openItems(_ sender: Any?) { onCommand?(.open) }
    @objc func getInfo(_ sender: Any?) { onCommand?(.info) }
    @objc func duplicateItems(_ sender: Any?) { onCommand?(.duplicate) }
    @objc func quickLook(_ sender: Any?) { onCommand?(.quickLook) }
    @objc func moveToTrash(_ sender: Any?) { onCommand?(.trash) }
    @objc func deleteImmediately(_ sender: Any?) { onCommand?(.deleteNow) }
    @objc func pasteAsMove(_ sender: Any?) { onCommand?(.pasteMove) }
    @objc func copyPaths(_ sender: Any?) { onCommand?(.copyPaths) }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) != true { super.keyDown(with: event) }
    }

    // MARK: Quick Look

    /// The files Quick Look shows for this list right now.
    var previewItems: (() -> [URL])?
    private var previewing: [URL] = []
    private var controlsPreview = false

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible { panel.orderOut(nil) } else { panel.makeKeyAndOrderFront(nil) }
    }

    /// The cursor moved while the panel is open: it follows.
    func refreshQuickLook() {
        guard controlsPreview, let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        previewing = previewItems?() ?? []
        panel.reloadData()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        previewing = previewItems?() ?? []
        controlsPreview = true
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        controlsPreview = false
        previewing = []
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }
}

extension FileTableView: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewing.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewing.indices.contains(index) ? previewing[index] as NSURL : nil
    }

    /// ↑ and ↓ in the panel move the cursor in the list, as in Finder.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, event.keyCode == 125 || event.keyCode == 126 else { return false }
        keyDown(with: event)
        return true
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

/// A menu item that carries what it does, so a menu can be put together without a selector per entry.
final class ActionItem: NSMenuItem {
    private var run: (() -> Void)?

    convenience init(_ title: String, key: String? = nil, enabled: Bool = true, run: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.run = run
        target = self
        isEnabled = enabled
        if let key { badge = NSMenuItemBadge(string: key) }
    }

    @objc private func fire() { run?() }
}

final class PaneViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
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
    /// What a context-menu command acts on while it runs; nil means "marked rows, else the cursor".
    private var menuTargets: [String]?
    private var renameField: NSTextField?
    private var renaming: String?
    private var sharePicker: NSSharingServicePicker?
    private var history = FolderHistory<VFSPath>()
    private let openWith = OpenWithMenu()

    let table = FileTableView()
    private let tabBar = TabBarView()
    private let pathBar = ColorView(Palette.bg1, bottomLine: true)
    private let crumbBar = PathBarView()
    private let autosave: String
    private let statusBar = ColorView(Palette.bg2)
    private let statusLabel = label(font: .systemFont(ofSize: 11), color: Palette.dim)

    var isActivePane = false {
        didSet {
            crumbBar.active = isActivePane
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

    init(service: DualisService, session: PaneSession, autosave: String) {
        self.service = service
        self.session = session
        self.autosave = autosave
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ColorView(Palette.bg1)

        pathBar.addSubview(crumbBar)
        statusBar.addSubview(statusLabel)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        crumbBar.onNavigate = { [weak self] crumb in
            guard let self else { return }
            self.view.window?.makeFirstResponder(self.table)
            crumb.path == self.current ? self.reload() : self.navigate(to: crumb.path, select: crumb.next)
        }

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
        // Column widths and order are remembered per pane.
        table.autosaveName = autosave
        table.autosaveTableColumns = true
        let hidden = Set(UserDefaults.standard.stringArray(forKey: hiddenColumnsKey) ?? [])
        for column in table.tableColumns where column.identifier.rawValue != "name" { column.isHidden = hidden.contains(column.identifier.rawValue) }
        let columnsMenu = NSMenu()
        columnsMenu.delegate = self
        table.headerView?.menu = columnsMenu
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
        table.menuProvider = { [weak self] in self?.contextMenu(row: $0) }
        table.onSlowClick = { [weak self] in self?.beginRename(row: $0) }
        table.onMarkAll = { [weak self] in self?.markAll($0) }
        table.onMarkClick = { [weak self] row, range in self?.markClick(row: row, range: range) }
        table.onClipboard = { [weak self] action in
            guard let self else { return }
            switch action {
            case #selector(FileTableView.cut(_:)): self.host?.paneClipboard(self, cut: true)
            case #selector(FileTableView.copy(_:)): self.host?.paneClipboard(self, cut: false)
            default: self.host?.panePaste(self, forceMove: false)
            }
        }
        table.onCommand = { [weak self] in self?.perform($0) }
        table.previewItems = { [weak self] in self?.previewURLs() ?? [] }
        openWith.note = { [weak self] in self?.flash($0) }
        table.onFocus = { [weak self] in
            guard let self else { return }
            self.host?.paneBecameActive(self)
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        // The name editor does not travel with the list, so scrolling finishes the rename first.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endRename(commit: true, refocus: true) }
        }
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
            crumbBar.leadingAnchor.constraint(equalTo: pathBar.leadingAnchor, constant: 10),
            crumbBar.trailingAnchor.constraint(equalTo: pathBar.trailingAnchor, constant: -10),
            crumbBar.topAnchor.constraint(equalTo: pathBar.topAnchor), crumbBar.bottomAnchor.constraint(equalTo: pathBar.bottomAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusBar.trailingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
        ])

        tabBar.onSelect = { [weak self] in self?.selectTab($0) }
        tabBar.onClose = { [weak self] in self?.closeTab($0) }
        tabBar.onTogglePin = { [weak self] in self?.togglePin($0) }
        tabBar.onRename = { [weak self] in self?.renameTab($0) }
        tabBar.onNew = { [weak self] in self?.newTab() }
        tabBar.onDropTab = { [weak self] source, index, slot in
            guard let self else { return }
            self.host?.paneTabDropped(from: source, tab: index, onto: self, slot: slot)
        }
        tabBar.titleForVolume = { [weak self] id in
            guard let self else { return nil }
            if let file = VFSPath(volume: id, path: "/").archiveFile { return VFSPath(path: file).lastComponent }
            return self.host?.paneLabel(for: VFSPath(volume: id, path: "/")).replacingOccurrences(of: ":/", with: "")
        }
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Not while the pane is still being laid out at no width: fitting then would squeeze every column, and the
        // squeezed widths would be remembered.
        if view.bounds.width > 300 { table.sizeToFit() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        applySettings()
        reload()
    }

    func applySettings() {
        table.rowHeight = CGFloat(SettingsStore.shared.value.rowHeight)
        crumbBar.font = Fonts.list()
        statusLabel.font = Fonts.ui(delta: -1.5)
        tabBar.render(session)
        rearrangeKeepingCursor()
    }

    // MARK: Navigation

    func navigateLocal(_ path: String) {
        navigate(to: VFSPath(path: path))
    }

    func navigate(to target: VFSPath, select name: String? = nil, record: Bool = true) {
        if record, target != current { history.visited(leaving: current) }
        session.navigate(toVolume: target.volume, path: target.path)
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
        crumbBar.crumbs = PathCrumbs.crumbs(for: path, rootTitle: host?.paneLabel(for: VFSPath(volume: path.volume, path: "/")) ?? "/")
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
        endRename(commit: false, refocus: renameField?.currentEditor() != nil)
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
        if let menuTargets { return menuTargets }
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
        refreshRows()
    }

    func refreshRows() {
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

    func goBack() {
        guard let place = history.goBack(from: current) else { return flash("No earlier folder in this tab.") }
        let from = current
        navigate(to: place, select: from.parent == place ? from.lastComponent : nil, record: false)
    }

    func goForward() {
        guard let place = history.goForward(from: current) else { return flash("No later folder in this tab.") }
        navigate(to: place, record: false)
    }

    /// ⌘O: everything marked, else the item under the cursor.
    func openTargets() {
        let chosen = targetEntries
        if chosen.isEmpty { return openCursor() }
        if chosen.count == 1 { return open(chosen[0]) }
        guard isLocal else { return flash("On a server or in an archive, open one file at a time.") }
        let files = chosen.filter { !$0.isDirectory }
        guard !files.isEmpty else { return flash("Open one folder at a time.") }
        // Each file may start a program; a slip on a large marked set should not start a hundred of them.
        guard files.count <= 25 else { return flash("\(files.count) files are marked. Open works on up to 25 at a time.") }
        let here = current
        for file in files { NSWorkspace.shared.open(URL(fileURLWithPath: here.appending(file.name).path)) }
    }

    @objc func openCursor() {
        guard let e = cursorEntry else { return }
        open(e)
    }

    private func open(_ e: Entry) {
        if e.name == Self.parentName { return goParent() }
        let target = current.appending(e.name)
        if e.isDirectory {
            navigate(to: target)
        } else if isLocal && VFSPath.isArchiveName(e.name) {
            navigate(to: VFSPath.archive(target.path))
        } else if isLocal {
            NSWorkspace.shared.open(URL(fileURLWithPath: target.path))
        } else {
            host?.paneOpenRemote(target, from: self)
        }
    }

    // MARK: Tabs

    func owns(_ bar: TabBarView) -> Bool { bar === tabBar }

    /// Tabs were dragged in, out or around; the pane shows whatever is active afterwards.
    func replaceSession(_ new: PaneSession) {
        guard new != session else { return }
        session = new
        history.clear()
        marked.removeAll()
        tabBar.render(session)
        reload()
    }

    func newTab() {
        session.tabs.append(TabSession(volume: current.volume, path: currentPath))
        selectTab(session.tabs.count - 1)
    }

    func selectTab(_ index: Int) {
        guard session.tabs.indices.contains(index) else { return }
        session.active = index
        history.clear()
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

    func renameTab(_ index: Int? = nil) {
        let i = index ?? session.active
        guard session.tabs.indices.contains(i), let window = view.window else { return }
        let tab = session.tabs[i]
        let alert = NSAlert()
        alert.messageText = "Name for this tab"
        alert.informativeText = "\(tab.path)\nA name of your own is marked with *. Leave the field empty to show the folder's name again."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = (tab.path as NSString).lastPathComponent
        field.stringValue = tab.title ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            defer { self.view.window?.makeFirstResponder(self.table) }
            // The tabs may have changed while the sheet was open; only the same tab is renamed.
            guard response == .alertFirstButtonReturn, self.session.tabs.indices.contains(i), self.session.tabs[i] == tab else { return }
            self.session.tabs[i].setTitle(field.stringValue)
            self.tabBar.render(self.session)
            self.host?.paneSessionChanged()
        }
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
        let ctrl = event.modifierFlags.contains(.control)
        let shiftOnly = event.modifierFlags.intersection([.command, .shift, .option, .control]) == .shift
        switch event.keyCode {
        // Ctrl+A as on Windows; ⌘A and ⌥⌘A arrive through the Edit menu.
        case 0 where ctrl: markAll(!event.modifierFlags.contains(.shift))
        // ⇧ with a key that moves the cursor marks everything it passes.
        case 125 where shiftOnly: extendMarks(to: table.selectedRow + 1)
        case 126 where shiftOnly: extendMarks(to: table.selectedRow - 1)
        case 115 where shiftOnly: extendMarks(to: 0)
        case 119 where shiftOnly: extendMarks(to: entries.count - 1)
        case 116 where shiftOnly: extendMarks(to: max(0, table.selectedRow - pageRows))
        case 121 where shiftOnly: extendMarks(to: min(entries.count - 1, table.selectedRow + pageRows))
        case 36, 76: openCursor()
        case 51: goParent()
        case 126 where cmd: goParent()
        case 125 where cmd: openCursor()
        case 48 where ctrl: cycleTab(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 48: host?.paneWantsSwitch(self)
        case 49: toggleMark()
        case 101: openTerminal()
        case 99: host?.pane(self, wants: .view)
        case 118: host?.pane(self, wants: .edit)
        case 120: beginRename()
        case 97 where event.modifierFlags.contains(.shift): beginRename()
        case 96: host?.pane(self, wants: .copy)
        case 97: host?.pane(self, wants: .move)
        case 98: host?.pane(self, wants: .newFolder)
        case 100: host?.pane(self, wants: .delete(permanent: event.modifierFlags.contains(.shift)))
        default: return false
        }
        return true
    }

    func cycleTab(_ step: Int) {
        let count = session.tabs.count
        guard count > 1 else { return }
        selectTab((session.active + step + count) % count)
    }

    // MARK: Finder commands

    private func perform(_ command: PaneCommand) {
        switch command {
        case .open: openTargets()
        case .info: showInfo()
        case .duplicate: host?.paneDuplicate(self)
        case .quickLook: toggleQuickLook()
        case .trash: host?.pane(self, wants: .delete(permanent: false))
        case .deleteNow: host?.pane(self, wants: .delete(permanent: true))
        case .pasteMove: host?.panePaste(self, forceMove: true)
        case .copyPaths: copyPaths(targetNames.isEmpty ? [current] : targetNames.map(current.appending))
        }
    }

    private func copyPaths(_ subject: [VFSPath]) {
        let text = subject.map { $0.volume == VFSPath.localVolume ? $0.path : host?.paneLabel(for: $0) ?? $0.path }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text.joined(separator: "\n"), forType: .string)
        flash(subject.count == 1 ? "Path copied." : "\(subject.count) paths copied.")
    }

    private func showInfo() {
        guard isLocal else { return flash("Get Info is Finder's window; it shows files on this Mac only.") }
        let paths = (targetNames.isEmpty ? [current] : targetNames.map(current.appending)).map(\.path)
        guard paths.count <= 10 else { return flash("\(paths.count) items are marked. Get Info opens up to 10 windows at a time.") }
        FinderInfo.show(paths) { [weak self] problem in self?.flash(problem) }
    }

    private func previewURLs() -> [URL] {
        isLocal ? targetNames.map { URL(fileURLWithPath: current.appending($0).path) } : []
    }

    private func toggleQuickLook() {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { return table.toggleQuickLook() }
        guard isLocal else { return flash("Quick Look shows files on this Mac. F3 views a file on a server or in an archive.") }
        guard !previewURLs().isEmpty else { return flash("Nothing selected.") }
        table.toggleQuickLook()
    }

    /// Files on this Mac among `names`; folders and anything on a server have no "Open With".
    private func openWithFiles(_ names: [String]) -> [URL] {
        guard isLocal else { return [] }
        let wanted = Set(names)
        let here = current
        return entries.filter { wanted.contains($0.name) && !$0.isDirectory }.map { URL(fileURLWithPath: here.appending($0.name).path) }
    }

    /// File › Open With, for what the pane's commands act on.
    func fillOpenWithMenu(_ menu: NSMenu) {
        openWith.fill(menu, files: openWithFiles(targetNames))
    }

    func openTerminal(in chosen: VFSPath? = nil) {
        let folder = chosen ?? contextFolder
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

    private var gesture = MarkGesture()
    // True while this pane itself moves the cursor as part of a range; any other move ends the range.
    private var extending = false

    private var pageRows: Int { max(1, Int(table.visibleRect.height / max(1, table.rowHeight + table.intercellSpacing.height)) - 1) }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !extending { gesture.reset() }
        table.refreshQuickLook()
    }

    private func extendMarks(to target: Int) {
        guard entries.indices.contains(target) else { return }
        gesture.extend(cursor: table.selectedRow, to: target, names: entries.map(\.name), marked: &marked, unmarkable: Self.parentName)
        showMarks(cursor: target)
    }

    private func markClick(row: Int, range: Bool) {
        guard range else {
            gesture.toggle(cursor: table.selectedRow, row: row, names: entries.map(\.name), marked: &marked, unmarkable: Self.parentName)
            showMarks(cursor: row)
            return
        }
        extendMarks(to: row)
    }

    private func showMarks(cursor: Int) {
        extending = true
        table.reloadData()
        table.selectRowIndexes([cursor], byExtendingSelection: false)
        table.scrollRowToVisible(cursor)
        extending = false
        updateStatus()
    }

    func markAll(_ on: Bool) {
        marked = on ? Set(entries.map(\.name).filter { $0 != Self.parentName }) : []
        let cursor = table.selectedRow
        table.reloadData()
        if entries.indices.contains(cursor) { table.selectRowIndexes([cursor], byExtendingSelection: false) }
        updateStatus()
    }

    /// A program icon arrived; only the name cells on screen need it.
    func iconsChanged() {
        let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        let visible = table.rows(in: table.visibleRect)
        guard column >= 0, visible.length > 0 else { return }
        table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<visible.location + visible.length), columnIndexes: [column])
    }

    // MARK: Columns

    private var hiddenColumnsKey: String { autosave + ".hiddenColumns" }

    /// One entry per column that can be switched off. The name column always stays.
    func fillColumnsMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        for column in table.tableColumns where column.identifier.rawValue != "name" {
            let item = ActionItem(column.title) { [weak self] in self?.toggleColumn(column) }
            item.state = column.isHidden ? .off : .on
            menu.addItem(item)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) { fillColumnsMenu(menu) }

    private func toggleColumn(_ column: NSTableColumn) {
        column.isHidden.toggle()
        UserDefaults.standard.set(table.tableColumns.filter(\.isHidden).map(\.identifier.rawValue), forKey: hiddenColumnsKey)
        table.sizeToFit()
    }

    // MARK: Rename in place

    func beginRename(row chosen: Int? = nil) {
        let row = chosen ?? table.selectedRow
        guard renameField == nil, entries.indices.contains(row), entries[row].name != Self.parentName else { return }
        if pale { return flash("This volume is offline. It reconnects on its own when the server is reachable.") }
        if current.archiveFile != nil { return flash("Archives are read-only.") }
        let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        guard column >= 0 else { return }
        let e = entries[row]
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
        let font = Fonts.list()
        var frame = table.frameOfCell(atColumn: column, row: row)
        frame.origin.x += 28
        frame.size.width -= 32
        let height = min(frame.height, ceil(font.ascender - font.descender + font.leading) + 4)
        frame = frame.insetBy(dx: 0, dy: (frame.height - height) / 2)
        // The editor sits on the pane, not in the table: a table exposes only its rows to accessibility, so a field
        // inside it would be invisible to VoiceOver and to anything else that asks what has the focus.
        let field = NSTextField(frame: view.convert(frame, from: table))
        field.stringValue = e.name
        field.font = font
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = Palette.bg0
        field.textColor = Palette.fg0
        field.cell?.isScrollable = true
        field.cell?.usesSingleLineMode = true
        field.delegate = self
        view.addSubview(field)
        renameField = field
        renaming = e.name
        view.window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: SlowClick.selectionLength(name: e.name, isDirectory: e.isDirectory))
    }

    private func endRename(commit: Bool, refocus: Bool) {
        guard let field = renameField, let old = renaming else { return }
        // Cleared first: taking the field away ends its editing, which calls back in here.
        renameField = nil
        renaming = nil
        let name = field.stringValue
        if refocus { view.window?.makeFirstResponder(table) }
        field.removeFromSuperview()
        if commit { host?.paneRename(current.appending(old), to: name) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): endRename(commit: true, refocus: true)
        case #selector(NSResponder.cancelOperation(_:)): endRename(commit: false, refocus: true)
        default: return false
        }
        return true
    }

    /// Clicking elsewhere keeps what was typed, as Finder does.
    func controlTextDidEndEditing(_ obj: Notification) {
        endRename(commit: true, refocus: false)
    }

    // MARK: Context menu

    private func contextMenu(row: Int) -> NSMenu? {
        endRename(commit: true, refocus: true)
        let onItem = entries.indices.contains(row) && entries[row].name != Self.parentName
        if entries.indices.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        // A marked row stands for all marked rows; any other row is acted on alone, whatever is marked elsewhere.
        let names: [String] = !onItem ? [] : marked.contains(entries[row].name) ? entries.map(\.name).filter(marked.contains) : [entries[row].name]
        let here = current
        let sources = names.map(here.appending)
        let single = names.count == 1 ? entries[row] : nil
        let writable = !pale && here.archiveFile == nil
        let local = isLocal

        // Host commands read `targetNames`; this pins them to what the menu was opened on for the length of the call.
        func on(_ work: @escaping () -> Void) -> () -> Void {
            { [weak self] in
                guard let self else { return }
                self.menuTargets = names
                defer { self.menuTargets = nil }
                work()
            }
        }
        func ask(_ action: PaneAction) -> () -> Void { on { [weak self] in self.map { $0.host?.pane($0, wants: action) } } }

        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, key: String? = nil, enabled: Bool = true, _ run: @escaping () -> Void) {
            menu.addItem(ActionItem(title, key: key, enabled: enabled, run: run))
        }

        if onItem {
            add("Open", key: names.count > 1 ? "⌘O" : "↩", on { [weak self] in self?.openTargets() })
            let files = openWithFiles(names)
            // Only where every chosen item is a file on this Mac; a folder among them has no program to pick.
            if local, files.count == names.count { menu.addItem(openWith.item(for: files)) }
            if local { add("Quick Look", key: "⌘Y", on { [weak self] in self?.perform(.quickLook) }) }
            add("View", key: "F3", enabled: single?.isDirectory == false && !pale, ask(.view))
            add("Edit", key: "F4", enabled: single?.isDirectory == false && local, ask(.edit))
            menu.addItem(.separator())
            add("Cut", key: "⌘X", enabled: writable, on { [weak self] in self.map { $0.host?.paneClipboard($0, cut: true) } })
            add("Copy", key: "⌘C", enabled: !pale, on { [weak self] in self.map { $0.host?.paneClipboard($0, cut: false) } })
        }
        add("Paste", key: "⌘V", enabled: writable && !DragPayload(NSPasteboard.general).isEmpty) { [weak self] in self.map { $0.host?.panePaste($0, forceMove: false) } }
        menu.addItem(.separator())
        if onItem {
            add("Copy to Other Pane…", key: "F5", enabled: !pale, ask(.copy))
            add("Move to Other Pane…", key: "F6", enabled: writable, ask(.move))
            menu.addItem(.separator())
            add("Rename", key: "F2", enabled: writable && single != nil) { [weak self] in self?.beginRename(row: row) }
            add("Duplicate", key: "⌘D", enabled: writable, on { [weak self] in self?.perform(.duplicate) })
        }
        add("New Folder…", key: "F7", enabled: writable, ask(.newFolder))
        if onItem {
            // Remote volumes have no Trash; the confirmation says so before anything is deleted.
            add(local ? "Move to Trash…" : "Delete…", key: "F8", enabled: writable, ask(.delete(permanent: false)))
            if local {
                let forever = ActionItem("Delete Permanently…", key: "⇧F8", enabled: writable, run: ask(.delete(permanent: true)))
                forever.isAlternate = true
                forever.keyEquivalentModifierMask = .option
                menu.addItem(forever)
            }
        }
        menu.addItem(.separator())
        if onItem, local {
            let picker = NSSharingServicePicker(items: sources.map { URL(fileURLWithPath: $0.path) })
            sharePicker = picker
            menu.addItem(picker.standardShareMenuItem)
        }
        let subject = sources.isEmpty ? [here] : sources
        add(subject.count > 1 ? "Copy Paths" : "Copy Path", key: "⌥⌘C") { [weak self] in self?.copyPaths(subject) }
        if local {
            add("Get Info", key: "⌘I") { [weak self] in
                FinderInfo.show(subject.prefix(10).map(\.path)) { problem in self?.flash(problem) }
            }
            add("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting(subject.map { URL(fileURLWithPath: $0.path) }) }
        }
        let folder = single?.isDirectory == true ? here.appending(single!.name) : here
        add("Open Terminal Here", key: "F9") { [weak self] in self?.openTerminal(in: folder) }
        // On a folder row: that folder. Anywhere else: the folder the pane shows. Not inside archives, which are files.
        if folder.archiveFile == nil, names.count <= 1 {
            let isFavorite = host?.paneIsFavorite(folder) ?? false
            add(isFavorite ? "Remove from Favorites" : "Add to Favorites") { [weak self] in self?.host?.paneSetFavorite(folder, !isFavorite) }
        }
        menu.addItem(.separator())
        add("Refresh", key: "⌘R") { [weak self] in self?.reload() }
        return menu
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
        let cut = host?.cutPaths ?? []
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? FileCell ?? FileCell(id: column.identifier)
        let text: String
        var color = pale ? Palette.off : isMarked ? Palette.mark : Palette.dim
        var font = Fonts.list()
        switch column.identifier.rawValue {
        case "name":
            text = e.isDirectory ? e.name : e.stem
            color = pale ? Palette.off : isMarked ? Palette.mark : e.isDirectory ? Palette.fg0 : Palette.fg2
            if e.isDirectory { font = Fonts.list(bold: true) }
            if !e.isDirectory, !e.isLink, let program = FileIcons.shared.icon(forExtension: e.ext) {
                cell.setImage(program, faded: pale)
            } else {
                cell.setIcon(e.isDirectory ? (e.isLink ? "folder.badge.gearshape" : "folder.fill") : (e.isLink ? "link" : "doc"),
                             tint: e.isDirectory && !pale ? Palette.link : Palette.off)
            }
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
        // Cut items stay where they are until pasted; they are shown faded meanwhile.
        cell.alphaValue = !isParent && cut.contains(current.appending(e.name)) ? 0.4 : 1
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
            icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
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
        icon.alphaValue = 1
        icon.isHidden = false
        leading.constant = 30
    }

    func setImage(_ image: NSImage, faded: Bool) {
        icon.image = image
        icon.contentTintColor = nil
        icon.alphaValue = faded ? 0.45 : 1
        icon.isHidden = false
        leading.constant = 30
    }
}
