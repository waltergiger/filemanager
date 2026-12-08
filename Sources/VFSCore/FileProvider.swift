import DualisKit

public enum VFSError: Error, Equatable, Sendable {
    case notFound
    case notDirectory
    case permissionDenied
    case unknownVolume(String)
    case io(Int32)

    public var message: String {
        switch self {
        case .notFound: return "Folder not found"
        case .notDirectory: return "Not a folder"
        case .permissionDenied: return "Permission denied"
        case .unknownVolume(let v): return "Unknown volume \(v)"
        case .io(let code): return "I/O error \(code)"
        }
    }
}

public protocol FileProvider: Sendable {
    /// Batched so the first screen can paint while a large or slow directory is still arriving.
    func list(_ path: String) -> AsyncThrowingStream<[Entry], Error>
    func stat(_ path: String) async throws -> Entry
}

extension FileProvider {
    public func listAll(_ path: String) async throws -> [Entry] {
        var all: [Entry] = []
        for try await batch in list(path) {
            all.append(contentsOf: batch)
        }
        return all
    }
}

public actor VFSRouter {
    private var providers: [String: any FileProvider] = [:]

    public init() {}

    public func register(_ provider: any FileProvider, volume: String) {
        providers[volume] = provider
    }

    public func provider(for path: VFSPath) throws -> any FileProvider {
        guard let p = providers[path.volume] else { throw VFSError.unknownVolume(path.volume) }
        return p
    }
}
