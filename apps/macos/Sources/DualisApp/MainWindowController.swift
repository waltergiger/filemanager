import AppKit
import DualisKit
import PaneCore
import ServiceAPI

final class MainWindowController: NSWindowController, NSWindowDelegate, PaneHost {
    let service: DualisService
    private(set) var panes: [PaneViewController] = []
    private var activeIndex = 0
    private let sessionStore = Store<Session>(url: SettingsStore.supportDir.appendingPathComponent("session.json"))
    /// One navigation per pane, same index: the left one drives the left pane, the right one the right pane.
    private(set) var sidebars: [SidebarView] = []
    private var favorites = FavoriteFolders()
    private var groupBars: [ColorView] = []
    private var sidebarWidths: [NSLayoutConstraint] = []
    private var paneSplit: NSLayoutConstraint?
    private var dragStart: Double = 0
    /// Files being fetched from a server so they can be opened: job id → where the copy lands.
    private var pendingOpens: [UInt64: URL] = [:]
    private var lastJobs: [JobSnapshot] = []
    private let themeToggle = ThemeToggleView()
    var cutState: (paths: Set<VFSPath>, changeCount: Int)?

    var activePane: PaneViewController { panes[activeIndex] }

    init(service: DualisService) {
        self.service = service
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Dualis"
        window.minSize = NSSize(width: 1080, height: 480)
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
        panes = session.panes.enumerated().map { PaneViewController(service: service, session: $1, autosave: "DualisPane\($0)") }
        panes.forEach { $0.host = self }
        activeIndex = min(session.activePane, 1)

        sidebars = [makeSidebar(for: 0, stateFile: "sidebar.json"), makeSidebar(for: 1, stateFile: "sidebar-right.json")]
        Task { @MainActor [weak self] in self?.showFavorites(await FavoritesStore.shared.load()) }
        FileIcons.shared.onChange = { [weak self] in self?.panes.forEach { $0.iconsChanged() } }
        // The default program of a type can be changed in Finder; coming back to Dualis is when that shows.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FileIcons.shared.refresh() }
        }
        let leftBox = ColorView(Palette.bg1), rightBox = ColorView(Palette.bg1)
        leftBox.addSubview(sidebars[0])
        let footLine = ColorView(Palette.line)
        leftBox.addSubview(footLine)
        leftBox.addSubview(themeToggle)
        // Explains the star that volumes and tabs with a name of the user's own carry.
        let legend = NSTextField(labelWithString: "* Custom Name")
        legend.font = Fonts.ui(delta: -1.5)
        legend.textColor = Palette.dim
        legend.translatesAutoresizingMaskIntoConstraints = false
        leftBox.addSubview(legend)
        rightBox.addSubview(sidebars[1])

