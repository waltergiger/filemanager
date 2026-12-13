import AppKit
import DualisKit
import PaneCore
import ServiceAPI

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class RowView: NSStackView {
    var fill: NSColor? { didSet { if fill != oldValue { needsDisplay = true } } }
    /// Drawn while a drag hovers over the row and a drop would land in it.
    var ring = false { didSet { if ring != oldValue { needsDisplay = true } } }
    /// Marks the folder the linked pane is showing.
    var here = false { didSet { if here != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        if let fill {
            fill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        if here {
            Palette.accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: 2, width: 3, height: bounds.height - 4), xRadius: 1.5, yRadius: 1.5).fill()
        }
        if ring {
            Palette.accent.setStroke()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            path.lineWidth = 2
            path.stroke()
        }
    }
}

/// A row's button that can also be dragged. NSButton tracks the mouse itself and would never let a drag start, so a
/// draggable row follows the mouse here: released in place it is a click, moved away it becomes a drag.
private final class RowButton: NSButton, NSDraggingSource {
    var dragPath: VFSPath?

    override func mouseDown(with event: NSEvent) {
        guard let dragPath, let window else { return super.mouseDown(with: event) }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                if bounds.contains(convert(next.locationInWindow, from: nil)) { sendAction(action, to: target) }
                return
            }
            guard hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 4 else { continue }
            let item = NSDraggingItem(pasteboardWriter: DragPayload.item(for: dragPath))
            let image = NSImage(size: bounds.size)
            if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
                cacheDisplay(in: bounds, to: rep)
                image.addRepresentation(rep)
            }
            item.setDraggingFrame(bounds, contents: image)
            beginDraggingSession(with: [item], event: event, source: self)
            return
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move, .generic] : .copy
    }
}

/// The left column: favourites, local volumes and permanent network volumes. Every one of them opens into a tree of
/// its folders, loaded one level at a time and only when asked for, so an unreachable server is never touched here.
///
/// Keys while the sidebar has the focus: arrows move and open/close branches, Return opens in the active pane,
/// ⌘Return in the other pane, ⌥Return in a new tab, Space toggles, ⌃Return or ⇧F10 shows the menu, letters jump,
/// Tab or Esc goes back to the pane. File operations on the cursor row: F7 new folder inside, F2 or ⇧F6 rename,
/// F5 / F6 copy or move to the active pane, F8 or ⌘⌫ to the Trash, ⇧F8 delete permanently.
final class SidebarView: NSView, NSMenuDelegate {
    enum Target { case active, other, newTab }
    enum FileAction { case newFolder, rename, copyToActivePane, moveToActivePane, delete(permanent: Bool) }

    var onFile: (FileAction, VFSPath) -> Void = { _, _ in }

    var onOpen: (VFSPath, Target) -> Void = { _, _ in }
    var onLeave: () -> Void = {}
    var onTerminal: (VFSPath) -> Void = { _ in }
    var onDrop: (DragPayload, VFSPath, Bool) -> Void = { _, _, _ in }
    var onConnect: () -> Void = {}
    var onRetry: (String) -> Void = { _ in }
    var onRemove: (String) -> Void = { _ in }
    var onRename: (VolumeStatus) -> Void = { _ in }
    var onFavorite: (VFSPath, Bool) -> Void = { _, _ in }
    /// Folders the user added to Favorites; the fixed places (Home, Desktop, …) are not part of it.
    var favorites: [FavoriteFolders.Item] = [] { didSet { if favorites != oldValue { render() } } }

    private enum Item {
        case section(key: String, title: String)
        case place(LocalPlace)
        case favorite(String)
        case volume(VolumeStatus)
        case folder(String)
        case note(String)
    }

    private struct Row {
        var item: Item
        var depth = 0
        var path: VFSPath?
        var canExpand = false

        var selectable: Bool { if case .note = item { false } else { true } }
        var title: String {
            switch item {
            case .section(_, let title): title
            case .place(let p): p.name
            case .volume(let s): s.record.displayName
            case .folder(let n), .note(let n), .favorite(let n): n
            }
        }
        /// Survives a redraw so the cursor stays on the same thing when rows above it come and go.
        var key: String {
            switch item {
            case .section(let key, _): "s|" + key
            case .place: "p|" + (path?.path ?? "")
            case .favorite: "u|\(path?.volume ?? "")|\(path?.path ?? "")"
            case .volume(let s): "v|" + s.id
            case .folder: "f|\(path?.volume ?? "")|\(path?.path ?? "")"
            case .note: ""
            }
        }
    }

