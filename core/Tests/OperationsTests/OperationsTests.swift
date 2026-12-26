import DualisKit
import Foundation
import Testing
import VFSCore
@testable import Operations
@testable import ProviderLocal

/// Hides the native fast path so the chunked read/write route is exercised, as it will be between two remote volumes.
private struct StreamOnlyProvider: FileProvider {
    let base = LocalProvider()
    func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> { base.list(path) }
    func stat(_ path: String) async throws -> Entry { try await base.stat(path) }
    func mkdir(_ path: String) async throws { try await base.mkdir(path) }
    func remove(_ path: String) async throws { try await base.remove(path) }
    func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        return try await base.read(path, offset: offset, length: length)
    }
    func write(_ path: String, offset: Int64, data: Data) async throws {
        try await Task.sleep(for: .milliseconds(10))
        try await base.write(path, offset: offset, data: data)
    }
}

private final class Sandbox {
    let root: URL
    let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("dualis-ops-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("src/tree/deep"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("dst"), withIntermediateDirectories: true)
        try write("src/a.txt", "alpha")
        try write("src/tree/b.txt", "bravo")
        try write("src/tree/deep/c.bin", String(repeating: "x", count: 300_000))
    }

    deinit { try? fm.removeItem(at: root) }

    func write(_ rel: String, _ text: String) throws { try Data(text.utf8).write(to: root.appendingPathComponent(rel)) }
    func text(_ rel: String) -> String? { try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) }
    func exists(_ rel: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(rel).path) }
    func path(_ rel: String, volume: String = VFSPath.localVolume) -> VFSPath { VFSPath(volume: volume, path: root.path + "/" + rel) }
}

private func engine(chunk: Int = 1 << 20) -> OperationEngine {
    OperationEngine(maxConcurrent: 2, chunkSize: chunk, maxChunkSize: chunk) { path in
        if path.volume == "remote" { return StreamOnlyProvider() }
        return LocalProvider()
    }
}

@Test func copiesATreeWithMetadataAndTotals() async throws {
    let box = try Sandbox()
    try box.fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: box.path("src/a.txt").path)
    let e = engine()
    let id = await e.submit(JobRequest(kind: .copy, sources: [box.path("src/a.txt"), box.path("src/tree")], destination: box.path("dst")))
    let done = try #require(await e.wait(id))

    #expect(done.state == .finished)
    #expect(done.errors.isEmpty)
    #expect(box.text("dst/a.txt") == "alpha")
    #expect(box.text("dst/tree/b.txt") == "bravo")
    #expect(box.text("dst/tree/deep/c.bin")?.count == 300_000)
    #expect(box.exists("src/tree/deep/c.bin"))
    #expect(done.bytesTotal == 300_010)
    #expect(done.bytesDone == done.bytesTotal)
    #expect(done.filesDone == done.filesTotal)
    let perms = try box.fm.attributesOfItem(atPath: box.path("dst/a.txt").path)[.posixPermissions] as? Int
    #expect(perms == 0o600)
}

@Test func conflictPolicies() async throws {
    let box = try Sandbox()
    try box.write("dst/a.txt", "old")
    let e = engine()

    var done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/a.txt")], destination: box.path("dst"), conflict: .skip))))
    #expect(done.skipped == 1)
    #expect(box.text("dst/a.txt") == "old")

    done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/a.txt")], destination: box.path("dst"), conflict: .keepBoth))))
    #expect(done.errors.isEmpty)
    #expect(box.text("dst/a (2).txt") == "alpha")
    #expect(box.text("dst/a.txt") == "old")

    done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/a.txt")], destination: box.path("dst"), conflict: .overwrite))))
    #expect(done.errors.isEmpty)
    #expect(box.text("dst/a.txt") == "alpha")
}

@Test func keepBothRenamesAWholeFolder() async throws {
    let box = try Sandbox()
    let e = engine()
    _ = await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/tree")], destination: box.path("dst"))))
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/tree")], destination: box.path("dst"), conflict: .keepBoth))))
    #expect(done.errors.isEmpty)
    #expect(box.text("dst/tree (2)/deep/c.bin")?.count == 300_000)
    #expect(box.text("dst/tree (2)/b.txt") == "bravo")
}

/// ⌘D in a front end: a copy into the folder the items are already in.
@Test func keepBothInTheSameFolderDuplicates() async throws {
    let box = try Sandbox()
    let e = engine()
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/a.txt"), box.path("src/tree")], destination: box.path("src"), conflict: .keepBoth))))
    #expect(done.errors.isEmpty)
    #expect(box.text("src/a.txt") == "alpha")
    #expect(box.text("src/a (2).txt") == "alpha")
    #expect(box.text("src/tree (2)/b.txt") == "bravo")
    #expect(box.text("src/tree (2)/deep/c.bin")?.count == 300_000)
    #expect(!box.exists("src/tree/tree (2)"))
}

