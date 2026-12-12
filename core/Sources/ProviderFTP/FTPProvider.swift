import CCurlShim
import DualisKit
import Foundation
import VFSCore

public struct FTPConfig: Sendable {
    public enum Security: Sendable {
        /// Everything, including the password, crosses the network readable.
        case none
        /// Starts plain on the FTP port and must upgrade with AUTH TLS before signing in; no silent fallback.
        case explicitTLS
        /// TLS from the first byte (classic port 990).
        case implicitTLS
    }

    public var host: String
    public var port: Int
    public var user: String
    public var password: String
    public var security: Security
    /// Skips certificate checks. The session is still encrypted but the server could be anyone.
    public var acceptUntrustedCertificate: Bool
    public var probePath: String
    public var connectTimeout: Int
    public var stallTimeout: Int

    public init(host: String, port: Int = 21, user: String, password: String, security: Security = .none,
                acceptUntrustedCertificate: Bool = false, probePath: String = "/", connectTimeout: Int = 3, stallTimeout: Int = 20) {
        self.host = host
        self.port = port
        self.user = user
        self.password = password
        self.security = security
        self.acceptUntrustedCertificate = acceptUntrustedCertificate
        self.probePath = probePath
        self.connectTimeout = connectTimeout
        self.stallTimeout = stallTimeout
    }
}

