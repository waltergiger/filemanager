import DualisKit
import Foundation
import ServiceAPI
import Testing
import Volumes

private func finished(_ service: InProcessService, _ id: UInt64) async -> JobSnapshot? {
    for await jobs in await service.jobUpdates() {
        if let job = jobs.first(where: { $0.id == id }), !job.isActive { return job }
    }
    return nil
}

private func settled(_ service: InProcessService, _ id: String) async -> VolumeState? {
    for await statuses in await service.volumeUpdates() {
        if let s = statuses.first(where: { $0.id == id }), s.state != .unknown, s.state != .connecting { return s.state }
    }
    return nil
}

private func scratchTree() throws -> (root: URL, big: Data) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-m3-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("out/tree/nested"), withIntermediateDirectories: true)
    let big = Data((0..<2_500_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    try big.write(to: root.appendingPathComponent("out/tree/big.bin"))
    try Data("hello".utf8).write(to: root.appendingPathComponent("out/tree/nested/note.txt"))
    try Data().write(to: root.appendingPathComponent("out/tree/nested/empty"))
    return (root, big)
}

/// Volume → probe → copy up → list → copy back → delete, through the same door the UI uses.
private func thereAndBack(_ record: VolumeRecord, secret: String, home: String) async throws {
    let (root, big) = try scratchTree()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = InProcessService(supportDir: root.appendingPathComponent("support"), secrets: MemorySecretStore())
    await service.addVolume(record, secret: secret)
    #expect(await settled(service, record.id) == .online)

    let base = VFSPath(volume: record.id, path: home + "/e2e-\(UUID().uuidString.prefix(8))")
    try await service.makeDirectory(base)
    let up = await service.submit(JobRequest(kind: .copy, sources: [VFSPath(path: root.appendingPathComponent("out/tree").path)], destination: base))
    let upResult = try #require(await finished(service, up))
    #expect(upResult.state == .finished && upResult.errors.isEmpty)

    let remoteTree = base.appending("tree")
    let listed = try await service.list(remoteTree)
    #expect(Set(listed.entries.map(\.name)) == ["big.bin", "nested"])
    #expect(listed.entries.first { $0.name == "big.bin" }?.size == 2_500_000)
    #expect(Set(try await service.list(remoteTree.appending("nested")).entries.map(\.name)) == ["note.txt", "empty"])

    // A second copy with "skip" must leave everything alone; with "overwrite" it must replace the files.
    let again = await service.submit(JobRequest(kind: .copy, sources: [VFSPath(path: root.appendingPathComponent("out/tree").path)], destination: base, conflict: .skip))
    #expect(try #require(await finished(service, again)).errors.isEmpty)
    try Data("changed".utf8).write(to: root.appendingPathComponent("out/tree/nested/note.txt"))
    let over = await service.submit(JobRequest(kind: .copy, sources: [VFSPath(path: root.appendingPathComponent("out/tree/nested/note.txt").path)],
                                               destination: remoteTree.appending("nested"), conflict: .overwrite))
    #expect(try #require(await finished(service, over)).errors.isEmpty)
    #expect(try await service.readHead(remoteTree.appending("nested").appending("note.txt"), maxBytes: 64) == Data("changed".utf8))

    let back = root.appendingPathComponent("back")
    try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
    let down = await service.submit(JobRequest(kind: .copy, sources: [remoteTree], destination: VFSPath(path: back.path)))
    #expect(try #require(await finished(service, down)).errors.isEmpty)
    #expect(try Data(contentsOf: back.appendingPathComponent("tree/big.bin")) == big)
    #expect(FileManager.default.fileExists(atPath: back.appendingPathComponent("tree/nested/empty").path))

    let wipe = await service.submit(JobRequest(kind: .delete(toTrash: false), sources: [base]))
    #expect(try #require(await finished(service, wipe)).errors.isEmpty)
    await #expect(throws: VFSError.notFound) { try await service.stat(base) }
    await service.removeVolume(record.id)
}

private func server(_ name: String, password: String) -> (host: String, port: Int, user: String, password: String)? {
    let env = ProcessInfo.processInfo.environment
    guard let raw = env[name], let secret = env[password] else { return nil }
    let p = raw.split(separator: ":").map(String.init)
    guard p.count == 3, let port = Int(p[1]) else { return nil }
    return (p[0], port, p[2], secret)
}

@Suite(.serialized)
struct M3EndToEnd {
    @Test(.enabled(if: server("DUALIS_DAV_TEST", password: "DUALIS_DAV_TEST_PASSWORD") != nil))
    func webdav() async throws {
        let t = server("DUALIS_DAV_TEST", password: "DUALIS_DAV_TEST_PASSWORD")!
        var record = VolumeRecord(name: "dav", proto: .webdav, host: t.host, port: t.port, user: t.user, auth: .password)
        record.plainHTTP = true
        try await thereAndBack(record, secret: t.password, home: "")
    }

    @Test(.enabled(if: server("DUALIS_FTP_TEST", password: "DUALIS_FTP_TEST_PASSWORD") != nil))
    func ftp() async throws {
        let t = server("DUALIS_FTP_TEST", password: "DUALIS_FTP_TEST_PASSWORD")!
        let home = ProcessInfo.processInfo.environment["DUALIS_FTP_TEST_HOME"] ?? ""
        try await thereAndBack(VolumeRecord(name: "ftp", proto: .ftp, host: t.host, port: t.port, user: t.user, path: home.isEmpty ? "/" : home, auth: .password),
                               secret: t.password, home: home)
    }

    @Test func archiveUnpacksThroughTheEngine() async throws {
        let (root, big) = try scratchTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = Process()
        #if os(Windows)
        // Windows has no zip tool; its bsdtar writes zip files when -a sees the name.
        zip.executableURL = URL(fileURLWithPath: "C:\\Windows\\System32\\tar.exe")
        zip.arguments = ["-a", "-cf", "a.zip", "tree"]
        #else
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-qr", "a.zip", "tree"]
        #endif
        zip.currentDirectoryURL = root.appendingPathComponent("out")
        try zip.run()
        zip.waitUntilExit()

        let service = InProcessService(supportDir: root.appendingPathComponent("support"), secrets: MemorySecretStore())
        let inside = VFSPath.archive(root.appendingPathComponent("out/a.zip").path)
        #expect(try await service.list(inside).entries.map(\.name) == ["tree"])
        #expect(try await service.readHead(inside.appending("tree").appending("nested").appending("note.txt"), maxBytes: 64) == Data("hello".utf8))

        let dest = root.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let job = await service.submit(JobRequest(kind: .copy, sources: [inside.appending("tree")], destination: VFSPath(path: dest.path)))
        let result = try #require(await finished(service, job))
        #expect(result.state == .finished && result.errors.isEmpty)
        #expect(try Data(contentsOf: dest.appendingPathComponent("tree/big.bin")) == big)
        #expect(try Data(contentsOf: dest.appendingPathComponent("tree/nested/note.txt")) == Data("hello".utf8))
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("tree/nested/empty").path))

        // Archives are read-only: deleting inside one must fail and leave the archive file untouched.
        let wipe = await service.submit(JobRequest(kind: .delete(toTrash: false), sources: [inside.appending("tree").appending("big.bin")]))
        #expect(try #require(await finished(service, wipe)).errors.isEmpty == false)
        #expect(try await service.list(inside.appending("tree")).entries.contains { $0.name == "big.bin" })
    }
}