@Test func moveOnSameVolumeRenames() async throws {
    let box = try Sandbox()
    let e = engine()
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .move, sources: [box.path("src/tree"), box.path("src/a.txt")], destination: box.path("dst")))))
    #expect(done.errors.isEmpty)
    #expect(!box.exists("src/tree"))
    #expect(!box.exists("src/a.txt"))
    #expect(box.text("dst/tree/deep/c.bin")?.count == 300_000)
    #expect(box.text("dst/a.txt") == "alpha")
}

@Test func moveAcrossVolumesStreamsThenDeletesSource() async throws {
    let box = try Sandbox()
    let e = engine(chunk: 64 * 1024)
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .move, sources: [box.path("src/tree")], destination: box.path("dst", volume: "remote")))))
    #expect(done.errors.isEmpty)
    #expect(!box.exists("src/tree"))
    #expect(box.text("dst/tree/b.txt") == "bravo")
    #expect(box.text("dst/tree/deep/c.bin")?.count == 300_000)
    #expect(done.bytesDone == 300_005)
}

@Test func refusesToCopyAFolderIntoItself() async throws {
    let box = try Sandbox()
    let e = engine()
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/tree")], destination: box.path("src/tree/deep")))))
    #expect(done.errors.count == 1)
    #expect(!box.exists("src/tree/deep/tree"))
}

@Test func permanentDeleteRemovesTreeButNotLinkTargets() async throws {
    let box = try Sandbox()
    try box.write("dst/keep.txt", "keep")
    try box.fm.createSymbolicLink(atPath: box.path("src/tree/link").path, withDestinationPath: box.path("dst").path)
    let e = engine()
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .delete(toTrash: false), sources: [box.path("src/tree"), box.path("src/missing")]))))
    #expect(!box.exists("src/tree"))
    #expect(box.text("dst/keep.txt") == "keep")
    #expect(done.errors.count == 1)
    #expect(done.filesDone == 2)
}

@Test func pauseHoldsProgressAndCancelCleansUp() async throws {
    let box = try Sandbox()
    let e = engine(chunk: 4 * 1024)
    let id = await e.submit(JobRequest(kind: .copy, sources: [box.path("src/tree/deep/c.bin")], destination: box.path("dst", volume: "remote")))

    try await Task.sleep(for: .milliseconds(150))
    await e.pause(id)
    try await Task.sleep(for: .milliseconds(120))
    let first = try #require(await e.snapshots().first)
    try await Task.sleep(for: .milliseconds(200))
    let second = try #require(await e.snapshots().first)
    #expect(first.state == .paused)
    #expect(first.bytesDone > 0)
    #expect(first.bytesDone < 300_000)
    #expect(second.bytesDone == first.bytesDone)

    await e.resume(id)
    try await Task.sleep(for: .milliseconds(100))
    await e.cancel(id)
    let done = try #require(await e.wait(id))
    #expect(done.state == .cancelled)
    #expect(!box.exists("dst/c.bin"))
}

@Test func queueRunsAtMostTwoJobsAndPublishesUpdates() async throws {
    let box = try Sandbox()
    let e = engine(chunk: 4 * 1024)
    var ids: [UInt64] = []
    for i in 0..<3 {
        try box.fm.createDirectory(at: box.root.appendingPathComponent("out\(i)"), withIntermediateDirectories: true)
        ids.append(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/tree/deep/c.bin")], destination: box.path("out\(i)", volume: "remote"))))
    }
    try await Task.sleep(for: .milliseconds(100))
    let states = await e.snapshots().map(\.state)
    #expect(states.filter { $0 == .running }.count == 2)
    #expect(states.filter { $0 == .queued }.count == 1)

    var sawProgress = false
    for await all in await e.updates() {
        if all.contains(where: { $0.state == .running && $0.bytesDone > 0 }) { sawProgress = true }
        if all.allSatisfy({ !$0.isActive }) { break }
    }
    #expect(sawProgress)
    for i in 0..<3 { #expect(box.text("out\(i)/c.bin")?.count == 300_000) }
    await e.dismiss(ids[0])
    #expect(await e.snapshots().count == 2)
}

// MARK: Parallel work and throughput

/// Counts what happens at the same time, and is slow enough for it to show.
private final class Gauge: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0, writes = 0
    private(set) var mostWrites = 0
    private(set) var readCalls = 0
    private(set) var overlapped = false

    func enter(read: Bool) {
        lock.lock(); defer { lock.unlock() }
        if read { reads += 1; readCalls += 1 } else { writes += 1 }
        mostWrites = max(mostWrites, writes)
        if reads > 0 && writes > 0 { overlapped = true }
    }

    func leave(read: Bool) {
        lock.lock(); defer { lock.unlock() }
        if read { reads -= 1 } else { writes -= 1 }
    }
}

private struct SlowProvider: FileProvider {
    let base = LocalProvider()
    let gauge: Gauge
    var width = 1
    var pause: Duration = .milliseconds(20)

    var parallelTransfers: Int { width }
    func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> { base.list(path) }
    func stat(_ path: String) async throws -> Entry { try await base.stat(path) }
    func mkdir(_ path: String) async throws { try await base.mkdir(path) }
    func remove(_ path: String) async throws { try await base.remove(path) }
    func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        gauge.enter(read: true)
        defer { gauge.leave(read: true) }
        try await Task.sleep(for: pause)
        return try await base.read(path, offset: offset, length: length)
    }
    func write(_ path: String, offset: Int64, data: Data) async throws {
        gauge.enter(read: false)
        defer { gauge.leave(read: false) }
        try await Task.sleep(for: pause)
        try await base.write(path, offset: offset, data: data)
    }
}

