import DualisKit
import Foundation
import Testing
import VFSCore
@testable import ProviderSMB

/// Integration tests against a real SMB server. Set DUALIS_SMB_TEST to "host:port:user:share" and DUALIS_SMB_TEST_PASSWORD
/// to the throwaway account's password; skipped otherwise. The password is never part of the repository.
private struct Target {
    let host: String, port: Int, user: String, share: String, password: String

    static let current: Target? = {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["DUALIS_SMB_TEST"], let password = env["DUALIS_SMB_TEST_PASSWORD"] else { return nil }
        let p = raw.split(separator: ":").map(String.init)
        guard p.count == 4, let port = Int(p[1]) else { return nil }
        return Target(host: p[0], port: port, user: p[2], share: p[3], password: password)
    }()

    func config(password: String? = nil, port: Int? = nil, share: String?? = nil, encrypt: Bool = false) -> SMBConfig {
        SMBConfig(host: host, port: port ?? self.port, user: user, password: password ?? self.password,
                  initialShare: share ?? self.share, requireEncryption: encrypt, connectTimeout: .seconds(2))
    }
}

@Suite(.enabled(if: Target.current != nil), .serialized)
struct SMBIntegration {
    private let t = Target.current!

    @Test func fullRoundTrip() async throws {
        let p = SMBProvider(config: t.config())
        #expect(try await p.connect() == nil)

        let base = "/\(t.share)/rt-\(UUID().uuidString.prefix(8))"
        try await p.mkdir(base)
        await #expect(throws: VFSError.exists) { try await p.mkdir(base) }

        let payload = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try await p.write(base + "/data.bin", offset: 0, data: payload.prefix(2_000_000))
        try await p.write(base + "/data.bin", offset: 2_000_000, data: payload.suffix(1_000_000))
        #expect(try await p.read(base + "/data.bin", offset: 0, length: 4 << 20) == payload)
        #expect(try await p.read(base + "/data.bin", offset: 2_950_000, length: 100_000) == payload.suffix(50_000))
        #expect(try await p.read(base + "/data.bin", offset: 3_000_000, length: 10).isEmpty)

        // Offset 0 starts the file over, also when it already exists and the new content is shorter or empty.
        try await p.write(base + "/data.bin", offset: 0, data: payload.prefix(10))
        #expect(try await p.stat(base + "/data.bin").size == 10)
        try await p.write(base + "/empty", offset: 0, data: Data())
        #expect(try await p.stat(base + "/empty").size == 0)
        try await p.write(base + "/data.bin", offset: 0, data: payload)

        try await p.mkdir(base + "/sub")
        let byName = Dictionary(uniqueKeysWithValues: try await p.listAll(base).map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["data.bin", "empty", "sub"])
        #expect(byName["data.bin"]?.size == 3_000_000)
        #expect(byName["data.bin"]?.kind == .file)
        #expect(byName["sub"]?.kind == .directory)
        #expect(abs((byName["data.bin"]?.modified ?? 0) - Date().timeIntervalSince1970) < 120)
        #expect(try await p.stat(base + "/sub").isDirectory)
        #expect(try await p.stat(base + "/data.bin").name == "data.bin")

        // No server-side copy yet: the engine must get "not handled" and stream the file itself.
        #expect(try await p.copyNative(base + "/data.bin", to: base + "/sub/copy.bin", onBytes: { _ in }, isCancelled: { false }) == false)
        try await p.write(base + "/sub/copy.bin", offset: 0, data: payload.prefix(5))

        try await p.rename(base + "/data.bin", to: base + "/sub/moved.bin")
        #expect(Set(try await p.listAll(base + "/sub").map(\.name)) == ["moved.bin", "copy.bin"])
        await #expect(throws: VFSError.io(EXDEV)) { try await p.rename(base + "/empty", to: "/other/empty") }
        await #expect(throws: (any Error).self) { try await p.remove(base + "/sub") }
        try await p.remove(base + "/sub/moved.bin")
        try await p.remove(base + "/sub/copy.bin")
        try await p.remove(base + "/sub")
        try await p.remove(base + "/empty")
        try await p.remove(base)
        await #expect(throws: VFSError.notFound) { try await p.listAll(base) }
        await #expect(throws: VFSError.notFound) { try await p.stat(base) }
        await p.disconnect()
    }

    @Test func rootListsShares() async throws {
        let p = SMBProvider(config: t.config(share: .some(nil)))
        #expect(try await p.connect() == nil)
        #expect(try await p.listAll("/").contains { $0.name == t.share && $0.isDirectory })
        #expect(try await p.stat("/").isDirectory)
        #expect(try await p.stat("/" + t.share).isDirectory)
        await #expect(throws: VFSError.permissionDenied) { try await p.mkdir("/newshare") }
        await p.disconnect()
    }

    @Test func encryptedSessionWorks() async throws {
        let p = SMBProvider(config: t.config(encrypt: true))
        #expect(try await p.connect() == nil)
        _ = try await p.listAll("/" + t.share)
        await p.disconnect()
    }

