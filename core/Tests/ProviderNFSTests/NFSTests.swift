import Foundation
import ProviderNFS
import Testing
import VFSCore

/// Needs a server: DUALIS_NFS_TEST=host:port:/export, plus DUALIS_NFS_TEST_MOUNT=port when the mount service has its own (see docs/context/ENVIRONMENT.md for a throwaway container).
private func target(version: Int = 3) -> NFSConfig? {
    guard let spec = ProcessInfo.processInfo.environment["DUALIS_NFS_TEST"] else { return nil }
    let parts = spec.split(separator: ":", maxSplits: 2).map(String.init)
    guard parts.count == 3, let port = Int(parts[1]) else { return nil }
    var config = NFSConfig(host: parts[0], port: port, export: parts[2], version: version)
    config.mountPort = ProcessInfo.processInfo.environment["DUALIS_NFS_TEST_MOUNT"].flatMap { Int($0) }
    return config
}

/// DUALIS_NFS_TEST_VERSIONS=3 limits the run to the versions the server speaks (Tests/Support/nfs3_test_server.py has only 3).
private let versions: [Int] = ProcessInfo.processInfo.environment["DUALIS_NFS_TEST_VERSIONS"]?.split(separator: ",").compactMap { Int($0) } ?? [3, 4]

struct NFSParsing {
    @Test func userAndGroupNumbers() {
        #expect(NFSConfig.ids("1026:100").uid == 1026 && NFSConfig.ids("1026:100").gid == 100)
        #expect(NFSConfig.ids("1026").uid == 1026 && NFSConfig.ids("1026").gid == nil)
        #expect(NFSConfig.ids("").uid == nil && NFSConfig.ids("walter").uid == nil)
    }

    @Test func aDeadServerIsReportedQuickly() async {
        let p = NFSProvider(config: NFSConfig(host: "127.0.0.1", port: 1, export: "/x", connectTimeout: .seconds(2)))
        let started = ContinuousClock.now
        await #expect(throws: VFSError.offline) { try await p.connect() }
        #expect(ContinuousClock.now - started < .seconds(3))
        await #expect(throws: VFSError.offline) { try await p.listAll("/") }
    }
}

@Suite(.enabled(if: target() != nil))
struct NFSAgainstAServer {
    @Test(arguments: versions) func filesAndFoldersRoundTrip(version: Int) async throws {
        let p = NFSProvider(config: target(version: version)!)
        _ = try await p.connect()
        let dir = "/dualis-\(UUID().uuidString.prefix(8))"
        try await p.mkdir(dir)
        await #expect(throws: VFSError.exists) { try await p.mkdir(dir) }

        let body = Data((0..<2_500_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try await p.write(dir + "/blob.bin", offset: 0, data: body.prefix(1_000_000))
        try await p.write(dir + "/blob.bin", offset: 1_000_000, data: body.suffix(1_500_000))
        try await p.finishWrite(dir + "/blob.bin", commit: true)
        try await p.setModified(dir + "/blob.bin", to: 1_700_000_000)

        let entry = try await p.stat(dir + "/blob.bin")
        #expect(entry.kind == .file && entry.size == 2_500_000 && entry.modified == 1_700_000_000)
        #expect(try await p.read(dir + "/blob.bin", offset: 999_990, length: 20) == body.subdata(in: 999_990..<1_000_010))
        #expect(try await p.read(dir + "/blob.bin", offset: 2_499_990, length: 100).count == 10)
        var all = Data()
        while true {
            let chunk = try await p.read(dir + "/blob.bin", offset: Int64(all.count), length: 1 << 20)
            if chunk.isEmpty { break }
            all.append(chunk)
        }
        #expect(all == body)

        // Starting over at offset 0 replaces the file instead of leaving the old tail.
        try await p.write(dir + "/blob.bin", offset: 0, data: Data("short".utf8))
        #expect(try await p.stat(dir + "/blob.bin").size == 5)

        try await p.mkdir(dir + "/sub")
        try await p.write(dir + "/sub/häuser 日本.txt", offset: 0, data: Data("x".utf8))
        let listed = try await p.listAll(dir)
        #expect(listed.map(\.name).sorted() == ["blob.bin", "sub"])
        #expect(listed.first { $0.name == "sub" }?.isDirectory == true)
        #expect(try await p.listAll(dir + "/sub").map(\.name) == ["häuser 日本.txt"])

        try await p.rename(dir + "/blob.bin", to: dir + "/sub/moved.bin")
        await #expect(throws: VFSError.notFound) { try await p.stat(dir + "/blob.bin") }
        await #expect(throws: VFSError.io(ENOTEMPTY)) { try await p.remove(dir + "/sub") }
        await #expect(throws: VFSError.notFound) { try await p.listAll(dir + "/nope") }
        try await p.remove(dir + "/sub/moved.bin")
        try await p.remove(dir + "/sub/häuser 日本.txt")
        try await p.remove(dir + "/sub")
        try await p.remove(dir)
        await p.disconnect()
        await #expect(throws: VFSError.offline) { try await p.stat("/") }
    }

    @Test func aMissingExportIsRefused() async {
        var config = target()!
        config.export = "/no-such-export"
        await #expect(throws: VFSError.self) { try await NFSProvider(config: config).connect() }
    }
}
