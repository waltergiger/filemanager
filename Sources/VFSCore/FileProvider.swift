import DualisKit
import Foundation

public enum VFSError: Error, Equatable, Sendable {
    case notFound
    case notDirectory
    case permissionDenied
    case exists
    case unsupported
    case unknownVolume(String)
    case io(Int32)

    public var message: String {
        switch self {
        case .notFound: return "Folder not found"
        case .notDirectory: return "Not a folder"
        case .permissionDenied: return "Permission denied"
        case .exists: return "Already exists"
        case .unsupported: return "Not supported on this volume"
        case .unknownVolume(let v): return "Unknown volume \(v)"
        case .io(let code): return "I/O error \(code)"
        }
    }
}

public protocol FileProvider: Sendable {
    /// Batched so the first screen can paint while a large or slow directory is still arriving.
    func list(_ path: String) -> AsyncThrowingStream<[Entry], Error>
    func stat(_ path: String) async throws -> Entry

    func mkdir(_ path: String) async throws
    /// Removes one file, link or empty folder. Recursion is the caller's job so progress and cancellation stay in one place.
    func remove(_ path: String) async throws
    func trash(_ path: String) async throws
    /// Same-volume rename. Throws `.io(EXDEV)` when source and target are on different devices.
    func rename(_ from: String, to: String) async throws

    /// Positional and stateless, so a slow consumer applies back-pressure and an interrupted transfer can resume at an offset.
    func read(_ path: String, offset: Int64, length: Int) async throws -> Data
    func write(_ path: String, offset: Int64, data: Data) async throws

    /// Fast path for a copy inside one provider (clone, server-side copy). Returns false when the provider has none.
    func copyNative(_ from: String, to: String, onBytes: @escaping @Sendable (Int64) -> Void, isCancelled: @escaping @Sendable () -> Bool) async throws -> Bool
}

extension FileProvider {
    public func mkdir(_ path: String) async throws { throw VFSError.unsupported }
    public func remove(_ path: String) async throws { throw VFSError.unsupported }
    public func trash(_ path: String) async throws { throw VFSError.unsupported }
    public func rename(_ from: String, to: String) async throws { throw VFSError.unsupported }
    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data { throw VFSError.unsupported }
    public func write(_ path: String, offset: Int64, data: Data) async throws { throw VFSError.unsupported }
    public func copyNative(_ from: String, to: String, onBytes: @escaping @Sendable (Int64) -> Void, isCancelled: @escaping @Sendable () -> Bool) async throws -> Bool { false }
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
