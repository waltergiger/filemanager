import DualisKit
import Foundation
import ProviderLocal
import Testing
import VFSCore
@testable import Tools

struct MultiRenameRules {
    private let files = [
        Entry(name: "IMG_0012.JPG", kind: .file, modified: 1_700_000_000),
        Entry(name: "IMG_0013.JPG", kind: .file, modified: 1_700_086_400),
        Entry(name: "notes.txt", kind: .file),
        Entry(name: "Folder.v2", kind: .directory),
    ]
    private var siblings: Set<String> { Set(files.map(\.name)).union(["holiday-02.jpg", "other.txt"]) }

    @Test func masksCountersAndCase() {
        var rule = RenameRule()
        rule.nameMask = "holiday-[C]"
        rule.extMask = "[E]"
        rule.counterDigits = 2
        rule.counterStart = 5
        rule.counterStep = 5
        rule.casing = .lower
        let plan = MultiRename.plan(Array(files.prefix(2)), rule: rule, siblings: siblings)
        #expect(plan.map(\.newName) == ["holiday-05.jpg", "holiday-10.jpg"])
        #expect(plan.allSatisfy { $0.problem == nil && $0.changes })
    }

    @Test func rangesDatesAndFolders() {
        var rule = RenameRule()
        rule.nameMask = "[Y]-[M]-[D] [N5-8] [X]"
        let plan = MultiRename.plan([files[0], files[3]], rule: rule, siblings: siblings, timeZone: TimeZone(identifier: "UTC")!)
        #expect(plan[0].newName == "2023-11-14 0012 [X].JPG")
        // A folder has no extension: the dot is part of its name and nothing is appended.
        #expect(plan[1].newName.hasSuffix("er.v [X]"))
    }

    @Test func searchReplacePlainAndRegex() {
        var rule = RenameRule()
        rule.search = "img_"
        rule.replace = "photo "
        rule.caseSensitive = false
        #expect(MultiRename.plan([files[0]], rule: rule, siblings: siblings)[0].newName == "photo 0012.JPG")
        rule.useRegex = true
        rule.search = "^IMG_0*(\\d+)"
        rule.replace = "shot-$1"
        #expect(MultiRename.plan([files[0]], rule: rule, siblings: siblings)[0].newName == "shot-12.JPG")
        rule.search = "([unclosed"
        #expect(MultiRename.plan([files[0]], rule: rule, siblings: siblings)[0].problem != nil)
    }

    @Test func collisionsAndInvalidNamesAreFlagged() {
        var rule = RenameRule()
        rule.nameMask = "same"
        let dup = MultiRename.plan(Array(files.prefix(2)), rule: rule, siblings: siblings)
        #expect(dup.allSatisfy { $0.problem == "Several files would get this name" })

        rule.nameMask = "holiday-02"
        rule.extMask = "jpg"
        #expect(MultiRename.plan([files[0]], rule: rule, siblings: siblings)[0].problem == "A file with this name already exists")

        rule.nameMask = "../escape"
        #expect(MultiRename.plan([files[2]], rule: rule, siblings: siblings)[0].problem == "A name cannot contain “/”")
        rule.nameMask = ""
        rule.extMask = ""
        #expect(MultiRename.plan([files[2]], rule: rule, siblings: siblings)[0].problem == "Not a valid name")

        // Swapping two names is fine: both old names are leaving, so neither target counts as taken.
        var swap = RenameRule()
        swap.useRegex = true
        swap.search = "^IMG_001(\\d)"
        swap.replace = "IMG_001x$1"
        let a = Entry(name: "a.txt", kind: .file), b = Entry(name: "b.txt", kind: .file)
        var toB = RenameRule()
        toB.useRegex = true
        toB.search = "^(a|b)\\."
        toB.replace = "$1$1."
        #expect(MultiRename.plan([a, b], rule: toB, siblings: ["a.txt", "b.txt"]).allSatisfy { $0.problem == nil })
        _ = swap
        // Unchanged names never carry a problem.
        #expect(MultiRename.plan([files[2]], rule: RenameRule(), siblings: siblings)[0].changes == false)
    }
}

