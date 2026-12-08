import DualisKit
import Foundation
import ServiceAPI
import Testing
import Volumes

/// The whole path the UI uses: permanent volume → probe → listing → background jobs, against a real SMB server.
/// Same switches as the provider suite: DUALIS_SMB_TEST="host:port:user:share" and DUALIS_SMB_TEST_PASSWORD.
private let target: (host: String, port: Int, user: String, share: String, password: String)? = {
    let env = ProcessInfo.processInfo.environment
    guard let raw = env["DUALIS_SMB_TEST"], let password = env["DUALIS_SMB_TEST_PASSWORD"] else { return nil }
    let p = raw.split(separator: ":").map(String.init)
    guard p.count == 4, let port = Int(p[1]) else { return nil }
    return (p[0], port, p[2], p[3], password)
}()

@Suite(.enabled(if: target != nil), .serialized)
struct SMBEndToEnd {
    private func finished(_ service: InProcessService, _ id: UInt64) async -> JobSnapshot? {
        for await jobs in await service.jobUpdates() {
            if let job = jobs.first(where: { $0.id == id }), !job.isActive { return job }
        }
        return nil
    }

    private func state(_ service: InProcessService, _ id: String, where match: @Sendable (VolumeState) -> Bool) async -> VolumeState? {
        for await statuses in await service.volumeUpdates() {
            if let s = statuses.first(where: { $0.id == id }), match(s.state) { return s.state }
        }
        return nil
    }

    @Test func copyThereAndBackThroughTheService() async throws {
        let t = target!
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-e2e-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let source = scratch.appendingPathComponent("out/tree")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("nested"), withIntermediateDirectories: true)
        let big = Data((0..<5_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try big.write(to: source.appendingPathComponent("big.bin"))
        try Data("hello".utf8).write(to: source.appendingPathComponent("nested/note.txt"))
        try Data().write(to: source.appendingPathComponent("nested/empty"))

        let secrets = MemorySecretStore()
        let service = InProcessService(supportDir: scratch.appendingPathComponent("support"), secrets: secrets)
        let record = VolumeRecord(name: "e2e", proto: .smb, host: t.host, port: t.port, user: t.user, path: "/" + t.share, auth: .password)
        await service.addVolume(record, secret: t.password)
        #expect(await state(service, record.id) { $0 == .online || $0 != .unknown && $0 != .connecting } == .online)

        // The password must not leak into the registry file next to the record.
        let registry = try String(contentsOf: scratch.appendingPathComponent("support/volumes.json"), encoding: .utf8)
        #expect(!registry.contains(t.password))

        let remoteBase = VFSPath(volume: record.id, path: "/\(t.share)/e2e-\(UUID().uuidString.prefix(8))")
        try await service.makeDirectory(remoteBase)
        let up = await service.submit(JobRequest(kind: .copy, sources: [VFSPath(path: source.path)], destination: remoteBase))
        let upResult = try #require(await finished(service, up))
        #expect(upResult.state == .finished)
        #expect(upResult.errors.isEmpty)

        let remoteTree = VFSPath(volume: record.id, path: remoteBase.path + "/tree")
        let listed = try await service.list(remoteTree)
        #expect(!listed.stale)
        #expect(Set(listed.entries.map(\.name)) == ["big.bin", "nested"])
        #expect(listed.entries.first { $0.name == "big.bin" }?.size == 5_000_000)
        #expect(try await service.readHead(VFSPath(volume: record.id, path: remoteTree.path + "/nested/note.txt"), maxBytes: 64) == Data("hello".utf8))

        let back = scratch.appendingPathComponent("back")
        try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
        let down = await service.submit(JobRequest(kind: .copy, sources: [remoteTree], destination: VFSPath(path: back.path)))
        #expect(try #require(await finished(service, down)).errors.isEmpty)
        #expect(try Data(contentsOf: back.appendingPathComponent("tree/big.bin")) == big)
        #expect(try Data(contentsOf: back.appendingPathComponent("tree/nested/note.txt")) == Data("hello".utf8))
        #expect(FileManager.default.fileExists(atPath: back.appendingPathComponent("tree/nested/empty").path))

        let wipe = await service.submit(JobRequest(kind: .delete(toTrash: false), sources: [remoteBase]))
        #expect(try #require(await finished(service, wipe)).errors.isEmpty)
        await #expect(throws: VFSError.notFound) { try await service.stat(remoteBase) }

        await service.removeVolume(record.id)
    }

    @Test func wrongPasswordAsksForSignInInsteadOfRetrying() async throws {
        let t = target!
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-e2e-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let service = InProcessService(supportDir: scratch, secrets: MemorySecretStore())
        let record = VolumeRecord(name: "bad", proto: .smb, host: t.host, port: t.port, user: t.user, path: "/" + t.share, auth: .password)
        await service.addVolume(record, secret: "wrong-\(UUID().uuidString)")
        let settled = await state(service, record.id) { $0 != .unknown && $0 != .connecting }
        guard case .needsAuth = settled else {
            Issue.record("expected needsAuth, got \(String(describing: settled))")
            return
        }
    }
}
