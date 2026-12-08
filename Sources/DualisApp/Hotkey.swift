import AppKit
import Carbon.HIToolbox
import PaneCore

/// Carbon hot keys work system-wide without the Accessibility permission an event tap would need.
final class HotkeyCenter {
    static let shared = HotkeyCenter()
    var onPress: (() -> Void)?

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func register(_ hotkey: Hotkey) {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
                guard let userData else { return noErr }
                let me = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { me.onPress?() }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x4455_4C53), id: 1)
        RegisterEventHotKey(hotkey.keyCode, hotkey.modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    static func hotkey(from event: NSEvent) -> Hotkey? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let fKeys: [UInt16: String] = [122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        // A bare letter as a global hot key would swallow normal typing everywhere.
        guard !flags.subtracting(.shift).isEmpty || fKeys[event.keyCode] != nil else { return nil }
        var carbon: UInt32 = 0
        var text = ""
        if flags.contains(.control) { carbon |= UInt32(controlKey); text += "⌃" }
        if flags.contains(.option) { carbon |= UInt32(optionKey); text += "⌥" }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey); text += "⇧" }
        if flags.contains(.command) { carbon |= UInt32(cmdKey); text += "⌘" }
        let special: [UInt16: String] = [49: "Space", 36: "↩", 48: "⇥", 53: "⎋", 51: "⌫"]
        text += special[event.keyCode] ?? fKeys[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "?").uppercased()
        return Hotkey(keyCode: UInt32(event.keyCode), modifiers: carbon, display: text)
    }
}

enum TerminalLauncher {
    static let apps: [(name: String, bundleID: String)] = [
        ("Terminal", "com.apple.Terminal"), ("iTerm", "com.googlecode.iterm2"),
        ("Ghostty", "com.mitchellh.ghostty"), ("Warp", "dev.warp.Warp-Stable"),
    ]

    @discardableResult
    static func open(path: String) -> Bool {
        let ws = NSWorkspace.shared
        let wanted = apps.first { $0.name == SettingsStore.shared.value.terminalApp }?.bundleID ?? apps[0].bundleID
        guard let appURL = ws.urlForApplication(withBundleIdentifier: wanted) ?? ws.urlForApplication(withBundleIdentifier: apps[0].bundleID) else { return false }
        ws.open([URL(fileURLWithPath: path, isDirectory: true)], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}
