import Foundation

/// Servers the connect sheet offers again: the ones used last and the ones marked as favourites.
///
/// Security: an entry is a `VolumeRecord`, which never holds a password or passphrase; those stay in the Keychain
/// under the volume's id. A pinned host key or certificate travels along on purpose, so a server offered again is
/// still checked against the identity it showed the first time.
public struct ServerHistory: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public var record: VolumeRecord
        public var lastUsed: Date
        public var favorite: Bool

        public var id: String { record.id }
    }

    public static let recentLimit = 5

    public var entries: [Entry] = []

    public init() {}

    private static func sameServer(_ a: VolumeRecord, _ b: VolumeRecord) -> Bool {
        a.id == b.id || (a.proto == b.proto && a.host.lowercased() == b.host.lowercased() && a.port == b.port && a.user == b.user && a.path == b.path)
    }

    /// Called when a server is connected. One entry per server: connecting again moves it to the front.
    public mutating func note(_ record: VolumeRecord, at time: Date = Date()) {
        let favorite = entries.contains { Self.sameServer($0.record, record) && $0.favorite }
        entries.removeAll { Self.sameServer($0.record, record) }
        entries.append(Entry(record: record, lastUsed: time, favorite: favorite))
        prune()
    }

    public mutating func toggleFavorite(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].favorite.toggle()
        prune()
    }

    public mutating func forget(_ id: String) {
        entries.removeAll { $0.id == id }
    }

    /// A volume got another name; the list should not keep offering the old one.
    public mutating func rename(_ id: String, to name: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].record.name = name
    }

    public var favorites: [Entry] {
        entries.filter(\.favorite).sorted { $0.record.displayName.localizedCaseInsensitiveCompare($1.record.displayName) == .orderedAscending }
    }

    public var recents: [Entry] {
        Array(entries.filter { !$0.favorite }.sorted { $0.lastUsed > $1.lastUsed }.prefix(Self.recentLimit))
    }

    private mutating func prune() {
        let keep = Set(recents.map(\.id))
        entries.removeAll { !$0.favorite && !keep.contains($0.id) }
    }
}
