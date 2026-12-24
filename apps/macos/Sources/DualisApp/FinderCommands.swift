import AppKit
import DualisKit
import ServiceAPI

/// Finder's own Get Info window, the only place with the full set (permissions, "Open with", "Change All…").
enum FinderInfo {
    // The paths travel as arguments, never as script text: a file name with quotes in it cannot become AppleScript.
    private static let script = [
        "on run argv",
        "repeat with p in argv",
        "set f to (POSIX file (p as text)) as alias",
        "tell application \"Finder\" to open information window of f",
        "end repeat",
        "tell application \"Finder\" to activate",
        "end run",
    ]

    static func show(_ paths: [String], failed: @escaping @MainActor (String) -> Void) {
        guard !paths.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = script.flatMap { ["-e", $0] } + paths
            let errors = Pipe()
            process.standardError = errors
            process.standardOutput = FileHandle.nullDevice
            do {
                try process.run()
                let said = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                process.waitUntilExit()
                guard process.terminationStatus != 0 else { return }
                // -1743: the user has not allowed Dualis to send commands to Finder.
                let text = said.contains("-1743")
                    ? "Get Info needs permission: System Settings › Privacy & Security › Automation › Dualis › Finder."
                    : "Finder could not show Get Info: \(said.trimmingCharacters(in: .whitespacesAndNewlines))"
                await failed(text)
            } catch {
                await failed("Finder could not be asked: \(error.localizedDescription)")
            }
        }
    }
}

extension MainWindowController {
    /// ⇧⌘G. A path on this Mac; `~` stands for the home folder, a path without a leading slash starts in the pane's folder.
    func showGoToFolder() {
        guard let window else { return }
        let pane = activePane
        let alert = NSAlert()
        alert.messageText = "Go to Folder"
        alert.informativeText = "A path on this Mac. A file's path opens its folder with the file under the cursor."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        field.placeholderString = "/path or ~/path"
        field.stringValue = pane.isLocal ? pane.currentPath : ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            defer { self?.focusActive() }
            guard response == .alertFirstButtonReturn, let self else { return }
            var typed = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard !typed.isEmpty else { return }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if typed == "~" { typed = home } else if typed.hasPrefix("~/") { typed = home + typed.dropFirst(1) }
            if !typed.hasPrefix("/") { typed = (pane.isLocal ? pane.currentPath : home) + "/" + typed }
            let target = VFSPath(path: URL(fileURLWithPath: typed).standardizedFileURL.path)
            Task { @MainActor in
                guard let entry = try? await self.service.stat(target) else { return pane.flash("There is no “\(target.path)”.") }
                if entry.isDirectory { pane.navigate(to: target) } else { pane.navigate(to: target.parent, select: target.lastComponent) }
            }
        }
    }

    func newFolderInActivePane() { pane(activePane, wants: .newFolder) }
}