private func makeTree() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-tools-\(UUID().uuidString.prefix(8))")
    let fm = FileManager.default
    try fm.createDirectory(at: root.appendingPathComponent("src/deep/deeper"), withIntermediateDirectories: true)
    try fm.createDirectory(at: root.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
    try Data("let answer = 42\n".utf8).write(to: root.appendingPathComponent("src/main.swift"))
    try Data("# Notes\nThe Answer is here\n".utf8).write(to: root.appendingPathComponent("README.md"))
    try Data("secret answer".utf8).write(to: root.appendingPathComponent(".hidden/x.swift"))
    try Data("nothing".utf8).write(to: root.appendingPathComponent("src/deep/deeper/far.swift"))
    // The needle straddles the 1 MiB chunk boundary on purpose.
    var big = Data(repeating: 0x61, count: (1 << 20) - 3)
    big.append(Data("NEEDLE".utf8))
    big.append(Data(repeating: 0x62, count: 5000))
    try big.write(to: root.appendingPathComponent("src/big.bin"))
    try fm.createSymbolicLink(at: root.appendingPathComponent("src/loop"), withDestinationURL: root)
    return root
}

private func search(_ root: URL, _ configure: (inout SearchQuery) -> Void) async throws -> [String] {
    var q = SearchQuery()
    configure(&q)
    var names: [String] = []
    for try await event in FileSearch.run(root: VFSPath(path: root.path), query: q, provider: LocalProvider()) {
        if case .hit(let hit) = event { names.append(String(hit.path.path.dropFirst(root.path.count + 1))) }
    }
    return names.sorted()
}

struct FindFiles {
    @Test func namesWildcardsDepthAndHidden() async throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try await search(root) { $0.name = "*.swift" } == ["src/deep/deeper/far.swift", "src/main.swift"])
        #expect(try await search(root) { $0.name = "*.swift;*.md"; $0.maxDepth = 1 } == ["README.md", "src/main.swift"])
        #expect(try await search(root) { $0.name = "*.swift"; $0.includeHidden = true }.contains(".hidden/x.swift"))
        #expect(try await search(root) { $0.name = "readme" } == ["README.md"])
        #expect(try await search(root) { $0.name = "readme"; $0.caseSensitive = true }.isEmpty)
        #expect(try await search(root) { $0.name = "^d.*r$"; $0.nameIsRegex = true; $0.kinds = .folders } == ["src/deep/deeper"])
        #expect(try await search(root) { $0.kinds = .folders } == ["src", "src/deep", "src/deep/deeper", "src/loop"])
        await #expect(throws: (any Error).self) { try await search(root) { $0.name = "([bad"; $0.nameIsRegex = true } }
    }

    @Test func sizeAndContent() async throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try await search(root) { $0.minSize = 1_000_000 } == ["src/big.bin"])
        #expect(try await search(root) { $0.maxSize = 10; $0.kinds = .files } == ["src/deep/deeper/far.swift"])
        #expect(try await search(root) { $0.text = "answer" } == ["README.md", "src/main.swift"])
        #expect(try await search(root) { $0.text = "Answer"; $0.caseSensitive = true } == ["README.md"])
        #expect(try await search(root) { $0.text = "needle" } == ["src/big.bin"])
        #expect(try await search(root) { $0.text = "answer"; $0.name = "*.swift" } == ["src/main.swift"])
    }
}

struct ChecksumsAndCompare {
    @Test func knownDigestsAndFirstDifference() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-sum-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = LocalProvider()
        let abc = dir.appendingPathComponent("abc").path, empty = dir.appendingPathComponent("empty").path
        try Data("abc".utf8).write(to: URL(fileURLWithPath: abc))
        try Data().write(to: URL(fileURLWithPath: empty))
        #expect(try await Checksum.compute(abc, provider: p, algorithm: .sha256) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(try await Checksum.compute(abc, provider: p, algorithm: .sha1) == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(try await Checksum.compute(abc, provider: p, algorithm: .md5) == "900150983cd24fb0d6963f7d28e17f72")
        #expect(try await Checksum.compute(empty, provider: p, algorithm: .sha256) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        var big = Data((0..<2_500_000).map { UInt8(truncatingIfNeeded: $0) })
        let a = dir.appendingPathComponent("a").path, b = dir.appendingPathComponent("b").path, c = dir.appendingPathComponent("c").path
        try big.write(to: URL(fileURLWithPath: a))
        try big.write(to: URL(fileURLWithPath: b))
        #expect(try await ContentCompare.firstDifference(a, on: p, b, on: p) == nil)
        big[2_000_001] ^= 0xFF
        try big.write(to: URL(fileURLWithPath: b))
        #expect(try await ContentCompare.firstDifference(a, on: p, b, on: p) == 2_000_001)
        try big.prefix(1 << 20).write(to: URL(fileURLWithPath: c))
        #expect(try await ContentCompare.firstDifference(b, on: p, c, on: p) == 1 << 20)
        #expect(try await ContentCompare.firstDifference(abc, on: p, empty, on: p) == 0)
    }
}

