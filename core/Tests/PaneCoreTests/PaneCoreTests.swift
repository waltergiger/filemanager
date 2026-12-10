import DualisKit
import Foundation
import Testing
@testable import PaneCore

private let sample = [
    Entry(name: "b.txt", kind: .file, size: 10, modified: 300),
    Entry(name: "a.zip", kind: .file, size: 30, modified: 100),
    Entry(name: "zeta", kind: .directory),
    Entry(name: ".hidden", kind: .file, size: 1),
    Entry(name: "Alpha", kind: .directory),
    Entry(name: "file10.txt", kind: .file, size: 5, modified: 200),
    Entry(name: "file2.txt", kind: .file, size: 5, modified: 250),
]

@Test func foldersFirstAndNaturalNameOrder() {
    let out = Listing.arrange(sample, sort: SortSpec(), showHidden: false).map(\.name)
    #expect(out == ["Alpha", "zeta", "a.zip", "b.txt", "file2.txt", "file10.txt"])
}

@Test func hiddenFilesAndQuickFilter() {
    #expect(Listing.arrange(sample, sort: SortSpec(), showHidden: true).contains { $0.name == ".hidden" })
    #expect(Listing.arrange(sample, sort: SortSpec(), showHidden: false, filter: "FILE").map(\.name) == ["file2.txt", "file10.txt"])
}

@Test func sortBySizeDescendingKeepsFoldersOnTop() {
    let out = Listing.arrange(sample, sort: SortSpec(key: .size, ascending: false), showHidden: false).map(\.name)
    #expect(out == ["Alpha", "zeta", "a.zip", "b.txt", "file10.txt", "file2.txt"])
}

@Test func sortByExtensionAndDate() {
    let ext = Listing.arrange(sample, sort: SortSpec(key: .ext), showHidden: false).map(\.name)
    #expect(ext == ["Alpha", "zeta", "b.txt", "file2.txt", "file10.txt", "a.zip"])
    let date = Listing.arrange(sample, sort: SortSpec(key: .modified), showHidden: false).map(\.name)
    #expect(date == ["Alpha", "zeta", "a.zip", "file10.txt", "file2.txt", "b.txt"])
}

@Test func markedSummary() {
    let shown = Listing.arrange(sample, sort: SortSpec(), showHidden: false)
    #expect(Listing.summary(entries: shown, marked: ["a.zip"]) == "1 of 6 marked · 30 of 50")
}

@Test func pinnedTabsCannotBeClosed() {
    var pane = PaneSession(tabs: [TabSession(path: "/a", pinned: true), TabSession(path: "/b"), TabSession(path: "/c")], active: 2)
    #expect(!pane.canClose(0))
    pane.close(0)
    #expect(pane.tabs.count == 3)
    pane.close(1)
    #expect(pane.tabs.map(\.path) == ["/a", "/c"])
    #expect(pane.active == 1)
    pane.close(1)
    #expect(pane.tabs.map(\.path) == ["/a"])
    pane.close(0)
    #expect(pane.tabs.count == 1)
}

@Test func onlyPinnedAndActiveTabsAreRestored() {
    let s = Session(panes: [
        PaneSession(tabs: [TabSession(path: "/a"), TabSession(path: "/p", pinned: true), TabSession(path: "/cur")], active: 2),
        PaneSession(tabs: [TabSession(path: "/x")], active: 0),
    ])
    let r = s.restorable()
    #expect(r.panes[0].tabs.map(\.path) == ["/p", "/cur"])
    #expect(r.panes[0].active == 1)
    #expect(r.panes[1].tabs.map(\.path) == ["/x"])
}

@Test func settingsSurviveMissingKeysAndRoundTrip() throws {
    let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"theme":"light"}"#.utf8))
    #expect(old.theme == .light)
    #expect(old.hotkey == .optionSpace)
    #expect(old.rowHeight == 23)

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-test-\(UUID().uuidString)/settings.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = Store<AppSettings>(url: url)
    var s = AppSettings()
    s.listFontSize = 14
    s.hotkey = Hotkey(keyCode: 3, modifiers: 0x0100, display: "⌘F")
    try store.save(s)
    #expect(store.load() == s)
}
