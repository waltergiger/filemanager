#if canImport(AMSMB2)
import AMSMB2
#endif
import DualisKit
import Foundation
import VFSCore

public struct SMBConfig: Sendable {
    public var host: String
    public var port: Int
    /// "user", "DOMAIN\user" or "DOMAIN;user". Empty means guest.
    public var user: String
    public var password: String
    /// Share the volume opens in; it is connected by the probe so a wrong share name shows up at once.
    public var initialShare: String?
    /// Demands SMB3 transport encryption. Without it a server that only offers SMB2 is still accepted, and file
    /// contents then travel signed but readable on the wire.
    public var requireEncryption: Bool
    public var connectTimeout: Duration
    public var requestTimeout: Duration

    public init(host: String, port: Int = 445, user: String, password: String, initialShare: String? = nil,
                requireEncryption: Bool = false, connectTimeout: Duration = .seconds(3), requestTimeout: Duration = .seconds(20)) {
        self.host = host
        self.port = port
        self.user = user
        self.password = password
        self.initialShare = initialShare
        self.requireEncryption = requireEncryption
        self.connectTimeout = connectTimeout
        self.requestTimeout = requestTimeout
    }
}

// Windows has its own SMBProvider (SMBProvider+Windows.swift), built on the system's SMB client.
#if canImport(AMSMB2)
/// One SMB server. Paths are "/share/folder/file": the root lists the server's shares and each share gets its own
/// session on first use, so a single permanent volume can cover a whole NAS.
public actor SMBProvider: ConnectableProvider {
    private let config: SMBConfig
    private var sessions: [String: SMB2Manager] = [:]

    public init(config: SMBConfig) {
        self.config = config
    }

    // MARK: Connection

    public func connect() async throws -> String? {
        await disconnect()
        if let share = config.initialShare, !share.isEmpty {
            _ = try await session(share)
        } else {
            _ = try await shareNames()
        }
        // SMB with NTLM has no server identity to pin, unlike an SSH host key.
        return nil
    }

    public func disconnect() async {
        for manager in sessions.values { try? await manager.disconnectShare(gracefully: false) }
        sessions = [:]
    }

    private func makeManager() throws -> SMB2Manager {
        var components = URLComponents()
        components.scheme = "smb"
        components.host = config.host
        if config.port != 445 { components.port = config.port }
        var domain = ""
        var user = config.user
        if let cut = user.firstIndex(where: { $0 == "\\" || $0 == ";" }) {
            domain = String(user[..<cut])
            user = String(user[user.index(after: cut)...])
        }
        // The password lives only in this in-memory credential; it is never written to the URL or to disk.
        let credential = user.isEmpty ? nil : URLCredential(user: user, password: config.password, persistence: .none)
        guard let url = components.url, let manager = SMB2Manager(url: url, domain: domain, credential: credential) else {
            throw VFSError.offline
        }
        return manager
    }

    private static func seconds(_ d: Duration) -> TimeInterval {
        TimeInterval(d.components.seconds) + TimeInterval(d.components.attoseconds) / 1e18
    }

    private func session(_ share: String) async throws -> SMB2Manager {
        if let existing = sessions[share] { return existing }
        let manager = try makeManager()
        manager.timeout = Self.seconds(config.connectTimeout)
        let encrypted = config.requireEncryption
        do {
            try await Deadline.run(config.connectTimeout) { try await manager.connectShare(name: share, encrypted: encrypted) }
        } catch {
            throw Self.map(error, connecting: true)
        }
        manager.timeout = Self.seconds(config.requestTimeout)
        sessions[share] = manager
        return manager
    }

    private func shareNames() async throws -> [String] {
        let manager = try makeManager()
        manager.timeout = Self.seconds(config.connectTimeout)
        do {
            return try await Deadline.run(config.connectTimeout) {
                let names = try await manager.listShares().map(\.name)
                try? await manager.disconnectShare(gracefully: false)
                return names
            }
        } catch {
            throw Self.map(error, connecting: true)
        }
    }

    /// Every request gets a deadline and its errors are folded into the app's own error set, so a dead link
    /// surfaces as `.offline` or `.timeout` and the volume can turn pale instead of hanging a pane.
    private func request<T: Sendable>(_ share: String, _ work: @escaping @Sendable (SMB2Manager) async throws -> T) async throws -> T {
        let manager = try await session(share)
        do {
            return try await Deadline.run(config.requestTimeout) { try await work(manager) }
        } catch {
            let mapped = Self.map(error, connecting: false)
            // A broken session is dropped so the next probe builds a fresh one instead of reusing a dead socket.
            if mapped == .offline || mapped == .timeout { sessions[share] = nil }
            throw mapped
        }
    }

    static func map(_ error: Error, connecting: Bool) -> VFSError {
        if let e = error as? VFSError { return e }
        guard let posix = error as? POSIXError else { return .io(EIO) }
        let text = posix.localizedDescription.uppercased()
        switch posix.code {
        case .ENOENT: return .notFound
        case .ENOTDIR: return .notDirectory
        case .EEXIST: return .exists
        case .EACCES, .EPERM:
            return connecting ? .authFailed : .permissionDenied
        case .ECONNREFUSED:
            // libsmb2 reports a rejected logon with the same code as a closed port; only the status text tells them apart.
            return text.contains("LOGON") || text.contains("PASSWORD") || text.contains("ACCOUNT") || text.contains("0XC000006D") ? .authFailed : .offline
        case .ETIMEDOUT: return .timeout
        case .ENOTCONN, .ECONNRESET, .ECONNABORTED, .EPIPE, .ENETDOWN, .ENETUNREACH, .ENETRESET, .EHOSTUNREACH, .EHOSTDOWN, .EBADF:
            return .offline
        case .ENOTSUP, .EOPNOTSUPP: return .unsupported
        default:
            return connecting ? .offline : .io(posix.code.rawValue)
        }
    }

    // MARK: Paths

    private struct Location: Sendable {
        var share: String
        /// Path inside the share, without a leading slash; empty for the share's root.
        var inner: String
    }

    private static func locate(_ path: String) -> Location? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard let share = parts.first else { return nil }
        return Location(share: String(share), inner: parts.dropFirst().joined(separator: "/"))
    }

    // MARK: Reading

    private static func entry(_ attributes: [URLResourceKey: Any], name: String? = nil) -> Entry {
        let type = attributes[.fileResourceTypeKey] as? URLFileResourceType
        let isDirectory = type == .directory
        return Entry(
            name: name ?? (attributes[.nameKey] as? String ?? ""),
            kind: isDirectory ? .directory : type == .regular ? .file : .other,
            isLink: type == .symbolicLink,
            size: isDirectory ? 0 : (attributes[.fileSizeKey] as? NSNumber)?.int64Value ?? 0,
            modified: (attributes[.contentModificationDateKey] as? Date)?.timeIntervalSince1970 ?? 0,
            mode: 0)
    }

    public nonisolated func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    continuation.yield(try await self.listNow(path))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func listNow(_ path: String) async throws -> [Entry] {
        guard let at = Self.locate(path) else {
            return try await shareNames().map { Entry(name: $0, kind: .directory, isLink: false, size: 0, modified: 0, mode: 0) }
        }
        return try await request(at.share) { manager in
            try await manager.contentsOfDirectory(atPath: at.inner).map { Self.entry($0) }
        }
    }

    public func stat(_ path: String) async throws -> Entry {
        guard let at = Self.locate(path) else {
            return Entry(name: "", kind: .directory, isLink: false, size: 0, modified: 0, mode: 0)
        }
        if at.inner.isEmpty {
            _ = try await session(at.share)
            return Entry(name: at.share, kind: .directory, isLink: false, size: 0, modified: 0, mode: 0)
        }
        let name = VFSPath(path: path).lastComponent
        return try await request(at.share) { manager in
            Self.entry(try await manager.attributesOfItem(atPath: at.inner), name: name)
        }
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        guard let at = Self.locate(path), !at.inner.isEmpty else { throw VFSError.notFound }
        let range = UInt64(offset)..<(UInt64(offset) + UInt64(length))
        return try await request(at.share) { manager in
            try await manager.contents(atPath: at.inner, range: range, progress: nil)
        }
    }

    // MARK: Writing

    public func mkdir(_ path: String) async throws {
        // Shares are created on the server, not through the file protocol.
        guard let at = Self.locate(path), !at.inner.isEmpty else { throw VFSError.permissionDenied }
        try await request(at.share) { try await $0.createDirectory(atPath: at.inner) }
    }

    public func remove(_ path: String) async throws {
        guard let at = Self.locate(path), !at.inner.isEmpty else { throw VFSError.permissionDenied }
        let entry = try await stat(path)
        try await request(at.share) { manager in
            if entry.isDirectory && !entry.isLink {
                // SMB deletes a folder when its handle closes, and a refusal at that point is not reported back, so a
                // non-empty folder would look deleted while still being there.
                guard try await manager.contentsOfDirectory(atPath: at.inner).isEmpty else { throw VFSError.io(ENOTEMPTY) }
                // Non-recursive on purpose: the Operation Engine walks the tree itself so progress and cancel keep working.
                try await manager.removeDirectory(atPath: at.inner, recursive: false)
            } else {
                try await manager.removeFile(atPath: at.inner)
            }
        }
    }

    public func rename(_ from: String, to: String) async throws {
        guard let a = Self.locate(from), let b = Self.locate(to), !a.inner.isEmpty, !b.inner.isEmpty else { throw VFSError.permissionDenied }
        // Each share is its own tree on the server; the engine falls back to copy + delete on EXDEV.
        guard a.share == b.share else { throw VFSError.io(EXDEV) }
        try await request(a.share) { try await $0.moveItem(atPath: a.inner, toPath: b.inner) }
    }

    public func setModified(_ path: String, to time: Double) async throws {
        guard let at = Self.locate(path), !at.inner.isEmpty else { throw VFSError.permissionDenied }
        let stamp = Date(timeIntervalSince1970: time)
        try await request(at.share) { try await $0.setAttributes(attributes: [.contentModificationDateKey: stamp], ofItemAtPath: at.inner) }
    }

    public func write(_ path: String, offset: Int64, data: Data) async throws {
        guard let at = Self.locate(path), !at.inner.isEmpty else { throw VFSError.permissionDenied }
        try await request(at.share) { manager in
            if offset == 0 {
                // The library refuses to replace an existing file, while offset 0 means "start this file over".
                try? await manager.removeFile(atPath: at.inner)
                try await manager.write(data: data, toPath: at.inner, progress: nil)
            } else {
                try await manager.append(data: data, toPath: at.inner, offset: offset, progress: nil)
            }
        }
    }
}
#endif
