import Foundation
import Testing
import DualisKit
@testable import PaneCore

@Suite struct FavoriteFoldersTests {
    @Test func addedFolderTakesItsLastPathPartAsName() {
        var f = FavoriteFolders()
        let added = f.add(VFSPath(path: "/Users/x/Projects/Alpha"))
        #expect(added)
        #expect(f.items.map(\.name) == ["Alpha"])
        #expect(f.contains(VFSPath(path: "/Users/x/Projects/Alpha")))
    }

    @Test func sameFolderIsNotAddedTwice() {
        var f = FavoriteFolders()
        f.add(VFSPath(path: "/a/b"))
        let again = f.add(VFSPath(path: "/a/b/"))
        #expect(!again)
        #expect(f.items.count == 1)
    }

    @Test func sameFolderOnAnotherVolumeIsItsOwnFavourite() {
        var f = FavoriteFolders()
        f.add(VFSPath(path: "/data"))
        let added = f.add(VFSPath(volume: "nas", path: "/data"))
        #expect(added)
        #expect(f.items.count == 2)
    }

    @Test func ownNameIsKeptAndBlankFallsBack() {
        var f = FavoriteFolders()
        f.add(VFSPath(path: "/a/b"), name: "  Work ")
        f.add(VFSPath(path: "/a/c"), name: "   ")
        f.add(VFSPath(volume: "nas", path: "/"))
        #expect(f.items.map(\.name) == ["Work", "c", "/"])
    }

    @Test func removeTakesOnlyThatFolder() {
        var f = FavoriteFolders()
        f.add(VFSPath(path: "/a"))
        f.add(VFSPath(path: "/b"))
        let removed = f.remove(VFSPath(path: "/a"))
        let missing = f.remove(VFSPath(path: "/zzz"))
        #expect(removed)
        #expect(!missing)
        #expect(f.items.map(\.path.path) == ["/b"])
    }

    @Test func removedVolumeTakesItsFavouritesAlong() {
        var f = FavoriteFolders()
        f.add(VFSPath(path: "/a"))
        f.add(VFSPath(volume: "nas", path: "/x"))
        f.add(VFSPath(volume: "nas", path: "/y"))
        f.removeAll(onVolume: "nas")
        #expect(f.items.map(\.path.volume) == [VFSPath.localVolume])
    }

    @Test func survivesAFileRoundTrip() throws {
        var f = FavoriteFolders()
        f.add(VFSPath(volume: "nas", path: "/media/Photos"), name: "Pictures")
        let back = try JSONDecoder().decode(FavoriteFolders.self, from: JSONEncoder().encode(f))
        #expect(back == f)
    }
}
