import Foundation
import Testing
@testable import ProviderLocal

struct CloudPlacesTests {
    @Test func Names() {
        #expect(LocalVolumes.cloudName(folder: "Dropbox") == "Dropbox")
        #expect(LocalVolumes.cloudName(folder: "OneDrive-Personal") == "OneDrive – Personal")
        #expect(LocalVolumes.cloudName(folder: "GoogleDrive-me@my-site.example") == "Google Drive – me@my-site.example")
        #expect(LocalVolumes.cloudName(folder: "Something") == "Something")
        #expect(LocalVolumes.cloudName(folder: "Box-") == "Box")
    }

    #if !os(Windows)
    @Test func FoldersFound() throws {
        let home = NSTemporaryDirectory() + "dualis-cloud-" + UUID().uuidString
        let fm = FileManager.default
        defer { try? fm.removeItem(atPath: home) }
        #expect(LocalVolumes.cloudPlaces(home: home) == [])
        try fm.createDirectory(atPath: home + "/Library/Mobile Documents/com~apple~CloudDocs", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Library/CloudStorage/OneDrive-Personal", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Library/CloudStorage/Dropbox", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Library/CloudStorage/.hidden", withIntermediateDirectories: true)
        fm.createFile(atPath: home + "/Library/CloudStorage/afile", contents: nil)
        let places = LocalVolumes.cloudPlaces(home: home)
        #expect(places.map(\.name) == ["iCloud Drive", "Dropbox", "OneDrive – Personal"])
        #expect(places.last?.path == home + "/Library/CloudStorage/OneDrive-Personal")
        #expect(places.allSatisfy { $0.group == .cloud })
    }
    #endif
}