        // Each navigation and its pane form one block under a shared bar; the bar of the active block is lit, and
        // a gutter keeps the two blocks apart.
        func group(_ views: [NSView]) -> NSView {
            let bar = ColorView(Palette.line)
            groupBars.append(bar)
            let inner = NSStackView(views: views)
            inner.orientation = .horizontal
            inner.spacing = 0
            inner.distribution = .fill
            let box = NSStackView(views: [bar, inner])
            box.orientation = .vertical
            box.spacing = 0
            NSLayoutConstraint.activate([bar.heightAnchor.constraint(equalToConstant: 3), bar.widthAnchor.constraint(equalTo: box.widthAnchor),
                                         inner.widthAnchor.constraint(equalTo: box.widthAnchor)])
            views.forEach { $0.heightAnchor.constraint(equalTo: inner.heightAnchor).isActive = true }
            return box
        }
        let divider1 = SplitHandle(Palette.bg1, line: true), divider2 = SplitHandle(Palette.bg1, line: true), gutter = SplitHandle(Palette.bg0)
        // Each handle remembers where the drag began, so the edge follows the pointer and stops cleanly at its limits.
        for (i, handle) in [divider1, divider2].enumerated() {
            handle.onBegin = { [weak self] in self?.dragStart = Double(self?.sidebarWidths[i].constant ?? 0) }
            handle.onDrag = { [weak self] dx in
                guard let self else { return }
                self.sidebarWidths[i].constant = CGFloat(SplitRules.sidebarWidth(self.dragStart + Double(i == 0 ? dx : -dx)))
            }
            handle.onReset = { [weak self] in self?.sidebarWidths[i].constant = CGFloat(SplitRules.defaultSidebar) }
            handle.onDone = { [weak self] in self?.saveLayout() }
        }
        gutter.onBegin = { [weak self] in self?.dragStart = Double(self?.panes[0].view.frame.width ?? 0) }
        gutter.onDrag = { [weak self] dx in
            guard let self else { return }
            let total = Double(self.panes[0].view.frame.width + self.panes[1].view.frame.width)
            self.setSplit(SplitRules.split(left: self.dragStart + Double(dx), total: total))
        }
        gutter.onReset = { [weak self] in self?.setSplit(0.5) }
        gutter.onDone = { [weak self] in self?.saveLayout() }
        let leftGroup = group([leftBox, divider1, panes[0].view]), rightGroup = group([panes[1].view, divider2, rightBox])
        let row = NSStackView(views: [leftGroup, gutter, rightGroup])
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
        transfers.onClear = { [weak self] ids in
            Task { for id in ids { await self?.service.dismissJob(id) } }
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
            divider1.widthAnchor.constraint(equalToConstant: 5), divider2.widthAnchor.constraint(equalToConstant: 5),
            gutter.widthAnchor.constraint(equalToConstant: 7),
            panes[0].view.widthAnchor.constraint(greaterThanOrEqualToConstant: 220), panes[1].view.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            leftGroup.heightAnchor.constraint(equalTo: row.heightAnchor), rightGroup.heightAnchor.constraint(equalTo: row.heightAnchor),
            gutter.heightAnchor.constraint(equalTo: row.heightAnchor),
            sidebars[0].topAnchor.constraint(equalTo: leftBox.topAnchor), sidebars[0].bottomAnchor.constraint(equalTo: footLine.topAnchor),
            footLine.heightAnchor.constraint(equalToConstant: 1), footLine.bottomAnchor.constraint(equalTo: legend.topAnchor, constant: -5),
            legend.bottomAnchor.constraint(equalTo: themeToggle.topAnchor, constant: -1),
            legend.leadingAnchor.constraint(equalTo: leftBox.leadingAnchor, constant: 10), legend.trailingAnchor.constraint(lessThanOrEqualTo: leftBox.trailingAnchor, constant: -6),
            footLine.leadingAnchor.constraint(equalTo: leftBox.leadingAnchor), footLine.trailingAnchor.constraint(equalTo: leftBox.trailingAnchor),
            themeToggle.bottomAnchor.constraint(equalTo: leftBox.bottomAnchor),
            themeToggle.leadingAnchor.constraint(equalTo: leftBox.leadingAnchor), themeToggle.trailingAnchor.constraint(equalTo: leftBox.trailingAnchor),
            sidebars[0].leadingAnchor.constraint(equalTo: leftBox.leadingAnchor), sidebars[0].trailingAnchor.constraint(equalTo: leftBox.trailingAnchor),
            sidebars[1].topAnchor.constraint(equalTo: rightBox.topAnchor), sidebars[1].bottomAnchor.constraint(equalTo: rightBox.bottomAnchor),
            sidebars[1].leadingAnchor.constraint(equalTo: rightBox.leadingAnchor), sidebars[1].trailingAnchor.constraint(equalTo: rightBox.trailingAnchor),
        ])
        let defaults = UserDefaults.standard
        sidebarWidths = [leftBox, rightBox].enumerated().map { i, box in
            let saved = defaults.object(forKey: "DualisSidebarWidth\(i)") as? Double ?? SplitRules.defaultSidebar
            let c = box.widthAnchor.constraint(equalToConstant: CGFloat(SplitRules.sidebarWidth(saved)))
            // Below "required": in a narrow window the panes keep their minimum and the navigations give way.
            c.priority = .defaultHigh
            c.isActive = true
            return c
        }
        setSplit(defaults.object(forKey: "DualisPaneSplit") as? Double ?? 0.5)
        // Copies fetched for opening are throwaway; whatever an earlier run left behind goes.
        let cache = Self.openCache
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: cache) }
        syncSidebars()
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

    private func makeSidebar(for index: Int, stateFile: String) -> SidebarView {
        let sidebar = SidebarView(service: service, stateFile: stateFile)
        sidebar.onOpen = { [weak self] path, target in
            guard let self else { return }
            // "Open" means this sidebar's own pane, whichever pane was active before.
            self.setActive(target == .other ? 1 - index : index)
            if target == .newTab { self.activePane.newTab() }
            self.activePane.navigate(to: path)
            self.focusActive()
        }
        sidebar.onDrop = { [weak self] payload, destination, move in self?.paneDropped(payload, on: destination, move: move) }
        sidebar.onFile = { [weak self] action, path in
            guard let self else { return }
            switch action {
            case .newFolder: self.promptNewFolder(in: path) { [weak self] _ in self?.panes.filter { $0.current == path }.forEach { $0.reload() } }
            case .rename: self.promptRename(path)
            case .copyToActivePane: self.transfer([path], to: self.activePane.current, move: false)
            case .moveToActivePane: self.transfer([path], to: self.activePane.current, move: true)
            case .delete(let permanent): self.confirmDelete([path], permanent: permanent)
            }
        }
        sidebar.onLeave = { [weak self] in
            self?.setActive(index)
            self?.focusActive()
        }
        sidebar.onTerminal = { [weak self] path in
            if path.volume != VFSPath.localVolume {
                self?.paneOpenShell(volume: path.volume)
            } else if !TerminalLauncher.open(path: path.path) {
                self?.activePane.flash("No terminal app found.")
            }
        }
        sidebar.onConnect = { [weak self] in self?.showConnect() }
        sidebar.onRetry = { [weak self] id in Task { await self?.service.retryVolume(id) } }
        sidebar.onRemove = { [weak self] id in
            Task { @MainActor in
                await self?.service.removeVolume(id)
                self?.changeFavorites { $0.removeAll(onVolume: id) }
            }
        }
        sidebar.onRename = { [weak self] status in self?.promptVolumeName(status) }
        sidebar.onFavorite = { [weak self] path, on in self?.paneSetFavorite(path, on) }
        return sidebar
    }

    private var split = 0.5

    private func setSplit(_ share: Double) {
        split = min(max(share, SplitRules.splitRange.lowerBound), SplitRules.splitRange.upperBound)
        paneSplit?.isActive = false
        // A multiplier cannot be changed on a live constraint, so the constraint is replaced.
        let c = panes[0].view.widthAnchor.constraint(equalTo: panes[1].view.widthAnchor, multiplier: CGFloat(split / (1 - split)))
        c.priority = .defaultHigh
        c.isActive = true
        paneSplit = c
    }

    private func saveLayout() {
        for (i, c) in sidebarWidths.enumerated() { UserDefaults.standard.set(Double(c.constant), forKey: "DualisSidebarWidth\(i)") }
        UserDefaults.standard.set(split, forKey: "DualisPaneSplit")
    }

    /// A name of the user's own for a network volume. Only the label changes; the connection is not touched.
    private func promptVolumeName(_ status: VolumeStatus) {
        guard let window else { return }
        let record = status.record
        let alert = NSAlert()
        alert.messageText = "Name for “\(record.displayName)”"
        alert.informativeText = "\(record.url)\nA name of your own is marked with * in the navigation. Leave the field empty to show the server's address again."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = record.host
        field.stringValue = record.hasCustomName ? record.name : ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            defer { self?.focusActive() }
            guard response == .alertFirstButtonReturn, let self else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            Task {
                await self.service.renameVolume(record.id, to: name)
                await ServerHistoryStore.update { $0.rename(record.id, to: name) }
            }
        }
    }

    /// Each navigation marks the folder its own pane shows.
    private func syncSidebars() {
        for (sidebar, pane) in zip(sidebars, panes) { sidebar.here = pane.current }
    }

    // MARK: Tabs between panes

    func paneTabDropped(from source: TabBarView, tab: Int, onto pane: PaneViewController, slot: Int) {
        guard let from = panes.first(where: { $0.owns(source) }) else { return }
        if from === pane {
            var session = pane.session
            TabMove.reorder(&session, from: tab, toSlot: slot)
            pane.replaceSession(session)
        } else {
            var giving = from.session, taking = pane.session
            let wasLast = giving.tabs.count == 1
            guard TabMove.transfer(tab, from: &giving, to: &taking, slot: slot) else { return }
            from.replaceSession(giving)
            pane.replaceSession(taking)
            if wasLast { pane.flash("A pane keeps its last tab, so this one was copied.") }
        }
        panes.firstIndex(of: pane).map(setActive)
        focusActive()
        syncSidebars()
        saveSession()
    }

    // MARK: Opening files that are not on this Mac

    private static let openCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("dev.dualis.app/Open")

    /// A file on a server or inside an archive is fetched into a private folder and that copy is opened.
    func paneOpenRemote(_ file: VFSPath, from pane: PaneViewController) {
        if pane.pale { return pane.flash("This volume is offline. It reconnects on its own when the server is reachable.") }
        let folder = Self.openCache.appendingPathComponent(UUID().uuidString)
        pane.flash("Fetching “\(file.lastComponent)” to open it…")
        Task { @MainActor [weak self] in
            // Owner-only: the copy may be a confidential document from a share with its own access rules.
            let made = await Task.detached {
                (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil
            }.value
            guard let self else { return }
            guard made else { return pane.flash("Could not create a folder for the copy.") }
            let id = await self.service.submit(JobRequest(kind: .copy, sources: [file], destination: VFSPath(path: folder.path), conflict: .overwrite))
            self.pendingOpens[id] = folder.appendingPathComponent(file.lastComponent)
            // A small file can be done before its id is known here.
            if let job = self.lastJobs.first(where: { $0.id == id }), !job.isActive { self.finishOpen(job) }
        }
    }

    private func finishOpen(_ job: JobSnapshot) {
        guard let url = pendingOpens.removeValue(forKey: job.id) else { return }
        let name = url.lastPathComponent
        guard job.state == .finished, job.errors.isEmpty, job.skipped == 0 else {
            return activePane.flash(job.state == .cancelled ? "Opening “\(name)” was cancelled." : "Could not fetch “\(name)”: \(job.errors.first ?? "nothing was copied")")
        }
        Task { @MainActor [weak self] in
            // Read-only, and never executable: edits to this copy would not reach the server, so the app that opens
            // it should say so instead of saving into a cache; and a script fetched from a share must not become
            // runnable by a double click.
            await Task.detached { try? FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path) }.value
            NSWorkspace.shared.open(url)
            self?.activePane.flash("Opened a read-only copy of “\(name)”. Changes are not written back; copy the file to edit it.")
        }
    }

    let transfers = JobsPanel()
    private var settled = Set<UInt64>()

    /// Held while jobs run. Without it macOS naps an app that is not in front: its timers and its disk and network
    /// access are throttled, and a copy started before switching to another program crawls. It also keeps the Mac
    /// from going to sleep in the middle of a transfer; the display may still sleep.
    private var jobActivity: NSObjectProtocol?

    private func holdAwake(_ busy: Bool) {
        if busy, jobActivity == nil {
            jobActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying, moving or deleting files")
        } else if !busy, let activity = jobActivity {
            ProcessInfo.processInfo.endActivity(activity)
            jobActivity = nil
        }
    }

    private func jobsChanged(_ jobs: [JobSnapshot]) {
        holdAwake(jobs.contains { $0.state == .running || $0.state == .queued })
        transfers.render(jobs)
        lastJobs = jobs
        for job in jobs where !job.isActive && settled.insert(job.id).inserted {
            if pendingOpens[job.id] != nil {
                // Fetching a copy to open it changes nothing the panes show; reloading would only wipe the note
                // that says the copy is read-only.
                finishOpen(job)
            } else {
                let touched = Set(job.touched)
                for pane in panes where touched.contains(pane.current) { pane.reload() }
                sidebars.forEach { $0.refresh(touched) }
            }
            // A clean result needs no attention; anything skipped or failed stays visible until dismissed.
            if job.errors.isEmpty && job.skipped == 0 {
                let id = job.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    Task { await self?.service.dismissJob(id) }
                }
            }
        }
    }

    private(set) var volumes: [VolumeStatus] = []

    private func volumesChanged(_ new: [VolumeStatus]) {
        let before = Dictionary(uniqueKeysWithValues: volumes.map { ($0.id, $0.state.isOnline) })
        volumes = new
        sidebars.forEach { $0.update(volumes: new) }
        // Colour returns by itself: a pane on a volume whose reachability flipped is refreshed without being asked.
        for status in new where before[status.id] != status.state.isOnline {
            if case .connecting = status.state { continue }
            for pane in panes where pane.current.volume == status.id { pane.reload() }
        }
    }

    @objc func showConnect() {
        guard let window else { return }
        ConnectSheet.present(on: window, service: service) { [weak self] record in
            self?.activePane.navigate(to: VFSPath(volume: record.id, path: record.path))
            self?.focusActive()
        }
    }

    func paneIsFavorite(_ folder: VFSPath) -> Bool { favorites.contains(folder) }

    /// The folder the active pane shows becomes a favourite, or stops being one.
    func toggleFavoriteOfActivePane() {
        let folder = activePane.current
        guard folder.archiveFile == nil else { return activePane.flash("A folder inside an archive cannot be a favourite.") }
        let on = !favorites.contains(folder)
        paneSetFavorite(folder, on)
        activePane.flash(on ? "Added to Favorites." : "Removed from Favorites.")
    }

    func paneSetFavorite(_ folder: VFSPath, _ on: Bool) {
        changeFavorites { if on { $0.add(folder) } else { $0.remove(folder) } }
    }

    private func changeFavorites(_ edit: @escaping @Sendable (inout FavoriteFolders) -> Void) {
        Task { @MainActor in showFavorites(await FavoritesStore.shared.change(edit)) }
    }

    private func showFavorites(_ new: FavoriteFolders) {
        favorites = new
        sidebars.forEach { $0.favorites = new.items }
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
            self.sidebars.forEach { $0.render() }
            self.themeToggle.sync()
            self.panes.forEach { $0.applySettings() }
        }
    }

    func setActive(_ index: Int) {
        activeIndex = index
        for (i, p) in panes.enumerated() { p.isActivePane = i == index }
        for (i, bar) in groupBars.enumerated() { bar.color = i == index ? Palette.accent : Palette.line }
    }

    func focusSidebar() { sidebars[activeIndex].focusCursor() }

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

    func paneSessionChanged() {
        saveSession()
        syncSidebars()
    }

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
