import Foundation
import Testing
@testable import PaneCore

@Suite struct MarkGestureTests {
    let names = ["..", "a", "b", "c", "d", "e"]

    @Test func shiftMarksFromCursorToTargetInclusive() {
        var g = MarkGesture(), marked = Set<String>()
        g.extend(cursor: 2, to: 4, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["b", "c", "d"])
        #expect(g.anchor == 2)
    }

    @Test func rangeThatTurnsRoundGivesBackWhatItMarked() {
        var g = MarkGesture(), marked = Set<String>()
        g.extend(cursor: 3, to: 5, names: names, marked: &marked, unmarkable: "..")
        g.extend(cursor: 5, to: 4, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["c", "d"])
        g.extend(cursor: 4, to: 1, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["a", "b", "c"])
    }

    @Test func shrinkingKeepsEarlierMarks() {
        var g = MarkGesture(), marked: Set<String> = ["d"]
        g.extend(cursor: 2, to: 5, names: names, marked: &marked, unmarkable: "..")
        g.extend(cursor: 5, to: 2, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["b", "d"])
    }

    @Test func parentRowIsNeverMarked() {
        var g = MarkGesture(), marked = Set<String>()
        g.extend(cursor: 2, to: 0, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["a", "b"])
        g.toggle(cursor: 2, row: 0, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["a", "b"])
    }

    @Test func firstToggleTakesTheCursorRowAlong() {
        var g = MarkGesture(), marked = Set<String>()
        g.toggle(cursor: 1, row: 3, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["a", "c"])
        g.toggle(cursor: 3, row: 5, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["a", "c", "e"])
        g.toggle(cursor: 5, row: 3, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["a", "e"])
    }

    @Test func toggleSetsTheAnchorForAFollowingRange() {
        var g = MarkGesture(), marked = Set<String>()
        g.toggle(cursor: 0, row: 2, names: names, marked: &marked, unmarkable: "..")
        g.extend(cursor: 2, to: 4, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["b", "c", "d"])
    }

    @Test func resetStartsANewRangeAndKeepsMarks() {
        var g = MarkGesture(), marked = Set<String>()
        g.extend(cursor: 1, to: 2, names: names, marked: &marked, unmarkable: "..")
        g.reset()
        g.extend(cursor: 4, to: 5, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["a", "b", "d", "e"])
    }

    @Test func outOfRangeTargetChangesNothing() {
        var g = MarkGesture(), marked = Set<String>()
        g.extend(cursor: 1, to: 9, names: names, marked: &marked, unmarkable: "..")
        g.extend(cursor: -1, to: 3, names: names, marked: &marked, unmarkable: "..")
        #expect(marked == ["c"])
    }
}
