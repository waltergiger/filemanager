import DualisKit
import Foundation
import VFSCore

public actor OperationEngine {
    public typealias Resolver = @Sendable (VFSPath) async throws -> any FileProvider

    // Only ever touched on the engine's actor; marked so the tasks that copy several files at once may carry it.
    private final class Record: @unchecked Sendable {
        var snapshot: JobSnapshot
        let request: JobRequest
        var task: Task<Void, Never>?
        var paused = false
        let live = ProgressBox()
        let cancelled = Flag()
        var meter = SpeedMeter()
        /// Names handed out by "keep both" that are not on disk yet, so two files copied at once never get the same one.
        var reserved = Set<VFSPath>()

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
    private let maxChunkSize: Int
    private var records: [UInt64: Record] = [:]
    private var order: [UInt64] = []
    private var nextID: UInt64 = 1
    private var running = 0
    private var subscribers: [UUID: AsyncStream<[JobSnapshot]>.Continuation] = [:]

    /// Eight jobs at once: each started job runs right away instead of waiting behind the others. A file starts
    /// with chunks of `chunkSize` and grows them up to `maxChunkSize` while the link keeps up.
    public init(maxConcurrent: Int = 8, chunkSize: Int = 1 << 20, maxChunkSize: Int = 8 << 20, resolve: @escaping Resolver) {
        self.resolve = resolve
        self.maxConcurrent = maxConcurrent
        self.chunkSize = chunkSize
        self.maxChunkSize = max(chunkSize, maxChunkSize)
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
        r.meter.reset()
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
        } else {
            r.snapshot.cancelling = true
        }
        publish()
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
        if s.state == .running {
            s.bytesPerSecond = r.meter.bytesPerSecond
            s.itemsPerSecond = r.meter.itemsPerSecond
        }
        return s
    }

    private func measure(_ r: Record) {
        guard r.snapshot.state == .running else { return }
        r.meter.sample(at: Double(DispatchTime.now().uptimeNanoseconds) / 1e9, bytes: r.snapshot.bytesDone + r.live.get(),
                       items: r.snapshot.filesDone + r.snapshot.removed)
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
            // The user is waiting for it: background classes are throttled on disk and network access.
            r.task = Task(priority: .userInitiated) { await self.run(r) }
        }
        publish()
    }

    private func run(_ r: Record) async {
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                self.measure(r)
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
        r.live.reset()
        r.snapshot.cancelling = false
        r.reserved = []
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

        // Folders first and in order, so every file finds its folder; then the files, several at a time.
        var copiedFolders: [VFSPath] = []
        var renamedRoots: [String: String] = [:]
        func retargeted(_ item: Item) -> Item {
            var item = item
            for (from, to) in renamedRoots where item.target.path.hasPrefix(from + "/") {
                item.target = VFSPath(volume: item.target.volume, path: to + item.target.path.dropFirst(from.count))
            }
            return item
        }
        for folder in items where folder.isFolder {
            try await gate(r)
            var item = retargeted(folder)
            r.snapshot.current = item.source.lastComponent
            do {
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
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                r.snapshot.errors.append("\(item.source.lastComponent): \(Self.describe(error))")
            }
            r.snapshot.filesDone += 1
        }

        let files = items.filter { !$0.isFolder }.map(retargeted)
        var width = destProvider.parallelTransfers
        if let first = files.first { width = min(width, try await resolve(first.source).parallelTransfers) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            var active = 0
            for item in files {
                if active >= max(1, width) {
                    try await group.next()
                    active -= 1
                }
                try await gate(r)
                group.addTask { try await self.transferFile(r, item, move: move, dest: destProvider) }
                active += 1
            }
            try await group.waitForAll()
        }
        if move {
            // Deepest first; a folder that still holds skipped or failed items stays where it is.
            for folder in copiedFolders.reversed() {
                try? await resolve(folder).remove(folder.path)
            }
        }
    }

    /// One file of a job. Problems with it are noted on the job and do not stop the others; only a cancel does.
    private func transferFile(_ r: Record, _ item: Item, move: Bool, dest: any FileProvider) async throws {
        r.snapshot.current = item.source.lastComponent
        let progress = FileProgress(r.live)
        var reserved: VFSPath?
        do {
            let sourceProvider = try await resolve(item.source)
            if let final = try await resolveConflict(r, target: item.target, provider: dest, isFolder: false) {
                reserved = final
                try await copyFile(r, from: item.source, to: final, size: item.size, source: sourceProvider, dest: dest, progress: progress)
                if move { try await sourceProvider.remove(item.source.path) }
            }
        } catch is CancellationError {
            progress.set(0)
            throw CancellationError()
        } catch {
            r.snapshot.errors.append("\(item.source.lastComponent): \(Self.describe(error))")
        }
        if let reserved { r.reserved.remove(reserved) }
        // No suspension between these lines, so a snapshot never counts the file twice or not at all.
        progress.set(0)
        r.snapshot.bytesDone += item.size
        r.snapshot.filesDone += 1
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
                if r.reserved.contains(candidate) { continue }
                if (try? await provider.stat(candidate.path)) == nil, r.reserved.insert(candidate).inserted { return candidate }
            }
            throw VFSError.exists
        }
    }

    private func copyFile(_ r: Record, from: VFSPath, to: VFSPath, size: Int64, source: any FileProvider, dest: any FileProvider,
                          progress: FileProgress) async throws {
        let cancelled = r.cancelled
        var ahead: Task<Data, Error>?
        do {
            if from.volume == to.volume,
               try await source.copyNative(from.path, to: to.path, onBytes: { progress.set($0) }, isCancelled: { cancelled.get() }) {
                return
            }
            // The next chunk is read while this one is written, so the slower side sets the pace instead of the sum
            // of both. One chunk ahead, never more: memory stays at two chunks a file.
            // Every chunk costs an open and a close on a server, so on a fast link big chunks are what makes it fast.
            // On a slow one a big chunk would run into the provider's time limit for one request, so the size follows
            // the time a chunk takes.
            var size = chunkSize
            let smallest = min(chunkSize, 256 << 10)
            var asked = size
            var offset: Int64 = 0
            ahead = Task(priority: .userInitiated) { [size] in try await source.read(from.path, offset: 0, length: size) }
            while let reading = ahead {
                try await gate(r)
                let started = ContinuousClock.now
                let data = try await reading.value
                if data.isEmpty && offset > 0 { break }
                let more = data.count == asked
                let next = offset + Int64(data.count)
                if more {
                    asked = size
                    ahead = Task(priority: .userInitiated) { [size] in try await source.read(from.path, offset: next, length: size) }
                } else {
                    ahead = nil
                }
                try await dest.write(to.path, offset: offset, data: data)
                offset = next
                progress.set(offset)
                let took = ContinuousClock.now - started
                if took < .milliseconds(400) {
                    size = min(size * 2, maxChunkSize)
                } else if took > .seconds(3) {
                    size = max(size / 2, smallest)
                }
            }
            try await dest.finishWrite(to.path, commit: true)
            // Best effort: not every protocol can set a time, and a copy without it is still a good copy.
            if let modified = try? await source.stat(from.path).modified, modified > 0 {
                try? await dest.setModified(to.path, to: modified)
            }
        } catch {
            ahead?.cancel()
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
                    r.snapshot.removed += 1
                }
            }
        }
        try await provider.remove(path.path)
        r.snapshot.removed += 1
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