    @Test func failuresMapToVolumeStates() async throws {
        await #expect(throws: VFSError.authFailed) { try await SMBProvider(config: t.config(password: "wrong-\(UUID().uuidString)")).connect() }
        await #expect(throws: VFSError.authFailed) { try await SMBProvider(config: t.config(password: "wrong", share: .some(nil))).connect() }
        await #expect(throws: (any Error).self) { try await SMBProvider(config: t.config(share: "no-such-share")).connect() }

        let started = Date()
        await #expect(throws: VFSError.self) { try await SMBProvider(config: t.config(port: 1)).connect() }
        // 203.0.113.0/24 is reserved for documentation, so nothing answers: the probe must give up at its deadline.
        let dead = SMBProvider(config: SMBConfig(host: "203.0.113.1", user: "x", password: "x", initialShare: "s", connectTimeout: .seconds(2)))
        await #expect(throws: VFSError.self) { try await dead.connect() }
        #expect(Date().timeIntervalSince(started) < 6)
    }
}

#if os(Windows)
/// Against this PC's own file sharing, as the person signed in to Windows (no password involved). Needs the "Users"
/// share Windows offers by default and the temporary folder below it; returns early where either is missing.
@Suite(.serialized)
struct SMBThroughWindowsClient {
    private static func scratch() -> String? {
        let temp = FileManager.default.temporaryDirectory.path.replacingOccurrences(of: "\\", with: "/")
        guard let cut = temp.range(of: ":/Users/", options: .caseInsensitive) else { return nil }
        let inner = temp[cut.upperBound...].split(separator: "/").joined(separator: "/")
        return "/Users/" + inner + "/dualis-smb-" + UUID().uuidString.prefix(8)
    }

    @Test func roundTripOnThisPC() async throws {
        let p = SMBProvider(config: SMBConfig(host: "localhost", user: "", password: "", connectTimeout: .seconds(2)))
        guard (try? await p.connect()) != nil, try await p.listAll("/").contains(where: { $0.name == "Users" && $0.isDirectory }),
              let base = Self.scratch() else { return }
        #expect(try await p.stat("/").isDirectory)
        #expect(try await p.stat("/Users").name == "Users")
        try await p.mkdir(base)
        await #expect(throws: VFSError.exists) { try await p.mkdir(base) }
        let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try await p.write(base + "/data ü.bin", offset: 0, data: payload.prefix(200_000))
        try await p.write(base + "/data ü.bin", offset: 200_000, data: payload.suffix(100_000))
        try await p.finishWrite(base + "/data ü.bin", commit: true)
        #expect(try await p.read(base + "/data ü.bin", offset: 0, length: 1 << 20) == payload)
        #expect(try await p.read(base + "/data ü.bin", offset: 250_000, length: 100_000) == payload.suffix(50_000))
        #expect(try await p.stat(base + "/data ü.bin").size == 300_000)
        try await p.setModified(base + "/data ü.bin", to: 1_700_000_000)
        #expect(try await p.stat(base + "/data ü.bin").modified == 1_700_000_000)
        try await p.mkdir(base + "/sub")
        try await p.rename(base + "/data ü.bin", to: base + "/sub/moved.bin")
        #expect(try await p.listAll(base).map(\.name) == ["sub"])
        #expect(try await p.listAll(base + "/sub").map(\.name) == ["moved.bin"])
        await #expect(throws: VFSError.io(EXDEV)) { try await p.rename(base + "/sub/moved.bin", to: "/Other/moved.bin") }
        await #expect(throws: VFSError.permissionDenied) { try await p.mkdir("/NewShare") }
        await #expect(throws: VFSError.permissionDenied) { try await p.remove("/Users") }
        await #expect(throws: (any Error).self) { try await p.remove(base + "/sub") }
        try await p.remove(base + "/sub/moved.bin")
        try await p.remove(base + "/sub")
        try await p.remove(base)
        await #expect(throws: VFSError.notFound) { try await p.stat(base) }
        await p.disconnect()
    }

    @Test func failuresMapToVolumeStates() async throws {
        // Demanding encryption cannot be honoured through the system's client, so it is refused, not ignored.
        await #expect(throws: VFSError.untrusted) {
            try await SMBProvider(config: SMBConfig(host: "localhost", user: "", password: "", requireEncryption: true)).connect()
        }
        await #expect(throws: VFSError.unsupported) { try await SMBProvider(config: SMBConfig(host: "localhost", port: 4450, user: "", password: "")).connect() }
        // 192.0.2.0/24 is reserved for documentation: nothing answers there.
        await #expect(throws: VFSError.offline) {
            try await SMBProvider(config: SMBConfig(host: "192.0.2.1", user: "", password: "", connectTimeout: .seconds(1))).connect()
        }
        let p = SMBProvider(config: SMBConfig(host: "localhost", user: "", password: "", initialShare: "dualis-no-such-share", connectTimeout: .seconds(2)))
        await #expect(throws: VFSError.notFound) { try await p.connect() }
    }
}
#endif
