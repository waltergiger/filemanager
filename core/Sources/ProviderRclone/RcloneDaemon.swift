import Foundation
import VFSCore
#if os(Windows)
import WinSDK
#endif

/// Where an rclone remote-control server listens and how to sign in to it.
public struct RcloneEndpoint: Sendable {
    public var url: URL
    public var user: String
    public var password: String

    public init(url: URL, user: String, password: String) {
        self.url = url
        self.user = user
        self.password = password
    }
}

/// Runs one private `rclone rcd` for the whole app and hands out its endpoint. Started on first use, stopped with the app.
public actor RcloneDaemon {
    public static let shared = RcloneDaemon()

    private var process: Process?
    private var endpoint: RcloneEndpoint?

    private static let lock = NSLock()
    nonisolated(unsafe) private static var child: Process?

    /// Synchronous, for app exit: a daemon left behind would keep serving the cloud accounts with nobody watching.
    public static func terminateNow() {
        lock.lock()
        child?.terminate()
        child = nil
        lock.unlock()
    }

    #if os(Windows)
    public static func findBinary() -> String? {
        let candidates = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ";").map { String($0) + "\\rclone.exe" }
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    private static func freePort() -> Int? {
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { return nil }
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s != INVALID_SOCKET else { return nil }
        defer { closesocket(s) }
        var addr = sockaddr_in()
        addr.sin_family = ADDRESS_FAMILY(AF_INET)
        addr.sin_addr.S_un.S_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, length) == 0 && getsockname(s, $0, &length) == 0 }
        }
        return bound ? Int(UInt16(bigEndian: addr.sin_port)) : nil
    }
    #else
    public static func findBinary() -> String? {
        let candidates = ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone", "/usr/bin/rclone"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { $0 + "/rclone" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func freePort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        return bound ? Int(UInt16(bigEndian: addr.sin_port)) : nil
    }
    #endif

    public func ensureRunning() async throws -> RcloneEndpoint {
        if let endpoint, process?.isRunning == true { return endpoint }
        guard let binary = Self.findBinary(), let port = Self.freePort() else { throw VFSError.unsupported }

        // The control API can read and delete everything in every configured cloud account. It therefore listens on
        // loopback only and demands a password that is random per launch and exists only in this process and the
        // child's environment (not on its command line, where other users could read it with `ps`).
        let password = (0..<4).map { _ in String(UInt64.random(in: 0...UInt64.max), radix: 36) }.joined()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["rcd", "--rc-addr", "127.0.0.1:\(port)", "--rc-serve"]
        var env = ProcessInfo.processInfo.environment
        env["RCLONE_RC_USER"] = "dualis"
        env["RCLONE_RC_PASS"] = password
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw VFSError.unsupported }
        process = p
        Self.lock.withLock { Self.child = p }

        let made = RcloneEndpoint(url: URL(string: "http://127.0.0.1:\(port)")!, user: "dualis", password: password)
        for _ in 0..<40 {
            if await Reachability.tcp(host: "127.0.0.1", port: port, within: .milliseconds(200)) {
                endpoint = made
                return made
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        p.terminate()
        throw VFSError.offline
    }

    public func stop() {
        process?.terminate()
        process = nil
        endpoint = nil
    }
}
