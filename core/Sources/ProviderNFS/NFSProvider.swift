import CNFS
import DualisKit
import Foundation
import VFSCore

#if os(Windows)
// Microsoft's C library has no such error number; this is the Windows Sockets one for the same condition.
private let EHOSTDOWN: Int32 = 10064
#endif

public struct NFSConfig: Sendable {
    public var host: String
    /// 2049 means "the standard setup": for NFSv3 the server's portmapper is asked where its services listen.
    /// Any other port is used directly for both the NFS and the mount service.
    public var port: Int
    /// Port of the mount service when it differs from `port` (NFSv3 servers on fixed, non-standard ports).
    public var mountPort: Int?
    /// The exported folder on the server, e.g. "/volume1/data". It becomes the root of the volume.
    public var export: String
    public var version: Int
    /// The user and group numbers sent to the server; nil sends the ones this Mac's user has.
    public var uid: Int?
    public var gid: Int?
    public var connectTimeout: Duration
    public var requestTimeout: Duration

    public init(host: String, port: Int = 2049, export: String, version: Int = 3, uid: Int? = nil, gid: Int? = nil,
                connectTimeout: Duration = .seconds(3), requestTimeout: Duration = .seconds(20)) {
        self.host = host
        self.port = port
        self.export = export
        self.version = version
        self.uid = uid
        self.gid = gid
        self.connectTimeout = connectTimeout
        self.requestTimeout = requestTimeout
    }

    /// "1026", "1026:100" or empty.
    public static func ids(_ text: String) -> (uid: Int?, gid: Int?) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        return (parts.first ?? nil, parts.count > 1 ? parts[1] : nil)
    }
}

/// NFS v3/v4 in userspace through libnfs, so a dead server costs a timeout on a background queue instead of the
/// frozen process a kernel NFS mount gives.
///
/// Security: classic NFS has no sign-in and no encryption. The server decides by client address and believes the
/// user number sent to it, so this provider belongs on trusted networks only; the connect sheet says so.
public final class NFSProvider: ConnectableProvider, @unchecked Sendable {
    private let config: NFSConfig
    /// libnfs contexts are not thread-safe; every call goes through this queue.
    private let queue = DispatchQueue(label: "dualis.nfs")
    private var handle: OpaquePointer?

    public init(config: NFSConfig) {
        self.config = config
    }

    deinit {
        if let handle { dualis_nfs_close(handle) }
    }

