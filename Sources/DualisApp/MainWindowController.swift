import AppKit
import DualisKit
import PaneCore
import ServiceAPI

final class MainWindowController: NSWindowController, NSWindowDelegate, PaneHost {
    let service: DualisService
    private(set) var panes: [PaneViewController] = []
    private var activeIndex = 0
    private let sessionStore = Store<Session>(url: SettingsStore.supportDir.appendingPathComponent("session.json"))
    private let sidebar = NSStackView()

    var activePane: PaneViewController { panes[activeIndex] }

    init(service: DualisService) {
        self.service = service
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Dualis"
        window.minSize = NSSize(width: 900, height: 480)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Palette.bg2
        window.setFrameAutosaveName("DualisMain")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: SettingsStore.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func loadSession() -> Session {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard var s = sessionStore.load()?.restorable(), s.panes.count == 2 else { return .initial(home: home) }
        for p in s.panes.indices {
            // A folder that vanished since last launch falls back to home instead of opening on an error.
            for t in s.panes[p].tabs.indices where s.panes[p].tabs[t].volume == "local" && !FileManager.default.fileExists(atPath: s.panes[p].tabs[t].path) {
                s.panes[p].tabs[t].path = home
            }
            if s.panes[p].tabs.isEmpty { s.panes[p] = PaneSession(tabs: [TabSession(path: home)]) }
            s.panes[p].active = min(s.panes[p].active, s.panes[p].tabs.count - 1)
        }
        return s
    }

    private func build() {
        let session = loadSession()
        panes = session.panes.map { PaneViewController(service: service, session: $0) }
        panes.forEach { $0.host = self }
        activeIndex = min(session.activePane, 1)

        let sidebarBox = ColorView(Palette.bg1)
        sidebar.orientation = .vertical
        sidebar.alignment = .leading
        sidebar.spacing = 1
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebarBox.addSubview(sidebar)

        let divider1 = ColorView(Palette.line), divider2 = ColorView(Palette.line)
        let row = NSStackView(views: [sidebarBox, divider1, panes[0].view, divider2, panes[1].view])
        row.orientation = .horizontal
        row.spacing = 0
        row.distribution = .fill

        let keys = ColorView(Palette.line)
        let keyStack = NSStackView()
        keyStack.orientation = .horizontal
        keyStack.distribution = .fillEqually
        keyStack.spacing = 1
        keyStack.translatesAutoresizingMaskIntoConstraints = false
        keys.addSubview(keyStack)
        let labels = [("F3", "View"), ("F4", "Edit"), ("F5", "Copy"), ("F6", "Move"), ("F7", "New Folder"), ("F8", "Delete"), ("F9", "Terminal here"), ("⌘K", "Connect")]
        for (i, (key, title)) in labels.enumerated() {
            let b = NSButton(title: "\(key)  \(title)", target: self, action: #selector(fkey(_:)))
            b.tag = i
            b.isBordered = false
            b.font = Fonts.ui(delta: -0.5)
            b.contentTintColor = Palette.fg1
            b.wantsLayer = true
            let cell = ColorView(Palette.bg2)
            cell.addSubview(b)
            b.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([b.centerXAnchor.constraint(equalTo: cell.centerXAnchor), b.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            keyStack.addArrangedSubview(cell)
        }

        transfers.onPause = { [weak self] id, paused in
            Task { paused ? await self?.service.resumeJob(id) : await self?.service.pauseJob(id) }
        }
        transfers.onCancel = { [weak self] id, active in
            Task { active ? await self?.service.cancelJob(id) : await self?.service.dismissJob(id) }
        }
        transfers.isHidden = true
        let root = NSStackView(views: [row, transfers, keys])
        root.orientation = .vertical
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        let content = ColorView(Palette.bg2)
        content.addSubview(root)
        window?.contentView = content
        let guide = content.safeAreaLayoutGuide

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: guide.topAnchor), root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor), root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            row.widthAnchor.constraint(equalTo: root.widthAnchor), keys.widthAnchor.constraint(equalTo: root.widthAnchor),
            transfers.widthAnchor.constraint(equalTo: root.widthAnchor),
            keys.heightAnchor.constraint(equalToConstant: 34),
            keyStack.topAnchor.constraint(equalTo: keys.topAnchor, constant: 1), keyStack.bottomAnchor.constraint(equalTo: keys.bottomAnchor),
            keyStack.leadingAnchor.constraint(equalTo: keys.leadingAnchor), keyStack.trailingAnchor.constraint(equalTo: keys.trailingAnchor),
            sidebarBox.widthAnchor.constraint(equalToConstant: 200),
            divider1.widthAnchor.constraint(equalToConstant: 1), divider2.widthAnchor.constraint(equalToConstant: 1),
            panes[0].view.widthAnchor.constraint(equalTo: panes[1].view.widthAnchor),
            sidebarBox.heightAnchor.constraint(equalTo: row.heightAnchor), divider1.heightAnchor.constraint(equalTo: row.heightAnchor),
            divider2.heightAnchor.constraint(equalTo: row.heightAnchor),
            panes[0].view.heightAnchor.constraint(equalTo: row.heightAnchor), panes[1].view.heightAnchor.constraint(equalTo: row.heightAnchor),
            sidebar.topAnchor.constraint(equalTo: sidebarBox.topAnchor, constant: 8),
            sidebar.leadingAnchor.constraint(equalTo: sidebarBox.leadingAnchor, constant: 8),
            sidebar.trailingAnchor.constraint(equalTo: sidebarBox.trailingAnchor, constant: -8),
        ])
        renderSidebar()
        setActive(activeIndex)
        Task { @MainActor [weak self] in
            guard let updates = await self?.service.jobUpdates() else { return }
            for await jobs in updates { self?.jobsChanged(jobs) }
        }
        Task { @MainActor [weak self] in
            guard let updates = await self?.service.volumeUpdates() else { return }
            for await statuses in updates { self?.volumesChanged(statuses) }
        }
    }

