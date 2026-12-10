import DualisKit
import Foundation
import Testing
import VFSCore
@testable import ProviderFTP

struct FTPListingParsing {
    @Test func unixListing() throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-08T12:00:00Z")!
        let text = """
        total 12
        drwxr-xr-x    2 1000     1000         4096 Dec 08 10:30 sub folder
        -rw-r--r--    1 1000     1000      3000000 Dec 07 18:30 data.bin
        lrwxrwxrwx    1 root     root           11 Jan 02  2024 link -> /etc/passwd
        -rwxr-x---    1 1000     1000            5 Dec 31 23:59 last year.txt
        drwxr-xr-x    2 1000     1000         4096 Dec 08 10:30 .
        """
        let e = FTPListing.parseUnix(Data(text.utf8), now: now)
        #expect(e.map(\.name) == ["sub folder", "data.bin", "link", "last year.txt"])
        #expect(e[0].isDirectory && e[0].mode == 0o755)
        #expect(e[1].size == 3_000_000 && e[1].kind == .file && e[1].mode == 0o644)
        #expect(e[1].modified == ISO8601DateFormatter().date(from: "2026-12-07T18:30:00Z")!.timeIntervalSince1970)
        #expect(e[2].isLink && e[2].modified == ISO8601DateFormatter().date(from: "2024-01-02T00:00:00Z")!.timeIntervalSince1970)
        // 31 December seen on 8 December cannot be this year's.
        #expect(e[3].modified == ISO8601DateFormatter().date(from: "2025-12-31T23:59:00Z")!.timeIntervalSince1970)
        #expect(e[3].mode == 0o750)
    }

    @Test func machineListing() throws {
        let text = "type=cdir;modify=20261208103000; .\r\ntype=dir;modify=20261208103000;UNIX.mode=0755; sub folder\r\n"
            + "Type=file;Size=42;Modify=20261207183000.123;UNIX.mode=0640; a;b = c.txt\r\n"
        let e = FTPListing.parseMLSD(Data(text.utf8))
        #expect(e.map(\.name) == ["sub folder", "a;b = c.txt"])
        #expect(e[0].isDirectory)
        #expect(e[1].size == 42 && e[1].mode == 0o640)
        #expect(e[1].modified == ISO8601DateFormatter().date(from: "2026-12-07T18:30:00Z")!.timeIntervalSince1970)
    }

    @Test func namesCannotSmuggleCommands() async throws {
        let p = FTPProvider(config: FTPConfig(host: "127.0.0.1", port: 1, user: "x", password: "x", connectTimeout: 1))
        await #expect(throws: VFSError.notFound) { try await p.mkdir("/a\r\nDELE /b") }
        await #expect(throws: VFSError.notFound) { try await p.rename("/a", to: "/b\nSITE CHMOD 777 /") }
    }
}

/// Integration tests. DUALIS_FTP_TEST="host:port:user" is a plain server, DUALIS_FTPS_TEST one that offers explicit TLS
/// with a self-signed certificate, DUALIS_FTPM_TEST one that supports MLSD; DUALIS_FTP_TEST_PASSWORD covers all three.
private func target(_ name: String) -> (host: String, port: Int, user: String, password: String)? {
    let env = ProcessInfo.processInfo.environment
    guard let raw = env[name], let password = env["DUALIS_FTP_TEST_PASSWORD"] else { return nil }
    let p = raw.split(separator: ":").map(String.init)
    guard p.count == 3, let port = Int(p[1]) else { return nil }
    return (p[0], port, p[2], password)
}

