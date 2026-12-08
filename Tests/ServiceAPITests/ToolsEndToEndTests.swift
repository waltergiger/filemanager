import DualisKit
import Foundation
import ServiceAPI
import Testing
import Volumes

private func done(_ service: InProcessService, _ ids: [UInt64]) async -> [JobSnapshot] {
    var pending = Set(ids)
    var out: [JobSnapshot] = []
    guard !pending.isEmpty else { return [] }
    for await jobs in await service.jobUpdates() {
        for job in jobs where pending.contains(job.id) && !job.isActive {
            pending.remove(job.id)
            out.append(job)
        }
        if pending.isEmpty { break }
    }
    return out
}

struct ToolsThroughTheService {
    private func scratch() throws -> (URL, InProcessService) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-m4-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (root, InProcessService(supportDir: root.appendingPathComponent("support"), secrets: MemorySecretStore()))
    }

    private func write(_ root: URL, _ path: String, _ text: String, age: TimeInterval = 0) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 - age)], ofItemAtPath: url.path)
    }

    private func names(_ dir: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }

    @Test func renameBatchHandlesSwapsAndRefusesOverwrites() async throws {
        let (root, service) = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        for n in ["a.txt", "b.txt", "c.txt", "keep.txt"] { try write(root, n, n) }
        let folder = VFSPath(path: root.path)
        let failures = await service.renameItems(in: folder, [
            RenameProposal(oldName: "a.txt", newName: "b.txt"),   // chain: a → b → c → a
            RenameProposal(oldName: "b.txt", newName: "c.txt"),
            RenameProposal(oldName: "c.txt", newName: "a.txt"),
            RenameProposal(oldName: "keep.txt", newName: "keep.txt"),
        ])
        #expect(failures.isEmpty)
        #expect(names(root).filter { !$0.hasPrefix("support") } == ["a.txt", "b.txt", "c.txt", "keep.txt"])
        #expect(try String(contentsOf: root.appendingPathComponent("b.txt"), encoding: .utf8) == "a.txt")
        #expect(try String(contentsOf: root.appendingPathComponent("a.txt"), encoding: .utf8) == "c.txt")

        // A stale plan (the target appeared after the preview) must not overwrite anything.
        let clash = await service.renameItems(in: folder, [RenameProposal(oldName: "a.txt", newName: "keep.txt")])
        #expect(clash.count == 1)
        #expect(try String(contentsOf: root.appendingPathComponent("keep.txt"), encoding: .utf8) == "keep.txt")
        // Proposals carrying a problem are never executed.
        #expect(await service.renameItems(in: folder, [RenameProposal(oldName: "a.txt", newName: "x/y", problem: "bad")]).isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("a.txt").path))
    }

    @Test func findChecksumAndCompare() async throws {
        let (root, service) = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(root, "docs/one.md", "alpha beta")
        try write(root, "docs/two.md", "alpha gamma")
        try write(root, "docs/sub/three.txt", "beta")
        var q = SearchQuery()
        q.name = "*.md"
        q.text = "BETA"
        var hits: [String] = []
        for try await event in await service.findFiles(in: VFSPath(path: root.path), query: q) {
            if case .hit(let h) = event { hits.append(h.path.lastComponent) }
        }
        #expect(hits == ["one.md"])
        let one = VFSPath(path: root.appendingPathComponent("docs/one.md").path), two = VFSPath(path: root.appendingPathComponent("docs/two.md").path)
        #expect(try await service.firstDifference(one, two) == 6)
        #expect(try await service.firstDifference(one, one) == nil)
        #expect(try await service.checksum(one, algorithm: .sha256).count == 64)
    }

    @Test func syncBothWaysThenMirror() async throws {
        let (root, service) = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let l = root.appendingPathComponent("L"), r = root.appendingPathComponent("R")
        try write(l, "same.txt", "x"); try write(r, "same.txt", "x")
        try write(l, "sub/newer-left.txt", "LEFT"); try write(r, "sub/newer-left.txt", "old", age: 100)
        try write(l, "newer-right.txt", "old", age: 100); try write(r, "newer-right.txt", "RIGHT")
        try write(l, "only-left/inner/deep.txt", "deep")
        try write(r, "sub/only-right.txt", "r")
        let left = VFSPath(path: l.path), right = VFSPath(path: r.path)

        let plan = SyncPlanner.assign(try await service.scanSync(left: left, right: right, options: SyncOptions()), mode: .both)
        let jobs = await done(service, await service.applySync(plan, left: left, right: right))
        #expect(jobs.allSatisfy { $0.state == .finished && $0.errors.isEmpty })
        #expect(try String(contentsOf: r.appendingPathComponent("sub/newer-left.txt"), encoding: .utf8) == "LEFT")
        #expect(try String(contentsOf: l.appendingPathComponent("newer-right.txt"), encoding: .utf8) == "RIGHT")
        #expect(try String(contentsOf: r.appendingPathComponent("only-left/inner/deep.txt"), encoding: .utf8) == "deep")
        #expect(FileManager.default.fileExists(atPath: l.appendingPathComponent("sub/only-right.txt").path))
        // Copies keep the original's time, so a second scan finds nothing left to do.
        let after = try await service.scanSync(left: left, right: right, options: SyncOptions())
        #expect(after.allSatisfy { $0.state == .equal })

        // Mirror: what exists only on the right goes away, nothing on the left is touched.
        try write(r, "stray.txt", "stray")
        try write(r, "strayDir/x.txt", "x")
        let mirror = SyncPlanner.assign(try await service.scanSync(left: left, right: right, options: SyncOptions()), mode: .mirrorRight)
        #expect(Set(mirror.filter { $0.action != .none }.map(\.relativePath)) == ["stray.txt", "strayDir"])
        let leftBefore = names(l)
        let wipe = await done(service, await service.applySync(mirror, left: left, right: right))
        #expect(wipe.allSatisfy { $0.errors.isEmpty })
        #expect(!FileManager.default.fileExists(atPath: r.appendingPathComponent("stray.txt").path))
        #expect(!FileManager.default.fileExists(atPath: r.appendingPathComponent("strayDir").path))
        #expect(names(l) == leftBefore)
        #expect(names(r) == names(l))
    }
}
