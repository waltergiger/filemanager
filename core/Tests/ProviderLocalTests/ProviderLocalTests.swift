import DualisKit
import Foundation
import Testing
import VFSCore
@testable import ProviderLocal

private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func bulkListingMatchesFileManager() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let fm = FileManager.default
    try Data(repeating: 7, count: 1234).write(to: dir.appendingPathComponent("data.bin"))
    try Data().write(to: dir.appendingPathComponent(".hidden"))
    try Data("x".utf8).write(to: dir.appendingPathComponent("ünïcode name.txt"))
    try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: dir.path + "/link-to-sub", withDestinationPath: dir.path + "/sub")
    try fm.createSymbolicLink(atPath: dir.path + "/dangling", withDestinationPath: dir.path + "/nope")
    try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: dir.path + "/data.bin")

    let entries = try await LocalProvider().listAll(dir.path)
    let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })

    #expect(Set(byName.keys) == Set(try fm.contentsOfDirectory(atPath: dir.path)))
    #expect(byName["data.bin"]?.size == 1234)
    #expect(byName["data.bin"]?.kind == .file)
    #expect(byName["data.bin"]?.mode == 0o640)
    #expect(byName["sub"]?.kind == .directory)
    #expect(byName["link-to-sub"]?.kind == .directory)
    #expect(byName["link-to-sub"]?.isLink == true)
    #expect(byName["dangling"]?.isLink == true)
    #expect(byName["dangling"]?.kind == .other)
    #expect(byName["ünïcode name.txt"]?.size == 1)

    let mtime = try #require(fm.attributesOfItem(atPath: dir.path + "/data.bin")[.modificationDate] as? Date)
    #expect(abs((byName["data.bin"]?.modified ?? 0) - mtime.timeIntervalSince1970) < 0.001)
}

@Test func listingSpansManyBatches() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let count = 5000
    for i in 0..<count {
        FileManager.default.createFile(atPath: dir.path + "/file-with-a-fairly-long-name-to-fill-buffers-\(i).dat", contents: nil)
    }
    var batches = 0
    var total = 0
    for try await batch in LocalProvider().list(dir.path) {
        batches += 1
        total += batch.count
    }
    #expect(total == count)
    #expect(batches > 1)
}

@Test func errorsAreMappedNotThrownRaw() async throws {
    let provider = LocalProvider()
    await #expect(throws: VFSError.notFound) { try await provider.listAll("/definitely/not/here") }
    await #expect(throws: VFSError.notDirectory) { try await provider.listAll("/etc/hosts") }
    await #expect(throws: VFSError.notFound) { try await provider.stat("/definitely/not/here") }
    #expect(try await provider.stat("/usr").kind == .directory)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["DUALIS_BENCH"] != nil))
func benchmark100kEntries() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    for i in 0..<100_000 {
        FileManager.default.createFile(atPath: dir.path + "/f\(i).txt", contents: nil)
    }
    _ = try await LocalProvider().listAll(dir.path)
    let clock = ContinuousClock()
    var entries: [Entry] = []
    let listTime = try await clock.measure { entries = try await LocalProvider().listAll(dir.path) }
    print("BENCH list 100k: \(listTime)")
    #expect(entries.count == 100_000)
}

#if os(Windows)
import WinSDK

@Test func windowsAttributesBecomeFlags() async throws {
    let dir = try makeTempDir()
    defer {
        // A read-only file cannot be deleted until the attribute is taken off again.
        _ = (dir.path + "/locked.txt").withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_NORMAL)) }
        try? FileManager.default.removeItem(at: dir)
    }
    for name in ["plain.txt", "secret.txt", "locked.txt"] { FileManager.default.createFile(atPath: dir.path + "/" + name, contents: Data("x".utf8)) }
    #expect((dir.path + "/secret.txt").withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM)) })
    #expect((dir.path + "/locked.txt").withCString(encodedAs: UTF16.self) { SetFileAttributesW($0, DWORD(FILE_ATTRIBUTE_READONLY)) })

    let byName = Dictionary(uniqueKeysWithValues: try await LocalProvider().listAll(dir.path).map { ($0.name, $0) })
    #expect(byName["plain.txt"]?.flags == [])
    #expect(byName["secret.txt"]?.flags == [.hidden, .system])
    #expect(byName["secret.txt"]?.isHidden == true)
    #expect(byName["locked.txt"]?.flags == [.readOnly])
    #expect(try await LocalProvider().stat(dir.path + "/secret.txt").flags == [.hidden, .system])
}
#endif
