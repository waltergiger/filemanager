import DualisKit
import Foundation

/// A directory entry as it travels over the wire: readable names instead of the in-memory raw values.
public struct WireEntry: Codable, Sendable, Equatable {
    public var name: String
    /// "file", "dir" or "other".
    public var kind: String
    public var link: Bool?
    public var size: Int64?
    /// Seconds since 1970.
    public var modified: Double?
    public var mode: UInt16?
    /// Present and true only when they apply: hidden (by the file system's mark or a leading dot), a system item, read-only.
    public var hidden: Bool?
    public var system: Bool?
    public var readOnly: Bool?

    public init(_ e: Entry) {
        name = e.name
        kind = e.kind == .directory ? "dir" : e.kind == .file ? "file" : "other"
        link = e.isLink ? true : nil
        size = e.size
        modified = e.modified
        mode = e.mode == 0 ? nil : e.mode
        hidden = e.isHidden ? true : nil
        system = e.flags.contains(.system) ? true : nil
        readOnly = e.flags.contains(.readOnly) ? true : nil
    }

    public var entry: Entry {
        var flags: Entry.Flags = []
        if hidden == true { flags.insert(.hidden) }
        if system == true { flags.insert(.system) }
        if readOnly == true { flags.insert(.readOnly) }
        return Entry(name: name, kind: kind == "dir" ? .directory : kind == "file" ? .file : .other, isLink: link ?? false,
                     size: size ?? 0, modified: modified ?? 0, mode: mode ?? 0, flags: flags)
    }
}
