import DualisKit
import Foundation

public struct SortSpec: Sendable, Equatable, Codable {
    public enum Key: String, Sendable, Codable { case name, ext, size, modified }
    public var key: Key
    public var ascending: Bool

    public init(key: Key = .name, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }
}

public enum Listing {
    /// Folders always sort before files and always by name, as in Total Commander.
    public static func arrange(_ entries: [Entry], sort: SortSpec, showHidden: Bool, filter: String = "") -> [Entry] {
        let needle = filter.lowercased()
        var dirs: [(String, Entry)] = []
        var files: [(String, Entry)] = []
        for e in entries {
            if !showHidden && e.isHidden { continue }
            let key = e.name.lowercased()
            if !needle.isEmpty && !key.contains(needle) { continue }
            if e.isDirectory { dirs.append((key, e)) } else { files.append((key, e)) }
        }
        dirs.sort { $0.0.compare($1.0, options: .numeric) == .orderedAscending }
        if !sort.ascending && sort.key == .name { dirs.reverse() }

        let byName: ((String, Entry), (String, Entry)) -> Bool = { $0.0.compare($1.0, options: .numeric) == .orderedAscending }
        switch sort.key {
        case .name:
            files.sort(by: byName)
        case .ext:
            files.sort { a, b in
                let (x, y) = (a.1.ext.lowercased(), b.1.ext.lowercased())
                return x == y ? byName(a, b) : x < y
            }
        case .size:
            files.sort { $0.1.size == $1.1.size ? byName($0, $1) : $0.1.size < $1.1.size }
        case .modified:
            files.sort { $0.1.modified == $1.1.modified ? byName($0, $1) : $0.1.modified < $1.1.modified }
        }
        if !sort.ascending { files.reverse() }
        return dirs.map(\.1) + files.map(\.1)
    }

    public static func summary(entries: [Entry], marked: Set<String>) -> String {
        var total: Int64 = 0
        var markedSize: Int64 = 0
        for e in entries where !e.isDirectory {
            total += e.size
            if marked.contains(e.name) { markedSize += e.size }
        }
        return "\(marked.count) of \(entries.count) marked · \(Format.size(markedSize)) of \(Format.size(total))"
    }
}
