import DualisKit
import Foundation
import ProviderPlugin
import VFSCore

/// Sample plugin: a small file system that lives in memory. It exists to show the plugin protocol end to end and to
/// give the tests a plugin to talk to.
actor MemoryFiles: FileProvider {
    private var files: [String: Data] = ["/README.txt": Data("This volume is served by a plugin process and forgets everything when it stops.\n".utf8)]
    private var folders: Set<String> = ["/", "/samples"]
    private var times: [String: Double] = [:]

    private func parent(_ path: String) -> String { VFSPath(path: path).parent.path }
    private func name(_ path: String) -> String { VFSPath(path: path).lastComponent }
    private func now() -> Double { Date().timeIntervalSince1970 }

    private func entry(_ path: String) throws -> Entry {
        if folders.contains(path) { return Entry(name: name(path), kind: .directory, modified: times[path] ?? 0) }
        guard let data = files[path] else { throw VFSError.notFound }
        return Entry(name: name(path), kind: .file, size: Int64(data.count), modified: times[path] ?? 0, mode: 0o644)
    }

    nonisolated func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> {
        AsyncThrowingStream { continuation in
            Task {
                do { continuation.yield(try await self.children(VFSPath(path: path).path)); continuation.finish() }
                catch { continuation.finish(throwing: error) }
            }
        }
    }

    private func children(_ path: String) throws -> [Entry] {
        guard folders.contains(path) else { throw files[path] == nil ? VFSError.notFound : VFSError.notDirectory }
        return try (Array(files.keys) + folders.filter { $0 != "/" }).filter { parent($0) == path }.sorted().map(entry)
    }

    func stat(_ path: String) throws -> Entry { try entry(VFSPath(path: path).path) }

    func mkdir(_ raw: String) throws {
        let path = VFSPath(path: raw).path
        guard folders.contains(parent(path)) else { throw VFSError.notFound }
        guard !folders.contains(path), files[path] == nil else { throw VFSError.exists }
        folders.insert(path)
        times[path] = now()
    }

    func remove(_ raw: String) throws {
        let path = VFSPath(path: raw).path
        if folders.contains(path) {
            guard path != "/" else { throw VFSError.permissionDenied }
            guard try children(path).isEmpty else { throw VFSError.io(ENOTEMPTY) }
            folders.remove(path)
        } else if files.removeValue(forKey: path) == nil {
            throw VFSError.notFound
        }
        times[path] = nil
    }

    func rename(_ a: String, to b: String) throws {
        let from = VFSPath(path: a).path, to = VFSPath(path: b).path
        guard folders.contains(parent(to)) else { throw VFSError.notFound }
        if let data = files.removeValue(forKey: from) {
            files[to] = data
        } else if folders.contains(from) {
            for key in files.keys where key.hasPrefix(from + "/") { files[to + key.dropFirst(from.count)] = files.removeValue(forKey: key) }
            for key in folders where key == from || key.hasPrefix(from + "/") {
                folders.remove(key)
                folders.insert(to + key.dropFirst(from.count))
            }
        } else {
            throw VFSError.notFound
        }
        times[to] = times.removeValue(forKey: from)
    }

    func read(_ raw: String, offset: Int64, length: Int) throws -> Data {
        guard let data = files[VFSPath(path: raw).path] else { throw VFSError.notFound }
        let start = min(Int(offset), data.count)
        return data.subdata(in: start..<min(data.count, start + max(0, length)))
    }

    func write(_ raw: String, offset: Int64, data: Data) throws {
        let path = VFSPath(path: raw).path
        guard folders.contains(parent(path)), !folders.contains(path) else { throw VFSError.notFound }
        var current = offset == 0 ? Data() : (files[path] ?? Data())
        guard Int(offset) == current.count else { throw VFSError.io(EINVAL) }
        current.append(data)
        files[path] = current
        times[path] = now()
    }

    func setModified(_ raw: String, to time: Double) throws {
        let path = VFSPath(path: raw).path
        _ = try entry(path)
        times[path] = time
    }
}

PluginServer.run { _ in MemoryFiles() }