/// Owns the curl handle. All calls block, so they run on one private serial queue, never on a caller's thread.
private final class FTPConnection: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dualis.ftp")
    private var handle: UnsafeMutableRawPointer?

    struct Request: Sendable {
        var url: String
        var range: String?
        var custom: String?
        var quote: [String] = []
        var nobody = false
        var upload: Data?
        var append = false
    }

    struct Response: Sendable {
        var code: Int32
        var reply: Int
        var data: Data
    }

    func perform(_ r: Request, config: FTPConfig) async -> Response {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.handle == nil { self.handle = dualis_ftp_new() }
                continuation.resume(returning: Self.run(self.handle, r, config))
            }
        }
    }

    func close() {
        queue.async {
            dualis_ftp_free(self.handle)
            self.handle = nil
        }
    }

    private static func run(_ handle: UnsafeMutableRawPointer?, _ r: Request, _ config: FTPConfig) -> Response {
        func withOptional<T>(_ s: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
            guard let s else { return body(nil) }
            return s.withCString(body)
        }
        let upload = r.upload ?? Data()
        var res = r.url.withCString { url in
            config.user.withCString { user in
                config.password.withCString { password in
                    withOptional(r.range) { range in
                        withOptional(r.custom) { custom in
                            withOptional(r.quote.first) { q1 in
                                withOptional(r.quote.count > 1 ? r.quote[1] : nil) { q2 in
                                    upload.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> dualis_ftp_res in
                                        var req = dualis_ftp_req()
                                        req.url = url
                                        req.user = user
                                        req.password = password
                                        req.explicit_tls = { if case .explicitTLS = config.security { return 1 } else { return 0 } }()
                                        req.verify_peer = config.acceptUntrustedCertificate ? 0 : 1
                                        req.range = range
                                        req.custom = custom
                                        req.quote1 = q1
                                        req.quote2 = q2
                                        req.nobody = r.nobody ? 1 : 0
                                        req.upload = bytes.bindMemory(to: UInt8.self).baseAddress
                                        req.upload_len = Int64(upload.count)
                                        req.has_upload = r.upload == nil ? 0 : 1
                                        req.append = r.append ? 1 : 0
                                        req.connect_timeout = CLong(config.connectTimeout + 8)
                                        req.stall_timeout = CLong(config.stallTimeout)
                                        return dualis_ftp_perform(handle, &req)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        defer { dualis_ftp_res_free(&res) }
        let data = res.data.map { Data(bytes: $0, count: res.len) } ?? Data()
        return Response(code: res.code, reply: Int(res.response), data: data)
    }
}

public actor FTPProvider: ConnectableProvider {
    private let config: FTPConfig
    private let connection = FTPConnection()
    /// FTP has no stat; the last folder listing answers the engine's per-file questions for a moment.
    private var recent: (path: String, entries: [Entry], at: ContinuousClock.Instant)?
    #if os(Windows)
    private var reading: (path: String, size: Int64)?
    #endif

    public init(config: FTPConfig) {
        self.config = config
    }

    // MARK: Requests

    /// CR or LF inside a name would let it smuggle extra commands onto the control connection.
    private static func safe(_ path: String) throws -> String {
        // Scalars, not Characters: Swift treats CR+LF as one Character, which a per-Character comparison would miss.
        guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { throw VFSError.notFound }
        return "/" + path.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
    }

    private func url(_ path: String, folder: Bool) throws -> String {
        let clean = try Self.safe(path)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let parts = clean.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
        let scheme: String = { if case .implicitTLS = config.security { return "ftps" } else { return "ftp" } }()
        let host = config.host.contains(":") ? "[\(config.host)]" : config.host
        // The doubled slash makes the path absolute on the server instead of relative to the login folder.
        return "\(scheme)://\(host):\(config.port)//" + parts.joined(separator: "/") + (folder && !parts.isEmpty ? "/" : "")
    }

    private func perform(_ request: FTPConnection.Request, connecting: Bool = false) async throws -> Data {
        var r = await connection.perform(request, config: config)
        if r.code == 13 || r.code == 14 {
            // The reply to the passive-mode request made no sense: the control connection is out of step (seen after a
            // ranged download over TLS). No data has moved yet, so a fresh connection can safely repeat the request.
            connection.close()
            r = await connection.perform(request, config: config)
        }
        guard r.code != 0 else { return r.data }
        throw Self.map(code: r.code, reply: r.reply, connecting: connecting)
    }

    static func map(code: Int32, reply: Int, connecting: Bool) -> VFSError {
        switch code {
        case 5, 6, 7, 52, 55, 56: return .offline            // proxy, DNS, connect, empty reply, send, receive
        case 28: return .timeout
        case 67: return .authFailed                          // login denied
        case 35, 51, 53, 54, 58, 59, 60, 64, 66, 77, 83, 90, 91: return .untrusted   // TLS handshake, certificate, TLS required but refused
        case 9: return reply == 530 ? .authFailed : .notFound // access denied, usually a failed CWD
        case 78, 19: return reply == 530 ? .authFailed : .notFound
        case 25: return reply == 550 || reply == 553 ? .permissionDenied : .io(EIO)
        case 21: return reply == 550 ? .permissionDenied : .io(EIO)   // a quoted command was refused
        case 8, 11, 13, 14, 84: return .offline               // not an FTP server on that port
        default: return connecting ? .offline : .io(EIO)
        }
    }

    // MARK: Connection

    public nonisolated var signInAllowance: Duration { .seconds(8) }

    public func connect() async throws -> String? {
        // curl's connect timeout also covers the login dialogue, which servers slow down on purpose after a wrong
        // password. Reachability is therefore checked on its own with the short limit, and sign-in gets more time.
        guard await Reachability.tcp(host: config.host, port: config.port, within: .seconds(config.connectTimeout)) else { throw VFSError.offline }
        _ = try await perform(.init(url: try url(config.probePath, folder: true), nobody: true), connecting: true)
        return nil
    }

    public func disconnect() async {
        recent = nil
        connection.close()
    }

    // MARK: Reading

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

    private var machineListing = true

    private func listNow(_ path: String) async throws -> [Entry] {
        let clean = try Self.safe(path)
        let address = try url(path, folder: true)
        var entries: [Entry]?
        if machineListing {
            // MLSD has an exact, timezone-free format; servers without it (vsftpd) answer with an error once.
            if let data = try? await perform(.init(url: address, custom: "MLSD")) {
                entries = FTPListing.parseMLSD(data)
            } else {
                machineListing = false
            }
        }
        if entries == nil {
            entries = FTPListing.parseUnix(try await perform(.init(url: address)), now: Date())
        }
        recent = (clean, entries ?? [], .now)
        return entries ?? []
    }

    public func stat(_ path: String) async throws -> Entry {
        let p = VFSPath(path: try Self.safe(path))
        if p.isRoot { return Entry(name: "", kind: .directory, isLink: false, size: 0, modified: 0, mode: 0) }
        let parent = p.parent.path
        let entries: [Entry]
        if let recent, recent.path == parent, ContinuousClock.now - recent.at < .seconds(2) {
            entries = recent.entries
        } else {
            entries = try await listNow(parent)
        }
        guard let entry = entries.first(where: { $0.name == p.lastComponent }) else { throw VFSError.notFound }
        return entry
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        #if os(Windows)
        // The libcurl built for Windows reports a range that reaches past the end of the file as a failed transfer,
        // although every byte up to the end arrived. So the range is cut to the size, asked once per file.
        if offset == 0 || reading?.path != path { reading = (try? await stat(path).size).map { (path, $0) } }
        let left = reading.map { $0.size - offset } ?? Int64(length)
        guard left > 0 else { return Data() }
        let length = Int(min(Int64(length), left))
        #endif
        do {
            return try await perform(.init(url: try url(path, folder: false), range: "\(offset)-\(offset + Int64(length) - 1)"))
        } catch {
            // Servers reject a start position at or past the end; that is simply "no more data".
            if offset > 0, let size = try? await stat(path).size, offset >= size { return Data() }
            throw error
        }
    }

    // MARK: Writing

    private func command(_ lines: [String]) async throws {
        recent = nil
        _ = try await perform(.init(url: try url("/", folder: true), quote: lines, nobody: true))
    }

    public func mkdir(_ path: String) async throws {
        let clean = try Self.safe(path)
        if (try? await stat(clean)) != nil { throw VFSError.exists }
        try await command(["MKD \(clean)"])
    }

    public func remove(_ path: String) async throws {
        let clean = try Self.safe(path)
        let entry = try await stat(clean)
        try await command([(entry.isDirectory && !entry.isLink ? "RMD " : "DELE ") + clean])
    }

    public func rename(_ from: String, to: String) async throws {
        let a = try Self.safe(from), b = try Self.safe(to)
        // FTP renames replace an existing target silently on many servers.
        if (try? await stat(b)) != nil { throw VFSError.exists }
        _ = try await stat(a)
        try await command(["RNFR \(a)", "RNTO \(b)"])
    }

    /// MFMT is an extension; servers without it reject the command and the copy simply keeps its upload time.
    public func setModified(_ path: String, to time: Double) async throws {
        let clean = try Self.safe(path)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss"
        do {
            try await command(["MFMT \(f.string(from: Date(timeIntervalSince1970: time))) \(clean)"])
        } catch let error as VFSError where error == .permissionDenied || error == .io(EIO) {
            throw VFSError.unsupported
        }
    }

    public func write(_ path: String, offset: Int64, data: Data) async throws {
        recent = nil
        // Offset 0 stores a fresh file; later chunks are appended, which is what the engine's sequential writes need.
        _ = try await perform(.init(url: try url(path, folder: false), upload: data, append: offset > 0))
    }
}

enum FTPListing {
    static func parseMLSD(_ data: Data) -> [Entry] {
        var out: [Entry] = []
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            guard let cut = line.firstIndex(of: " ") else { continue }
            let name = String(line[line.index(after: cut)...])
            var facts: [String: String] = [:]
            for fact in line[..<cut].split(separator: ";") {
                let kv = fact.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { facts[kv[0].lowercased()] = String(kv[1]) }
            }
            let type = facts["type"]?.lowercased() ?? "file"
            if type == "cdir" || type == "pdir" || name == "." || name == ".." { continue }
            let isLink = type.hasPrefix("os.unix=slink") || type.hasPrefix("os.unix=symlink")
            out.append(Entry(name: name, kind: type == "dir" ? .directory : type == "file" ? .file : .other, isLink: isLink,
                             size: type == "dir" ? 0 : Int64(facts["size"] ?? "") ?? 0, modified: timestamp(facts["modify"]),
                             mode: UInt16(facts["unix.mode"] ?? "", radix: 8).map { $0 & 0o7777 } ?? 0))
        }
        return out
    }

    private static func timestamp(_ text: String?) -> TimeInterval {
        guard let text, text.count >= 14 else { return 0 }
        let d = text.prefix(14).compactMap(\.wholeNumberValue)
        guard d.count == 14 else { return 0 }
        var c = DateComponents()
        c.year = d[0] * 1000 + d[1] * 100 + d[2] * 10 + d[3]
        c.month = d[4] * 10 + d[5]
        c.day = d[6] * 10 + d[7]
        c.hour = d[8] * 10 + d[9]
        c.minute = d[10] * 10 + d[11]
        c.second = d[12] * 10 + d[13]
        return utc.date(from: c)?.timeIntervalSince1970 ?? 0
    }

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]

    /// `ls -l` style lines. The format carries no timezone and drops the year for recent files, so times are read as UTC
    /// and a date that would lie in the future is taken to be last year's.
    static func parseUnix(_ data: Data, now: Date) -> [Entry] {
        var out: [Entry] = []
        for raw in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let line = String(raw)
            var fields: [Substring] = []
            var rest = Substring(line)
            for _ in 0..<8 {
                rest = rest.drop(while: { $0 == " " })
                guard let end = rest.firstIndex(of: " ") else { break }
                fields.append(rest[..<end])
                rest = rest[end...]
            }
            guard fields.count == 8, let perms = fields.first, perms.count >= 10, "-dlbcps".contains(perms.first!) else { continue }
            var name = String(rest.dropFirst())
            let isLink = perms.first == "l"
            if isLink, let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
            if name == "." || name == ".." || name.isEmpty { continue }

            var mode: UInt16 = 0
            for (i, ch) in perms.dropFirst().prefix(9).enumerated() where ch != "-" { mode |= 1 << UInt16(8 - i) }

            var c = DateComponents()
            c.month = months[fields[5].lowercased()]
            c.day = Int(fields[6])
            let yearNow = utc.component(.year, from: now)
            if fields[7].contains(":") {
                let hm = fields[7].split(separator: ":")
                c.hour = Int(hm[0])
                c.minute = hm.count > 1 ? Int(hm[1]) : 0
                c.year = yearNow
                if let d = utc.date(from: c), d.timeIntervalSince(now) > 86_400 * 2 { c.year = yearNow - 1 }
            } else {
                c.year = Int(fields[7])
            }
            let kind: Entry.Kind = perms.first == "d" ? .directory : perms.first == "-" ? .file : .other
            out.append(Entry(name: name, kind: kind, isLink: isLink, size: kind == .directory ? 0 : Int64(fields[4]) ?? 0,
                             modified: utc.date(from: c)?.timeIntervalSince1970 ?? 0, mode: mode))
        }
        return out
    }
}
