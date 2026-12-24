import Testing
@testable import PaneCore

@Suite struct FolderHistoryTests {
    @Test func backReturnsFoldersInReverseAndForwardRetracesThem() {
        var h = FolderHistory<String>()
        h.visited(leaving: "/a")
        h.visited(leaving: "/b")
        #expect(h.goBack(from: "/c") == "/b")
        #expect(h.goBack(from: "/b") == "/a")
        #expect(h.goBack(from: "/a") == nil)
        #expect(h.goForward(from: "/a") == "/b")
        #expect(h.goForward(from: "/b") == "/c")
        #expect(h.goForward(from: "/c") == nil)
    }

    @Test func pickingANewFolderDropsWhatLayAhead() {
        var h = FolderHistory<String>()
        h.visited(leaving: "/a")
        #expect(h.goBack(from: "/b") == "/a")
        h.visited(leaving: "/a")
        #expect(h.goForward(from: "/x") == nil)
        #expect(h.goBack(from: "/x") == "/a")
    }

    @Test func oldestEntriesFallOutAtTheLimit() {
        var h = FolderHistory<Int>(limit: 3)
        for i in 1...5 { h.visited(leaving: i) }
        #expect(h.back == [3, 4, 5])
    }

    @Test func clearForgetsBothDirections() {
        var h = FolderHistory<String>()
        h.visited(leaving: "/a")
        _ = h.goBack(from: "/b")
        h.visited(leaving: "/a")
        h.clear()
        #expect(h.back.isEmpty && h.forward.isEmpty)
    }
}
