import AppKit
import PaneCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store = SettingsStore.shared
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Form {
            Section("Global hotkey") {
                HStack {
                    Text("Bring Dualis to the front")
                    Spacer()
                    Text(recording ? "Press the new shortcut…" : store.value.hotkey.display)
                        .font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(recording ? Color.accentColor : Color.secondary.opacity(0.4)))
                    Button(recording ? "Cancel" : "Record…") { recording ? stopRecording() : startRecording() }
                }
                Toggle("Same hotkey hides the window again", isOn: $store.value.hotkeyTogglesHide)
            }
            Section("Appearance") {
                Picker("Theme", selection: $store.value.theme) {
                    Text("Dark").tag(AppSettings.Theme.dark)
                    Text("Light").tag(AppSettings.Theme.light)
                    Text("Match system").tag(AppSettings.Theme.system)
                }
                .pickerStyle(.segmented)
                Stepper("Interface font size: \(Int(store.value.uiFontSize)) pt", value: $store.value.uiFontSize, in: 10...20)
                Picker("File list font", selection: $store.value.listFontName) {
                    ForEach(Fonts.available, id: \.self) { Text($0).tag($0) }
                }
                Stepper("File list font size: \(Int(store.value.listFontSize)) pt", value: $store.value.listFontSize, in: 9...24)
            }
            Section("Files") {
                Toggle("Show hidden files", isOn: $store.value.showHidden)
            }
            Section("Automation") {
                Toggle("Let the command line tool and other apps control Dualis", isOn: $store.value.controlSocket)
                Text(store.value.controlSocket
                     ? "On: programs running under your account can use dualisctl or the local socket to browse, copy and delete on this Mac and on your mapped volumes, with their saved sign-ins. Stored passwords are never handed out."
                     : "Off: the socket is closed and open connections are dropped. dualisctl then works on its own, without the running app.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Terminal") {
                Picker("Terminal app for F9", selection: $store.value.terminalApp) {
                    ForEach(TerminalLauncher.apps, id: \.name) { Text($0.name).tag($0.name) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 600)
        .onDisappear(perform: stopRecording)
    }

    private func startRecording() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stopRecording(); return nil }
            guard let hotkey = HotkeyCenter.hotkey(from: event) else { return nil }
            store.value.hotkey = hotkey
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
        window.title = "Dualis Settings"
        window.styleMask = [.titled, .closable]
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
