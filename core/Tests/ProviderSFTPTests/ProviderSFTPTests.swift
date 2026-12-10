import DualisKit
import Foundation
import Testing
import VFSCore
@testable import ProviderSFTP

/// Integration tests against a real SSH server. Set DUALIS_SFTP_TEST to "host:port:user:keyPath:remoteDir"; skipped otherwise.
private struct Target {
    let host: String, port: Int, user: String, key: String, dir: String

    static let current: Target? = {
        guard let raw = ProcessInfo.processInfo.environment["DUALIS_SFTP_TEST"] else { return nil }
        let p = raw.split(separator: ":", maxSplits: 4).map(String.init)
        guard p.count == 5, let port = Int(p[1]) else { return nil }
        return Target(host: p[0], port: port, user: p[2], key: p[3], dir: p[4])
    }()

    func config(pinned: String? = nil, key: String? = nil, port: Int? = nil) -> SFTPConfig {
        SFTPConfig(host: host, port: port ?? self.port, user: user, auth: .keyFile(path: key ?? self.key, passphrase: nil),
                   pinnedFingerprint: pinned, connectTimeoutSeconds: 2)
    }
}

@Suite(.enabled(if: Target.current != nil), .serialized)
struct SFTPIntegration {
    private let t = Target.current!

    @Test func fullRoundTrip() async throws {
        let p = SFTPProvider(config: t.config())
        let fingerprint = try #require(try await p.connect())
        #expect(fingerprint.hasPrefix("SHA256:"))

        let base = t.dir + "/rt-\(UUID().uuidString.prefix(8))"
        try await p.mkdir(base)
        await #expect(throws: VFSError.exists) { try await p.mkdir(base) }

        // Larger than one SFTP packet and written in two positional chunks, as the Operation Engine does.
        let payload = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try await p.write(base + "/data.bin", offset: 0, data: payload.prefix(400_000))
        try await p.write(base + "/data.bin", offset: 400_000, data: payload.suffix(300_000))
        #expect(try await p.read(base + "/data.bin", offset: 0, length: 1 << 20) == payload)
        #expect(try await p.read(base + "/data.bin", offset: 650_000, length: 100_000) == payload.suffix(50_000))
        #expect(try await p.read(base + "/data.bin", offset: 700_000, length: 10).isEmpty)

        try await p.mkdir(base + "/sub")
        try FileManager.default.createSymbolicLink(atPath: base + "/link", withDestinationPath: base + "/sub")
        let listed = try await p.listAll(base)
        let byName = Dictionary(uniqueKeysWithValues: listed.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["data.bin", "sub", "link"])
        #expect(byName["data.bin"]?.size == 700_000)
        #expect(byName["data.bin"]?.kind == .file)
        #expect(byName["sub"]?.kind == .directory)
        #expect(byName["link"]?.isLink == true)
        #expect(byName["link"]?.kind == .directory)
        #expect(abs((byName["data.bin"]?.modified ?? 0) - Date().timeIntervalSince1970) < 120)

        #expect(try await p.stat(base + "/sub").isLink == false)
        #expect(try await p.stat(base + "/link").isLink == true)
        #expect(try await p.stat(base + "/data.bin").size == 700_000)

        try await p.rename(base + "/data.bin", to: base + "/sub/moved.bin")
        #expect(try await p.listAll(base + "/sub").map(\.name) == ["moved.bin"])
        try await p.remove(base + "/link")
        #expect(FileManager.default.fileExists(atPath: base + "/sub/moved.bin"))
        try await p.remove(base + "/sub/moved.bin")
        try await p.remove(base + "/sub")
        try await p.remove(base)
        await #expect(throws: VFSError.notFound) { try await p.listAll(base) }
        await #expect(throws: VFSError.notFound) { try await p.stat(base) }

        await p.disconnect()
        await #expect(throws: VFSError.offline) { try await p.listAll(t.dir) }
    }

    @Test func pinnedHostKeyIsEnforced() async throws {
        let first = SFTPProvider(config: t.config())
        let fingerprint = try #require(try await first.connect())
        await first.disconnect()

        let same = SFTPProvider(config: t.config(pinned: fingerprint))
        #expect(try await same.connect() == fingerprint)
        await same.disconnect()

        let impostor = SFTPProvider(config: t.config(pinned: "SHA256:someoneElse"))
        await #expect(throws: VFSError.hostKeyChanged) { try await impostor.connect() }
    }

    @Test func wrongKeyIsAnAuthFailureAndClosedPortIsOffline() async throws {
        let keyURL = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-wrong-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: keyURL); try? FileManager.default.removeItem(atPath: keyURL.path + ".pub") }
        let gen = Process()
        gen.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        gen.arguments = ["-q", "-t", "ed25519", "-N", "", "-f", keyURL.path]
        try gen.run()
        gen.waitUntilExit()

        await #expect(throws: VFSError.authFailed) { try await SFTPProvider(config: t.config(key: keyURL.path)).connect() }
        await #expect(throws: VFSError.authFailed) { try await SFTPProvider(config: t.config(key: "/no/such/key")).connect() }
        await #expect(throws: VFSError.offline) { try await SFTPProvider(config: t.config(port: 1)).connect() }
    }
}
