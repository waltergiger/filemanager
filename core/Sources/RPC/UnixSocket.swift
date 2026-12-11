import Foundation

public enum UnixSocketError: Error, Equatable {
    case pathTooLong
    case inUse
    case system(Int32)
}

#if os(Windows)
// Not ported: on Windows the front end starts the core as a child and talks over its standard input and output
// (docs/context/WINDOWS.md). Until a per-user named pipe exists nothing listens, and nothing can connect.
public enum UnixSocket {
    public static func connect(_ path: String) throws -> Int32 { throw UnixSocketError.system(ENOSYS) }
}

public final class UnixSocketServer: @unchecked Sendable {
    public let path: String

    public init(path: String, accept: @escaping @Sendable (Int32) -> Void) {
        self.path = path
    }

    public func start() throws { throw UnixSocketError.system(ENOSYS) }
    public func stop() {}
}
#else
public enum UnixSocket {
    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw UnixSocketError.pathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = try address(path)
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    static func make() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw UnixSocketError.system(errno) }
        // A peer that went away must surface as a write error, not as a signal that kills the process.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    /// Connects to a listening socket and returns the descriptor.
    public static func connect(_ path: String) throws -> Int32 {
        let fd = try make()
        let result = try withAddress(path) { Darwin.connect(fd, $0, $1) }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw UnixSocketError.system(code)
        }
        return fd
    }
}

/// Listens on a Unix socket that only the owning user can reach.
public final class UnixSocketServer: @unchecked Sendable {
    public let path: String
    private let accept: @Sendable (Int32) -> Void
    private var listener: Int32 = -1
    private let lock = NSLock()

    /// `accept` receives each connected descriptor and owns it from then on.
    public init(path: String, accept: @escaping @Sendable (Int32) -> Void) {
        self.path = path
        self.accept = accept
    }

    public func start() throws {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: path) {
            // A socket file survives a crash. It is only replaced when nobody answers on it.
            if let probe = try? UnixSocket.connect(path) {
                close(probe)
                throw UnixSocketError.inUse
            }
            unlink(path)
        }
        let fd = try UnixSocket.make()
        let bound = try UnixSocket.withAddress(path) { bind(fd, $0, $1) }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw UnixSocketError.system(code)
        }
        // Access control, first layer: the socket file is readable and writable by the owner only.
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            throw UnixSocketError.system(code)
        }
        lock.withLock { listener = fd }
        let thread = Thread { [self] in acceptLoop(fd) }
        thread.name = "dualis.rpc.accept"
        thread.start()
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = Darwin.accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            // Access control, second layer: the kernel tells us who connected. Anyone but the user this process runs
            // as is turned away, whatever the file permissions say (they can be changed, or the folder shared).
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
                close(client)
                continue
            }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            accept(client)
        }
    }

    public func stop() {
        let fd = lock.withLock { () -> Int32 in defer { listener = -1 }; return listener }
        guard fd >= 0 else { return }
        close(fd)
        unlink(path)
    }
}
#endif
