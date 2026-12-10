import DualisKit
import Foundation
import Network

public enum VFSError: Error, Equatable, Sendable {
    case notFound
    case notDirectory
    case permissionDenied
    case exists
    case unsupported
    case offline
    case timeout
    case authFailed
    case hostKeyChanged
    /// The connection could not be encrypted, or the server's certificate is not trusted.
    case untrusted
    case unknownVolume(String)
    case io(Int32)

    public var message: String {
        switch self {
        case .notFound: return "Folder not found"
        case .notDirectory: return "Not a folder"
        case .permissionDenied: return "Permission denied"
        case .exists: return "Already exists"
        case .unsupported: return "Not supported on this volume"
        case .offline: return "Volume is offline"
        case .timeout: return "No answer from the server"
        case .authFailed: return "Sign-in was rejected"
        case .hostKeyChanged: return "The server's identity changed"
        case .untrusted: return "No trusted encrypted connection to this server"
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
    /// Called once after the last `write` of a file. Protocols that can only upload a whole file (WebDAV PUT) collect the
    /// chunks locally and send them here; `commit: false` means the transfer failed and anything collected is dropped.
    func finishWrite(_ path: String, commit: Bool) async throws

    /// Sets the modification time (seconds since 1970). Copies call it so the copy carries the original's time and a
    /// later directory comparison sees the two as equal. Optional: protocols without it throw `.unsupported`.
    func setModified(_ path: String, to time: Double) async throws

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
    public func finishWrite(_ path: String, commit: Bool) async throws {}
    public func setModified(_ path: String, to time: Double) async throws { throw VFSError.unsupported }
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

/// A provider that owns a network session. Local providers have nothing to connect.
public protocol ConnectableProvider: FileProvider {
    /// Returns the fingerprint of the server identity that was accepted, when the protocol has one.
    func connect() async throws -> String?
    func disconnect() async
    /// Extra time a probe may take once the server has answered. Some servers delay the reply to a wrong password by
    /// seconds; cutting that off would look like "unreachable" and the retry timer would then repeat the bad sign-in.
    nonisolated var signInAllowance: Duration { get }
}

extension ConnectableProvider {
    public nonisolated var signInAllowance: Duration { .zero }
}

public enum Reachability {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    /// True when a TCP connection to the port opens within the limit. Says nothing about who answers.
    public static func tcp(host: String, port: Int, within limit: Duration) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let flag = Flag()
        let queue = DispatchQueue(label: "dualis.reach")
        return await withCheckedContinuation { continuation in
            @Sendable func finish(_ ok: Bool) {
                guard flag.first() else { return }
                connection.cancel()
                continuation.resume(returning: ok)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled, .waiting: finish(false)
                default: break
                }
            }
            connection.start(queue: queue)
            let ms = Int(limit.components.seconds * 1000 + limit.components.attoseconds / 1_000_000_000_000_000)
            queue.asyncAfter(deadline: .now() + .milliseconds(ms)) { finish(false) }
        }
    }
}

public enum Deadline {
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?

        init(_ c: CheckedContinuation<T, Error>) { continuation = c }

        func finish(_ result: Result<T, Error>) {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(with: result)
        }
    }

    /// Returns when the work finishes or the time is up, whichever is first. The loser is cancelled but never awaited:
    /// a network call that ignores cancellation must not be able to hold the caller, which is what keeps the UI responsive.
    public static func run<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once(continuation)
            let worker = Task {
                do { once.finish(.success(try await work())) } catch { once.finish(.failure(error)) }
            }
            Task {
                try? await Task.sleep(for: limit)
                once.finish(.failure(VFSError.timeout))
                worker.cancel()
            }
        }
    }
}
