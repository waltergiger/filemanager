import AppKit
import PaneCore
import ServiceAPI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var main: MainWindowController!
    private var socket: ServiceSocket?

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyTheme()
        main = MainWindowController(service: InProcessService(supportDir: SettingsStore.supportDir))
        applySocketSetting()
        buildMenu()
        main.window?.center()
        main.showWindow(nil)
        main.window?.makeKeyAndOrderFront(nil)
        main.focusActive()
        NSApp.activate(ignoringOtherApps: true)

        HotkeyCenter.shared.onPress = { [weak self] in self?.main.toggleFromHotkey() }
        HotkeyCenter.shared.register(SettingsStore.shared.value.hotkey)
        NotificationCenter.default.addObserver(forName: SettingsStore.changed, object: nil, queue: .main) { [weak self] _ in
            self?.applyTheme()
            self?.applySocketSetting()
            HotkeyCenter.shared.register(SettingsStore.shared.value.hotkey)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        main.window?.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        main.saveSession()
        socket?.stop()
        main.service.shutdown()
    }

    /// Opens or closes the control socket to match Settings. Closing also drops clients that are connected, so
    /// switching it off takes effect at once and not only for newcomers.
    private func applySocketSetting() {
        let wanted = SettingsStore.shared.value.controlSocket
        if wanted, socket == nil {
            let made = ServiceSocket(service: main.service, path: ServiceSocket.path(in: SettingsStore.supportDir))
            // When a headless `dualisctl serve` already owns the socket, the app simply runs without one.
            if (try? made.start()) != nil { socket = made }
        } else if !wanted, let open = socket {
            open.stop()
            socket = nil
        }
    }

    private func applyTheme() {
        switch SettingsStore.shared.value.theme {
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .system: NSApp.appearance = nil
        }
    }

    private func buildMenu() {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem()
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            item.submenu = m
            bar.addItem(item)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, appTarget: Bool = false) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            if !appTarget { i.target = self }
            return i
        }
        // An item without a target goes to whatever has the focus. The file commands are sent that way on purpose:
        // ⌘⌫ or ⌘D must act on files only while a file list has the focus, never while a name is being typed.
        func focused(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            item(title, action, key, mods, appTarget: true)
        }
        func sub(_ title: String) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            m.delegate = self
            i.submenu = m
            return i
        }
        // A second shortcut for a command that already has one.
        func alias(_ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem {
            let i = item("", action, key, mods)
            i.isHidden = true
            i.allowsKeyEquivalentWhenHidden = true
            return i
        }
        let backspace = "\u{8}"
        menu("Dualis", [
            item("About Dualis", #selector(openAbout)), .separator(),
            item("Settings…", #selector(openSettings), ","), .separator(),
            item("Hide Dualis", #selector(NSApplication.hide(_:)), "h", appTarget: true),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], appTarget: true),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), appTarget: true), .separator(),
            item("Quit Dualis", #selector(NSApplication.terminate(_:)), "q", appTarget: true),
        ])
        menu("File", [
            item("New Tab", #selector(newTab), "t"), item("New Folder…", #selector(newFolder), "n", [.command, .shift]),
            focused("Open", #selector(FileTableView.openItems(_:)), "o"), sub(Self.openWithTitle),
            item("Close Tab", #selector(closeTab), "w"), .separator(),
            focused("Get Info", #selector(FileTableView.getInfo(_:)), "i"),
            focused("Duplicate", #selector(FileTableView.duplicateItems(_:)), "d"),
            focused("Quick Look", #selector(FileTableView.quickLook(_:)), "y"), .separator(),
            focused("Move to Trash…", #selector(FileTableView.moveToTrash(_:)), backspace),
            focused("Delete Immediately…", #selector(FileTableView.deleteImmediately(_:)), backspace, [.command, .option]), .separator(),
            item("Pin or Unpin Tab", #selector(togglePin), "p", [.command, .option]), item("Rename Tab…", #selector(renameTab), ""), .separator(),
            item("Open Terminal Here", #selector(terminalHere), "t", [.command, .option]),
            item("Connect to Server…", #selector(connect), "k"),
        ])
        // Untargeted, so they reach whatever has the focus: a text field, or a file list (which cuts and pastes files).
        menu("Edit", [
            item("Cut", #selector(NSText.cut(_:)), "x", appTarget: true), item("Copy", #selector(NSText.copy(_:)), "c", appTarget: true),
            item("Paste", #selector(NSText.paste(_:)), "v", appTarget: true),
            focused("Move Item Here", #selector(FileTableView.pasteAsMove(_:)), "v", [.command, .option]),
            focused("Copy Path", #selector(FileTableView.copyPaths(_:)), "c", [.command, .option]), .separator(),
            item("Select All", #selector(NSResponder.selectAll(_:)), "a", appTarget: true),
            item("Deselect All", #selector(NSTableView.deselectAll(_:)), "a", [.command, .option], appTarget: true),
        ])
        menu("View", [
            item("Refresh", #selector(refresh), "r"),
            item("Show Hidden Files", #selector(toggleHidden), ".", [.command, .shift]), .separator(),
            item("Dark", #selector(themeDark)), item("Light", #selector(themeLight)), item("Match System", #selector(themeSystem)), .separator(),
            item("Bigger Text", #selector(zoomIn), "+"), item("Smaller Text", #selector(zoomOut), "-"),
            item("Taller Rows", #selector(rowsTaller), "+", [.command, .option]), item("Shorter Rows", #selector(rowsShorter), "-", [.command, .option]),
            sub(Self.columnsTitle), .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], appTarget: true),
        ])
        menu("Go", [
            item("Back", #selector(goBack), "["), item("Forward", #selector(goForward), "]"),
            item("Enclosing Folder", #selector(goParent), String(UnicodeScalar(NSUpArrowFunctionKey)!)), .separator(),
            item("Home", #selector(goHome), "h", [.command, .shift]),
            item("Desktop", #selector(goDesktop), "d", [.command, .shift]),
            item("Documents", #selector(goDocuments), "o", [.command, .shift]),
            item("Downloads", #selector(goDownloads), "l", [.command, .option]),
            item("Applications", #selector(goApplications), "a", [.command, .shift]),
            item("Utilities", #selector(goUtilities), "u", [.command, .shift]),
            item("iCloud Drive", #selector(goICloud), "i", [.command, .shift]),
            item("Computer", #selector(goComputer), "c", [.command, .shift]),
            item("Go to Folder…", #selector(goToFolder), "g", [.command, .shift]), .separator(),
            item("Other Pane", #selector(otherPane), "\t", []),
            item("Next Tab", #selector(nextTab), "]", [.command, .shift]),
            item("Previous Tab", #selector(previousTab), "[", [.command, .shift]),
            item("Sidebar", #selector(goSidebar), "s", [.command, .option]),
            .separator(),
            item("Add or Remove Favorite", #selector(toggleFavorite), "t", [.command, .control]),
        ])
        menu("Tools", [
            item("Find Files…", #selector(findFiles), "f"),
            alias(#selector(findFiles), String(UnicodeScalar(NSF7FunctionKey)!), [.option]),
            item("Multi-Rename…", #selector(multiRename), "m", [.control]),
            item("Synchronize Folders…", #selector(syncFolders), "y", [.command, .control]), .separator(),
            item("Compare by Content", #selector(compareContent), "="),
            item("Checksums…", #selector(checksums), "k", [.command, .shift]),
        ])
        menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", appTarget: true),
            item("Zoom", #selector(NSWindow.performZoom(_:)), appTarget: true),
        ])
        NSApp.windowsMenu = bar.items.last?.submenu
        NSApp.mainMenu = bar
    }

    @objc private func goSidebar() { main.focusSidebar() }
    @objc private func openAbout() { AboutWindowController.shared.show() }
    @objc private func openSettings() { SettingsWindowController.shared.show() }
    @objc private func newTab() { main.activePane.newTab() }
    @objc private func closeTab() { main.activePane.closeTab() }
    @objc private func togglePin() { main.activePane.togglePin() }
    @objc private func renameTab() { main.activePane.renameTab() }
    @objc private func terminalHere() { main.activePane.openTerminal() }
    @objc private func connect() { main.showConnect() }
    @objc private func toggleFavorite() { main.toggleFavoriteOfActivePane() }
    @objc private func findFiles() { main.showFind() }
    @objc private func multiRename() { main.showMultiRename() }
    @objc private func syncFolders() { main.showSync() }
    @objc private func compareContent() { main.compareByContent() }
    @objc private func checksums() { main.showChecksums() }
    @objc private func refresh() { main.activePane.reload() }
    @objc private func toggleHidden() { SettingsStore.shared.value.showHidden.toggle() }
    @objc private func themeDark() { SettingsStore.shared.value.theme = .dark }
    @objc private func themeLight() { SettingsStore.shared.value.theme = .light }
    @objc private func themeSystem() { SettingsStore.shared.value.theme = .system }
    @objc private func zoomIn() { SettingsStore.shared.value.listFontSize = min(24, SettingsStore.shared.value.listFontSize + 1) }
    @objc private func zoomOut() { SettingsStore.shared.value.listFontSize = max(9, SettingsStore.shared.value.listFontSize - 1) }
    private static let columnsTitle = "Columns", openWithTitle = "Open With"

    /// Both submenus depend on the active pane (its columns, its selection), so they are filled each time they open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == Self.openWithTitle { main.activePane.fillOpenWithMenu(menu) } else { main.activePane.fillColumnsMenu(menu) }
    }

    /// Neither submenu has shortcuts. Saying so keeps AppKit from filling them on every key press, which for
    /// "Open With" would mean a Launch Services lookup per keystroke.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool {
        false
    }

    @objc private func rowsTaller() { scaleRows(by: 0.15) }
    @objc private func rowsShorter() { scaleRows(by: -0.15) }
    private func scaleRows(by step: Double) {
        let range = AppSettings.rowScaleRange
        SettingsStore.shared.value.rowScale = min(range.upperBound, max(range.lowerBound, SettingsStore.shared.value.rowScale + step))
    }
    @objc private func goParent() { main.activePane.goParent() }
    @objc private func goHome() { main.activePane.navigateLocal(FileManager.default.homeDirectoryForCurrentUser.path) }
    @objc private func otherPane() { main.paneWantsSwitch(main.activePane) }
    @objc private func newFolder() { main.newFolderInActivePane() }
    @objc private func goBack() { main.activePane.goBack() }
    @objc private func goForward() { main.activePane.goForward() }
    @objc private func nextTab() { main.activePane.cycleTab(1) }
    @objc private func previousTab() { main.activePane.cycleTab(-1) }
    @objc private func goToFolder() { main.showGoToFolder() }
    private func go(_ path: String) {
        main.activePane.navigateLocal(path)
        main.focusActive()
    }
    private func goUnderHome(_ relative: String) { go(FileManager.default.homeDirectoryForCurrentUser.path + "/" + relative) }
    @objc private func goDesktop() { goUnderHome("Desktop") }
    @objc private func goDocuments() { goUnderHome("Documents") }
    @objc private func goDownloads() { goUnderHome("Downloads") }
    @objc private func goICloud() { goUnderHome("Library/Mobile Documents/com~apple~CloudDocs") }
    @objc private func goApplications() { go("/Applications") }
    @objc private func goUtilities() { go("/Applications/Utilities") }
    @objc private func goComputer() { go("/Volumes") }
}
