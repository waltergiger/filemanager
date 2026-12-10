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

    public init(_ e: Entry) {
        name = e.name
        kind = e.kind == .directory ? "dir" : e.kind == .file ? "file" : "other"
        link = e.isLink ? true : nil
        size = e.size
        modified = e.modified
        mode = e.mode == 0 ? nil : e.mode
    }

    public var entry: Entry {
        Entry(name: name, kind: kind == "dir" ? .directory : kind == "file" ? .file : .other, isLink: link ?? false,
              size: size ?? 0, modified: modified ?? 0, mode: mode ?? 0)
    }
}