    private static func ms(_ d: Duration) -> Int32 {
        Int32(clamping: d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    // MARK: Connection

    public func connect() async throws -> String? {
        let config = config
        // A closed port is noticed at once this way; libnfs itself would wait for its whole timeout.
        let probePort = config.port == 2049 && config.version == 3 ? 111 : config.port
        guard await Reachability.tcp(host: config.host, port: probePort, within: config.connectTimeout) else { throw VFSError.offline }
        try await onQueue { [self] in
            if let handle { dualis_nfs_close(handle) }
            handle = nil
            var out: OpaquePointer?
            var message = [CChar](repeating: 0, count: 256)
            let direct = Int32(config.port == 2049 ? 0 : config.port)
            let mount = Int32(config.mountPort ?? Int(direct))
            let rc = config.host.withCString { host in
                config.export.withCString { export in
                    var options = dualis_nfs_options(server: host, export_path: export, version: Int32(config.version), nfs_port: direct,
                                                     mount_port: mount, uid: Int32(config.uid ?? -1), gid: Int32(config.gid ?? -1),
                                                     timeout_ms: Self.ms(config.connectTimeout))
                    return dualis_nfs_open(&options, &out, &message, message.count)
                }
            }
            guard rc == 0, let out else { throw Self.map(rc, String(cString: message), connecting: true) }
            dualis_nfs_set_timeout(out, Self.ms(config.requestTimeout))
            handle = out
        }
        // NFS has no server identity to pin.
        return nil
    }

    public func disconnect() async {
        _ = try? await onQueue { [self] in
            if let handle { dualis_nfs_close(handle) }
            handle = nil
        }
    }

    static func map(_ code: Int32, _ text: String, connecting: Bool) -> VFSError {
        let lower = text.lowercased()
        switch -code {
        case ENOENT: return connecting ? .notFound : .notFound
        case ENOTDIR: return .notDirectory
        case EACCES, EPERM: return .permissionDenied
        case EEXIST: return .exists
        case ENOTEMPTY: return .io(ENOTEMPTY)
        case ETIMEDOUT: return .timeout
        case ECONNREFUSED, ECONNRESET, ENOTCONN, EPIPE, ENETUNREACH, EHOSTUNREACH, ENETDOWN, EHOSTDOWN, EBADF: return .offline
        case ENOTSUP, EOPNOTSUPP: return .unsupported
        default:
            // libnfs reports a lost or silent server as a generic failure; only its text tells that apart from a real I/O error.
            if lower.contains("timed out") || lower.contains("timeout") { return .timeout }
            if connecting || lower.contains("socket") || lower.contains("connection") || lower.contains("reconnect") { return .offline }
            return .io(-code > 0 ? -code : EIO)
        }
    }

    /// Runs one libnfs call. A connection that turns out to be dead is dropped, so the next probe starts clean.
    private func request<T: Sendable>(_ work: @escaping @Sendable (OpaquePointer) throws -> T) async throws -> T {
        try await onQueue { [self] in
            guard let handle else { throw VFSError.offline }
            do {
                return try work(handle)
            } catch let error as VFSError {
                if error == .offline || error == .timeout {
                    dualis_nfs_close(handle)
                    self.handle = nil
                }
                throw error
            }
        }
    }

    private static func check(_ rc: Int32, _ handle: OpaquePointer) throws {
        if rc < 0 { throw map(rc, String(cString: dualis_nfs_error(handle)), connecting: false) }
    }

    // MARK: Reading

    private final class Collector {
        var entries: [Entry] = []
    }

    private static func entry(_ name: String, _ st: dualis_nfs_stat) -> Entry {
        Entry(name: name, kind: st.kind == 1 ? .directory : st.kind == 0 ? .file : .other, isLink: st.is_link != 0,
              size: st.kind == 1 ? 0 : Int64(clamping: st.size), modified: st.modified, mode: UInt16(truncatingIfNeeded: st.mode))
    }

    public func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let entries = try await self.request { handle -> [Entry] in
                        let collector = Collector()
                        let rc = dualis_nfs_list(handle, path, { context, name, st in
                            guard let context, let name, let st else { return }
                            Unmanaged<Collector>.fromOpaque(context).takeUnretainedValue().entries.append(NFSProvider.entry(String(cString: name), st.pointee))
                        }, Unmanaged.passUnretained(collector).toOpaque())
                        try Self.check(rc, handle)
                        return collector.entries
                    }
                    continuation.yield(entries)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func stat(_ path: String) async throws -> Entry {
        let name = VFSPath(path: path).lastComponent
        return try await request { handle in
            var st = dualis_nfs_stat()
            try Self.check(dualis_nfs_stat_path(handle, path, &st), handle)
            return Self.entry(name == "/" ? "" : name, st)
        }
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        try await request { handle in
            var data = Data(count: length)
            let n = data.withUnsafeMutableBytes { dualis_nfs_read(handle, path, UInt64(offset), $0.baseAddress, length) }
            try Self.check(n, handle)
            data.count = Int(n)
            return data
        }
    }

    // MARK: Writing

    public func write(_ path: String, offset: Int64, data: Data) async throws {
        try await request { handle in
            let n = data.withUnsafeBytes { dualis_nfs_write(handle, path, UInt64(offset), $0.baseAddress, data.count) }
            try Self.check(n, handle)
            if Int(n) != data.count { throw VFSError.io(EIO) }
        }
    }

    public func mkdir(_ path: String) async throws {
        try await request { try Self.check(dualis_nfs_mkdir($0, path), $0) }
    }

    public func remove(_ path: String) async throws {
        try await request { handle in
            var st = dualis_nfs_stat()
            try Self.check(dualis_nfs_stat_path(handle, path, &st), handle)
            // A link to a folder is removed as the link it is, never by emptying what it points to.
            let rc = st.kind == 1 && st.is_link == 0 ? dualis_nfs_rmdir(handle, path) : dualis_nfs_unlink(handle, path)
            try Self.check(rc, handle)
        }
    }

    public func rename(_ from: String, to: String) async throws {
        try await request { try Self.check(dualis_nfs_rename($0, from, to), $0) }
    }

    public func setModified(_ path: String, to time: Double) async throws {
        try await request { try Self.check(dualis_nfs_set_modified($0, path, time), $0) }
    }
}