    /// More than this many subfolders are not drawn; the pane is the place for long lists.
    private static let maxChildren = 150
    private static let bundleExtensions: Set<String> = ["app", "bundle", "framework", "plugin", "kext", "photoslibrary", "xcodeproj", "lproj"]

    private let service: DualisService
    private let store: Store<SidebarState>
    /// The folder shown by the pane this sidebar belongs to.
    var here: VFSPath? { didSet { if here != oldValue { paintCursor() } } }
    private var state: SidebarState
    private var expanded: Set<VFSPath>
    private var children: [VFSPath: [String]] = [:]
    private var loading = Set<VFSPath>()
    private var volumes: [VolumeStatus] = []
    private var rows: [Row] = []
    private var rowViews: [RowView] = []
    private var cursor: Int?
    private var cursorKey = ""
    private var wantedKey: String?
    private var typed = (text: "", at: Date.distantPast)
    private var dropKey: String?
    private var springTimer: Timer?
    private let contextMenu = NSMenu()
    private var menuRow: Row?
    /// Set when the menu is opened from the keyboard, where there is no mouse position to find the row by.
    private var menuFromKeyboard = false
    private let stack = NSStackView()
    private let scroll = NSScrollView()

    init(service: DualisService, stateFile: String = "sidebar.json") {
        self.service = service
        store = Store<SidebarState>(url: SettingsStore.supportDir.appendingPathComponent(stateFile))
        state = store.load() ?? SidebarState()
        expanded = Set(state.expanded)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -6),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -8),
        ])
        contextMenu.delegate = self
        contextMenu.autoenablesItems = false
        menu = contextMenu
        registerForDraggedTypes(DragPayload.accepted)
        render()
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(volumes new: [VolumeStatus]) {
        // What was listed while a volume was reachable says nothing once its state changes.
        for status in new where volumes.first(where: { $0.id == status.id })?.state.isOnline != status.state.isOnline {
            children = children.filter { $0.key.volume != status.id }
        }
        volumes = new
        render()
    }

    /// Folders in these places changed (a job finished); their open branches are read again.
    func refresh(_ paths: Set<VFSPath>) {
        let stale = paths.filter { children[$0] != nil }
        guard !stale.isEmpty else { return }
        stale.forEach { children[$0] = nil }
        render()
    }

    /// A folder got a new name: what was open below it stays open under the new one.
    func renamed(_ old: VFSPath, to new: VFSPath) {
        func moved(_ path: VFSPath) -> VFSPath? {
            guard path == old || DropRules.isInside(path, old) else { return nil }
            return VFSPath(volume: new.volume, path: new.path + path.path.dropFirst(old.path.count))
        }
        expanded = Set(expanded.map { moved($0) ?? $0 })
        children = children.filter { moved($0.key) == nil }
        children[old.parent] = nil
        if cursorKey == "f|\(old.volume)|\(old.path)" { wantedKey = "f|\(new.volume)|\(new.path)" }
        save()
        render()
    }

    // MARK: Model

    private func buildRows() -> [Row] {
        var out: [Row] = []
        let collapsed = Set(state.collapsedSections)

        func branch(_ path: VFSPath, depth: Int) {
            guard expanded.contains(path) else { return }
            guard let names = children[path] else {
                out.append(Row(item: .note("Loading…"), depth: depth))
                load(path)
                return
            }
            for name in names.prefix(Self.maxChildren) {
                let child = path.appending(name)
                out.append(Row(item: .folder(name), depth: depth, path: child, canExpand: true))
                branch(child, depth: depth + 1)
            }
            if names.count > Self.maxChildren { out.append(Row(item: .note("… \(names.count - Self.maxChildren) more"), depth: depth)) }
            if names.isEmpty { out.append(Row(item: .note("no folders"), depth: depth)) }
        }

        func section(_ key: String, _ title: String, _ fill: () -> Void) {
            out.append(Row(item: .section(key: key, title: title)))
            if !collapsed.contains(key) { fill() }
        }

        let places = service.localPlaces()
        section("favorites", "FAVORITES") {
            for place in places where place.group == .favorite {
                let path = VFSPath(path: place.path)
                out.append(Row(item: .place(place), path: path, canExpand: true))
                branch(path, depth: 1)
            }
            for favorite in favorites {
                // A favourite on a server that is not reachable keeps its row but is not opened into a tree.
                let reachable = favorite.path.volume == VFSPath.localVolume || volumes.contains { $0.id == favorite.path.volume && $0.state.isOnline }
                out.append(Row(item: .favorite(favorite.name), path: favorite.path, canExpand: reachable))
                if reachable { branch(favorite.path, depth: 1) }
            }
        }
        section("volumes", "VOLUMES") {
            for place in places where place.group == .volume {
                let path = VFSPath(path: place.path)
                out.append(Row(item: .place(place), path: path, canExpand: true))
                branch(path, depth: 1)
            }
        }
        let clouds = places.filter { $0.group == .cloud }
        if !clouds.isEmpty {
            section("cloud", "CLOUD") {
                for place in clouds {
                    let path = VFSPath(path: place.path)
                    out.append(Row(item: .place(place), path: path, canExpand: true))
                    branch(path, depth: 1)
                }
            }
        }
        section("network", "NETWORK · PERMANENT") {
            for status in volumes {
                let path = VFSPath(volume: status.record.id, path: status.record.path)
                // An offline volume keeps its row but cannot be opened into a tree: that would mean asking the server.
                out.append(Row(item: .volume(status), path: path, canExpand: status.state.isOnline))
                if status.state.isOnline { branch(path, depth: 1) }
            }
        }
        return out
    }

    private func load(_ path: VFSPath) {
        guard loading.insert(path).inserted else { return }
        let showHidden = SettingsStore.shared.value.showHidden
        Task { @MainActor [weak self] in
            let entries = (try? await self?.service.list(path))?.entries ?? []
            guard let self else { return }
            self.loading.remove(path)
            // Bundles are folders on disk but nobody navigates a tree through them; /Applications would be all noise.
            self.children[path] = entries.filter { $0.isDirectory && (showHidden || !$0.isHidden) }.map(\.name)
                .filter { !Self.bundleExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            self.render()
        }
    }

    private func save() {
        state.expanded = expanded.sorted { ($0.volume, $0.path) < ($1.volume, $1.path) }
        try? store.save(state)
    }

    // MARK: Drawing

    func render() {
        rows = buildRows()
        restoreCursor()
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rowViews = []
        for (i, row) in rows.enumerated() {
            let view = self.view(for: row, index: i)
            if case .section = row.item, i > 0, let previous = stack.arrangedSubviews.last { stack.setCustomSpacing(12, after: previous) }
            stack.addArrangedSubview(view)
            rowViews.append(view)
        }
        paintCursor()
        let connect = NSButton(title: "+ Connect to server  ⌘K", target: self, action: #selector(connectPressed))
        connect.isBordered = false
        connect.font = Fonts.ui(delta: -1)
        connect.contentTintColor = Palette.link
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(8, after: last) }
        stack.addArrangedSubview(connect)
    }

    private func chevron(open: Bool, index: Int, label: String) -> NSButton {
        let b = NSButton(title: "", target: self, action: #selector(toggle(_:)))
        b.tag = index
        b.isBordered = false
        b.image = NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right", accessibilityDescription: open ? "Collapse \(label)" : "Expand \(label)")?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))
        b.contentTintColor = Palette.dim
        b.imagePosition = .imageOnly
        b.setAccessibilityLabel(open ? "Collapse \(label)" : "Expand \(label)")
        b.widthAnchor.constraint(equalToConstant: 14).isActive = true
        return b
    }

    private func spacer(_ width: CGFloat) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: width).isActive = true
        return v
    }

    private func view(for row: Row, index: Int) -> RowView {
        let line = RowView()
        line.orientation = .horizontal
        line.spacing = 2
        line.menu = contextMenu
        // Full width, so the cursor bar and the right-click area do not depend on the length of the name.
        line.widthAnchor.constraint(equalToConstant: 186).isActive = true
        if row.depth > 0 { line.addArrangedSubview(spacer(CGFloat(row.depth) * 12)) }

        switch row.item {
        case .section(let key, let title):
            line.addArrangedSubview(chevron(open: !state.collapsedSections.contains(key), index: index, label: title))
            let b = NSButton(title: "", target: self, action: #selector(toggle(_:)))
            b.tag = index
            b.isBordered = false
            b.attributedTitle = NSAttributedString(string: title, attributes: [.font: Fonts.ui(.semibold, delta: -3), .foregroundColor: Palette.dim])
            b.alignment = .left
            b.menu = contextMenu
            line.addArrangedSubview(b)
            return line
        case .note(let text):
            line.addArrangedSubview(spacer(16))
            line.addArrangedSubview(label(text, font: NSFontManager.shared.convert(Fonts.ui(delta: -1), toHaveTrait: .italicFontMask), color: Palette.off))
            return line
        default: break
        }

        var title = ""
        if row.canExpand, let path = row.path {
            switch row.item {
            case .place(let p): title = p.name
            case .volume(let s): title = s.record.displayName
            case .folder(let n), .favorite(let n): title = n
            default: break
            }
            line.addArrangedSubview(chevron(open: expanded.contains(path), index: index, label: title))
        } else {
            line.addArrangedSubview(spacer(14))
        }

        let b = RowButton(title: "", target: self, action: #selector(open(_:)))
        b.tag = index
        // Only plain folders travel: dragging Home or a whole volume somewhere is never what a slip should offer.
        if case .folder = row.item { b.dragPath = row.path }
        b.isBordered = false
        b.imagePosition = .imageLeading
        b.alignment = .left
        b.lineBreakMode = .byTruncatingMiddle
        b.menu = contextMenu
        switch row.item {
        case .place(let place):
            b.attributedTitle = NSAttributedString(string: place.name, attributes: [.font: Fonts.ui(), .foregroundColor: Palette.fg1])
            let symbol = switch place.group {
            case .favorite: "folder"
            case .volume: "internaldrive"
            case .cloud: place.name == "iCloud Drive" ? "icloud" : "cloud"
            }
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            b.contentTintColor = Palette.fg1
            b.toolTip = place.path
        case .favorite(let name):
            let local = row.path?.volume == VFSPath.localVolume
            let color = row.canExpand ? Palette.fg1 : Palette.off
            b.attributedTitle = NSAttributedString(string: name, attributes: [.font: Fonts.ui(), .foregroundColor: color])
            b.image = NSImage(systemSymbolName: local ? "folder" : "externaldrive.connected.to.line.below", accessibilityDescription: nil)
            b.contentTintColor = color
            b.toolTip = row.path.map { path in
                local ? path.path : "\(volumes.first { $0.id == path.volume }?.record.displayName ?? path.volume):\(path.path)"
            }
        case .folder(let name):
            b.attributedTitle = NSAttributedString(string: name, attributes: [.font: Fonts.ui(delta: -1), .foregroundColor: Palette.fg2])
            b.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
            b.contentTintColor = Palette.dim
            b.toolTip = row.path?.path
        case .volume(let status):
            let online = status.state.isOnline
            var needsAuth = false
            var detail = status.record.url
            switch status.state {
            case .offline(let why): detail += "\nOffline: \(why). Retrying quietly."
            case .needsAuth(let why): needsAuth = true; detail += "\n\(why). Right-click to reconnect or remove."
            case .connecting, .unknown: detail += "\nConnecting…"
            case .online: detail += status.latencyMs.map { "\nOnline · connected in \($0) ms" } ?? "\nOnline"
            }
            // Unreachable is a look, not an event: pale and italic, with a hollow dot.
            let color = online ? Palette.fg1 : needsAuth ? Palette.mark : Palette.off
            let font = online ? Fonts.ui() : NSFontManager.shared.convert(Fonts.ui(), toHaveTrait: .italicFontMask)
            // The star says "this is my name for it"; the address is in the tooltip.
            let shown = status.record.displayName + (status.record.hasCustomName ? " *" : "")
            b.attributedTitle = NSAttributedString(string: shown, attributes: [.foregroundColor: color, .font: font])
            b.image = NSImage(systemSymbolName: online ? "circle.fill" : needsAuth ? "key.fill" : "circle", accessibilityDescription: online ? "online" : "offline")?
                .withSymbolConfiguration(.init(pointSize: 7, weight: .bold))
            b.contentTintColor = online ? Palette.ok : color
            b.toolTip = detail
        default: break
        }
        line.addArrangedSubview(b)
        // Long names give way instead of widening the column.
        b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        b.setContentHuggingPriority(.init(1), for: .horizontal)
        return line
    }

    // MARK: Actions

    @objc private func toggle(_ sender: NSButton) {
        setCursor(sender.tag)
        toggleRow(sender.tag)
    }

    private func toggleRow(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        let row = rows[index]
        if case .section(let key, _) = row.item {
            if let at = state.collapsedSections.firstIndex(of: key) { state.collapsedSections.remove(at: at) } else { state.collapsedSections.append(key) }
        } else if let path = row.path, row.canExpand {
            if expanded.remove(path) != nil {
                // Opening it again reads the folder afresh.
                children[path] = nil
            } else {
                expanded.insert(path)
            }
        } else {
            return
        }
        save()
        render()
    }

    @objc private func open(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag), let path = rows[sender.tag].path else { return }
        setCursor(sender.tag)
        onOpen(path, NSEvent.modifierFlags.contains(.command) ? .other : .active)
    }

    @objc private func connectPressed() { onConnect() }

    // MARK: Cursor

    private var isFocused: Bool { window?.firstResponder === self }
    private var cursorRow: Row? { cursor.flatMap { rows.indices.contains($0) ? rows[$0] : nil } }

    private func restoreCursor() {
        // A renamed row only reappears once its parent has been read again; the cursor waits for it.
        if let wanted = wantedKey, let index = rows.firstIndex(where: { $0.key == wanted }) {
            cursor = index
            cursorKey = wanted
            wantedKey = nil
            return
        }
        guard let old = cursor else { return }
        if rows.indices.contains(old), rows[old].key == cursorKey { return }
        let same = rows.indices.filter { rows[$0].key == cursorKey }
        if let nearest = same.min(by: { abs($0 - old) < abs($1 - old) }) {
            cursor = nearest
        } else {
            // Its row is gone (a parent was closed, a volume removed): fall back to the nearest line above.
            cursor = rows.indices.last { $0 <= old && rows[$0].selectable } ?? rows.firstIndex(where: \.selectable)
            cursorKey = cursor.map { rows[$0].key } ?? ""
        }
    }

    private func setCursor(_ index: Int?, reveal: Bool = false) {
        cursor = index.flatMap { rows.indices.contains($0) && rows[$0].selectable ? $0 : nil }
        cursorKey = cursor.map { rows[$0].key } ?? ""
        wantedKey = nil
        paintCursor()
        if reveal, let cursor, rowViews.indices.contains(cursor) {
            let view = rowViews[cursor]
            view.scrollToVisible(view.bounds.insetBy(dx: 0, dy: -6))
        }
    }

    private func paintCursor() {
        let focused = isFocused
        for (i, view) in rowViews.enumerated() {
            view.fill = i == cursor ? (focused ? Palette.cursor : Palette.line) : nil
            view.ring = dropKey != nil && rows[i].path != nil && rows[i].key == dropKey
            view.here = here != nil && rows[i].path == here
        }
    }

    // MARK: Drop target

    private func row(at windowPoint: NSPoint) -> Int? {
        let point = stack.convert(windowPoint, from: nil)
        return rowViews.firstIndex { $0.frame.insetBy(dx: 0, dy: -1).contains(NSPoint(x: $0.frame.midX, y: point.y)) }
    }

    /// The folder a drop at this point would land in, if that row takes drops at all.
    private func dropTarget(_ info: NSDraggingInfo) -> (index: Int, path: VFSPath)? {
        guard let index = row(at: info.draggingLocation), let path = rows[index].path else { return nil }
        // An offline volume takes nothing: the job could only fail.
        if case .volume(let status) = rows[index].item, !status.state.isOnline { return nil }
        let payload = DragPayload(info.draggingPasteboard)
        guard !payload.isEmpty else { return nil }
        // Paths from other apps are only known after the drop; those are checked then.
        if payload.foreignURLs.isEmpty, DropRules.refusal(sources: payload.paths, destination: path) != nil { return nil }
        return (index, path)
    }

    private func setDropRow(_ index: Int?) {
        let key = index.map { rows[$0].key }
        guard key != dropKey else { return }
        dropKey = key
        paintCursor()
        springTimer?.invalidate()
        springTimer = nil
        guard let index, rows[index].canExpand, let path = rows[index].path, !expanded.contains(path) else { return }
        // Hovering with a drag opens the branch, so a folder deeper down can be reached without letting go.
        springTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dropKey == key, let now = self.rows.firstIndex(where: { $0.key == key && $0.path == path }) else { return }
                self.toggleRow(now)
            }
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let target = dropTarget(sender)
        setDropRow(target?.index)
        return target == nil ? [] : DragPayload.operation(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { setDropRow(nil) }
    override func draggingEnded(_ sender: NSDraggingInfo) { setDropRow(nil) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { setDropRow(nil) }
        guard let target = dropTarget(sender) else { return false }
        onDrop(DragPayload(sender.draggingPasteboard), target.path, DragPayload.isMove(sender))
        return true
    }

    private var treeRows: [TreeRow] {
        rows.map { row in
            if case .section(let key, let title) = row.item {
                return TreeRow(depth: 0, title: title, expandable: true, expanded: !state.collapsedSections.contains(key))
            }
            return TreeRow(depth: row.depth + 1, title: row.title, selectable: row.selectable, expandable: row.canExpand,
                           expanded: row.path.map(expanded.contains) ?? false)
        }
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        // AppKit hands the focus to the first view that takes it while the window opens; that is not the user asking.
        if cursor == nil, window?.isVisible == true { setCursor(rows.firstIndex { $0.path != nil } ?? rows.firstIndex(where: \.selectable)) }
        DispatchQueue.main.async { [weak self] in self?.paintCursor() }
        return true
    }

    override func resignFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.paintCursor() }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keys: [UInt16: TreeKey] = [126: .up, 125: .down, 123: .left, 124: .right, 115: .home, 119: .end, 116: .pageUp, 121: .pageDown]
        if let key = keys[event.keyCode] {
            let page = max(1, Int(scroll.contentView.bounds.height / 19) - 1)
            switch TreeNavigation.move(key, from: cursor, in: treeRows, page: page) {
            case .cursor(let index): setCursor(index, reveal: true)
            case .expand(let index), .collapse(let index): toggleRow(index)
            case .none: break
            }
            return
        }
        switch event.keyCode {
        case 36, 76:
            guard let cursor, rows.indices.contains(cursor) else { return }
            if flags.contains(.control) {
                showMenuAtCursor()
            } else if let path = rows[cursor].path {
                onOpen(path, flags.contains(.command) ? .other : flags.contains(.option) ? .newTab : .active)
            } else {
                toggleRow(cursor)
            }
        case 49:
            if let cursor { toggleRow(cursor) }
        case 109 where flags.contains(.shift):
            showMenuAtCursor()
        // The panes' own function keys, applied to the cursor row.
        case 98: perform(.newFolder, on: cursorRow)
        case 120: perform(.rename, on: cursorRow)
        case 97 where flags.contains(.shift): perform(.rename, on: cursorRow)
        case 96: perform(.copyToActivePane, on: cursorRow)
        case 97: perform(.moveToActivePane, on: cursorRow)
        case 100, 51 where flags.contains(.command), 117:
            guard let row = cursorRow else { return NSSound.beep() }
            // No Trash on servers: there the plain key already means "permanently", and the sheet says so.
            perform(.delete(permanent: flags.contains(.shift) || row.path?.volume != VFSPath.localVolume), on: row)
        case 48, 53:
            onLeave()
        default:
            guard flags.isDisjoint(with: [.command, .control]), let text = event.characters, !text.isEmpty,
                  text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) else {
                super.keyDown(with: event)
                return
            }
            // Letters typed within a second build one prefix, as in the panes.
            let now = Date()
            typed = (now.timeIntervalSince(typed.at) < 1 ? typed.text + text : text, now)
            if let hit = TreeNavigation.match(prefix: typed.text, from: cursor, in: treeRows) { setCursor(hit, reveal: true) }
        }
    }

    func focusCursor() {
        window?.makeFirstResponder(self)
        setCursor(cursor ?? rows.firstIndex { $0.path != nil }, reveal: true)
    }

    // MARK: Context menu

    private func showMenuAtCursor() {
        guard let cursor, rowViews.indices.contains(cursor) else { return }
        menuFromKeyboard = true
        let view = rowViews[cursor]
        contextMenu.popUp(positioning: nil, at: NSPoint(x: 24, y: view.bounds.midY), in: view)
        menuFromKeyboard = false
    }

    private func rowUnderMouse() -> Int? {
        guard let event = NSApp.currentEvent, event.window === window else { return nil }
        return row(at: event.locationInWindow)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let index = menuFromKeyboard ? cursor : rowUnderMouse()
        if !menuFromKeyboard { setCursor(index) }
        menuRow = index.flatMap { rows.indices.contains($0) && rows[$0].selectable ? rows[$0] : nil }

        @discardableResult func add(_ title: String, _ action: Selector, enabled: Bool = true) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            return item
        }
        guard let row = menuRow else {
            add("Connect to Server…", #selector(connectPressed))
            add("Collapse All Folders", #selector(menuCollapseAll), enabled: !expanded.isEmpty)
            return
        }
        if case .section(let key, _) = row.item {
            add(state.collapsedSections.contains(key) ? "Expand" : "Collapse", #selector(menuToggle))
            add("Collapse All Folders", #selector(menuCollapseAll), enabled: !expanded.isEmpty)
            return
        }
        guard let path = row.path else { return }
        let isOpen = expanded.contains(path)
        let isLocal = path.volume == VFSPath.localVolume
        let record = volumes.first { $0.id == path.volume }?.record

        add("Open", #selector(menuOpen))
        add("Open in Other Pane", #selector(menuOpenOther))
        add("Open in New Tab", #selector(menuOpenNewTab))
        menu.addItem(.separator())
        add(isOpen ? "Collapse" : "Expand", #selector(menuToggle), enabled: row.canExpand)
        add("Refresh", #selector(menuRefresh), enabled: isOpen)
        menu.addItem(.separator())
        if isLocal { add("Reveal in Finder", #selector(menuReveal)) }
        // A shell exists for local folders and SSH servers only.
        if isLocal || record?.proto == .sftp { add(isLocal ? "Open Terminal Here" : "Open SSH Session", #selector(menuTerminal)) }
        add("Copy Path", #selector(menuCopyPath))

        switch row.item {
        case .favorite:
            menu.addItem(.separator())
            add("Remove from Favorites", #selector(menuUnfavorite))
        case .folder:
            menu.addItem(.separator())
            let already = favorites.contains { $0.path == path }
            add(already ? "Remove from Favorites" : "Add to Favorites", already ? #selector(menuUnfavorite) : #selector(menuFavorite))
        default: break
        }

        if case .volume(let status) = row.item {
            add("Copy Address", #selector(menuCopyAddress))
            menu.addItem(.separator())
            add("Rename Volume…", #selector(menuRenameVolume))
            add("Reconnect Now", #selector(menuRetry), enabled: !status.state.isOnline)
            add("Remove Volume", #selector(menuRemove))
        }

        // File operations. Each one asks before it does anything; none runs against an offline volume. The badges
        // name the keys that do the same on the cursor row while the sidebar has the focus.
        @discardableResult func file(_ title: String, _ action: Selector, _ kind: FileAction, key: String) -> NSMenuItem? {
            guard let enabled = availability(kind, for: row) else { return nil }
            let item = add(title, action, enabled: enabled)
            item.badge = NSMenuItemBadge(string: key)
            return item
        }
        menu.addItem(.separator())
        file("New Folder Inside…", #selector(menuNewFolder), .newFolder, key: "F7")
        file("Rename…", #selector(menuRename), .rename, key: "F2")
        file("Copy to Active Pane…", #selector(menuCopyToPane), .copyToActivePane, key: "F5")
        file("Move to Active Pane…", #selector(menuMoveToPane), .moveToActivePane, key: "F6")
        guard availability(.delete(permanent: true), for: row) != nil else { return }
        menu.addItem(.separator())
        if isLocal {
            file("Move to Trash…", #selector(menuTrash), .delete(permanent: false), key: "F8")
            // Shown in place of "Move to Trash" while ⌥ is held.
            let forever = file("Delete Permanently…", #selector(menuDeleteForever), .delete(permanent: true), key: "⇧F8")
            forever?.isAlternate = true
            forever?.keyEquivalentModifierMask = .option
        } else {
            file("Delete Permanently…", #selector(menuDeleteForever), .delete(permanent: true), key: "F8")
        }
    }

    /// nil: this kind of row never offers the operation. false: it does, but not right now (volume offline).
    /// The menu and the keys both ask here, so a key can never do what the menu would not show.
    private func availability(_ action: FileAction, for row: Row) -> Bool? {
        guard row.path != nil else { return nil }
        switch row.item {
        case .folder:
            return true
        case .place(let place):
            // Home, a disk or a whole server is not something to rename, move or delete.
            switch action {
            case .newFolder: return true
            case .copyToActivePane: return place.group == .volume ? nil : true
            default: return nil
            }
        case .favorite:
            // The favourite is a pointer; renaming, moving or deleting the folder behind it is done on the folder itself.
            switch action {
            case .newFolder, .copyToActivePane: return row.canExpand
            default: return nil
            }
        case .volume(let status):
            if case .newFolder = action { return status.state.isOnline }
            return nil
        case .section, .note:
            return nil
        }
    }

    private func perform(_ action: FileAction, on row: Row?) {
        guard let row, let path = row.path, availability(action, for: row) == true else { return NSSound.beep() }
        onFile(action, path)
    }

    private func indexOfMenuRow() -> Int? {
        guard let row = menuRow else { return nil }
        return rows.firstIndex { $0.key == row.key && $0.path == row.path }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func menuOpen() { menuRow?.path.map { onOpen($0, .active) } }
    @objc private func menuOpenOther() { menuRow?.path.map { onOpen($0, .other) } }
    @objc private func menuOpenNewTab() { menuRow?.path.map { onOpen($0, .newTab) } }
    @objc private func menuToggle() { indexOfMenuRow().map(toggleRow) }
    @objc private func menuNewFolder() { perform(.newFolder, on: menuRow) }
    @objc private func menuRename() { perform(.rename, on: menuRow) }
    @objc private func menuCopyToPane() { perform(.copyToActivePane, on: menuRow) }
    @objc private func menuMoveToPane() { perform(.moveToActivePane, on: menuRow) }
    @objc private func menuTrash() { perform(.delete(permanent: false), on: menuRow) }
    @objc private func menuDeleteForever() { perform(.delete(permanent: true), on: menuRow) }
    @objc private func menuTerminal() { menuRow?.path.map(onTerminal) }

    @objc private func menuRefresh() {
        guard let path = menuRow?.path else { return }
        children = children.filter { $0.key != path && !($0.key.volume == path.volume && $0.key.path.hasPrefix(path.path.hasSuffix("/") ? path.path : path.path + "/")) }
        render()
    }

    @objc private func menuCollapseAll() {
        expanded.removeAll()
        children.removeAll()
        save()
        render()
    }

    @objc private func menuReveal() {
        guard let path = menuRow?.path, path.volume == VFSPath.localVolume else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path.path)])
    }

    @objc private func menuCopyPath() {
        guard let path = menuRow?.path else { return }
        // Remote paths in the form the command line tool accepts.
        let name = volumes.first { $0.id == path.volume }?.record.displayName
        copy(name.map { "\($0):\(path.path)" } ?? path.path)
    }

    @objc private func menuCopyAddress() {
        // The address never contains the password: that lives in the Keychain only.
        if case .volume(let status)? = menuRow?.item { copy(status.record.url) }
    }

    @objc private func menuRetry() {
        if case .volume(let status)? = menuRow?.item { onRetry(status.id) }
    }

    @objc private func menuRenameVolume() {
        if case .volume(let status)? = menuRow?.item { onRename(status) }
    }

    @objc private func menuFavorite() { menuRow?.path.map { onFavorite($0, true) } }
    @objc private func menuUnfavorite() { menuRow?.path.map { onFavorite($0, false) } }

    @objc private func menuRemove() {
        if case .volume(let status)? = menuRow?.item { onRemove(status.id) }
    }
}