private func slowEngine(_ gauge: Gauge, width: Int, chunk: Int = 1 << 20, largest: Int? = nil, pause: Duration = .milliseconds(20)) -> OperationEngine {
    OperationEngine(maxConcurrent: 8, chunkSize: chunk, maxChunkSize: largest ?? chunk) { _ in SlowProvider(gauge: gauge, width: width, pause: pause) }
}

@Test func severalFilesOfOneJobAreCopiedAtOnceWhereTheProviderAllowsIt() async throws {
    let box = try Sandbox()
    for i in 0..<12 { try box.write("src/tree/f\(i).txt", "file \(i)") }
    let gauge = Gauge()
    let e = slowEngine(gauge, width: 4)
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/tree", volume: "a")], destination: box.path("dst", volume: "b")))))
    #expect(done.errors.isEmpty)
    #expect(done.filesDone == done.filesTotal)
    for i in 0..<12 { #expect(box.text("dst/tree/f\(i).txt") == "file \(i)") }
    #expect(box.text("dst/tree/deep/c.bin")?.count == 300_000)
    #expect(gauge.mostWrites > 1)
    #expect(gauge.mostWrites <= 4)
    #expect(done.bytesDone == done.bytesTotal)
}

@Test func aProviderThatTakesOneTransferGetsOne() async throws {
    let box = try Sandbox()
    for i in 0..<6 { try box.write("src/tree/f\(i).txt", "file \(i)") }
    let gauge = Gauge()
    let e = slowEngine(gauge, width: 1)
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/tree", volume: "a")], destination: box.path("dst", volume: "b")))))
    #expect(done.errors.isEmpty)
    #expect(gauge.mostWrites == 1)
}

@Test func theNextChunkIsReadWhileThisOneIsWritten() async throws {
    let box = try Sandbox()
    let gauge = Gauge()
    let e = slowEngine(gauge, width: 1, chunk: 32 * 1024)
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/tree/deep/c.bin", volume: "a")], destination: box.path("dst", volume: "b")))))
    #expect(done.errors.isEmpty)
    #expect(gauge.overlapped)
    let copy = try Data(contentsOf: box.root.appendingPathComponent("dst/c.bin"))
    #expect(copy == Data(String(repeating: "x", count: 300_000).utf8))
}

@Test func aFileOfExactlyWholeChunksAndAnEmptyFileSurviveTheReadAhead() async throws {
    let box = try Sandbox()
    try box.write("src/exact.bin", String(repeating: "y", count: 4 * 4096))
    try box.write("src/empty.bin", "")
    let e = slowEngine(Gauge(), width: 1, chunk: 4096)
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/exact.bin", volume: "a"), box.path("src/empty.bin", volume: "a")], destination: box.path("dst", volume: "b")))))
    #expect(done.errors.isEmpty)
    #expect(box.text("dst/exact.bin")?.count == 4 * 4096)
    #expect(box.text("dst/empty.bin") == "")
}

@Test func aRunningJobReportsItsSpeedAndTheTimeLeft() async throws {
    let box = try Sandbox()
    try box.write("src/big.bin", String(repeating: "z", count: 2_000_000))
    let e = slowEngine(Gauge(), width: 1, chunk: 32 * 1024)
    let id = await e.submit(JobRequest(kind: .copy, sources: [box.path("src/big.bin", volume: "a")], destination: box.path("dst", volume: "b")))
    var fastest = 0.0
    var sawTimeLeft = false
    for await jobs in await e.updates() {
        guard let job = jobs.first(where: { $0.id == id }) else { break }
        fastest = max(fastest, job.bytesPerSecond)
        if job.secondsLeft != nil { sawTimeLeft = true }
        if !job.isActive { break }
    }
    #expect(fastest > 100_000)
    #expect(sawTimeLeft)
    let done = try #require(await e.wait(id))
    #expect(done.bytesPerSecond == 0)
    #expect(box.text("dst/big.bin")?.count == 2_000_000)
}

@Test func fiveJobsStartedTogetherAllRunTogether() async throws {
    let box = try Sandbox()
    for i in 0..<5 {
        try box.write("src/j\(i).bin", String(repeating: "q", count: 400_000))
        try box.fm.createDirectory(at: box.root.appendingPathComponent("dst/\(i)"), withIntermediateDirectories: true)
    }
    let e = slowEngine(Gauge(), width: 1, chunk: 32 * 1024)
    var ids: [UInt64] = []
    for i in 0..<5 {
        ids.append(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/j\(i).bin", volume: "a")], destination: box.path("dst/\(i)", volume: "b"))))
    }
    var mostRunning = 0
    for await jobs in await e.updates() {
        mostRunning = max(mostRunning, jobs.filter { $0.state == .running }.count)
        if jobs.allSatisfy({ !$0.isActive }) { break }
    }
    #expect(mostRunning == 5)
    for i in 0..<5 { #expect(box.text("dst/\(i)/j\(i).bin")?.count == 400_000) }
}

@Test func keepBothGivesFilesCopiedAtOnceDifferentNames() async throws {
    let box = try Sandbox()
    try box.fm.createDirectory(at: box.root.appendingPathComponent("one"), withIntermediateDirectories: true)
    try box.fm.createDirectory(at: box.root.appendingPathComponent("two"), withIntermediateDirectories: true)
    try box.write("one/n.txt", "first")
    try box.write("two/n.txt", "second")
    try box.write("dst/n.txt", "there")
    let e = slowEngine(Gauge(), width: 4)
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("one/n.txt", volume: "a"), box.path("two/n.txt", volume: "a")], destination: box.path("dst", volume: "b"), conflict: .keepBoth))))
    #expect(done.errors.isEmpty)
    #expect(box.text("dst/n.txt") == "there")
    #expect(Set([box.text("dst/n (2).txt"), box.text("dst/n (3).txt")]) == ["first", "second"])
}

