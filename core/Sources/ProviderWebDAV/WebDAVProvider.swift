#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import DualisKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif
import VFSCore

public struct WebDAVConfig: Sendable {
    /// False sends everything, including the password, readable over HTTP. Only for servers on a trusted network.
    public var secure: Bool
    public var host: String
    public var port: Int
    public var user: String
    public var password: String
    /// Folder the probe asks for; a wrong path shows up at connect time rather than in the pane.
    public var probePath: String
    public var pinnedCertificate: String?
    public var requestTimeout: TimeInterval

    public init(secure: Bool = true, host: String, port: Int? = nil, user: String, password: String, probePath: String = "/",
                pinnedCertificate: String? = nil, requestTimeout: TimeInterval = 20) {
        self.secure = secure
        self.host = host
        self.port = port ?? (secure ? 443 : 80)
        self.user = user
        self.password = password
        self.probePath = probePath
        self.pinnedCertificate = pinnedCertificate
        self.requestTimeout = requestTimeout
    }
}

/// Answers the two challenges a WebDAV server raises: who the server is and who the user is.
private final class Gatekeeper: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let user: String
    private let password: String
    private let pinned: String?
    private let lock = NSLock()
    private var _seen: String?
    private var _mismatch = false

    init(user: String, password: String, pinned: String?) {
        self.user = user
        self.password = password
        self.pinned = pinned
    }

    var seen: String? { lock.lock(); defer { lock.unlock() }; return _seen }
    var mismatch: Bool { lock.lock(); defer { lock.unlock() }; return _mismatch }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        answer(challenge, completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        answer(challenge, completionHandler)
    }

    private func answer(_ challenge: URLAuthenticationChallenge, _ done: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        #if canImport(Security)
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = space.serverTrust else { return done(.cancelAuthenticationChallenge, nil) }
            // A certificate the system already trusts needs nothing more. Anything else (self-signed NAS certificates
            // above all) is handled like an SSH host key: remembered on first use, and from then on only that exact
            // certificate is accepted, so a later impostor is refused instead of receiving the password.
            if SecTrustEvaluateWithError(trust, nil) { return done(.performDefaultHandling, nil) }
            guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return done(.cancelAuthenticationChallenge, nil) }
            let fingerprint = "SHA256:" + Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)).base64EncodedString()
            lock.lock()
            _seen = fingerprint
            _mismatch = pinned != nil && pinned != fingerprint
            let refuse = _mismatch
            lock.unlock()
            if refuse { done(.cancelAuthenticationChallenge, nil) } else { done(.useCredential, URLCredential(trust: trust)) }
        #endif
        // Without Apple's Security framework (Windows) the server-trust challenge never arrives and the certificate
        // cannot be looked at, so nothing can be pinned: only what the system itself trusts is accepted, and a
        // self-signed server is refused by the default handling below, never let through.
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest:
            // Offered once; a second challenge means the server rejected it, and repeating would only lock the account.
            if challenge.previousFailureCount > 0 || user.isEmpty { return done(.cancelAuthenticationChallenge, nil) }
            done(.useCredential, URLCredential(user: user, password: password, persistence: .forSession))
        default:
            done(.performDefaultHandling, nil)
        }
    }

    /// Redirects are refused: following one could replay the request, and the credentials with it, to another host.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public actor WebDAVProvider: ConnectableProvider {
    private let config: WebDAVConfig
    private let gate: Gatekeeper
    private let session: URLSession
    private var spools: [String: URL] = [:]

    public init(config: WebDAVConfig) {
        self.config = config
        gate = Gatekeeper(user: config.user, password: config.password, pinned: config.pinnedCertificate)
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = config.requestTimeout
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.urlCache = nil
        #if canImport(Darwin)
        c.waitsForConnectivity = false
        #endif
        session = URLSession(configuration: c, delegate: gate, delegateQueue: nil)
    }

    // MARK: Requests

    private func url(_ path: String, folder: Bool = false) throws -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: ";?#%")
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map {
            String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0)
        }
        var text = "\(config.secure ? "https" : "http")://\(config.host.contains(":") ? "[\(config.host)]" : config.host):\(config.port)/" + parts.joined(separator: "/")
        if folder && !parts.isEmpty { text += "/" }
        guard let url = URL(string: text) else { throw VFSError.notFound }
        return url
    }

    private func send(_ method: String, _ path: String, folder: Bool = false, headers: [String: String] = [:], body: Data? = nil,
                      bodyFile: URL? = nil, connecting: Bool = false) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: try url(path, folder: folder))
        request.httpMethod = method
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response): (Data, URLResponse)
            if let bodyFile {
                (data, response) = try await session.upload(for: request, fromFile: bodyFile)
            } else {
                request.httpBody = body
                (data, response) = try await session.data(for: request)
            }
            guard let http = response as? HTTPURLResponse else { throw VFSError.io(EIO) }
            return (data, http)
        } catch let error as URLError {
            if gate.mismatch { throw VFSError.hostKeyChanged }
            switch error.code {
            case .timedOut: throw VFSError.timeout
            case .userAuthenticationRequired, .userCancelledAuthentication: throw VFSError.authFailed
            case .cancelled: throw connecting ? VFSError.authFailed : VFSError.offline
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .secureConnectionFailed:
                throw VFSError.hostKeyChanged
            default: throw VFSError.offline
            }
        }
    }

    private func check(_ response: HTTPURLResponse, connecting: Bool = false) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401: throw VFSError.authFailed
        case 403: throw connecting ? VFSError.authFailed : VFSError.permissionDenied
        case 404, 410: throw VFSError.notFound
        case 405, 501: throw VFSError.unsupported
        case 409: throw VFSError.notFound
        case 412: throw VFSError.exists
        case 423: throw VFSError.permissionDenied
        case 507: throw VFSError.io(ENOSPC)
        case 300..<400: throw VFSError.unsupported
        default: throw VFSError.io(EIO)
        }
    }

    // MARK: Connection

    public func connect() async throws -> String? {
        #if os(Windows)
        // URLSession here reports a closed port as a timeout after the whole request time; asking the port first
        // tells "nobody there" apart from "slow server", as the Mac does on its own.
        guard await Reachability.tcp(host: config.host, port: config.port, within: .seconds(3)) else { throw VFSError.offline }
        #endif
        _ = try await propfind(config.probePath, depth: 0, connecting: true)
        return gate.seen
    }

    public func disconnect() async {
        for file in spools.values { try? FileManager.default.removeItem(at: file) }
        spools = [:]
        session.invalidateAndCancel()
    }

    // MARK: Reading

    private static let propfindBody = Data("""
    <?xml version="1.0" encoding="utf-8"?><D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/><D:getcontentlength/><D:getlastmodified/></D:prop></D:propfind>
    """.utf8)

    private func propfind(_ path: String, depth: Int, connecting: Bool = false) async throws -> [(path: String, entry: Entry)] {
        let (data, response) = try await send("PROPFIND", path, folder: depth > 0, headers: ["Depth": String(depth), "Content-Type": "application/xml"],
                                              body: Self.propfindBody, connecting: connecting)
        try check(response, connecting: connecting)
        return MultiStatus.parse(data)
    }

    private static func normalized(_ path: String) -> String {
        "/" + path.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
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
        let own = Self.normalized(path)
        let found = try await propfind(path, depth: 1)
        if let me = found.first(where: { $0.path == own }), !me.entry.isDirectory { throw VFSError.notDirectory }
        return found.filter { $0.path != own }.map(\.entry)
    }

    public func stat(_ path: String) async throws -> Entry {
        guard var entry = try await propfind(path, depth: 0).first?.entry else { throw VFSError.notFound }
        entry.name = VFSPath(path: path).lastComponent
        return entry
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        let (data, response) = try await send("GET", path, headers: ["Range": "bytes=\(offset)-\(offset + Int64(length) - 1)"])
        // 416: the range starts at or past the end of the file.
        if response.statusCode == 416 { return Data() }
        try check(response)
        if response.statusCode == 206 { return data }
        // The server ignored the range and sent the whole file.
        let start = Int(min(offset, Int64(data.count)))
        return data.subdata(in: (data.startIndex + start)..<(data.startIndex + min(start + length, data.count)))
    }

    // MARK: Writing

    public func mkdir(_ path: String) async throws {
        // Some servers answer MKCOL on an existing folder with success, which would hide a name clash from the engine.
        if (try? await propfind(path, depth: 0)) != nil { throw VFSError.exists }
        let (_, response) = try await send("MKCOL", path, folder: true)
        if response.statusCode == 405 { throw VFSError.exists }
        try check(response)
    }

    public func remove(_ path: String) async throws {
        let entry = try await stat(path)
        if entry.isDirectory {
            // DELETE on a collection removes the whole tree; the contract here is one empty folder at a time.
            guard try await listNow(path).isEmpty else { throw VFSError.io(ENOTEMPTY) }
        }
        try check(try await send("DELETE", path, folder: entry.isDirectory).1)
    }

    public func rename(_ from: String, to: String) async throws {
        let (_, response) = try await send("MOVE", from, headers: ["Destination": try url(to).absoluteString, "Overwrite": "F"])
        try check(response)
    }

    /// HTTP has no "write at offset", so chunks are collected in a private temporary file and sent as one PUT.
    public func write(_ path: String, offset: Int64, data: Data) async throws {
        if offset == 0 || spools[path] == nil {
            if let old = spools[path] { try? FileManager.default.removeItem(at: old) }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-put-\(UUID().uuidString)")
            // 0600: the spool holds user data in a shared temp folder.
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw VFSError.io(EIO) }
            spools[path] = file
        }
        guard let file = spools[path], let handle = try? FileHandle(forWritingTo: file) else { throw VFSError.io(EIO) }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: data)
        } catch {
            throw VFSError.io(EIO)
        }
    }

    public func finishWrite(_ path: String, commit: Bool) async throws {
        guard let file = spools.removeValue(forKey: path) else { return }
        defer { try? FileManager.default.removeItem(at: file) }
        guard commit else { return }
        try check(try await send("PUT", path, headers: ["Content-Type": "application/octet-stream"], bodyFile: file).1)
    }

    /// COPY runs on the server, so the bytes never pass through this Mac.
    public func copyNative(_ from: String, to: String, onBytes: @escaping @Sendable (Int64) -> Void,
                           isCancelled: @escaping @Sendable () -> Bool) async throws -> Bool {
        let (_, response) = try await send("COPY", from, headers: ["Destination": try url(to).absoluteString, "Overwrite": "T", "Depth": "0"])
        if response.statusCode == 405 || response.statusCode == 501 { return false }
        try check(response)
        return true
    }
}

