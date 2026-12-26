import Foundation
import Testing
@testable import DualisKit

@Test func extensionFollowsTotalCommanderRules() {
    #expect(Entry(name: "archive.tar.gz", kind: .file).ext == "gz")
    #expect(Entry(name: "archive.tar.gz", kind: .file).stem == "archive.tar")
    #expect(Entry(name: ".gitignore", kind: .file).ext == "")
    #expect(Entry(name: "LICENSE", kind: .file).ext == "")
    #expect(Entry(name: "folder.d", kind: .directory).ext == "")
}

@Test func pathNormalisationAndParent() {
    #expect(VFSPath(path: "/a/b/../c/./d/").path == "/a/c/d")
    #expect(VFSPath(path: "/a/c").parent.path == "/a")
    #expect(VFSPath(path: "/a").parent.path == "/")
    #expect(VFSPath(path: "/").parent.path == "/")
    #expect(VFSPath(path: "/").appending("x").path == "/x")
    #expect(VFSPath(path: "/a/b").lastComponent == "b")
}

@Test func sizeAndPermissionFormatting() {
    #expect(Format.size(912) == "912")
    #expect(Format.size(4300) == "4.2 K")
    #expect(Format.size(50 * 1024 * 1024) == "50.0 M")
    #expect(Format.permissions(mode: 0o755, isDirectory: true, isLink: false) == "drwxr-xr-x")
    #expect(Format.permissions(mode: 0o640, isDirectory: false, isLink: false) == "-rw-r-----")
}

@Test func hiddenComesFromTheFileSystemMarkOrALeadingDot() {
    #expect(Entry(name: "notes.txt", kind: .file).isHidden == false)
    #expect(Entry(name: ".profile", kind: .file).isHidden)
    #expect(Entry(name: "desktop.ini", kind: .file, flags: [.hidden, .system]).isHidden)
    #expect(Entry(name: "readme.txt", kind: .file, flags: [.readOnly]).isHidden == false)
}

@Test func listingsCachedBeforeFlagsExistedStillDecode() throws {
    let old = #"{"name":"a.txt","kind":0,"isLink":false,"size":3,"modified":1700000000,"mode":420}"#
    let entry = try JSONDecoder().decode(Entry.self, from: Data(old.utf8))
    #expect(entry.name == "a.txt" && entry.size == 3 && entry.flags.isEmpty)

    let marked = Entry(name: "b", kind: .directory, flags: [.hidden, .readOnly])
    #expect(try JSONDecoder().decode(Entry.self, from: JSONEncoder().encode(marked)) == marked)
}

@Test func ratesAndRemainingTimeReadTheWayPeopleSayThem() {
    #expect(Format.rate(0) == "0 B/s")
    #expect(Format.rate(850 * 1024) == "850 KB/s")
    #expect(Format.rate(84.2 * 1024 * 1024) == "84.2 MB/s")
    #expect(Format.rate(1.5 * 1024 * 1024 * 1024) == "1.50 GB/s")
    #expect(Format.timeLeft(0.2) == "1 s left")
    #expect(Format.timeLeft(35) == "35 s left")
    #expect(Format.timeLeft(125) == "2:05 min left")
    #expect(Format.timeLeft(2 * 3600 + 10 * 60 + 5) == "2 h 10 min left")
}