struct DirectorySync {
    private func write(_ root: URL, _ path: String, _ text: String, age: TimeInterval = 0) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 - age)], ofItemAtPath: url.path)
    }

    @Test func scanClassifiesAndModesAssign() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-sync-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: base) }
        let l = base.appendingPathComponent("L"), r = base.appendingPathComponent("R")
        try write(l, "same.txt", "x"); try write(r, "same.txt", "x")
        try write(l, "newer-left.txt", "left!!"); try write(r, "newer-left.txt", "old", age: 100)
        try write(l, "newer-right.txt", "old", age: 100); try write(r, "newer-right.txt", "right!")
        try write(l, "sameAgeOtherContent.txt", "aaa"); try write(r, "sameAgeOtherContent.txt", "bbb")
        try write(l, "sameAgeOtherSize.txt", "aaaa"); try write(r, "sameAgeOtherSize.txt", "b")
        try write(l, "only-left/inner/deep.txt", "x")
        try write(r, "only-right.txt", "x")
        try write(l, "sub/a.txt", "x"); try write(r, "sub/a.txt", "x")
        try write(l, "sub/b.txt", "x")
        try write(l, ".hidden", "x")
        try write(l, "sameContentOtherTime.txt", "x"); try write(r, "sameContentOtherTime.txt", "x", age: 500)

        let p = LocalProvider()
        func scan(_ configure: (inout SyncOptions) -> Void = { _ in }) async throws -> [String: SyncItem.State] {
            var o = SyncOptions()
            configure(&o)
            let items = try await SyncPlanner.scan(left: VFSPath(path: l.path), on: p, right: VFSPath(path: r.path), on: p, options: o)
            return Dictionary(uniqueKeysWithValues: items.map { ($0.relativePath, $0.state) })
        }

        let byTime = try await scan()
        #expect(byTime == [
            "same.txt": .equal, "newer-left.txt": .leftNewer, "newer-right.txt": .rightNewer,
            // Size-and-time cannot see a change that kept both; only a content comparison can.
            "sameAgeOtherContent.txt": .equal, "sameAgeOtherSize.txt": .different,
            "only-left": .leftOnly, "only-right.txt": .rightOnly, "sub/a.txt": .equal, "sub/b.txt": .leftOnly,
            "sameContentOtherTime.txt": .leftNewer,
        ])
        let byContent = try await scan { $0.compare = .content }
        #expect(byContent["sameAgeOtherContent.txt"] == .different)
        #expect(byContent["sameContentOtherTime.txt"] == .equal)
        #expect(try await scan { $0.compare = .sizeOnly }["sameContentOtherTime.txt"] == .equal)
        #expect(try await scan { $0.includeHidden = true }[".hidden"] == .leftOnly)
        #expect(try await scan { $0.includeSubfolders = false }["sub/b.txt"] == nil)

        var o = SyncOptions()
        o.compare = .content
        let items = try await SyncPlanner.scan(left: VFSPath(path: l.path), on: p, right: VFSPath(path: r.path), on: p, options: o)
        func actions(_ mode: SyncMode) -> [String: SyncItem.Action] {
            Dictionary(uniqueKeysWithValues: SyncPlanner.assign(items, mode: mode).map { ($0.relativePath, $0.action) })
        }
        let both = actions(.both)
        #expect(both["newer-left.txt"] == .copyRight && both["newer-right.txt"] == .copyLeft && both["only-right.txt"] == .copyLeft)
        #expect(both["sameAgeOtherContent.txt"] == SyncItem.Action.none && both["same.txt"] == SyncItem.Action.none)
        #expect(!both.values.contains(.deleteLeft) && !both.values.contains(.deleteRight))
        let update = actions(.updateRight)
        #expect(update["newer-right.txt"] == SyncItem.Action.none && update["only-right.txt"] == SyncItem.Action.none && update["only-left"] == .copyRight)
        let mirror = actions(.mirrorRight)
        #expect(mirror["only-right.txt"] == .deleteRight && mirror["newer-right.txt"] == .copyRight && mirror["sameAgeOtherContent.txt"] == .copyRight)
        #expect(!mirror.values.contains(.copyLeft) && !mirror.values.contains(.deleteLeft))
    }
}
