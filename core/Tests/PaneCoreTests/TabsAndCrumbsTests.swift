import Foundation
import DualisKit
import PaneCore
import Testing

@Suite struct TabsAndCrumbsTests {
    private func pane(_ names: String..., active: Int = 0, pinned: Set<String> = []) -> PaneSession {
        PaneSession(tabs: names.map { TabSession(path: "/" + $0, pinned: pinned.contains($0)) }, active: active)
    }
    private func names(_ p: PaneSession) -> [String] { p.tabs.map { String($0.path.dropFirst()) } }

    @Test func reorderingKeepsTheShownTabActive() {
        var p = pane("a", "b", "c", "d", active: 1)
        TabMove.reorder(&p, from: 0, toSlot: 3)
        #expect(names(p) == ["b", "c", "a", "d"])
        #expect(p.active == 0)
        TabMove.reorder(&p, from: 0, toSlot: 4)
        #expect(names(p) == ["c", "a", "d", "b"])
        #expect(p.active == 3)
        TabMove.reorder(&p, from: 2, toSlot: 0)
        #expect(names(p) == ["d", "c", "a", "b"])
        #expect(p.active == 3)
    }

    @Test func droppingATabNextToItselfChangesNothing() {
        var p = pane("a", "b", "c", active: 2)
        let before = p
        TabMove.reorder(&p, from: 1, toSlot: 1)
        TabMove.reorder(&p, from: 1, toSlot: 2)
        TabMove.reorder(&p, from: 9, toSlot: 0)
        #expect(p == before)
    }

    @Test func aTabMovesToTheOtherPaneAndBecomesActiveThere() {
        var left = pane("a", "b", "c", active: 2, pinned: ["b"]), right = pane("x", "y")
        #expect(TabMove.transfer(1, from: &left, to: &right, slot: 1))
        #expect(names(left) == ["a", "c"])
        #expect(left.active == 1)
        #expect(names(right) == ["x", "b", "y"])
        #expect(right.active == 1)
        #expect(right.tabs[1].pinned)
    }

    @Test func movingTheActiveTabAwayLeavesAValidActiveTab() {
        var left = pane("a", "b", active: 1), right = pane("x")
        TabMove.transfer(1, from: &left, to: &right, slot: 99)
        #expect(names(left) == ["a"])
        #expect(left.active == 0)
        #expect(names(right) == ["x", "b"])
        #expect(right.active == 1)
    }

    @Test func theLastTabIsCopiedNotTakenAndTheCopyIsNotPinned() {
        var left = pane("a", pinned: ["a"]), right = pane("x")
        #expect(TabMove.transfer(0, from: &left, to: &right, slot: 0))
        #expect(names(left) == ["a"])
        #expect(left.tabs[0].pinned)
        #expect(names(right) == ["a", "x"])
        #expect(!right.tabs[0].pinned)
        #expect(!TabMove.transfer(5, from: &left, to: &right, slot: 0))
    }

    @Test func crumbsLeadFromTheRootToTheFolder() {
        let crumbs = PathCrumbs.crumbs(for: VFSPath(volume: "nas", path: "/share/docs/2026"), rootTitle: "NAS:/")
        #expect(crumbs.map(\.title) == ["NAS:/", "share", "docs", "2026"])
        #expect(crumbs.map(\.path.path) == ["/", "/share", "/share/docs", "/share/docs/2026"])
        #expect(crumbs.map(\.next) == ["share", "docs", "2026", nil])
        #expect(crumbs.allSatisfy { $0.path.volume == "nas" })
        #expect(PathCrumbs.crumbs(for: VFSPath(path: "/"), rootTitle: "/") == [PathCrumb(title: "/", path: VFSPath(path: "/"), next: nil)])
    }

    @Test func leadingCrumbsAreHiddenUntilTheRestFits() {
        let w = [10.0, 40, 40, 40]
        #expect(PathCrumbs.hiddenCount(widths: w, separator: 5, ellipsis: 12, available: 200) == 0)
        #expect(PathCrumbs.hiddenCount(widths: w, separator: 5, ellipsis: 12, available: 145) == 0)
        #expect(PathCrumbs.hiddenCount(widths: w, separator: 5, ellipsis: 12, available: 144) == 1)
        #expect(PathCrumbs.hiddenCount(widths: w, separator: 5, ellipsis: 12, available: 100) == 2)
        #expect(PathCrumbs.hiddenCount(widths: w, separator: 5, ellipsis: 12, available: 5) == 3)
        #expect(PathCrumbs.hiddenCount(widths: [], separator: 5, ellipsis: 12, available: 5) == 0)
    }
}

