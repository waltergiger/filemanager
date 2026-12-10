import DualisKit
import Foundation
import Testing
import VFSCore
@testable import Volumes

private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [String]
    private(set) var connects = 0

    init(_ outcomes: [String]) { self.outcomes = outcomes }

    func next() -> String {
        lock.lock(); defer { lock.unlock() }
        connects += 1
        return outcomes.count > 1 ? outcomes.removeFirst() : outcomes[0]
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return connects }
}

private struct FakeProvider: ConnectableProvider {
    let script: Script

    func connect() async throws -> String? {
        switch script.next() {
        case "ok": return "SHA256:test"
        case "auth": throw VFSError.authFailed
        case "hostkey": throw VFSError.hostKeyChanged
        case "hang":
            try await Task.sleep(for: .seconds(30))
            return nil
        default: throw VFSError.offline
        }
    }

    func disconnect() async {}
    func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> { AsyncThrowingStream { $0.finish() } }
    func stat(_ path: String) async throws -> Entry { Entry(name: "x", kind: .directory) }
}

private func tempURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("dualis-vol-\(UUID().uuidString)/volumes.json")
}

private func manager(_ url: URL, _ script: Script, secrets: any SecretStore = MemorySecretStore()) -> VolumeManager {
    VolumeManager(storeURL: url, secrets: secrets, connectTimeout: .milliseconds(150),
                  backoff: [.milliseconds(60), .milliseconds(120)]) { _, _ in FakeProvider(script: script) }
}

private func waitFor(_ m: VolumeManager, timeout: Duration = .seconds(3), _ predicate: @Sendable (VolumeState) -> Bool) async -> VolumeState? {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if let s = await m.statuses().first?.state, predicate(s) { return s }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await m.statuses().first?.state
}

@Test func parsesPastedURLsAndNeverKeepsAPassword() {
    let r = VolumeRecord.parse("sftp://walter:secret@media-server.lan:2222/srv/media")
    #expect(r?.proto == .sftp)
    #expect(r?.host == "media-server.lan")
    #expect(r?.port == 2222)
    #expect(r?.user == "walter")
    #expect(r?.path == "/srv/media")
    #expect(r?.url == "sftp://walter@media-server.lan:2222/srv/media")
    #expect(VolumeRecord.parse("smb://nas/media")?.port == 445)
    #expect(VolumeRecord.parse("https://dav.example.net/remote.php")?.proto == .webdav)
    #expect(VolumeRecord.parse("not a url") == nil)
    #expect(VolumeRecord.parse("gopher://x") == nil)
}

@Test func volumesArePermanentAndSecretsStayOutOfTheFile() async throws {
    let url = tempURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let secrets = MemorySecretStore()
    let first = manager(url, Script(["ok"]), secrets: secrets)
    await first.start(watchNetwork: false)
    await first.add(VolumeRecord(id: "v1", name: "media", host: "h", user: "u", auth: .password), secret: "hunter2-test")
    #expect(await waitFor(first) { $0 == .online } == .online)

    let text = try String(contentsOf: url, encoding: .utf8)
    #expect(!text.contains("hunter2-test"))
    #expect(text.contains("SHA256:test"))
    #expect(secrets.secret(for: "v1") == "hunter2-test")

    let second = manager(url, Script(["ok"]), secrets: secrets)
    await second.start(watchNetwork: false)
    #expect(await second.statuses().map(\.record.name) == ["media"])
    #expect(await waitFor(second) { $0 == .online } == .online)

    await second.remove("v1")
    #expect(await second.statuses().isEmpty)
    #expect(secrets.secret(for: "v1") == nil)
}

@Test func unreachableVolumeGoesOfflineQuietlyAndRecoversByItself() async throws {
    let url = tempURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let script = Script(["down", "down", "ok"])
    let m = manager(url, script)
    await m.start(watchNetwork: false)
    await m.add(VolumeRecord(id: "v1", host: "h"), secret: nil)

    let offline = await waitFor(m) { if case .offline = $0 { return true } else { return false } }
    #expect(offline == .offline("Volume is offline"))
    await #expect(throws: VFSError.offline) { try await m.provider(for: "v1") }

    #expect(await waitFor(m) { $0 == .online } == .online)
    #expect(script.count == 3)
    _ = try await m.provider(for: "v1")
}

@Test func hangingServerIsCutOffAtTheDeadline() async throws {
    let url = tempURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let m = manager(url, Script(["hang"]))
    await m.start(watchNetwork: false)
    let started = ContinuousClock.now
    await m.add(VolumeRecord(id: "v1", host: "h"), secret: nil)
    let state = await waitFor(m) { if case .offline = $0 { return true } else { return false } }
    #expect(state == .offline("No answer from the server"))
    #expect(ContinuousClock.now - started < .seconds(1))
}

@Test func rejectedSignInAndChangedHostKeyWaitForTheUser() async throws {
    let url = tempURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let script = Script(["auth"])
    let m = manager(url, script)
    await m.start(watchNetwork: false)
    await m.add(VolumeRecord(id: "v1", host: "h"), secret: nil)
    #expect(await waitFor(m) { if case .needsAuth = $0 { return true } else { return false } } == .needsAuth("Sign-in was rejected"))
    try await Task.sleep(for: .milliseconds(400))
    #expect(script.count == 1)

    let (state, _) = await manager(url, Script(["hostkey"])).test(VolumeRecord(host: "h"), secret: nil)
    #expect(state == .needsAuth("The server's identity changed"))
}

@Test func lostConnectionTurnsVolumeOfflineThenReconnects() async throws {
    let url = tempURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let m = manager(url, Script(["ok"]))
    await m.start(watchNetwork: false)
    await m.add(VolumeRecord(id: "v1", host: "h"), secret: nil)
    #expect(await waitFor(m) { $0 == .online } == .online)

    await m.reportFailure("v1", VFSError.notFound)
    #expect(await m.statuses().first?.state == .online)
    await m.reportFailure("v1", VFSError.timeout)
    #expect(await m.statuses().first?.state != .online)
    #expect(await waitFor(m) { $0 == .online } == .online)
}

@Test func listingCacheSurvivesANewInstance() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-cache-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = VFSPath(volume: "v1", path: "/srv/media")
    await ListingCache(directory: dir).store([Entry(name: "a.txt", kind: .file, size: 3)], for: path)
    #expect(await ListingCache(directory: dir).entries(for: path)?.map(\.name) == ["a.txt"])
    #expect(await ListingCache(directory: dir).entries(for: VFSPath(volume: "v1", path: "/other")) == nil)
}

@Test func deadlineReturnsFirstResult() async throws {
    #expect(try await Deadline.run(.seconds(1)) { 7 } == 7)
    await #expect(throws: VFSError.timeout) {
        try await Deadline.run(.milliseconds(50)) { try await Task.sleep(for: .seconds(5)) }
    }
}