@Test func deletingATreeCountsWhatItRemoves() async throws {
    let box = try Sandbox()
    let e = engine()
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .delete(toTrash: false), sources: [box.path("src/tree")]))))
    #expect(done.errors.isEmpty)
    #expect(!box.exists("src/tree"))
    #expect(done.removed == 4)
}

@Test func theMeterFollowsTheTransferAndFallsToZeroWhenItStalls() {
    var meter = SpeedMeter(window: 3)
    #expect(meter.bytesPerSecond == 0)
    for i in 0...10 { meter.sample(at: Double(i) * 0.5, bytes: Int64(i) * 5_000_000, items: i) }
    #expect(abs(meter.bytesPerSecond - 10_000_000) < 1)
    #expect(abs(meter.itemsPerSecond - 2) < 0.001)
    for i in 11...20 { meter.sample(at: Double(i) * 0.5, bytes: 50_000_000, items: 10) }
    #expect(meter.bytesPerSecond == 0)
    meter.reset()
    #expect(meter.bytesPerSecond == 0)
}

@Test func chunksGrowWhileTheLinkKeepsUp() async throws {
    let box = try Sandbox()
    let gauge = Gauge()
    let e = slowEngine(gauge, width: 1, chunk: 4096, largest: 64 * 1024, pause: .milliseconds(1))
    let done = try #require(await e.wait(await e.submit(JobRequest(kind: .copy, sources: [box.path("src/tree/deep/c.bin", volume: "a")], destination: box.path("dst", volume: "b")))))
    #expect(done.errors.isEmpty)
    #expect(box.text("dst/c.bin")?.count == 300_000)
    // 74 reads at a fixed 4 K; growing to 64 K needs about a dozen.
    #expect(gauge.readCalls < 20)
}

@Test func aCancelShowsAtOnceEvenWhileTheLastChunkIsStillOnItsWay() async throws {
    let box = try Sandbox()
    try box.write("src/big.bin", String(repeating: "z", count: 2_000_000))
    let e = slowEngine(Gauge(), width: 1, chunk: 32 * 1024, pause: .milliseconds(150))
    let id = await e.submit(JobRequest(kind: .copy, sources: [box.path("src/big.bin", volume: "a")], destination: box.path("dst", volume: "b")))
    try await Task.sleep(for: .milliseconds(250))
    await e.cancel(id)
    let now = await e.snapshots().first { $0.id == id }
    #expect(now?.cancelling == true || now?.state == .cancelled)
    let done = try #require(await e.wait(id))
    #expect(done.state == .cancelled)
    #expect(!done.cancelling)
    #expect(!box.exists("dst/big.bin"))
}
