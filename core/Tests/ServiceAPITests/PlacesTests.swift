import Foundation
import ServiceAPI
import Testing
import Volumes

struct PlacesOverTheDispatcher {
    @Test func homeIsAFavoriteAndEveryPlaceCanBeListed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-places-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let dispatcher = ServiceDispatcher(service: InProcessService(supportDir: root, secrets: MemorySecretStore()))
        let places = try await dispatcher.handle("places.list", nil).array ?? []
        #expect(places.first?["name"].string == "Home")
        #expect(places.first?["group"].string == "favorite")
        #expect(places.contains { $0["group"].string == "volume" })
        // A place is only useful if its path is one the same service accepts.
        let home = try await dispatcher.handle("fs.stat", ["path": places[0]["path"]])
        #expect(home["kind"].string == "dir")
    }
}
