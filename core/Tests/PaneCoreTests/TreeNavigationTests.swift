import PaneCore
import Testing

@Suite struct TreeNavigationTests {
    // FAVORITES / Home (open) / a / Loading… / b / VOLUMES / Disk (closed) / NETWORK (collapsed)
    let rows = [
        TreeRow(depth: 0, title: "FAVORITES", expandable: true, expanded: true),
        TreeRow(depth: 1, title: "Home", expandable: true, expanded: true),
        TreeRow(depth: 2, title: "alpha", expandable: true, expanded: true),
        TreeRow(depth: 3, title: "Loading…", selectable: false),
        TreeRow(depth: 2, title: "Älpen", expandable: true),
        TreeRow(depth: 0, title: "VOLUMES", expandable: true, expanded: true),
        TreeRow(depth: 1, title: "Disk", expandable: true),
        TreeRow(depth: 0, title: "NETWORK", expandable: true),
    ]

    @Test func upAndDownSkipFillerLines() {
        #expect(TreeNavigation.move(.down, from: 2, in: rows) == .cursor(4))
        #expect(TreeNavigation.move(.up, from: 4, in: rows) == .cursor(2))
        #expect(TreeNavigation.move(.up, from: 0, in: rows) == .none)
        #expect(TreeNavigation.move(.down, from: 7, in: rows) == .none)
    }

    @Test func noCursorStartsAtAnEnd() {
        #expect(TreeNavigation.move(.down, from: nil, in: rows) == .cursor(0))
        #expect(TreeNavigation.move(.up, from: nil, in: rows) == .cursor(7))
        #expect(TreeNavigation.move(.down, from: 99, in: rows) == .cursor(0))
        #expect(TreeNavigation.move(.down, from: nil, in: []) == .none)
        #expect(TreeNavigation.move(.down, from: nil, in: [TreeRow(depth: 0, title: "x", selectable: false)]) == .none)
    }

    @Test func rightOpensThenStepsIn() {
        #expect(TreeNavigation.move(.right, from: 6, in: rows) == .expand(6))
        #expect(TreeNavigation.move(.right, from: 1, in: rows) == .cursor(2))
        // Open, but its only line is the loading note: stay.
        #expect(TreeNavigation.move(.right, from: 2, in: rows) == .none)
        #expect(TreeNavigation.move(.right, from: 7, in: rows) == .expand(7))
    }

    @Test func leftClosesThenGoesToParent() {
        #expect(TreeNavigation.move(.left, from: 2, in: rows) == .collapse(2))
        #expect(TreeNavigation.move(.left, from: 4, in: rows) == .cursor(1))
        #expect(TreeNavigation.move(.left, from: 6, in: rows) == .cursor(5))
        #expect(TreeNavigation.move(.left, from: 7, in: rows) == .none)
        #expect(TreeNavigation.parent(of: 4, in: rows) == 1)
        #expect(TreeNavigation.parent(of: 0, in: rows) == nil)
    }

    @Test func pagesAndEnds() {
        #expect(TreeNavigation.move(.home, from: 6, in: rows) == .cursor(0))
        #expect(TreeNavigation.move(.end, from: 0, in: rows) == .cursor(7))
        #expect(TreeNavigation.move(.pageDown, from: 0, in: rows, page: 3) == .cursor(4))
        #expect(TreeNavigation.move(.pageDown, from: 5, in: rows, page: 10) == .cursor(7))
        #expect(TreeNavigation.move(.pageUp, from: 4, in: rows, page: 2) == .cursor(1))
    }

    @Test func typeAheadWrapsAndIgnoresCaseAndAccents() {
        #expect(TreeNavigation.match(prefix: "d", from: 0, in: rows) == 6)
        #expect(TreeNavigation.match(prefix: "a", from: 2, in: rows) == 4)
        #expect(TreeNavigation.match(prefix: "a", from: 4, in: rows) == 2)
        #expect(TreeNavigation.match(prefix: "al", from: 2, in: rows) == 2)
        #expect(TreeNavigation.match(prefix: "alpe", from: 2, in: rows) == 4)
        #expect(TreeNavigation.match(prefix: "load", from: 0, in: rows) == nil)
        #expect(TreeNavigation.match(prefix: "zz", from: nil, in: rows) == nil)
    }
}
