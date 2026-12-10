import Foundation
import Testing
@testable import Volumes

@Suite struct ServerHistoryTests {
    private func server(_ host: String, id: String? = nil, name: String = "") -> VolumeRecord {
        VolumeRecord(id: id ?? host, name: name, proto: .smb, host: host, port: 445, user: "u", auth: .password)
    }
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    @Test func keepsTheFiveUsedLastNewestFirst() {
        var h = ServerHistory()
        for (i, host) in ["a", "b", "c", "d", "e", "f", "g"].enumerated() { h.note(server(host), at: at(Double(i))) }
        #expect(h.recents.map(\.record.host) == ["g", "f", "e", "d", "c"])
        #expect(h.entries.count == 5)
    }

    @Test func connectingAgainMovesAServerToTheFrontWithoutADuplicate() {
        var h = ServerHistory()
        h.note(server("a"), at: at(1))
        h.note(server("b"), at: at(2))
        h.note(server("A", id: "other-id"), at: at(3))
        #expect(h.recents.map(\.record.host) == ["A", "b"])
        #expect(h.recents[0].id == "other-id")
    }

    @Test func favouritesAreKeptBeyondTheLimitAndSurviveReconnecting() {
        var h = ServerHistory()
        h.note(server("nas", name: "Zuhause"), at: at(0))
        h.toggleFavorite("nas")
        for (i, host) in ["a", "b", "c", "d", "e", "f"].enumerated() { h.note(server(host), at: at(Double(i + 1))) }
        #expect(h.favorites.map(\.record.host) == ["nas"])
        #expect(h.recents.count == 5)
        #expect(!h.recents.contains { $0.record.host == "nas" })
        h.note(server("nas", name: "Zuhause"), at: at(99))
        #expect(h.favorites.count == 1)
        h.toggleFavorite("nas")
        #expect(h.favorites.isEmpty)
        #expect(h.recents.first?.record.host == "nas")
        #expect(h.entries.count == 5)
    }

    @Test func forgetAndRename() {
        var h = ServerHistory()
        h.note(server("a"), at: at(1))
        h.note(server("b"), at: at(2))
        h.rename("a", to: "Archiv")
        #expect(h.recents.last?.record.displayName == "Archiv")
        h.forget("a")
        h.forget("missing")
        #expect(h.entries.map(\.id) == ["b"])
    }

    @Test func aNameCountsAsCustomOnlyWhenItDiffersFromTheHost() {
        #expect(!server("nas.local").hasCustomName)
        #expect(!server("nas.local", name: "nas.local").hasCustomName)
        #expect(server("nas.local", name: "Zuhause").hasCustomName)
    }

    @Test func nothingSecretIsWritten() throws {
        var h = ServerHistory()
        h.note(server("a"))
        let text = String(decoding: try JSONEncoder().encode(h), as: UTF8.self)
        #expect(!text.lowercased().contains("password\":\""))
        #expect(!text.lowercased().contains("secret"))
    }
}
