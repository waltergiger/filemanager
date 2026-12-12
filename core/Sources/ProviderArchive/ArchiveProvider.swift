import CArchiveShim
import DualisKit
import Foundation
import VFSCore

/// Shows an archive file as a read-only folder tree. Listing reads only the archive's headers; a file's bytes are
/// unpacked into a private cache the first time something reads them.
public actor ArchiveProvider: FileProvider {
    private struct Node {
        var entry: Entry
        var ordinal: Int
    }

    private let archive: String
    private var index: [String: [String: Node]]?
    private var encrypted = false
    private var cache: URL?
    private var unpacked: Set<Int> = []
    private var unpackedAll = false
    /// Above this much unpacked content, files are extracted one by one instead of all in one pass.
    private let bulkLimit: Int64

    public init(archivePath: String, bulkLimit: Int64 = 1 << 30) {
        archive = archivePath
        self.bulkLimit = bulkLimit
    }

    deinit {
        if let cache { try? FileManager.default.removeItem(at: cache) }
    }

    private func loaded() throws -> [String: [String: Node]] {
        if let index { return index }
        var raw: UnsafeMutablePointer<dualis_arc_entry>?
        var count = 0
        var enc: Int32 = 0
        guard dualis_arc_list(archive, &raw, &count, &enc) == 0 else {
            throw FileManager.default.fileExists(atPath: archive) ? VFSError.unsupported : VFSError.notFound
        }
        defer { dualis_arc_free(raw, count) }
        encrypted = enc != 0
        var tree: [String: [String: Node]] = ["/": [:]]
        for i in 0..<count {
            guard let item = raw?[i], let cpath = item.path else { continue }
            // Entry names are untrusted: "." and empty parts are dropped, and anything trying to climb out with ".."
            // is ignored altogether, so every node stays inside this archive's own tree.
            let parts = String(cString: cpath).split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }.map(String.init)
            guard !parts.isEmpty, !parts.contains("..") else { continue }
            var dir = "/"
            for folder in parts.dropLast() {
                if tree[dir]?[folder] == nil {
                    tree[dir, default: [:]][folder] = Node(entry: Entry(name: folder, kind: .directory, isLink: false, size: 0, modified: 0, mode: 0o755), ordinal: -1)
                }
                dir = (dir == "/" ? "" : dir) + "/" + folder
                if tree[dir] == nil { tree[dir] = [:] }
            }
            let name = parts[parts.count - 1]
            let kind: Entry.Kind = item.kind == 1 ? .directory : item.kind == 0 ? .file : .other
            let entry = Entry(name: name, kind: kind, isLink: item.kind == 2, size: kind == .file ? item.size : 0,
                              modified: TimeInterval(item.mtime), mode: UInt16(item.mode & 0o7777))
            tree[dir, default: [:]][name] = Node(entry: entry, ordinal: kind == .file ? Int(item.ordinal) : -1)
            if kind == .directory {
                let own = (dir == "/" ? "" : dir) + "/" + name
                if tree[own] == nil { tree[own] = [:] }
            }
        }
        index = tree
        return tree
    }

    private static func clean(_ path: String) -> String {
        "/" + path.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
    }

    private func node(_ path: String) throws -> Node {
        let p = VFSPath(path: Self.clean(path))
        guard let node = try loaded()[p.parent.path]?[p.lastComponent] else { throw VFSError.notFound }
        return node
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

    private func listNow(_ path: String) throws -> [Entry] {
        let key = Self.clean(path)
        let tree = try loaded()
        guard let children = tree[key] else {
            throw (try? node(key)) == nil ? VFSError.notFound : VFSError.notDirectory
        }
        return children.values.map(\.entry)
    }

    public func stat(_ path: String) async throws -> Entry {
        let key = Self.clean(path)
        if key == "/" {
            _ = try loaded()
            return Entry(name: "", kind: .directory, isLink: false, size: 0, modified: 0, mode: 0o555)
        }
        return try node(key).entry
    }

    private func cacheFolder() throws -> URL {
        if let cache { return cache }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-arc-\(UUID().uuidString)")
        // 0700: unpacked content is as private as the archive it came from.
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        cache = dir
        return dir
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        let node = try node(path)
        guard node.entry.kind == .file, node.ordinal >= 0 else { throw VFSError.unsupported }
        if encrypted { throw VFSError.permissionDenied }
        let dir = try cacheFolder()
        let file = dir.appendingPathComponent(String(node.ordinal))
        if !unpacked.contains(node.ordinal) && !unpackedAll {
            // Archives are sequential, so every single extraction rescans from the start. The first file is fetched on
            // its own (a quick look stays quick); a second one means a copy is under way, and one full pass is cheaper.
            let total = try loaded().values.reduce(Int64(0)) { $0 + $1.values.reduce(Int64(0)) { $0 + $1.entry.size } }
            if !unpacked.isEmpty && total <= bulkLimit {
                for done in unpacked { try? FileManager.default.removeItem(at: dir.appendingPathComponent(String(done))) }
                guard dualis_arc_extract(archive, -1, dir.path) == 0 else { throw VFSError.io(EIO) }
                unpackedAll = true
            } else {
                guard dualis_arc_extract(archive, CLong(node.ordinal), file.path) == 0 else { throw VFSError.io(EIO) }
                unpacked.insert(node.ordinal)
            }
        }
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw VFSError.io(EIO) }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: length) ?? Data()
        } catch {
            throw VFSError.io(EIO)
        }
    }
}
