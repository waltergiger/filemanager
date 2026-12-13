import DualisKit

/// Folders the user added to the Favorites section of the navigation. Kept in `favorites.json`; holds paths and names only.
public struct FavoriteFolders: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Hashable {
        public var path: VFSPath
        public var name: String

        public init(path: VFSPath, name: String) {
            self.path = path
            self.name = name
        }
    }

    public private(set) var items: [Item]

    public init(items: [Item] = []) { self.items = items }

    public func contains(_ path: VFSPath) -> Bool { items.contains { $0.path == path } }

    /// False when the folder is already a favourite; the list is then unchanged.
    @discardableResult public mutating func add(_ path: VFSPath, name: String? = nil) -> Bool {
        guard !contains(path) else { return false }
        let given = name?.trimmingCharacters(in: .whitespaces) ?? ""
        items.append(Item(path: path, name: given.isEmpty ? Self.defaultName(path) : given))
        return true
    }

    @discardableResult public mutating func remove(_ path: VFSPath) -> Bool {
        let before = items.count
        items.removeAll { $0.path == path }
        return items.count != before
    }

    /// A volume that was removed takes its favourites along: they would point nowhere.
    public mutating func removeAll(onVolume id: String) { items.removeAll { $0.path.volume == id } }

    static func defaultName(_ path: VFSPath) -> String {
        let last = path.path.split(separator: "/").last.map(String.init) ?? ""
        return last.isEmpty ? "/" : last
    }
}
