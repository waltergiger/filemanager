import DualisKit
import Foundation
import Testing
import VFSCore
@testable import ProviderArchive

private func run(_ tool: String, _ args: [String], in dir: URL) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    p.currentDirectoryURL = dir
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    #expect(p.terminationStatus == 0)
}

// Windows ships bsdtar, which also writes zip files (-a picks the format from the file name); there is no zip tool.
#if os(Windows)
private let tar = "C:\\Windows\\System32\\tar.exe"
private let zipTool = (tar, ["-a", "-cf", "a.zip", "tree"])
private let tarRewritesNames = false
#else
private let tarRewritesNames = true
private let tar = "/usr/bin/tar"
private let zipTool = ("/usr/bin/zip", ["-qr", "a.zip", "tree"])
#endif

struct ArchiveAsFolder {
    private let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })

    private func makeTree() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-arctest-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("tree/docs/deep"), withIntermediateDirectories: true)
        try payload.write(to: root.appendingPathComponent("tree/big.bin"))
        try Data("hello".utf8).write(to: root.appendingPathComponent("tree/docs/note ü.txt"))
        try Data("deep".utf8).write(to: root.appendingPathComponent("tree/docs/deep/x.txt"))
        try Data().write(to: root.appendingPathComponent("tree/empty"))
        return root
    }

    private func check(_ archive: URL) async throws {
        let p = ArchiveProvider(archivePath: archive.path)
        #expect(try await p.listAll("/").map(\.name) == ["tree"])
        let top = Dictionary(uniqueKeysWithValues: try await p.listAll("/tree").map { ($0.name, $0) })
        #expect(Set(top.keys) == ["big.bin", "docs", "empty"])
        #expect(top["big.bin"]?.size == 300_000 && top["big.bin"]?.kind == .file)
        #expect(top["docs"]?.isDirectory == true)
        #expect(abs((top["big.bin"]?.modified ?? 0) - Date().timeIntervalSince1970) < 120)
        #expect(try await p.stat("/tree/docs/note ü.txt").size == 5)
        #expect(try await p.stat("/").isDirectory)

        #expect(try await p.read("/tree/docs/note ü.txt", offset: 0, length: 100) == Data("hello".utf8))
        #expect(try await p.read("/tree/big.bin", offset: 0, length: 1 << 20) == payload)
        #expect(try await p.read("/tree/big.bin", offset: 299_990, length: 100) == payload.suffix(10))
        #expect(try await p.read("/tree/docs/deep/x.txt", offset: 1, length: 2) == Data("ee".utf8))
        #expect(try await p.read("/tree/empty", offset: 0, length: 10).isEmpty)

        await #expect(throws: VFSError.notFound) { try await p.stat("/tree/nope") }
        await #expect(throws: VFSError.notFound) { try await p.listAll("/nope") }
        await #expect(throws: VFSError.notDirectory) { try await p.listAll("/tree/big.bin") }
        await #expect(throws: VFSError.unsupported) { try await p.mkdir("/tree/new") }
        await #expect(throws: VFSError.unsupported) { try await p.remove("/tree/empty") }
        await #expect(throws: VFSError.unsupported) { try await p.write("/tree/empty", offset: 0, data: Data([1])) }
    }

    @Test func zip() async throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        try run(zipTool.0, zipTool.1, in: root)
        try await check(root.appendingPathComponent("a.zip"))
    }

    @Test func compressedTar() async throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        try run(tar, ["-czf", "a.tar.gz", "tree"], in: root)
        try await check(root.appendingPathComponent("a.tar.gz"))
    }

    // The tar that comes with Windows is built without the -s option this test makes its hostile names with.
    @Test(.enabled(if: tarRewritesNames)) func hostileNamesStayInsideTheArchive() async throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        // -P keeps the leading "/" and the ".." in the stored names, as a malicious archive would.
        try run(tar, ["-cPf", "evil.tar", "-s", "|tree/empty|../../escaped|", "-s", "|tree/big.bin|/abs/big.bin|", "tree/empty", "tree/big.bin", "tree/docs"], in: root)
        let p = ArchiveProvider(archivePath: root.appendingPathComponent("evil.tar").path)
        let names = Set(try await p.listAll("/").map(\.name))
        #expect(names == ["abs", "tree"])
        #expect(try await p.read("/abs/big.bin", offset: 0, length: 10) == payload.prefix(10))
    }

    @Test func notAnArchive() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-plain-\(UUID().uuidString.prefix(8)).zip")
        try Data("just text".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: VFSError.self) { try await ArchiveProvider(archivePath: file.path).listAll("/") }
        await #expect(throws: VFSError.notFound) { try await ArchiveProvider(archivePath: "/nonexistent/x.zip").listAll("/") }
    }
}