    let transfers = TransfersView()
    private var settled = Set<UInt64>()

    private func jobsChanged(_ jobs: [JobSnapshot]) {
        transfers.render(jobs)
        for job in jobs where !job.isActive && settled.insert(job.id).inserted {
            let touched = Set(job.touched)
            for pane in panes where touched.contains(pane.current) { pane.reload() }
            // A clean result needs no attention; anything skipped or failed stays visible until dismissed.
            if job.errors.isEmpty && job.skipped == 0 {
                let id = job.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    Task { await self?.service.dismissJob(id) }
                }
            }
        }
    }

    private var places: [LocalPlace] = []

    private func renderSidebar() {
        sidebar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        places = service.localPlaces()
        var lastGroup: LocalPlace.Group?
        for (i, place) in places.enumerated() {
            if place.group != lastGroup {
                let header = label(place.group == .favorite ? "FAVORITES" : "VOLUMES", font: Fonts.ui(.semibold, delta: -3), color: Palette.dim)
                sidebar.addArrangedSubview(header)
                sidebar.setCustomSpacing(4, after: header)
                if lastGroup != nil, let prev = sidebar.arrangedSubviews.dropLast().last { sidebar.setCustomSpacing(14, after: prev) }
                lastGroup = place.group
            }
            let b = NSButton(title: place.name, target: self, action: #selector(openPlace(_:)))
            b.tag = i
            b.isBordered = false
            b.font = Fonts.ui()
            b.contentTintColor = Palette.fg1
            b.image = NSImage(systemSymbolName: place.group == .favorite ? "folder" : "internaldrive", accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.toolTip = place.path
            sidebar.addArrangedSubview(b)
        }
        if let last = sidebar.arrangedSubviews.last { sidebar.setCustomSpacing(14, after: last) }
        let header = label("NETWORK · PERMANENT", font: Fonts.ui(.semibold, delta: -3), color: Palette.dim)
        sidebar.addArrangedSubview(header)
        sidebar.setCustomSpacing(4, after: header)
        for (i, status) in volumes.enumerated() {
            let online = status.state.isOnline
            var needsAuth = false
            var detail = status.record.url
            switch status.state {
            case .offline(let why): detail += "\nOffline: \(why). Retrying quietly."
            case .needsAuth(let why): needsAuth = true; detail += "\n\(why). Right-click to reconnect or remove."
            case .connecting, .unknown: detail += "\nConnecting…"
            case .online: detail += status.latencyMs.map { "\nOnline · connected in \($0) ms" } ?? "\nOnline"
            }
            let b = NSButton(title: "", target: self, action: #selector(openVolume(_:)))
            b.tag = i
            b.isBordered = false
            // Unreachable is a look, not an event: pale and italic, with a hollow dot.
            let color = online ? Palette.fg1 : needsAuth ? Palette.mark : Palette.off
            let font = online ? Fonts.ui() : NSFontManager.shared.convert(Fonts.ui(), toHaveTrait: .italicFontMask)
            b.attributedTitle = NSAttributedString(string: status.record.displayName, attributes: [.foregroundColor: color, .font: font])
            b.image = NSImage(systemSymbolName: online ? "circle.fill" : needsAuth ? "key.fill" : "circle", accessibilityDescription: online ? "online" : "offline")?
                .withSymbolConfiguration(.init(pointSize: 7, weight: .bold))
            b.contentTintColor = online ? Palette.ok : color
            b.imagePosition = .imageLeading
            b.toolTip = detail
            let menu = NSMenu()
            for (title, action) in [("Reconnect Now", #selector(retryVolume(_:))), ("Remove Volume", #selector(removeVolume(_:)))] {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.tag = i
            }
            b.menu = menu
            sidebar.addArrangedSubview(b)
        }
        let connect = NSButton(title: "+ Connect to server  ⌘K", target: self, action: #selector(showConnect))
        connect.isBordered = false
        connect.font = Fonts.ui(delta: -1)
        connect.contentTintColor = Palette.link
        if let last = sidebar.arrangedSubviews.last { sidebar.setCustomSpacing(8, after: last) }
        sidebar.addArrangedSubview(connect)
    }

    private(set) var volumes: [VolumeStatus] = []

    private func volumesChanged(_ new: [VolumeStatus]) {
        let before = Dictionary(uniqueKeysWithValues: volumes.map { ($0.id, $0.state.isOnline) })
        volumes = new
        renderSidebar()
        // Colour returns by itself: a pane on a volume whose reachability flipped is refreshed without being asked.
        for status in new where before[status.id] != status.state.isOnline {
            if case .connecting = status.state { continue }
            for pane in panes where pane.current.volume == status.id { pane.reload() }
        }
    }

    @objc private func openPlace(_ sender: NSButton) {
        activePane.navigateLocal(places[sender.tag].path)
        focusActive()
    }

    @objc private func openVolume(_ sender: NSButton) {
        guard volumes.indices.contains(sender.tag) else { return }
        let record = volumes[sender.tag].record
        activePane.navigate(to: VFSPath(volume: record.id, path: record.path))
        focusActive()
    }

    @objc private func retryVolume(_ sender: NSMenuItem) {
        guard volumes.indices.contains(sender.tag) else { return }
        let id = volumes[sender.tag].id
        Task { await service.retryVolume(id) }
    }

    @objc private func removeVolume(_ sender: NSMenuItem) {
        guard volumes.indices.contains(sender.tag) else { return }
        let id = volumes[sender.tag].id
        Task { await service.removeVolume(id) }
    }

    @objc func showConnect() {
        guard let window else { return }
        ConnectSheet.present(on: window, service: service) { [weak self] record in
            self?.activePane.navigate(to: VFSPath(volume: record.id, path: record.path))
            self?.focusActive()
        }
    }

    func paneLabel(for path: VFSPath) -> String {
        guard path.volume != VFSPath.localVolume else { return path.path }
        if let file = path.archiveFile { return file + (path.isRoot ? "/" : path.path) }
        guard let record = volumes.first(where: { $0.id == path.volume })?.record else { return "unknown volume:\(path.path)" }
        return "\(record.displayName):\(path.path)"
    }

    func paneOpenShell(volume: String) {
        guard let record = volumes.first(where: { $0.id == volume })?.record,
              let url = URL(string: "ssh://\(record.user.isEmpty ? "" : record.user + "@")\(record.host):\(record.port)") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func fkey(_ sender: NSButton) {
        let actions: [PaneAction] = [.view, .edit, .copy, .move, .newFolder, .delete(permanent: NSEvent.modifierFlags.contains(.shift))]
        if sender.tag < actions.count {
            pane(activePane, wants: actions[sender.tag])
        } else if sender.tag == 6 {
            activePane.openTerminal()
        } else {
            showConnect()
            return
        }
        focusActive()
    }

    @objc private func settingsChanged() {
        // Deferred one turn so the new appearance is in effect before colours are resolved again.
        DispatchQueue.main.async {
            self.renderSidebar()
            self.panes.forEach { $0.applySettings() }
        }
    }

    func setActive(_ index: Int) {
        activeIndex = index
        for (i, p) in panes.enumerated() { p.isActivePane = i == index }
    }

    func focusActive() {
        window?.makeFirstResponder(activePane.table)
    }

    func saveSession() {
        try? sessionStore.save(Session(panes: panes.map(\.session), activePane: activeIndex))
    }

    // MARK: PaneHost

    func paneBecameActive(_ pane: PaneViewController) {
        guard let i = panes.firstIndex(of: pane), i != activeIndex else { return }
        setActive(i)
        saveSession()
    }

    func paneWantsSwitch(_ pane: PaneViewController) {
        setActive(1 - activeIndex)
        focusActive()
        saveSession()
    }

    func paneSessionChanged() { saveSession() }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Hiding instead of closing keeps the window warm so the hot key shows it instantly.
        NSApp.hide(nil)
        return false
    }

    func toggleFromHotkey() {
        guard let window else { return }
        if NSApp.isActive && window.isVisible && window.isKeyWindow && SettingsStore.shared.value.hotkeyTogglesHide {
            NSApp.hide(nil)
        } else {
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            focusActive()
        }
    }
}
