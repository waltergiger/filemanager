import DualisKit
import Foundation
import Testing
import VFSCore
@testable import ProviderRclone

/// Integration tests against a running `rclone rcd --rc-serve`. DUALIS_RCLONE_TEST="http://host:port|user|fs" and
/// DUALIS_RCLONE_TEST_PASSWORD; skipped otherwise.
private let target: (endpoint: RcloneEndpoint, fs: String)? = {
    let env = ProcessInfo.processInfo.environment
    guard let raw = env["DUALIS_RCLONE_TEST"], let password = env["DUALIS_RCLONE_TEST_PASSWORD"] else { return nil }
    let p = raw.split(separator: "|").map(String.init)
    guard p.count == 3, let url = URL(string: p[0]) else { return nil }
    return (RcloneEndpoint(url: url, user: p[1], password: password), p[2])
}()

@Suite(.enabled(if: target != nil), .serialized)
struct RcloneIntegration {
    private let t = target!

    @Test func fullRoundTrip() async throws {
        let p = RcloneProvider(config: RcloneConfig(fs: t.fs, endpoint: t.endpoint, requestTimeout: 10))
        #expect(try await p.connect() == nil)

        let base = "/rt \(UUID().uuidString.prefix(8)) ü#%+"
        try await p.mkdir(base)
        await #expect(throws: VFSError.exists) { try await p.mkdir(base) }

        let payload = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try await p.write(base + "/da \"ta\".bin", offset: 0, data: payload.prefix(2_000_000))
        try await p.write(base + "/da \"ta\".bin", offset: 2_000_000, data: payload.suffix(1_000_000))
        try await p.finishWrite(base + "/da \"ta\".bin", commit: true)
        try await p.rename(base + "/da \"ta\".bin", to: base + "/data.bin")
        #expect(try await p.read(base + "/data.bin", offset: 0, length: 4 << 20) == payload)
        #expect(try await p.read(base + "/data.bin", offset: 2_950_000, length: 100_000) == payload.suffix(50_000))
        #expect(try await p.read(base + "/data.bin", offset: 3_000_000, length: 10).isEmpty)
        try await p.write(base + "/dropped", offset: 0, data: payload.prefix(10))
        try await p.finishWrite(base + "/dropped", commit: false)
        await #expect(throws: VFSError.notFound) { try await p.stat(base + "/dropped") }
        try await p.write(base + "/empty", offset: 0, data: Data())
        try await p.finishWrite(base + "/empty", commit: true)

        try await p.mkdir(base + "/sub")
        let byName = Dictionary(uniqueKeysWithValues: try await p.listAll(base).map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["data.bin", "empty", "sub"])
        #expect(byName["data.bin"]?.size == 3_000_000)
        #expect(byName["empty"]?.size == 0)
        #expect(byName["sub"]?.kind == .directory)
        #expect(abs((byName["data.bin"]?.modified ?? 0) - Date().timeIntervalSince1970) < 120)
        #expect(try await p.stat(base + "/sub").isDirectory)

        #expect(try await p.copyNative(base + "/data.bin", to: base + "/sub/copy.bin", onBytes: { _ in }, isCancelled: { false }))
        #expect(try await p.read(base + "/sub/copy.bin", offset: 0, length: 4 << 20) == payload)
        try await p.rename(base + "/sub", to: base + "/renamed")
        #expect(Set(try await p.listAll(base + "/renamed").map(\.name)) == ["copy.bin"])
        await #expect(throws: VFSError.exists) { try await p.rename(base + "/empty", to: base + "/data.bin") }
        await #expect(throws: VFSError.io(ENOTEMPTY)) { try await p.remove(base + "/renamed") }
        try await p.remove(base + "/renamed/copy.bin")
        try await p.remove(base + "/renamed")
        try await p.remove(base + "/data.bin")
        try await p.remove(base + "/empty")
        try await p.remove(base)
        await #expect(throws: VFSError.notFound) { try await p.listAll(base) }
        await p.disconnect()
    }

    @Test func failuresMapToVolumeStates() async throws {
        let bad = RcloneEndpoint(url: t.endpoint.url, user: t.endpoint.user, password: "wrong")
        await #expect(throws: VFSError.authFailed) { try await RcloneProvider(config: RcloneConfig(fs: t.fs, endpoint: bad)).connect() }
        await #expect(throws: VFSError.notFound) { try await RcloneProvider(config: RcloneConfig(fs: "no-such-remote:", endpoint: t.endpoint)).connect() }
        let dead = RcloneEndpoint(url: URL(string: "http://127.0.0.1:1")!, user: "x", password: "x")
        await #expect(throws: VFSError.offline) { try await RcloneProvider(config: RcloneConfig(fs: t.fs, endpoint: dead)).connect() }
    }
}
