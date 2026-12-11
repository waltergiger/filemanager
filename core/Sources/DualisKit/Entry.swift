import Foundation

public struct Entry: Sendable, Hashable, Codable {
    public enum Kind: UInt8, Sendable, Codable { case file, directory, other }

    public var name: String
    public var kind: Kind
    public var isLink: Bool
    public var size: Int64
    /// Seconds since 1970; 0 when unknown.
    public var modified: Double
    public var mode: UInt16
    /// What the file system itself says about the entry. Empty on systems and volumes that have no such marks.
    public var flags: Flags

    public struct Flags: OptionSet, Sendable, Hashable, Codable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        /// Marked as hidden by the file system (the Windows attribute), whatever its name.
        public static let hidden = Flags(rawValue: 1)
        /// Belongs to the operating system (the Windows attribute).
        public static let system = Flags(rawValue: 2)
        public static let readOnly = Flags(rawValue: 4)
    }

    public init(name: String, kind: Kind, isLink: Bool = false, size: Int64 = 0, modified: Double = 0, mode: UInt16 = 0, flags: Flags = []) {
        self.name = name
        self.kind = kind
        self.isLink = isLink
        self.size = size
        self.modified = modified
        self.mode = mode
        self.flags = flags
    }

    private enum CodingKeys: String, CodingKey { case name, kind, isLink, size, modified, mode, flags }

    // Written out by hand because listings cached before `flags` existed must still be readable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(Kind.self, forKey: .kind)
        isLink = try c.decode(Bool.self, forKey: .isLink)
        size = try c.decode(Int64.self, forKey: .size)
        modified = try c.decode(Double.self, forKey: .modified)
        mode = try c.decode(UInt16.self, forKey: .mode)
        flags = try c.decodeIfPresent(Flags.self, forKey: .flags) ?? []
    }

    public var isDirectory: Bool { kind == .directory }
    /// Hidden by the file system's own mark, or by the Unix convention of a leading dot.
    public var isHidden: Bool { flags.contains(.hidden) || name.hasPrefix(".") }

    /// Total Commander convention: a leading dot is part of the name, not an extension.
    public var ext: String {
        guard !isDirectory, let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...])
    }

    public var stem: String {
        guard !isDirectory, let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        return String(name[..<dot])
    }
}

public struct VFSPath: Sendable, Hashable, Codable {
    public static let localVolume = "local"

    public var volume: String
    public var path: String

    public init(volume: String = VFSPath.localVolume, path: String) {
        self.volume = volume
        self.path = VFSPath.normalize(path)
    }

    private static let archivePrefix = "archive:"
    private static let archiveExtensions: Set<String> = ["zip", "jar", "tar", "tgz", "tbz", "tbz2", "txz", "7z", "rar", "iso", "cpio", "xar", "cab", "lha", "lzh"]

    /// The inside of a local archive file, addressed like any other volume.
    public static func archive(_ localFile: String) -> VFSPath { VFSPath(volume: archivePrefix + localFile, path: "/") }

    /// The local archive file this path lives in, or nil for ordinary volumes.
    public var archiveFile: String? {
        volume.hasPrefix(Self.archivePrefix) ? String(volume.dropFirst(Self.archivePrefix.count)) : nil
    }

    public static func isArchiveName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"].contains(where: lower.hasSuffix) { return true }
        guard let dot = lower.lastIndex(of: "."), dot != lower.startIndex else { return false }
        return archiveExtensions.contains(String(lower[lower.index(after: dot)...]))
    }

    public var isRoot: Bool { path == "/" }
    public var lastComponent: String { isRoot ? "/" : String(path[path.index(after: path.lastIndex(of: "/")!)...]) }

    public var parent: VFSPath {
        guard !isRoot, let slash = path.lastIndex(of: "/") else { return self }
        return VFSPath(volume: volume, path: slash == path.startIndex ? "/" : String(path[..<slash]))
    }

    public func appending(_ name: String) -> VFSPath {
        VFSPath(volume: volume, path: isRoot ? "/" + name : path + "/" + name)
    }

    static func normalize(_ raw: String) -> String {
        var parts: [Substring] = []
        for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast(); continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }
}
