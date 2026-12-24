import AppKit
import PaneCore
import UniformTypeIdentifiers

/// Icon of the program that opens a file type by default (Preview or Acrobat for pdf, …), looked up once per
/// extension. Asking Launch Services and reading the program's icon touch the disk, so both happen off the main
/// thread; a row shows the plain document symbol until its icon has arrived.
@MainActor
final class FileIcons {
    static let shared = FileIcons()
    /// Called when icons arrived, so the lists can redraw their name cells.
    var onChange: () -> Void = {}

    private struct Found: @unchecked Sendable {
        let app: String
        let image: NSImage
    }

    private var cache: [String: Found?] = [:]
    private var pending = Set<String>()
    private var announced = false
    private var refreshing = false

    func icon(forExtension raw: String) -> NSImage? {
        let ext = raw.lowercased()
        guard !ext.isEmpty else { return nil }
        if let known = cache[ext] { return known?.image }
        guard pending.insert(ext).inserted else { return nil }
        Task.detached(priority: .utility) {
            let found = Self.lookUp(ext)
            await MainActor.run { self.store(found, for: ext) }
        }
        return nil
    }

    /// Default programs may have changed: here through "Always Open With", or in Finder while Dualis was in the
    /// background. Launch Services announces no such change, so every known extension is asked again. The old icon
    /// stays on screen until the answer differs, so nothing flickers when nothing changed.
    func refresh() {
        guard !refreshing, !cache.isEmpty else { return }
        refreshing = true
        let known = cache.mapValues { $0?.app }
        Task.detached(priority: .utility) {
            var changed: [String: Found?] = [:]
            for (ext, app) in known {
                let now = Self.handler(ext)
                if now?.path != app { changed.updateValue(now.map(Self.found), forKey: ext) }
            }
            let result = changed
            await MainActor.run { self.apply(result) }
        }
    }

    private func apply(_ changed: [String: Found?]) {
        refreshing = false
        guard !changed.isEmpty else { return }
        for (ext, found) in changed { cache.updateValue(found, forKey: ext) }
        onChange()
    }

    private func store(_ found: Found?, for ext: String) {
        pending.remove(ext)
        cache.updateValue(found, forKey: ext)
        // Many extensions resolve within the same moment when a folder opens; one redraw covers them.
        guard !announced else { return }
        announced = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.announced = false
            self?.onChange()
        }
    }

    nonisolated private static func handler(_ ext: String) -> URL? {
        UTType(filenameExtension: ext).flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    }

    nonisolated private static func found(_ app: URL) -> Found {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        return Found(app: app.path, image: icon)
    }

    nonisolated private static func lookUp(_ ext: String) -> Found? {
        handler(ext).map(found)
    }
}

/// `favorites.json` next to the other settings: the folders added to Favorites, paths and names only.
/// Reading and writing happen off the main thread, one at a time.
actor FavoritesStore {
    static let shared = FavoritesStore()
    private let store = Store<FavoriteFolders>(url: SettingsStore.supportDir.appendingPathComponent("favorites.json"))
    private var cached: FavoriteFolders?

    func load() -> FavoriteFolders {
        if let cached { return cached }
        let loaded = store.load() ?? FavoriteFolders()
        cached = loaded
        return loaded
    }

    @discardableResult
    func change(_ edit: @Sendable (inout FavoriteFolders) -> Void) -> FavoriteFolders {
        var favorites = load()
        edit(&favorites)
        cached = favorites
        try? store.save(favorites)
        return favorites
    }
}
