import AppKit
import UniformTypeIdentifiers

/// The "Open With" submenu for files on this Mac: the programs Launch Services offers for them, "Other…", and
/// "Always Open With", which changes the default program of the type. Asking Launch Services touches the disk, so the
/// submenu opens with a placeholder and is filled from a background lookup.
@MainActor
final class OpenWithMenu {
    /// Where a short result or problem is shown (the pane's status line).
    var note: (String) -> Void = { _ in }

    private struct App: @unchecked Sendable {
        let url: URL
        let name: String
        let icon: NSImage
    }

    private struct Choices: @unchecked Sendable {
        var apps: [App] = []
        var preferred: App?
        /// Set when all files are of one type; only then can a default be changed.
        var type: UTType?

        var signature: [String] { [preferred?.url.path ?? "", type?.identifier ?? ""] + apps.map(\.url.path) }
    }

    private var generation = 0
    /// The last answer, shown at once when the menu is opened again on the same files.
    private var last: (files: [URL], choices: Choices)?

    func item(for files: [URL]) -> NSMenuItem {
        let item = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Open With")
        item.submenu = menu
        item.isEnabled = !files.isEmpty
        fill(menu, files: files)
        return item
    }

    func fill(_ menu: NSMenu, files: [URL]) {
        generation += 1
        let gen = generation
        menu.removeAllItems()
        menu.autoenablesItems = false
        guard !files.isEmpty else {
            menu.addItem(ActionItem("Select a file on this Mac", enabled: false) {})
            return
        }
        let shown = last?.files == files ? last?.choices : nil
        if let shown { show(shown, in: menu, files: files) } else { menu.addItem(ActionItem("Looking for programs…", enabled: false) {}) }
        Task.detached(priority: .userInitiated) {
            let found = Self.choices(for: files)
            await MainActor.run {
                // A menu that was filled again meanwhile belongs to another selection.
                guard gen == self.generation else { return }
                self.last = (files, found)
                // Entries are only swapped under the pointer when the answer differs from what is on screen.
                if found.signature != shown?.signature { self.show(found, in: menu, files: files) }
            }
        }
    }

    private func show(_ choices: Choices, in menu: NSMenu, files: [URL]) {
        menu.removeAllItems()
        func entry(_ app: App, title: String? = nil, run: @escaping () -> Void) -> NSMenuItem {
            let item = ActionItem(title ?? app.name, run: run)
            item.image = app.icon
            return item
        }
        let others = choices.apps.filter { $0.url.path != choices.preferred?.url.path }
        if let app = choices.preferred {
            menu.addItem(entry(app, title: "\(app.name) (default)") { [weak self] in self?.open(files, with: app) })
            if !others.isEmpty { menu.addItem(.separator()) }
        }
        for app in others { menu.addItem(entry(app) { [weak self] in self?.open(files, with: app) }) }
        if choices.preferred == nil, others.isEmpty { menu.addItem(ActionItem("No program found", enabled: false) {}) }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Other…") { [weak self] in self?.chooseOther(files, type: choices.type, always: false) })

        guard let type = choices.type else { return }
        menu.addItem(.separator())
        let kind = Self.kindName(type, sample: files[0])
        let always = NSMenuItem(title: "Always Open \(kind) With", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: always.title)
        sub.autoenablesItems = false
        for app in [choices.preferred].compactMap({ $0 }) + others {
            let item = entry(app) { [weak self] in self?.makeDefault(app, for: type, kind: kind, thenOpen: files) }
            item.state = app.url.path == choices.preferred?.url.path ? .on : .off
            sub.addItem(item)
        }
        if sub.numberOfItems > 0 { sub.addItem(.separator()) }
        sub.addItem(ActionItem("Other…") { [weak self] in self?.chooseOther(files, type: type, always: true) })
        always.submenu = sub
        menu.addItem(always)
    }

    private static func kindName(_ type: UTType, sample: URL) -> String {
        let ext = sample.pathExtension
        return ext.isEmpty ? (type.localizedDescription ?? "This Kind") : ".\(ext) Files"
    }

    private func open(_ files: [URL], with app: App) {
        NSWorkspace.shared.open(files, withApplicationAt: app.url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            guard let error else { return }
            let text = "\(app.name) could not open this: \(error.localizedDescription)"
            DispatchQueue.main.async { self?.note(text) }
        }
    }

    private func makeDefault(_ app: App, for type: UTType, kind: String, thenOpen files: [URL]) {
        Task { @MainActor in
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: app.url, toOpen: type)
                FileIcons.shared.refresh()
                self.note("\(kind) now open with \(app.name).")
            } catch {
                self.note("The default program was not changed: \(error.localizedDescription)")
            }
            self.open(files, with: app)
        }
    }

    private func chooseOther(_ files: [URL], type: UTType?, always: Bool) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Open"
        panel.message = files.count == 1 ? "Choose a program to open “\(files[0].lastPathComponent)”." : "Choose a program to open \(files.count) files."
        let box = NSButton(checkboxWithTitle: "Always open with this program", target: nil, action: nil)
        box.state = always ? .on : .off
        if type != nil { panel.accessoryView = box }
        panel.isAccessoryViewDisclosed = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            let name = Self.displayName(url)
            Task.detached {
                let app = App(url: url, name: name, icon: Self.icon(url))
                await MainActor.run {
                    if let type, box.state == .on {
                        self.makeDefault(app, for: type, kind: Self.kindName(type, sample: files[0]), thenOpen: files)
                    } else {
                        self.open(files, with: app)
                    }
                }
            }
        }
    }

    nonisolated private static func displayName(_ app: URL) -> String {
        let name = app.deletingPathExtension().lastPathComponent
        return name.isEmpty ? app.lastPathComponent : name
    }

    nonisolated private static func icon(_ app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    nonisolated private static func choices(for files: [URL]) -> Choices {
        // Files with the same extension share their programs, so one of each is asked.
        var samples: [String: URL] = [:]
        for file in files where samples[file.pathExtension.lowercased()] == nil { samples[file.pathExtension.lowercased()] = file }
        let workspace = NSWorkspace.shared
        var common: [URL]?
        var defaults = Set<String>()
        for sample in samples.values.prefix(8) {
            let apps = workspace.urlsForApplications(toOpen: sample)
            let paths = Set(apps.map(\.path))
            common = common.map { $0.filter { paths.contains($0.path) } } ?? apps
            defaults.insert(workspace.urlForApplication(toOpen: sample)?.path ?? "")
        }
        var out = Choices()
        var seen = Set<String>()
        out.apps = (common ?? []).filter { seen.insert($0.path).inserted }
            .map { App(url: $0, name: displayName($0), icon: icon($0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if defaults.count == 1, let path = defaults.first, !path.isEmpty {
            out.preferred = out.apps.first { $0.url.path == path } ?? App(url: URL(fileURLWithPath: path), name: displayName(URL(fileURLWithPath: path)), icon: icon(URL(fileURLWithPath: path)))
        }
        if samples.count == 1, let sample = samples.values.first {
            out.type = (try? sample.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        }
        return out
    }
}