struct VolumeURLParsing {
    @Test func schemesMapToProtocols() throws {
        let dav = try #require(VolumeRecord.parse("https://me@cloud.example.net/remote.php/dav/files/me"))
        #expect(dav.proto == .webdav && dav.port == 443 && dav.plainHTTP == nil && dav.path == "/remote.php/dav/files/me" && dav.auth == .password)
        let plain = try #require(VolumeRecord.parse("http://nas.local:5005/share"))
        #expect(plain.proto == .webdav && plain.port == 5005 && plain.plainHTTP == true)
        #expect(VolumeRecord.parse("http://nas.local/x")?.port == 80)
        let ftps = try #require(VolumeRecord.parse("ftps://me@files.example.net/pub"))
        #expect(ftps.proto == .ftps && ftps.port == 21)
        let rclone = try #require(VolumeRecord.parse("rclone://gdrive/Projects"))
        #expect(rclone.proto == .rclone && rclone.host == "gdrive" && rclone.path == "/Projects" && rclone.url == "rclone://gdrive/Projects")
        // A password in a pasted URL never reaches the record, and so never reaches volumes.json.
        let withSecret = try #require(VolumeRecord.parse("ftp://me:hunter2@files.example.net/"))
        #expect(!withSecret.url.contains("hunter2"))
        #expect(VFSPath.isArchiveName("a.tar.gz") && VFSPath.isArchiveName("B.ZIP") && !VFSPath.isArchiveName("notes.gz") && !VFSPath.isArchiveName(".zip"))
    }
}
