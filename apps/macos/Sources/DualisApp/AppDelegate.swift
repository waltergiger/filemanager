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
        menu("Dualis", [
            item("About Dualis", #selector(openAbout)), .separator(),
            item("Settings…", #selector(openSettings), ","), .separator(),
            item("Hide Dualis", #selector(NSApplication.hide(_:)), "h", appTarget: true),
            item("Quit Dualis", #selector(NSApplication.terminate(_:)), "q", appTarget: true),
        ])
        menu("File", [
            item("New Tab", #selector(newTab), "t"), item("Close Tab", #selector(closeTab), "w"),
            item("Pin or Unpin Tab", #selector(togglePin), "p", [.command, .option]), item("Rename Tab…", #selector(renameTab), ""), .separator(),
            item("Open Terminal Here", #selector(terminalHere), "t", [.command, .option]),
            item("Connect to Server…", #selector(connect), "k"),
        ])
        // Untargeted, so they reach whatever has the focus: a text field, or a file list (which cuts and pastes files).
        menu("Edit", [
            item("Cut", #selector(NSText.cut(_:)), "x", appTarget: true), item("Copy", #selector(NSText.copy(_:)), "c", appTarget: true),
            item("Paste", #selector(NSText.paste(_:)), "v", appTarget: true), .separator(),
            item("Select All", #selector(NSResponder.selectAll(_:)), "a", appTarget: true),
            item("Deselect All", #selector(NSTableView.deselectAll(_:)), "a", [.command, .shift], appTarget: true),
        ])
        menu("View", [
            item("Refresh", #selector(refresh), "r"),
            item("Show Hidden Files", #selector(toggleHidden), ".", [.command, .shift]), .separator(),
            item("Dark", #selector(themeDark)), item("Light", #selector(themeLight)), item("Match System", #selector(themeSystem)), .separator(),
            item("Bigger Text", #selector(zoomIn), "+"), item("Smaller Text", #selector(zoomOut), "-"),
            item("Taller Rows", #selector(rowsTaller), "+", [.command, .option]), item("Shorter Rows", #selector(rowsShorter), "-", [.command, .option]),
            columnsItem(),
        ])
        menu("Go", [
            item("Enclosing Folder", #selector(goParent), String(UnicodeScalar(NSUpArrowFunctionKey)!)),
            item("Home", #selector(goHome), "h", [.command, .shift]),
            item("Other Pane", #selector(otherPane), "\t", []),
            item("Sidebar", #selector(goSidebar), "s", [.command, .option]),
            .separator(),
            item("Add or Remove Favorite", #selector(toggleFavorite), "d"),
        ])
        menu("Tools", [
            item("Find Files…", #selector(findFiles), String(UnicodeScalar(NSF7FunctionKey)!), [.option]),
            item("Multi-Rename…", #selector(multiRename), "m"),
            item("Synchronize Folders…", #selector(syncFolders), "y"), .separator(),
            item("Compare by Content", #selector(compareContent), "="),
            item("Checksums…", #selector(checksums), "k", [.command, .shift]),
        ])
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
    /// Columns of the active pane; filled each time it opens because the two panes can differ.
    private func columnsItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Columns", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Columns")
        menu.delegate = self
        item.submenu = menu
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) { main.activePane.fillColumnsMenu(menu) }

    @objc private func rowsTaller() { scaleRows(by: 0.15) }
    @objc private func rowsShorter() { scaleRows(by: -0.15) }
    private func scaleRows(by step: Double) {
        let range = AppSettings.rowScaleRange
        SettingsStore.shared.value.rowScale = min(range.upperBound, max(range.lowerBound, SettingsStore.shared.value.rowScale + step))
    }
    @objc private func goParent() { main.activePane.goParent() }
    @objc private func goHome() { main.activePane.navigateLocal(FileManager.default.homeDirectoryForCurrentUser.path) }
    @objc private func otherPane() { main.paneWantsSwitch(main.activePane) }
}