private func roundTrip(_ p: FTPProvider, home: String) async throws {
    #expect(try await p.connect() == nil)
    let base = home + "/rt \(UUID().uuidString.prefix(8)) ü#%"
    try await p.mkdir(base)
    await #expect(throws: VFSError.exists) { try await p.mkdir(base) }

    let payload = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    try await p.write(base + "/data.bin", offset: 0, data: payload.prefix(2_000_000))
    try await p.write(base + "/data.bin", offset: 2_000_000, data: payload.suffix(1_000_000))
    #expect(try await p.read(base + "/data.bin", offset: 0, length: 4 << 20) == payload)
    #expect(try await p.read(base + "/data.bin", offset: 1_000_000, length: 1_000_000) == payload[1_000_000..<2_000_000])
    #expect(try await p.read(base + "/data.bin", offset: 2_950_000, length: 100_000) == payload.suffix(50_000))
    #expect(try await p.read(base + "/data.bin", offset: 3_000_000, length: 10).isEmpty)
    try await p.write(base + "/data.bin", offset: 0, data: payload.prefix(10))
    #expect(try await p.stat(base + "/data.bin").size == 10)
    try await p.write(base + "/empty", offset: 0, data: Data())

    try await p.mkdir(base + "/sub")
    let byName = Dictionary(uniqueKeysWithValues: try await p.listAll(base).map { ($0.name, $0) })
    #expect(Set(byName.keys) == ["data.bin", "empty", "sub"])
    #expect(byName["data.bin"]?.kind == .file)
    #expect(byName["empty"]?.size == 0)
    #expect(byName["sub"]?.kind == .directory)
    #expect(abs((byName["data.bin"]?.modified ?? 0) - Date().timeIntervalSince1970) < 86_400)

    try await p.rename(base + "/data.bin", to: base + "/sub/moved.bin")
    await #expect(throws: VFSError.exists) { try await p.rename(base + "/empty", to: base + "/sub/moved.bin") }
    #expect(try await p.listAll(base + "/sub").map(\.name) == ["moved.bin"])
    await #expect(throws: (any Error).self) { try await p.remove(base + "/sub") }
    try await p.remove(base + "/sub/moved.bin")
    try await p.remove(base + "/sub")
    try await p.remove(base + "/empty")
    try await p.remove(base)
    await #expect(throws: VFSError.notFound) { try await p.listAll(base) }
    await #expect(throws: VFSError.notFound) { try await p.stat(base) }
    await p.disconnect()
}

@Suite(.enabled(if: target("DUALIS_FTP_TEST") != nil), .serialized)
struct FTPIntegration {
    private let t = target("DUALIS_FTP_TEST")!
    private let home = ProcessInfo.processInfo.environment["DUALIS_FTP_TEST_HOME"] ?? ""

    @Test func fullRoundTrip() async throws {
        try await roundTrip(FTPProvider(config: FTPConfig(host: t.host, port: t.port, user: t.user, password: t.password, stallTimeout: 5)), home: home)
    }

    @Test func failuresMapToVolumeStates() async throws {
        await #expect(throws: VFSError.authFailed) {
            try await FTPProvider(config: FTPConfig(host: t.host, port: t.port, user: t.user, password: "wrong-\(UUID().uuidString)")).connect()
        }
        await #expect(throws: VFSError.offline) { try await FTPProvider(config: FTPConfig(host: t.host, port: 1, user: "x", password: "x")).connect() }
        // Asking for TLS from a server that has none must fail, not continue in the clear.
        await #expect(throws: VFSError.untrusted) {
            try await FTPProvider(config: FTPConfig(host: t.host, port: t.port, user: t.user, password: t.password, security: .explicitTLS)).connect()
        }
    }
}

@Suite(.enabled(if: target("DUALIS_FTPS_TEST") != nil), .serialized)
struct FTPSIntegration {
    private let t = target("DUALIS_FTPS_TEST")!
    private let home = ProcessInfo.processInfo.environment["DUALIS_FTP_TEST_HOME"] ?? ""

    @Test func selfSignedCertificateIsRefusedUnlessAccepted() async throws {
        await #expect(throws: VFSError.untrusted) {
            try await FTPProvider(config: FTPConfig(host: t.host, port: t.port, user: t.user, password: t.password, security: .explicitTLS)).connect()
        }
        try await roundTrip(FTPProvider(config: FTPConfig(host: t.host, port: t.port, user: t.user, password: t.password, security: .explicitTLS,
                                                           acceptUntrustedCertificate: true, stallTimeout: 5)), home: home)
    }
}

@Suite(.enabled(if: target("DUALIS_FTPM_TEST") != nil), .serialized)
struct FTPMachineListingIntegration {
    private let t = target("DUALIS_FTPM_TEST")!

    @Test func listsThroughMLSD() async throws {
        let p = FTPProvider(config: FTPConfig(host: t.host, port: t.port, user: t.user, password: t.password, stallTimeout: 5))
        #expect(try await p.connect() == nil)
        let name = "mlsd \(UUID().uuidString.prefix(8)).txt"
        try await p.write("/" + name, offset: 0, data: Data("hello".utf8))
        let entry = try #require(try await p.listAll("/").first { $0.name == name })
        #expect(entry.size == 5 && entry.kind == .file)
        #expect(abs(entry.modified - Date().timeIntervalSince1970) < 120)
        #expect(try await p.read("/" + name, offset: 1, length: 3) == Data("ell".utf8))
        try await p.remove("/" + name)
        await p.disconnect()
    }
}
