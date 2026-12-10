import Citadel
import Crypto
import DualisKit
import Foundation
import NIOCore
import NIOSSH
import VFSCore

public struct SFTPConfig: Sendable {
    public enum Auth: Sendable {
        case password(String)
        case keyFile(path: String, passphrase: String?)
    }

    public var host: String
    public var port: Int
    public var user: String
    public var auth: Auth
    public var pinnedFingerprint: String?
    public var connectTimeoutSeconds: Int64
    public var requestTimeout: Duration

    public init(host: String, port: Int = 22, user: String, auth: Auth, pinnedFingerprint: String? = nil,
                connectTimeoutSeconds: Int64 = 3, requestTimeout: Duration = .seconds(20)) {
        self.host = host
        self.port = port
        self.user = user
        self.auth = auth
        self.pinnedFingerprint = pinnedFingerprint
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.requestTimeout = requestTimeout
    }
}

/// Trust on first use: the first key seen is reported back to be pinned; afterwards only that key is accepted,
/// so a server that suddenly presents another identity is refused instead of silently trusted.
private final class HostKeyPin: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let pinned: String?
    private let lock = NSLock()
    private var _seen: String?
    private var _mismatch = false

    init(pinned: String?) { self.pinned = pinned }

    var seen: String? { lock.lock(); defer { lock.unlock() }; return _seen }
    var mismatch: Bool { lock.lock(); defer { lock.unlock() }; return _mismatch }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let parts = String(openSSHPublicKey: hostKey).split(separator: " ")
        let blob = parts.count > 1 ? Data(base64Encoded: String(parts[1])) ?? Data() : Data()
        let fingerprint = "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        lock.lock()
        _seen = fingerprint
        _mismatch = pinned != nil && pinned != fingerprint
        let bad = _mismatch
        lock.unlock()
        if bad {
            validationCompletePromise.fail(VFSError.hostKeyChanged)
        } else {
            validationCompletePromise.succeed(())
        }
    }
}

