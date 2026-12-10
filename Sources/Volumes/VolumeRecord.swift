import Foundation

public struct VolumeRecord: Codable, Sendable, Hashable, Identifiable {
    public enum Proto: String, Codable, CaseIterable, Sendable {
        case sftp, smb, ftp, ftps, webdav, nfs, rclone, plugin

        public var defaultPort: Int {
            switch self {
            case .sftp: return 22
            case .smb: return 445
            case .ftp: return 21
            // Explicit TLS on the ordinary FTP port is what servers offer today; 990 selects the old implicit mode.
            case .ftps: return 21
            case .webdav: return 443
            case .nfs: return 2049
            case .rclone, .plugin: return 0
            }
        }

        /// Protocols with a working provider in this build.
        public var isAvailable: Bool { true }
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
    /// WebDAV only: talk plain HTTP. Password and files are then readable on the network.
    public var plainHTTP: Bool?
    /// FTPS only: skip certificate checks. Encrypted, but the server's identity is not verified.
    public var acceptUntrustedCertificate: Bool?
    /// NFS only: protocol version 3 or 4; nil means 3.
    public var nfsVersion: Int?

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

    /// True when the user gave the volume a name of their own instead of the server's address.
    public var hasCustomName: Bool { !name.isEmpty && name != host }

    public var url: String {
        if proto == .rclone || proto == .plugin { return "\(proto.rawValue)://\(user.isEmpty ? "" : user + "@")\(host)\(path == "/" ? "" : path)" }
        let scheme = proto == .webdav ? (plainHTTP == true ? "http" : "https") : proto.rawValue
        let portPart = port == proto.defaultPort ? "" : ":\(port)"
        return "\(scheme)://\(user.isEmpty ? "" : user + "@")\(host)\(portPart)\(path == "/" ? "" : path)"
    }

    /// Fills a record from a pasted URL. A password inside the URL is deliberately ignored so it never reaches the config file.
    public static func parse(_ text: String) -> VolumeRecord? {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespaces)), let scheme = c.scheme?.lowercased(),
              let host = c.host, !host.isEmpty else { return nil }
        let proto: Proto
        var plain: Bool?
        switch scheme {
        case "sftp", "ssh", "scp": proto = .sftp
        case "smb", "cifs": proto = .smb
        case "ftp": proto = .ftp
        case "ftps", "ftpes": proto = .ftps
        case "https", "webdav", "davs": proto = .webdav
        case "http", "dav": (proto, plain) = (.webdav, true)
        case "nfs": proto = .nfs
        case "rclone": proto = .rclone
        case "plugin": proto = .plugin
        default: return nil
        }
        var record = VolumeRecord(name: host, proto: proto, host: host, port: c.port ?? (plain == true ? 80 : proto.defaultPort), user: c.user ?? "",
                                  path: c.path.isEmpty ? "/" : c.path, auth: proto == .sftp ? .keyFile : .password)
        record.plainHTTP = plain
        // For NFS the part before @ is "uid:gid", two numbers and not a secret, so both are kept.
        if proto == .nfs, let gid = c.password, !gid.isEmpty { record.user += ":" + gid }
        return record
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

    public init(record: VolumeRecord, state: VolumeState, latencyMs: Int? = nil) {
        self.record = record
        self.state = state
        self.latencyMs = latencyMs
    }

    public var id: String { record.id }
}