/// Reads a 207 Multi-Status body into entries.
private final class MultiStatus: NSObject, XMLParserDelegate {
    private var results: [(path: String, entry: Entry)] = []
    private var text = ""
    private var href = ""
    private var isCollection = false
    private var size: Int64 = 0
    private var modified: TimeInterval = 0

    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    static func parse(_ data: Data) -> [(path: String, entry: Entry)] {
        let delegate = MultiStatus()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        // The body comes from the server: external entities stay off so it cannot make the parser read local files.
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        parser.parse()
        return delegate.results
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if name == "response" {
            href = ""
            isCollection = false
            size = 0
            modified = 0
        } else if name == "collection" {
            isCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href": href = value
        case "getcontentlength": size = Int64(value) ?? 0
        case "getlastmodified": modified = Self.dates.date(from: value)?.timeIntervalSince1970 ?? 0
        case "response":
            var raw = href
            if raw.contains("://"), let c = URLComponents(string: raw) { raw = c.percentEncodedPath }
            let path = "/" + (raw.removingPercentEncoding ?? raw).split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
            let name = path.split(separator: "/").last.map(String.init) ?? ""
            results.append((path, Entry(name: name, kind: isCollection ? .directory : .file, isLink: false, size: isCollection ? 0 : size, modified: modified, mode: 0)))
        default: break
        }
        text = ""
    }
}
