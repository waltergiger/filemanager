import DualisKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VFSCore

public struct RcloneConfig: Sendable {
    /// An rclone file system: a configured remote such as "gdrive:" or "s3:bucket".
    public var fs: String
    public var probePath: String
    /// A running control server to use. Nil starts (or reuses) the app's own private daemon.
    public var endpoint: RcloneEndpoint?
    public var requestTimeout: TimeInterval

    public init(fs: String, probePath: String = "/", endpoint: RcloneEndpoint? = nil, requestTimeout: TimeInterval = 60) {
        self.fs = fs
        self.probePath = probePath
        self.endpoint = endpoint
        self.requestTimeout = requestTimeout
    }
}

/// Reaches S3, cloud drives and the rest of rclone's backends through its remote-control API.
public actor RcloneProvider: ConnectableProvider {
    private let config: RcloneConfig
    private let session: URLSession
    private var endpoint: RcloneEndpoint?
    private var spools: [String: (file: URL, header: Int)] = [:]
    private let boundary = "dualis-\(UUID().uuidString)"

    public init(config: RcloneConfig) {
        self.config = config
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = config.requestTimeout
        c.urlCache = nil
        c.httpCookieStorage = nil
        session = URLSession(configuration: c)
    }

    /// Cloud backends refresh tokens and resolve folders on the first call, which routinely takes a few seconds.
    public nonisolated var signInAllowance: Duration { .seconds(12) }

    // MARK: Requests

    private func ready() async throws -> RcloneEndpoint {
        if let endpoint { return endpoint }
        let found: RcloneEndpoint
        if let fixed = config.endpoint { found = fixed } else { found = try await RcloneDaemon.shared.ensureRunning() }
        endpoint = found
        return found
    }

    private static func inner(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
    }

    private func authorized(_ url: URL, _ e: RcloneEndpoint) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Basic " + Data("\(e.user):\(e.password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        return request
    }

    private func transport<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as URLError {
            // The daemon is gone; forget it so the next probe starts a new one.
            endpoint = nil
            throw error.code == .timedOut ? VFSError.timeout : VFSError.offline
        }
    }

    private static func failure(_ data: Data, _ status: Int) -> VFSError {
        let text = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String ?? ""
        let t = text.lowercased()
        if status == 401 || status == 403 { return .authFailed }
        if t.contains("didn't find section in config file") { return .notFound }
        if status == 404 || t.contains("not found") || t.contains("no such file") { return .notFound }
        if t.contains("permission denied") || t.contains("access denied") || t.contains("forbidden") { return .permissionDenied }
        if t.contains("unauthorized") || t.contains("invalid_grant") || t.contains("token") && t.contains("expired") { return .authFailed }
        if t.contains("already exists") { return .exists }
        if t.contains("not empty") { return .io(ENOTEMPTY) }
        if t.contains("is a directory") || t.contains("not a directory") { return .notDirectory }
        if t.contains("dial tcp") || t.contains("no such host") || t.contains("connection refused") || t.contains("network is unreachable") { return .offline }
        if t.contains("timeout") || t.contains("deadline exceeded") { return .timeout }
        return .io(EIO)
    }

    @discardableResult
    private func call(_ command: String, _ parameters: [String: Any]) async throws -> [String: Any] {
        let e = try await ready()
        var request = authorized(e.url.appendingPathComponent(command), e)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: parameters)
        let (data, response) = try await transport { try await session.data(for: request) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard status == 200 else { throw Self.failure(data, status) }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
    }

    // MARK: Connection

    public func connect() async throws -> String? {
        _ = try await listNow(config.probePath)
        return nil
    }

    public func disconnect() async {
        for spool in spools.values { try? FileManager.default.removeItem(at: spool.file) }
        spools = [:]
        endpoint = nil
    }

    // MARK: Reading

    private static func timestamp(_ text: String?) -> TimeInterval {
        guard let text, text.count >= 19 else { return 0 }
        // RFC 3339 with up to nanoseconds; the fraction is dropped, the zone suffix kept.
        var zone = "Z"
        let tail = text.dropFirst(19)
        if let z = tail.firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) { zone = String(tail[z...]) }
        return ISO8601DateFormatter().date(from: text.prefix(19) + zone)?.timeIntervalSince1970 ?? 0
    }

    private static func entry(_ item: [String: Any]) -> Entry {
        let isDir = item["IsDir"] as? Bool ?? false
        let size = (item["Size"] as? NSNumber)?.int64Value ?? 0
        return Entry(name: item["Name"] as? String ?? "", kind: isDir ? .directory : .file, isLink: false,
                     size: isDir ? 0 : max(0, size), modified: timestamp(item["ModTime"] as? String), mode: 0)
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
        let result = try await call("operations/list", ["fs": config.fs, "remote": Self.inner(path)])
        return (result["list"] as? [[String: Any]] ?? []).map(Self.entry)
    }

    public func stat(_ path: String) async throws -> Entry {
        let inner = Self.inner(path)
        if inner.isEmpty { return Entry(name: "", kind: .directory, isLink: false, size: 0, modified: 0, mode: 0) }
        let result = try await call("operations/stat", ["fs": config.fs, "remote": inner])
        guard let item = result["item"] as? [String: Any] else { throw VFSError.notFound }
        return Self.entry(item)
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        let e = try await ready()
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: ";?#%[]")
        let object = ("[\(config.fs)]/" + Self.inner(path)).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        guard let url = URL(string: e.url.absoluteString + "/" + object) else { throw VFSError.notFound }
        var request = authorized(url, e)
        request.setValue("bytes=\(offset)-\(offset + Int64(length) - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await transport { try await session.data(for: request) }
        switch (response as? HTTPURLResponse)?.statusCode ?? 500 {
        case 206: return data
        case 416: return Data()
        case 200:
            let start = Int(min(offset, Int64(data.count)))
            return data.subdata(in: (data.startIndex + start)..<(data.startIndex + min(start + length, data.count)))
        case 404: throw VFSError.notFound
        case 401, 403: throw VFSError.authFailed
        default: throw VFSError.io(EIO)
        }
    }

    // MARK: Writing

    private func fsPath(_ path: String) -> String {
        let inner = Self.inner(path)
        if inner.isEmpty { return config.fs }
        return config.fs + (config.fs.hasSuffix(":") || config.fs.hasSuffix("/") ? "" : "/") + inner
    }

    public func mkdir(_ path: String) async throws {
        if (try? await stat(path)) != nil { throw VFSError.exists }
        try await call("operations/mkdir", ["fs": config.fs, "remote": Self.inner(path)])
    }

    public func remove(_ path: String) async throws {
        let entry = try await stat(path)
        if entry.isDirectory {
            // Checked here because bucket-style backends have no real folders and would report success either way.
            guard try await listNow(path).isEmpty else { throw VFSError.io(ENOTEMPTY) }
            try await call("operations/rmdir", ["fs": config.fs, "remote": Self.inner(path)])
        } else {
            try await call("operations/deletefile", ["fs": config.fs, "remote": Self.inner(path)])
        }
    }

    public func rename(_ from: String, to: String) async throws {
        let entry = try await stat(from)
        if (try? await stat(to)) != nil { throw VFSError.exists }
        if entry.isDirectory {
            try await call("sync/move", ["srcFs": fsPath(from), "dstFs": fsPath(to), "deleteEmptySrcDirs": true])
        } else {
            try await call("operations/movefile", ["srcFs": config.fs, "srcRemote": Self.inner(from), "dstFs": config.fs, "dstRemote": Self.inner(to)])
        }
    }

    /// The control API takes a file as one multipart upload, so chunks are collected in a private temporary file that
    /// already starts with the multipart header and is sent as it is.
    public func write(_ path: String, offset: Int64, data: Data) async throws {
        if offset == 0 || spools[path] == nil {
            if let old = spools[path] { try? FileManager.default.removeItem(at: old.file) }
            // Quoted-string escaping; line breaks are dropped so a name cannot add its own multipart headers.
            let name = VFSPath(path: path).lastComponent.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            let header = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file0\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-rc-\(UUID().uuidString)")
            // 0600: the spool holds user data in a shared temp folder.
            guard FileManager.default.createFile(atPath: file.path, contents: header, attributes: [.posixPermissions: 0o600]) else { throw VFSError.io(EIO) }
            spools[path] = (file, header.count)
        }
        guard let spool = spools[path], let handle = try? FileHandle(forWritingTo: spool.file) else { throw VFSError.io(EIO) }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(spool.header) + UInt64(offset))
            try handle.write(contentsOf: data)
        } catch {
            throw VFSError.io(EIO)
        }
    }

    public func finishWrite(_ path: String, commit: Bool) async throws {
        guard let spool = spools.removeValue(forKey: path) else { return }
        defer { try? FileManager.default.removeItem(at: spool.file) }
        guard commit else { return }
        do {
            let handle = try FileHandle(forWritingTo: spool.file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            try handle.close()
        } catch {
            throw VFSError.io(EIO)
        }
        let e = try await ready()
        var components = URLComponents(url: e.url.appendingPathComponent("operations/uploadfile"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "fs", value: config.fs), URLQueryItem(name: "remote", value: Self.inner(VFSPath(path: path).parent.path))]
        // URLQueryItem leaves "+" alone, which a form decoder would read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = authorized(components.url!, e)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 3600
        let (data, response) = try await transport { try await session.upload(for: request, fromFile: spool.file) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard status == 200 else { throw Self.failure(data, status) }
    }

    /// Lets the backend copy on its own side where it can (S3, Drive, …), so nothing is downloaded and re-uploaded.
    public func copyNative(_ from: String, to: String, onBytes: @escaping @Sendable (Int64) -> Void,
                           isCancelled: @escaping @Sendable () -> Bool) async throws -> Bool {
        try await call("operations/copyfile", ["srcFs": config.fs, "srcRemote": Self.inner(from), "dstFs": config.fs, "dstRemote": Self.inner(to)])
        return true
    }
}
