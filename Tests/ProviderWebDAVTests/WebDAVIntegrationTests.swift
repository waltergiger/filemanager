import DualisKit
import Foundation
import Testing
import VFSCore
@testable import ProviderWebDAV

/// Integration tests against real WebDAV servers. DUALIS_DAV_TEST="host:port:user" is a plain-HTTP server,
/// DUALIS_DAVS_TEST="host:port:user" one with a self-signed certificate; DUALIS_DAV_TEST_PASSWORD is the throwaway
/// account's password for both. Skipped without them.
private func target(_ name: String) -> (host: String, port: Int, user: String, password: String)? {
    let env = ProcessInfo.processInfo.environment
    guard let raw = env[name], let password = env["DUALIS_DAV_TEST_PASSWORD"] else { return nil }
    let p = raw.split(separator: ":").map(String.init)
    guard p.count == 3, let port = Int(p[1]) else { return nil }
    return (p[0], port, p[2], password)
}

@Suite(.enabled(if: target("DUALIS_DAV_TEST") != nil), .serialized)
struct WebDAVIntegration {
    private let t = target("DUALIS_DAV_TEST")!

    private func provider(password: String? = nil, port: Int? = nil) -> WebDAVProvider {
        WebDAVProvider(config: WebDAVConfig(secure: false, host: t.host, port: port ?? t.port, user: t.user, password: password ?? t.password, requestTimeout: 5))
    }

    @Test func fullRoundTrip() async throws {
        let p = provider()
        #expect(try await p.connect() == nil)

        let base = "/rt \(UUID().uuidString.prefix(8)) ü#%"
        try await p.mkdir(base)
        await #expect(throws: VFSError.exists) { try await p.mkdir(base) }

        let payload = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try await p.write(base + "/data.bin", offset: 0, data: payload.prefix(2_000_000))
        try await p.write(base + "/data.bin", offset: 2_000_000, data: payload.suffix(1_000_000))
        // Nothing is on the server until the transfer is committed.
        await #expect(throws: VFSError.notFound) { try await p.stat(base + "/data.bin") }
        try await p.finishWrite(base + "/data.bin", commit: true)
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
        #expect(byName["data.bin"]?.kind == .file)
        #expect(byName["sub"]?.kind == .directory)
        #expect(abs((byName["data.bin"]?.modified ?? 0) - Date().timeIntervalSince1970) < 120)
        #expect(try await p.stat(base + "/sub").isDirectory)
        #expect(try await p.stat(base + "/data.bin").size == 3_000_000)
        await #expect(throws: VFSError.notDirectory) { try await p.listAll(base + "/data.bin") }

        #expect(try await p.copyNative(base + "/data.bin", to: base + "/sub/copy.bin", onBytes: { _ in }, isCancelled: { false }))
        #expect(try await p.read(base + "/sub/copy.bin", offset: 0, length: 4 << 20) == payload)

        try await p.rename(base + "/data.bin", to: base + "/sub/moved.bin")
        await #expect(throws: VFSError.exists) { try await p.rename(base + "/empty", to: base + "/sub/moved.bin") }
        #expect(Set(try await p.listAll(base + "/sub").map(\.name)) == ["moved.bin", "copy.bin"])
        await #expect(throws: VFSError.io(ENOTEMPTY)) { try await p.remove(base + "/sub") }
        try await p.remove(base + "/sub/moved.bin")
        try await p.remove(base + "/sub/copy.bin")
        try await p.remove(base + "/sub")
        try await p.remove(base + "/empty")
        try await p.remove(base)
        await #expect(throws: VFSError.notFound) { try await p.listAll(base) }
        await #expect(throws: VFSError.notFound) { try await p.stat(base) }
        await p.disconnect()
    }

    @Test func failuresMapToVolumeStates() async throws {
        await #expect(throws: VFSError.authFailed) { try await provider(password: "wrong-\(UUID().uuidString)").connect() }
        await #expect(throws: VFSError.offline) { try await provider(port: 1).connect() }
    }
}

@Suite(.enabled(if: target("DUALIS_DAVS_TEST") != nil), .serialized)
struct WebDAVCertificatePinning {
    private let t = target("DUALIS_DAVS_TEST")!

    private func provider(pinned: String?) -> WebDAVProvider {
        WebDAVProvider(config: WebDAVConfig(host: t.host, port: t.port, user: t.user, password: t.password, pinnedCertificate: pinned, requestTimeout: 5))
    }

    @Test func selfSignedCertificateIsPinnedOnFirstUse() async throws {
        let first = provider(pinned: nil)
        let fingerprint = try #require(try await first.connect())
        #expect(fingerprint.hasPrefix("SHA256:"))
        _ = try await first.listAll("/")

        let again = provider(pinned: fingerprint)
        #expect(try await again.connect() == fingerprint)

        // A server presenting any other certificate than the remembered one must be refused before sign-in.
        await #expect(throws: VFSError.hostKeyChanged) { try await provider(pinned: "SHA256:somebody-else").connect() }
    }
}
