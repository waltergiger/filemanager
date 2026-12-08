import AppKit
import DualisKit
import PaneCore
import ServiceAPI

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The left column: favourites, local volumes and permanent network volumes. Every one of them opens into a tree of
/// its folders, loaded one level at a time and only when asked for, so an unreachable server is never touched here.
final class SidebarView: NSView {
    var onOpen: (VFSPath) -> Void = { _ in }
    var onConnect: () -> Void = {}
    var onRetry: (String) -> Void = { _ in }
    var onRemove: (String) -> Void = { _ in }

    private enum Item {
        case section(key: String, title: String)
        case place(LocalPlace)
        case volume(VolumeStatus)
        case folder(String)
        case note(String)
    }

    private struct Row {
        var item: Item
        var depth = 0
        var path: VFSPath?
        var canExpand = false
    }

    /// More than this many subfolders are not drawn; the pane is the place for long lists.
    private static let maxChildren = 150
    private static let bundleExtensions: Set<String> = ["app", "bundle", "framework", "plugin", "kext", "photoslibrary", "xcodeproj", "lproj"]

    private let service: DualisService
    private let store = Store<SidebarState>(url: SettingsStore.supportDir.appendingPathComponent("sidebar.json"))
    private var state: SidebarState
    private var expanded: Set<VFSPath>
    private var children: [VFSPath: [String]] = [:]
    private var loading = Set<VFSPath>()
    private var volumes: [VolumeStatus] = []
    private var rows: [Row] = []
    private let stack = NSStackView()
    private let scroll = NSScrollView()

    init(service: DualisService) {
        self.service = service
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
        }
        section("volumes", "VOLUMES") {
            for place in places where place.group != .favorite {
                let path = VFSPath(path: place.path)
                out.append(Row(item: .place(place), path: path, canExpand: true))
                branch(path, depth: 1)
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
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, row) in rows.enumerated() {
            let view = self.view(for: row, index: i)
            if case .section = row.item, i > 0, let previous = stack.arrangedSubviews.last { stack.setCustomSpacing(12, after: previous) }
            stack.addArrangedSubview(view)
        }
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

    private func view(for row: Row, index: Int) -> NSView {
        let line = NSStackView()
        line.orientation = .horizontal
        line.spacing = 2
        if row.depth > 0 { line.addArrangedSubview(spacer(CGFloat(row.depth) * 12)) }

        switch row.item {
        case .section(let key, let title):
            line.addArrangedSubview(chevron(open: !state.collapsedSections.contains(key), index: index, label: title))
            let b = NSButton(title: "", target: self, action: #selector(toggle(_:)))
            b.tag = index
            b.isBordered = false
            b.attributedTitle = NSAttributedString(string: title, attributes: [.font: Fonts.ui(.semibold, delta: -3), .foregroundColor: Palette.dim])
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
            case .folder(let n): title = n
            default: break
            }
            line.addArrangedSubview(chevron(open: expanded.contains(path), index: index, label: title))
        } else {
            line.addArrangedSubview(spacer(14))
        }

        let b = NSButton(title: "", target: self, action: #selector(open(_:)))
        b.tag = index
        b.isBordered = false
        b.imagePosition = .imageLeading
        b.lineBreakMode = .byTruncatingMiddle
        switch row.item {
        case .place(let place):
            b.attributedTitle = NSAttributedString(string: place.name, attributes: [.font: Fonts.ui(), .foregroundColor: Palette.fg1])
            b.image = NSImage(systemSymbolName: place.group == .favorite ? "folder" : "internaldrive", accessibilityDescription: nil)
            b.contentTintColor = Palette.fg1
            b.toolTip = place.path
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
            b.attributedTitle = NSAttributedString(string: status.record.displayName, attributes: [.foregroundColor: color, .font: font])
            b.image = NSImage(systemSymbolName: online ? "circle.fill" : needsAuth ? "key.fill" : "circle", accessibilityDescription: online ? "online" : "offline")?
                .withSymbolConfiguration(.init(pointSize: 7, weight: .bold))
            b.contentTintColor = online ? Palette.ok : color
            b.toolTip = detail
            let menu = NSMenu()
            for (title, action) in [("Reconnect Now", #selector(retry(_:))), ("Remove Volume", #selector(remove(_:)))] {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = status.id
            }
            b.menu = menu
        default: break
        }
        line.addArrangedSubview(b)
        // Long names give way instead of widening the column.
        b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.widthAnchor.constraint(lessThanOrEqualToConstant: 186).isActive = true
        return line
    }

    // MARK: Actions

    @objc private func toggle(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let row = rows[sender.tag]
        if case .section(let key, _) = row.item {
            if let at = state.collapsedSections.firstIndex(of: key) { state.collapsedSections.remove(at: at) } else { state.collapsedSections.append(key) }
        } else if let path = row.path {
            if expanded.remove(path) != nil {
                // Opening it again reads the folder afresh.
                children[path] = nil
            } else {
                expanded.insert(path)
            }
        }
        save()
        render()
    }

    @objc private func open(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag), let path = rows[sender.tag].path else { return }
        onOpen(path)
    }

    @objc private func connectPressed() { onConnect() }
    @objc private func retry(_ sender: NSMenuItem) { (sender.representedObject as? String).map(onRetry) }
    @objc private func remove(_ sender: NSMenuItem) { (sender.representedObject as? String).map(onRemove) }
}