public actor SFTPProvider: ConnectableProvider {
    private let config: SFTPConfig
    private var client: SSHClient?
    private var sftp: SFTPClient?
    private var readHandle: (path: String, file: SFTPFile)?
    private var writeHandle: (path: String, file: SFTPFile)?

    public init(config: SFTPConfig) {
        self.config = config
    }

    // MARK: Connection

    public func connect() async throws -> String? {
        let pin = HostKeyPin(pinned: config.pinnedFingerprint)
        do {
            let client = try await SSHClient.connect(
                host: config.host, port: config.port, authenticationMethod: try authentication(),
                hostKeyValidator: .custom(pin), reconnect: .never, connectTimeout: .seconds(config.connectTimeoutSeconds))
            self.client = client
            self.sftp = try await client.openSFTP()
            return pin.seen
        } catch let error as VFSError {
            throw error
        } catch {
            if pin.mismatch { throw VFSError.hostKeyChanged }
            // Once the host key was accepted, a failure before the session opens is the server rejecting the credentials.
            let text = String(describing: error).lowercased()
            if pin.seen != nil, text.contains("auth") || text.contains("permission") { throw VFSError.authFailed }
            throw VFSError.offline
        }
    }

    public func disconnect() async {
        try? await readHandle?.file.close()
        try? await writeHandle?.file.close()
        readHandle = nil
        writeHandle = nil
        try? await sftp?.close()
        try? await client?.close()
        sftp = nil
        client = nil
    }

    private func authentication() throws -> SSHAuthenticationMethod {
        switch config.auth {
        case .password(let password):
            return .passwordBased(username: config.user, password: password)
        case .keyFile(let path, let passphrase):
            guard let text = try? String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8) else { throw VFSError.authFailed }
            let key = passphrase.flatMap { $0.isEmpty ? nil : Data($0.utf8) }
            if let ed = try? Curve25519.Signing.PrivateKey(sshEd25519: text, decryptionKey: key) {
                return .ed25519(username: config.user, privateKey: ed)
            }
            if let rsa = try? Insecure.RSA.PrivateKey(sshRsa: text, decryptionKey: key) {
                return .rsa(username: config.user, privateKey: rsa)
            }
            throw VFSError.authFailed
        }
    }

    private func session() throws -> SFTPClient {
        guard let sftp, sftp.isActive else { throw VFSError.offline }
        return sftp
    }

    /// Every request gets a deadline and its errors are folded into the app's own error set, so a dead link
    /// surfaces as `.offline` or `.timeout` and the volume can turn pale instead of hanging a pane.
    private func request<T: Sendable>(_ work: @escaping @Sendable (SFTPClient) async throws -> T) async throws -> T {
        let sftp = try session()
        do {
            return try await Deadline.run(config.requestTimeout) { try await work(sftp) }
        } catch {
            throw Self.map(error)
        }
    }

    static func map(_ error: Error) -> VFSError {
        if let e = error as? VFSError { return e }
        if let status = error as? SFTPMessage.Status { return map(status.errorCode) }
        if let e = error as? SFTPError {
            switch e {
            case .errorStatus(let status): return map(status.errorCode)
            case .connectionClosed, .noResponseTarget, .missingResponse: return .offline
            default: return .io(EIO)
            }
        }
        if error is ChannelError || error is NIOSSHError { return .offline }
        return .io(EIO)
    }

    private static func map(_ code: SFTPStatusCode) -> VFSError {
        switch code {
        case .noSuchFile: return .notFound
        case .permissionDenied: return .permissionDenied
        case .noConnection, .connectionLost: return .offline
        case .unsupportedOperation: return .unsupported
        default: return .io(EIO)
        }
    }

    private func closeHandles() async {
        try? await readHandle?.file.close()
        try? await writeHandle?.file.close()
        readHandle = nil
        writeHandle = nil
    }

    // MARK: Reading

    private static func entry(name: String, attributes: SFTPFileAttributes, longname: String = "") -> Entry {
        let mode = attributes.permissions ?? 0
        var type = mode & 0o170000
        if attributes.permissions == nil, let first = longname.first {
            type = first == "d" ? 0o040000 : first == "l" ? 0o120000 : 0o100000
        }
        return Entry(
            name: name,
            kind: type == 0o040000 ? .directory : type == 0o100000 ? .file : .other,
            isLink: type == 0o120000,
            size: Int64(clamping: attributes.size ?? 0),
            modified: attributes.accessModificationTime?.modificationTime.timeIntervalSince1970 ?? 0,
            mode: UInt16(mode & 0o7777))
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
        await closeHandles()
        let names = try await request { try await $0.listDirectory(atPath: path) }
        var out: [Entry] = []
        for component in names.flatMap(\.components) where component.filename != "." && component.filename != ".." {
            var e = Self.entry(name: component.filename, attributes: component.attributes, longname: component.longname)
            if e.isLink {
                // Follow the link once so a linked folder navigates like a folder.
                let target = (path == "/" ? "" : path) + "/" + e.name
                if let attrs = try? await request({ try await $0.getAttributes(at: target) }) {
                    let resolved = Self.entry(name: e.name, attributes: attrs)
                    e.kind = resolved.kind
                    if resolved.kind == .file { e.size = resolved.size }
                }
            }
            out.append(e)
        }
        return out
    }

    public func stat(_ path: String) async throws -> Entry {
        await closeHandles()
        let p = VFSPath(path: path)
        let attrs = try await request { try await $0.getAttributes(at: p.path) }
        var e = Self.entry(name: p.lastComponent, attributes: attrs)
        if !p.isRoot {
            // stat follows links. Comparing resolved paths tells whether the last component itself is a link, which
            // matters because recursive copy and delete must never descend through one.
            let parent = p.parent.path
            if let realParent = try? await request({ try await $0.getRealPath(atPath: parent) }),
               let real = try? await request({ try await $0.getRealPath(atPath: p.path) }) {
                e.isLink = real != (realParent == "/" ? "" : realParent) + "/" + p.lastComponent
            }
        }
        return e
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        if readHandle?.path != path {
            try? await readHandle?.file.close()
            readHandle = nil
            let file = try await request { try await $0.openFile(filePath: path, flags: .read) }
            readHandle = (path, file)
        }
        guard let file = readHandle?.file else { throw VFSError.offline }
        var out = Data()
        out.reserveCapacity(length)
        // Servers answer with at most their own packet size, so keep asking until the chunk is full or the file ends.
        while out.count < length {
            let at = UInt64(offset) + UInt64(out.count)
            let want = UInt32(min(length - out.count, 1 << 18))
            let buffer = try await request { _ in try await file.read(from: at, length: want) }
            if buffer.readableBytes == 0 { break }
            out.append(contentsOf: buffer.readableBytesView)
        }
        return out
    }

    // MARK: Writing

    public func mkdir(_ path: String) async throws {
        await closeHandles()
        if (try? await request({ try await $0.getAttributes(at: path) })) != nil { throw VFSError.exists }
        try await request { try await $0.createDirectory(atPath: path) }
    }

    public func remove(_ path: String) async throws {
        let entry = try await stat(path)
        if entry.isDirectory && !entry.isLink {
            try await request { try await $0.rmdir(at: path) }
        } else {
            try await request { try await $0.remove(at: path) }
        }
    }

    public func rename(_ from: String, to: String) async throws {
        await closeHandles()
        try await request { try await $0.rename(at: from, to: to) }
    }

    public func setModified(_ path: String, to time: Double) async throws {
        await closeHandles()
        let stamp = Date(timeIntervalSince1970: time)
        try await request {
            try await $0.setAttributes(at: path, to: SFTPFileAttributes(accessModificationTime: .init(accessTime: stamp, modificationTime: stamp)))
        }
    }

    public func write(_ path: String, offset: Int64, data: Data) async throws {
        if writeHandle?.path != path || offset == 0 {
            try? await writeHandle?.file.close()
            writeHandle = nil
            let flags: SFTPOpenFileFlags = offset == 0 ? [.write, .create, .truncate] : [.write, .create]
            let file = try await request { try await $0.openFile(filePath: path, flags: flags) }
            writeHandle = (path, file)
        }
        guard let file = writeHandle?.file else { throw VFSError.offline }
        var sent = 0
        while sent < data.count {
            // A Data slice keeps its parent's indices, so offsets must start at startIndex, not 0.
            let from = data.startIndex + sent
            let slice = data.subdata(in: from..<min(from + 32 * 1024, data.endIndex))
            let at = UInt64(offset) + UInt64(sent)
            try await request { _ in try await file.write(ByteBuffer(bytes: slice), at: at) }
            sent += slice.count
        }
    }
}
