import DualisKit
import Foundation
import VFSCore

public struct SearchQuery: Sendable, Equatable {
    public enum Kinds: String, Sendable, CaseIterable { case files, folders, both }

    /// Wildcards separated by ";" (`*.swift;*.md`), or a regular expression. Empty matches every name.
    public var name = ""
    public var nameIsRegex = false
    /// Text that must occur in the file. Empty skips the content check.
    public var text = ""
    public var caseSensitive = false
    public var minSize: Int64?
    public var maxSize: Int64?
    public var modifiedAfter: Double?
    public var modifiedBefore: Double?
    /// 0 searches only the start folder; nil has no limit.
    public var maxDepth: Int?
    public var includeHidden = false
    public var kinds = Kinds.both

    public init() {}
}

public struct SearchHit: Sendable, Equatable, Identifiable {
    public var path: VFSPath
    public var entry: Entry
    public var id: String { path.volume + "\n" + path.path }
}

public enum SearchEvent: Sendable {
    case hit(SearchHit)
    case progress(folders: Int, current: String)
    /// Folders that could not be read (no permission, vanished); the search carries on without them.
    case skipped(Int)
}

public enum FileSearch {
    public static func nameMatcher(_ query: SearchQuery) throws -> @Sendable (String) -> Bool {
        let trimmed = query.name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return { _ in true } }
        let options: NSRegularExpression.Options = query.caseSensitive ? [] : [.caseInsensitive]
        let pattern: String
        if query.nameIsRegex {
            pattern = trimmed
        } else {
            let alternatives = trimmed.split(separator: ";").map { mask -> String in
                var m = mask.trimmingCharacters(in: .whitespaces)
                // A bare word finds names containing it, which is what people type first.
                if !m.contains("*") && !m.contains("?") { m = "*\(m)*" }
                return NSRegularExpression.escapedPattern(for: m).replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".")
            }
            pattern = "^(?:" + alternatives.joined(separator: "|") + ")$"
        }
        let regex = try NSRegularExpression(pattern: pattern, options: options)
        return { name in regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil }
    }

    /// Walks the tree breadth-first and streams matches as they are found. Cancelling the consuming task stops the walk.
    public static func run(root: VFSPath, query: SearchQuery, provider: any FileProvider) -> AsyncThrowingStream<SearchEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let matches = try nameMatcher(query)
                    let needle = Data((query.caseSensitive ? query.text : query.text.lowercased()).utf8)
                    var queue: [(path: VFSPath, depth: Int)] = [(root, 0)]
                    var folders = 0, skipped = 0
                    while !queue.isEmpty {
                        try Task.checkCancellation()
                        let (folder, depth) = queue.removeFirst()
                        folders += 1
                        continuation.yield(.progress(folders: folders, current: folder.path))
                        let entries: [Entry]
                        do {
                            entries = try await provider.listAll(folder.path)
                        } catch let error as VFSError where error == .offline || error == .timeout {
                            throw error
                        } catch {
                            if folders == 1 { throw error }
                            skipped += 1
                            continuation.yield(.skipped(skipped))
                            continue
                        }
                        for entry in entries.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                            if entry.isHidden && !query.includeHidden { continue }
                            let path = folder.appending(entry.name)
                            // Linked folders are listed but not entered, so a link back up the tree cannot loop the search.
                            if entry.isDirectory && !entry.isLink && (query.maxDepth.map { depth < $0 } ?? true) {
                                queue.append((path, depth + 1))
                            }
                            guard matches(entry.name) else { continue }
                            if entry.isDirectory {
                                if query.kinds == .files || !query.text.isEmpty || query.minSize != nil || query.maxSize != nil { continue }
                            } else {
                                if query.kinds == .folders { continue }
                                if let min = query.minSize, entry.size < min { continue }
                                if let max = query.maxSize, entry.size > max { continue }
                            }
                            if let after = query.modifiedAfter, entry.modified < after { continue }
                            if let before = query.modifiedBefore, entry.modified > before { continue }
                            if !needle.isEmpty {
                                guard entry.kind == .file,
                                      (try? await contains(needle, in: path.path, provider: provider, caseSensitive: query.caseSensitive)) == true else { continue }
                            }
                            continuation.yield(.hit(SearchHit(path: path, entry: entry)))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func contains(_ needle: Data, in path: String, provider: any FileProvider, caseSensitive: Bool) async throws -> Bool {
        let chunk = 1 << 20
        var offset: Int64 = 0
        var carry = Data()
        while true {
            try Task.checkCancellation()
            var data = try await provider.read(path, offset: offset, length: chunk)
            let got = data.count
            if got == 0 { return false }
            if !caseSensitive {
                // ASCII folding on the raw bytes: enough for source code and logs, and it never splits a UTF-8 sequence.
                data = Data(data.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 })
            }
            // The tail of the previous chunk is kept so a match across the boundary is still found.
            let window = carry + data
            if window.range(of: needle) != nil { return true }
            carry = window.suffix(max(0, needle.count - 1))
            offset += Int64(got)
            if got < chunk { return false }
        }
    }
}
