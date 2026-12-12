#if os(Windows)
import DualisKit
import Foundation
import ProviderLocal
import VFSCore
import WinSDK

/// One SMB server, reached through Windows' own SMB client instead of a client library inside Dualis. The provider
/// signs in to the server with the volume's user and password and then works on `\\server\share\…` like on a folder
/// of this PC. Paths are "/share/folder/file" as on the Mac; the root lists the server's shares.
///
/// What follows from using the system's client: the sign-in belongs to the Windows session, not to Dualis alone
/// (other programs reach the server with it until Dualis disconnects), Windows keeps one sign-in per server (a second
/// user for the same server is refused), and the port is always 445.
public actor SMBProvider: ConnectableProvider {
    private let config: SMBConfig
    private let local = LocalProvider()
    private var signedIn = false

    public init(config: SMBConfig) {
        self.config = config
    }

    // MARK: Connection

    /// A wrong password is answered slowly by Windows, after it has tried the server's sign-in methods in turn.
    public nonisolated var signInAllowance: Duration { .seconds(10) }

    /// The server's interprocess share: a session opened on it covers every share of the server.
    private nonisolated var door: String { "\\\\" + config.host + "\\IPC$" }

    public func connect() async throws -> String? {
        // Windows neither lets a program demand encryption for one connection nor says afterwards whether it was used.
        // A volume that requires it is refused rather than opened with a promise nobody can check.
        guard !config.requireEncryption else { throw VFSError.untrusted }
        guard config.port == 445 else { throw VFSError.unsupported }
        guard await Reachability.tcp(host: config.host, port: 445, within: config.connectTimeout) else { throw VFSError.offline }
        // Without a user the server sees the person signed in to Windows.
        if !config.user.isEmpty, !signedIn {
            let door = door, user = config.user.replacingOccurrences(of: ";", with: "\\"), password = config.password
            let code = try await Deadline.run(config.connectTimeout + signInAllowance) { Self.signIn(door, user: user, password: password) }
            guard code == 0 else { throw Self.map(code) }
            signedIn = true
        }
        do {
            if let share = config.initialShare, !share.isEmpty {
                _ = try await run { try await $0.stat(self.native("/" + share)) }
            } else {
                _ = try await run { try await $0.listAll(self.native("/")) }
            }
        } catch VFSError.permissionDenied {
            throw VFSError.authFailed
        }
        return nil
    }

    public func disconnect() async {
        guard signedIn else { return }
        signedIn = false
        let door = door
        // Not forced: a file another program still holds open on the server keeps the session alive.
        _ = door.withCString(encodedAs: UTF16.self) { WNetCancelConnection2W($0, 0, false) }
    }

    private static func signIn(_ door: String, user: String, password: String) -> DWORD {
        var resource = NETRESOURCEW()
        resource.dwType = DWORD(RESOURCETYPE_ANY)
        return door.withCString(encodedAs: UTF16.self) { name in
            resource.lpRemoteName = UnsafeMutablePointer(mutating: name)
            return user.withCString(encodedAs: UTF16.self) { user in
                // The password goes to Windows in memory only; CONNECT_TEMPORARY keeps Windows from remembering the
                // connection past this session. The copy that lasts is the one in the Credential Manager.
                password.withCString(encodedAs: UTF16.self) { WNetAddConnection2W(&resource, $0, user, DWORD(CONNECT_TEMPORARY)) }
            }
        }
    }

    static func map(_ code: DWORD) -> VFSError {
        switch Int32(code) {
        case ERROR_LOGON_FAILURE, ERROR_ACCESS_DENIED, ERROR_INVALID_PASSWORD, ERROR_BAD_USERNAME, ERROR_ACCOUNT_DISABLED,
             ERROR_ACCOUNT_LOCKED_OUT, ERROR_PASSWORD_EXPIRED, ERROR_ACCOUNT_RESTRICTION, ERROR_LOGON_TYPE_NOT_GRANTED,
             ERROR_PASSWORD_MUST_CHANGE, ERROR_NO_SUCH_USER:
            return .authFailed
        // Windows already holds a sign-in to this server under another user and will not add a second one.
        case ERROR_SESSION_CREDENTIAL_CONFLICT: return .authFailed
        case ERROR_BAD_NET_NAME: return .notFound
        case ERROR_SEM_TIMEOUT, WAIT_TIMEOUT: return .timeout
        default: return .offline
        }
    }

    // MARK: Paths

    /// "/share/folder" → the local provider's name for `\\server\share\folder`; "/" → the server itself.
    private nonisolated func native(_ path: String) -> String {
        "/\\\\" + ([config.host] + path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)).joined(separator: "/")
    }

    /// True for the server itself and for a share: those are made and removed on the server, not through the file protocol.
    private static func isShareLevel(_ path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: true).count < 2
    }

    private static func share(_ path: String) -> Substring? {
        path.split(separator: "/", omittingEmptySubsequences: true).first
    }

    /// Every request gets a deadline: Windows itself waits most of a minute for a server that went away, and a pane
    /// must turn pale long before that.
    private func run<T: Sendable>(_ work: @escaping @Sendable (LocalProvider) async throws -> T) async throws -> T {
        let local = local
        do {
            return try await Deadline.run(config.requestTimeout) { try await work(local) }
        } catch {
            throw await translate(error)
        }
    }

    /// A share on a server that is gone reports "path not found" like a folder that was deleted; whether the server
    /// still answers on its port tells the two apart.
    private nonisolated func translate(_ error: Error) async -> Error {
        switch error as? VFSError {
        case .exists?, .permissionDenied?, .notDirectory?, .unsupported?, .authFailed?: return error
        default:
            return await Reachability.tcp(host: config.host, port: 445, within: .seconds(1)) ? error : VFSError.offline
        }
    }

    // MARK: Reading

    public nonisolated func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> {
        let batches = local.list(native(path))
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await batch in batches { continuation.yield(batch) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: await self.translate(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func stat(_ path: String) async throws -> Entry {
        guard let share = Self.share(path) else { return Entry(name: "", kind: .directory, isLink: false, size: 0, modified: 0, mode: 0) }
        let target = native(path)
        var entry = try await run { try await $0.stat(target) }
        if Self.isShareLevel(path) { entry.name = String(share) }
        return entry
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        guard !Self.isShareLevel(path) else { throw VFSError.notFound }
        let target = native(path)
        return try await run { try await $0.read(target, offset: offset, length: length) }
    }

    // MARK: Writing

    public func mkdir(_ path: String) async throws {
        guard !Self.isShareLevel(path) else { throw VFSError.permissionDenied }
        let target = native(path)
        try await run { try await $0.mkdir(target) }
    }

    public func remove(_ path: String) async throws {
        guard !Self.isShareLevel(path) else { throw VFSError.permissionDenied }
        let target = native(path)
        try await run { try await $0.remove(target) }
    }

    public func rename(_ from: String, to: String) async throws {
        guard !Self.isShareLevel(from), !Self.isShareLevel(to) else { throw VFSError.permissionDenied }
        // Each share is its own tree on the server; the engine falls back to copy + delete on EXDEV.
        guard Self.share(from)?.lowercased() == Self.share(to)?.lowercased() else { throw VFSError.io(EXDEV) }
        let source = native(from), target = native(to)
        try await run { try await $0.rename(source, to: target) }
    }

    public func setModified(_ path: String, to time: Double) async throws {
        guard !Self.isShareLevel(path) else { throw VFSError.permissionDenied }
        let target = native(path)
        try await run { try await $0.setModified(target, to: time) }
    }

    public func write(_ path: String, offset: Int64, data: Data) async throws {
        guard !Self.isShareLevel(path) else { throw VFSError.permissionDenied }
        let target = native(path)
        try await run { try await $0.write(target, offset: offset, data: data) }
    }

    public func finishWrite(_ path: String, commit: Bool) async throws {
        guard !Self.isShareLevel(path) else { return }
        let target = native(path)
        try await run { try await $0.finishWrite(target, commit: commit) }
    }
}
#endif
