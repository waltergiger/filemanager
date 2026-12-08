import Foundation

public struct VolumeRecord: Codable, Sendable, Hashable, Identifiable {
    public enum Proto: String, Codable, CaseIterable, Sendable {
        case sftp, smb, ftp, ftps, webdav

        public var defaultPort: Int {
            switch self {
            case .sftp: return 22
            case .smb: return 445
            case .ftp: return 21
            case .ftps: return 990
            case .webdav: return 443
            }
        }

        /// Protocols with a working provider in this build.
        public var isAvailable: Bool { self == .sftp || self == .smb }
    }

    public enum Auth: String, Codable, CaseIterable, Sendable { case password, keyFile }

    public var id: String
    public var name: String
    public var proto: Proto
    public var host: String
    public var port: Int
    public var user: String
    public var path: String
    public var auth: Auth
    public var keyPath: String?
    /// Pinned on first successful connect; a different key later is treated as a possible impostor.
    public var hostKeyFingerprint: String?
    /// SMB only: refuse servers that cannot encrypt the session (SMB3). Optional so older config files still load.
    public var requireEncryption: Bool?

    public init(id: String = UUID().uuidString, name: String = "", proto: Proto = .sftp, host: String = "", port: Int = 22,
                user: String = "", path: String = "/", auth: Auth = .keyFile, keyPath: String? = nil, hostKeyFingerprint: String? = nil) {
        self.id = id
        self.name = name
        self.proto = proto
        self.host = host
        self.port = port
        self.user = user
        self.path = path
        self.auth = auth
        self.keyPath = keyPath
        self.hostKeyFingerprint = hostKeyFingerprint
    }

    public var displayName: String { name.isEmpty ? host : name }

    public var url: String {
        let scheme = proto == .webdav ? "https" : proto.rawValue
        let portPart = port == proto.defaultPort ? "" : ":\(port)"
        return "\(scheme)://\(user.isEmpty ? "" : user + "@")\(host)\(portPart)\(path == "/" ? "" : path)"
    }

    /// Fills a record from a pasted URL. A password inside the URL is deliberately ignored so it never reaches the config file.
    public static func parse(_ text: String) -> VolumeRecord? {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespaces)), let scheme = c.scheme?.lowercased(),
              let host = c.host, !host.isEmpty else { return nil }
        let proto: Proto
        switch scheme {
        case "sftp", "ssh", "scp": proto = .sftp
        case "smb", "cifs": proto = .smb
        case "ftp": proto = .ftp
        case "ftps": proto = .ftps
        case "http", "https", "webdav", "dav", "davs": proto = .webdav
        default: return nil
        }
        return VolumeRecord(name: host, proto: proto, host: host, port: c.port ?? proto.defaultPort, user: c.user ?? "",
                            path: c.path.isEmpty ? "/" : c.path)
    }
}

public enum VolumeState: Sendable, Equatable {
    case unknown, connecting, online
    case offline(String)
    case needsAuth(String)

    public var isOnline: Bool { self == .online }
}

public struct VolumeStatus: Sendable, Equatable, Identifiable {
    public var record: VolumeRecord
    public var state: VolumeState
    public var latencyMs: Int?

    public var id: String { record.id }
}
