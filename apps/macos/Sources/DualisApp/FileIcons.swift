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

    private var cache: [String: NSImage?] = [:]
    private var pending = Set<String>()
    private var announced = false

    func icon(forExtension raw: String) -> NSImage? {
        let ext = raw.lowercased()
        guard !ext.isEmpty else { return nil }
        if let known = cache[ext] { return known }
        guard pending.insert(ext).inserted else { return nil }
        Task.detached(priority: .utility) {
            let image = Self.lookUp(ext)
            await MainActor.run { self.store(image, for: ext) }
        }
        return nil
    }

    /// Default programs may have changed (the user picked another one in Finder).
    func forget() {
        cache.removeAll()
        onChange()
    }

    private func store(_ image: SendableImage?, for ext: String) {
        pending.remove(ext)
        cache[ext] = .some(image?.image)
        // Many extensions resolve within the same moment when a folder opens; one redraw covers them.
        guard !announced else { return }
        announced = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.announced = false
            self?.onChange()
        }
    }

    private struct SendableImage: @unchecked Sendable { let image: NSImage }

    nonisolated private static func lookUp(_ ext: String) -> SendableImage? {
        guard let type = UTType(filenameExtension: ext), let app = NSWorkspace.shared.urlForApplication(toOpen: type) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        return SendableImage(image: icon)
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