@Suite struct SplitRulesTests {
    @Test func dividersStayWithinUsableLimits() {
        #expect(SplitRules.sidebarWidth(50) == 120)
        #expect(SplitRules.sidebarWidth(250) == 250)
        #expect(SplitRules.sidebarWidth(9000) == 460)
        #expect(SplitRules.sidebarWidth(.nan) == 190)
        #expect(SplitRules.split(left: 300, total: 1000) == 0.3)
        #expect(SplitRules.split(left: 10, total: 1000) == 0.2)
        #expect(SplitRules.split(left: 990, total: 1000) == 0.8)
        #expect(SplitRules.split(left: 10, total: 0) == 0.5)
    }
}

@Suite struct TabFlowTests {
    @Test func everythingFitsOnOneLine() {
        #expect(TabFlow.rows(widths: [50, 50, 20], available: 200, spacing: 4) == [[0, 1, 2]])
    }

    @Test func overflowContinuesOnTheNextLine() {
        #expect(TabFlow.rows(widths: [80, 80, 80, 80, 60], available: 200, spacing: 4) == [[0, 1], [2, 3], [4]])
    }

    @Test func exactFitStaysOnTheLine() {
        #expect(TabFlow.rows(widths: [98, 98], available: 200, spacing: 4) == [[0, 1]])
        #expect(TabFlow.rows(widths: [98, 99], available: 200, spacing: 4) == [[0], [1]])
    }

    @Test func tooWideItemGetsItsOwnLine() {
        #expect(TabFlow.rows(widths: [40, 300, 40], available: 200, spacing: 4) == [[0], [1], [2]])
    }

    @Test func noItemsNoLines() {
        #expect(TabFlow.rows(widths: [], available: 200, spacing: 4).isEmpty)
    }
}

@Suite struct PinnedAndNamedTabsTests {
    @Test func leavingAPinnedTabOpensATabBesideIt() {
        var pane = PaneSession(tabs: [TabSession(path: "/a", pinned: true, title: "Work"), TabSession(path: "/z")], active: 0)
        let opened1 = pane.navigate(toVolume: "local", path: "/a/sub")
        #expect(opened1)
        #expect(pane.tabs.map(\.path) == ["/a", "/a/sub", "/z"])
        #expect(pane.active == 1)
        #expect(pane.tabs[0].pinned && pane.tabs[0].title == "Work")
        #expect(!pane.tabs[1].pinned && pane.tabs[1].title == nil)
    }

    @Test func theTabOpenedFromAPinnedOneMovesOnInPlace() {
        var pane = PaneSession(tabs: [TabSession(path: "/a", pinned: true)], active: 0)
        pane.navigate(toVolume: "local", path: "/a/sub")
        let opened2 = pane.navigate(toVolume: "local", path: "/a/sub/deeper")
        #expect(!opened2)
        #expect(pane.tabs.map(\.path) == ["/a", "/a/sub/deeper"])
    }

    @Test func aPinnedTabShownAgainStaysAsItIs() {
        var pane = PaneSession(tabs: [TabSession(path: "/a", pinned: true)], active: 0)
        let opened3 = pane.navigate(toVolume: "local", path: "/a")
        #expect(!opened3)
        #expect(pane.tabs.count == 1)
    }

    @Test func anotherVolumeCountsAsLeaving() {
        var pane = PaneSession(tabs: [TabSession(path: "/", pinned: true)], active: 0)
        let opened4 = pane.navigate(toVolume: "nas", path: "/")
        #expect(opened4)
        #expect(pane.tabs.map(\.volume) == ["local", "nas"])
    }

    @Test func anUnpinnedTabKeepsItsOwnNameWhileMoving() {
        var pane = PaneSession(tabs: [TabSession(path: "/a", title: "Inbox")], active: 0)
        let opened5 = pane.navigate(toVolume: "local", path: "/b")
        #expect(!opened5)
        #expect(pane.tabs == [TabSession(path: "/b", title: "Inbox")])
    }

    @Test func blankNameRemovesTheLabel() {
        var tab = TabSession(path: "/a")
        tab.setTitle("  Projects ")
        #expect(tab.title == "Projects" && tab.hasCustomTitle)
        tab.setTitle("   ")
        #expect(tab.title == nil && !tab.hasCustomTitle)
    }

    @Test func sessionsWithoutATitleStillLoad() throws {
        let old = Data(#"{"tabs":[{"volume":"local","path":"/a","pinned":true}],"active":0}"#.utf8)
        let pane = try JSONDecoder().decode(PaneSession.self, from: old)
        #expect(pane.tabs == [TabSession(path: "/a", pinned: true)])
        let named = try JSONDecoder().decode(PaneSession.self, from: JSONEncoder().encode(PaneSession(tabs: [TabSession(path: "/a", title: "X")])))
        #expect(named.tabs[0].title == "X")
    }
}
