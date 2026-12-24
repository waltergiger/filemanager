import DualisKit
import Foundation
import VFSCore

public actor OperationEngine {
    public typealias Resolver = @Sendable (VFSPath) async throws -> any FileProvider

    private final class Record {
        var snapshot: JobSnapshot
        let request: JobRequest
        var task: Task<Void, Never>?
        var paused = false
        let live = ProgressBox()
        let cancelled = Flag()

        init(snapshot: JobSnapshot, request: JobRequest) {
            self.snapshot = snapshot
            self.request = request
        }
    }

    private struct Item {
        var source: VFSPath
        var target: VFSPath
        var isFolder: Bool
        var size: Int64
    }

    private let resolve: Resolver
    private let maxConcurrent: Int
    private let chunkSize: Int
    private var records: [UInt64: Record] = [:]
    private var order: [UInt64] = []
    private var nextID: UInt64 = 1
    private var running = 0
    private var subscribers: [UUID: AsyncStream<[JobSnapshot]>.Continuation] = [:]

    public init(maxConcurrent: Int = 2, chunkSize: Int = 1 << 20, resolve: @escaping Resolver) {
        self.resolve = resolve
        self.maxConcurrent = maxConcurrent
        self.chunkSize = chunkSize
    }

    // MARK: Public API

    @discardableResult
    public func submit(_ request: JobRequest) -> UInt64 {
        let id = nextID
        nextID += 1
        var snapshot = JobSnapshot(id: id, title: Self.title(for: request))
        snapshot.filesTotal = request.sources.count
        snapshot.touched = Array(Set(request.sources.map(\.parent) + [request.destination].compactMap { $0 }))
        records[id] = Record(snapshot: snapshot, request: request)
        order.append(id)
        publish()
        pump()
        return id
    }

    public func snapshots() -> [JobSnapshot] {
        order.compactMap { id in records[id].map(current) }
    }

    public func updates() -> AsyncStream<[JobSnapshot]> {
        let key = UUID()
        return AsyncStream { continuation in
            subscribers[key] = continuation
            continuation.yield(snapshots())
            continuation.onTermination = { _ in Task { await self.unsubscribe(key) } }
        }
    }

    public func pause(_ id: UInt64) {
        guard let r = records[id], r.snapshot.state == .running else { return }
        r.paused = true
        r.snapshot.state = .paused
        publish()
    }

    public func resume(_ id: UInt64) {
        guard let r = records[id], r.snapshot.state == .paused else { return }
        r.paused = false
        r.snapshot.state = .running
        publish()
    }

    public func cancel(_ id: UInt64) {
        guard let r = records[id], r.snapshot.isActive else { return }
        r.cancelled.set()
        r.task?.cancel()
        if r.snapshot.state == .queued {
            r.snapshot.state = .cancelled
            publish()
        }
    }

    /// Finished jobs stay listed until dismissed so their result and any errors can be read.
    public func dismiss(_ id: UInt64) {
        guard let r = records[id], !r.snapshot.isActive else { return }
        records[id] = nil
        order.removeAll { $0 == id }
        publish()
    }

    public func wait(_ id: UInt64) async -> JobSnapshot? {
        await records[id]?.task?.value
        return records[id].map(current)
    }

    // MARK: Scheduling

    private func unsubscribe(_ key: UUID) { subscribers[key] = nil }

    private func current(_ r: Record) -> JobSnapshot {
        var s = r.snapshot
        s.bytesDone += r.live.get()
        return s
    }

    private func publish() {
        let all = snapshots()
        for c in subscribers.values { c.yield(all) }
    }

    private func pump() {
        for id in order where running < maxConcurrent {
            guard let r = records[id], r.snapshot.state == .queued, r.task == nil else { continue }
            running += 1
            r.snapshot.state = .running
            r.task = Task { await self.run(r) }
        }
        publish()
    }

    private func run(_ r: Record) async {
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                self.publish()
            }
        }
        do {
            switch r.request.kind {
            case .copy: try await transfer(r, move: false)
            case .move: try await transfer(r, move: true)
            case .delete(let toTrash): try await delete(r, toTrash: toTrash)
            }
            r.snapshot.state = .finished
        } catch is CancellationError {
            r.snapshot.state = .cancelled
        } catch {
            r.snapshot.errors.append(Self.describe(error))
            r.snapshot.state = .finished
        }
        ticker.cancel()
        r.live.set(0)
        r.snapshot.current = ""
        running -= 1
        pump()
    }

    private func gate(_ r: Record) async throws {
        while r.paused {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(40))
        }
        try Task.checkCancellation()
    }

    // MARK: Copy and move

    private func transfer(_ r: Record, move: Bool) async throws {
        guard let destination = r.request.destination else { throw VFSError.notFound }
        let destProvider = try await resolve(destination)
        var pending: [(VFSPath, VFSPath)] = []

        for source in r.request.sources {
            try await gate(r)
            let target = destination.appending(source.lastComponent)
            // Copying a folder into itself would recurse until the disk is full.
            if source.volume == destination.volume, destination.path == source.path || destination.path.hasPrefix(source.path + "/") {
                r.snapshot.errors.append("\(source.lastComponent): cannot be placed inside itself")
                r.snapshot.filesDone += 1
                continue
            }
            // Onto itself there is nothing to do, except for a copy that keeps both: that is a duplicate beside the
            // original. The tree is scanned before anything is written, so the copy never ends up inside itself.
            if source == target, move || r.request.conflict != .keepBoth {
                r.snapshot.skipped += 1
                r.snapshot.filesDone += 1
                continue
            }
            if move, source.volume == destination.volume {
                do {
                    let isFolder = try await destProvider.stat(source.path).isDirectory
                    guard let final = try await resolveConflict(r, target: target, provider: destProvider, isFolder: isFolder) else {
                        r.snapshot.filesDone += 1
                        continue
                    }
                    r.snapshot.current = source.lastComponent
                    try await destProvider.rename(source.path, to: final.path)
                    r.snapshot.filesDone += 1
                    continue
                } catch VFSError.io(let code) where code == EXDEV {
                    // Different device behind the same volume id: fall through to copy and delete.
                } catch let error as VFSError {
                    r.snapshot.errors.append("\(source.lastComponent): \(error.message)")
                    r.snapshot.filesDone += 1
                    continue
                }
            }
            pending.append((source, target))
        }
        guard !pending.isEmpty else { return }

        var items: [Item] = []
        for (source, target) in pending {
            try await gate(r)
            do {
                try await scan(source, target: target, into: &items)
            } catch let error as VFSError {
                r.snapshot.errors.append("\(source.lastComponent): \(error.message)")
            }
        }
        r.snapshot.filesTotal = r.snapshot.filesDone + items.count
        r.snapshot.bytesTotal = items.reduce(0) { $0 + $1.size }

        var copiedFolders: [VFSPath] = []
        var renamedRoots: [String: String] = [:]
        for var item in items {
            try await gate(r)
            for (from, to) in renamedRoots where item.target.path.hasPrefix(from + "/") {
                item.target = VFSPath(volume: item.target.volume, path: to + item.target.path.dropFirst(from.count))
            }
            r.snapshot.current = item.source.lastComponent
            do {
                let sourceProvider = try await resolve(item.source)
                if item.isFolder {
                    let existing = try? await destProvider.stat(item.target.path)
                    if let existing, !existing.isDirectory || r.request.conflict == .keepBoth {
                        guard let final = try await resolveConflict(r, target: item.target, provider: destProvider, isFolder: true) else {
                            throw VFSError.exists
                        }
                        if final != item.target { renamedRoots[item.target.path] = final.path }
                        item.target = final
                        try await destProvider.mkdir(final.path)
                    } else if existing == nil {
                        try await destProvider.mkdir(item.target.path)
                    }
                    copiedFolders.append(item.source)
                } else if let final = try await resolveConflict(r, target: item.target, provider: destProvider, isFolder: false) {
                    try await copyFile(r, from: item.source, to: final, size: item.size, source: sourceProvider, dest: destProvider)
                    if move { try await sourceProvider.remove(item.source.path) }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                r.snapshot.errors.append("\(item.source.lastComponent): \(Self.describe(error))")
            }
            r.snapshot.bytesDone += item.size
            r.live.set(0)
            r.snapshot.filesDone += 1
        }
        if move {
            // Deepest first; a folder that still holds skipped or failed items stays where it is.
            for folder in copiedFolders.reversed() {
                try? await resolve(folder).remove(folder.path)
            }
        }
    }

    private func scan(_ source: VFSPath, target: VFSPath, into items: inout [Item]) async throws {
        try Task.checkCancellation()
        let provider = try await resolve(source)
        let entry = try await provider.stat(source.path)
        // A linked folder is copied as the link it is; descending into it could loop or duplicate a whole tree.
        if entry.isDirectory && !entry.isLink {
            items.append(Item(source: source, target: target, isFolder: true, size: 0))
            for child in try await provider.listAll(source.path) {
                if child.isDirectory && !child.isLink {
                    try await scan(source.appending(child.name), target: target.appending(child.name), into: &items)
                } else {
                    items.append(Item(source: source.appending(child.name), target: target.appending(child.name), isFolder: false, size: child.isLink ? 0 : child.size))
                }
            }
        } else {
            items.append(Item(source: source, target: target, isFolder: false, size: entry.isLink ? 0 : entry.size))
        }
    }

    /// Returns the path to write to, or nil when the item is skipped.
    private func resolveConflict(_ r: Record, target: VFSPath, provider: any FileProvider, isFolder: Bool) async throws -> VFSPath? {
        guard let existing = try? await provider.stat(target.path) else { return target }
        switch r.request.conflict {
        case .skip:
            r.snapshot.skipped += 1
            return nil
        case .overwrite:
            // Replacing a whole folder silently is too destructive for a default; only files are overwritten.
            if existing.isDirectory && !existing.isLink || isFolder && existing.isDirectory { throw VFSError.exists }
            try await provider.remove(target.path)
            return target
        case .keepBoth:
            let entry = Entry(name: target.lastComponent, kind: isFolder ? .directory : .file)
            for n in 2..<10_000 {
                let name = entry.ext.isEmpty ? "\(entry.stem) (\(n))" : "\(entry.stem) (\(n)).\(entry.ext)"
                let candidate = target.parent.appending(name)
                if (try? await provider.stat(candidate.path)) == nil { return candidate }
            }
            throw VFSError.exists
        }
    }

    private func copyFile(_ r: Record, from: VFSPath, to: VFSPath, size: Int64, source: any FileProvider, dest: any FileProvider) async throws {
        let live = r.live
        let cancelled = r.cancelled
        do {
            if from.volume == to.volume,
               try await source.copyNative(from.path, to: to.path, onBytes: { live.set($0) }, isCancelled: { cancelled.get() }) {
                return
            }
            var offset: Int64 = 0
            while true {
                try await gate(r)
                let data = try await source.read(from.path, offset: offset, length: chunkSize)
                if data.isEmpty && offset > 0 { break }
                try await dest.write(to.path, offset: offset, data: data)
                offset += Int64(data.count)
                live.set(offset)
                if data.count < chunkSize { break }
            }
            try await dest.finishWrite(to.path, commit: true)
            // Best effort: not every protocol can set a time, and a copy without it is still a good copy.
            if let modified = try? await source.stat(from.path).modified, modified > 0 {
                try? await dest.setModified(to.path, to: modified)
            }
        } catch {
            try? await dest.finishWrite(to.path, commit: false)
            // A half-written target must not be mistaken for a complete file later.
            try? await dest.remove(to.path)
            throw error
        }
    }

    // MARK: Delete

    private func delete(_ r: Record, toTrash: Bool) async throws {
        for source in r.request.sources {
            try await gate(r)
            r.snapshot.current = source.lastComponent
            do {
                let provider = try await resolve(source)
                if toTrash {
                    try await provider.trash(source.path)
                } else {
                    try await removeTree(r, source, provider: provider)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                r.snapshot.errors.append("\(source.lastComponent): \(Self.describe(error))")
            }
            r.snapshot.filesDone += 1
        }
    }

    private func removeTree(_ r: Record, _ path: VFSPath, provider: any FileProvider) async throws {
        try await gate(r)
        let entry = try await provider.stat(path.path)
        if entry.isDirectory && !entry.isLink {
            for child in try await provider.listAll(path.path) {
                if child.isDirectory && !child.isLink {
                    try await removeTree(r, path.appending(child.name), provider: provider)
                } else {
                    try await gate(r)
                    try await provider.remove(path.appending(child.name).path)
                }
            }
        }
        try await provider.remove(path.path)
    }

    // MARK: Text

    private static func describe(_ error: Error) -> String {
        (error as? VFSError)?.message ?? error.localizedDescription
    }

    private static func title(for request: JobRequest) -> String {
        let what = request.sources.count == 1 ? request.sources[0].lastComponent : "\(request.sources.count) items"
        switch request.kind {
        case .copy: return "Copy \(what)"
        case .move: return "Move \(what)"
        case .delete(let toTrash): return toTrash ? "Trash \(what)" : "Delete \(what)"
        }
    }
}
