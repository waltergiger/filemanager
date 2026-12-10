import PaneCore
import Testing

@Suite struct PaneGesturesTests {
    private func rename(cursor: Bool = true, focus: Bool = true, name: Bool = true, clicks: Int = 1, mods: Bool = false, gap: Double? = 1.0) -> Bool {
        SlowClick.startsRename(onCursorRow: cursor, paneHadFocus: focus, onName: name, clickCount: clicks, modifiers: mods,
                               sinceLastClick: gap, doubleClickInterval: 0.5)
    }

    @Test func secondUnhurriedClickOnTheNameRenames() {
        #expect(rename())
        #expect(rename(gap: nil))
        #expect(rename(gap: 30))
    }

    @Test func doubleClickStillOpens() {
        #expect(!rename(gap: 0.2))
        #expect(!rename(gap: 0.5))
        #expect(!rename(clicks: 2))
    }

    @Test func clicksThatMoveCursorOrFocusDoNotRename() {
        #expect(!rename(cursor: false))
        #expect(!rename(focus: false))
        #expect(!rename(name: false))
        #expect(!rename(mods: true))
    }

    @Test func selectsTheStemOfFilesAndTheWholeFolderName() {
        #expect(SlowClick.selectionLength(name: "Report 2026.pdf", isDirectory: false) == 11)
        #expect(SlowClick.selectionLength(name: "archive.tar.gz", isDirectory: false) == 11)
        #expect(SlowClick.selectionLength(name: "Makefile", isDirectory: false) == 8)
        #expect(SlowClick.selectionLength(name: ".gitignore", isDirectory: false) == 10)
        #expect(SlowClick.selectionLength(name: "v1.2", isDirectory: true) == 4)
        #expect(SlowClick.selectionLength(name: "Zürich 🏔.txt", isDirectory: false) == 9)
    }

    @Test func pasteMovesOnlyWhileTheCutIsStillOnThePasteboard() {
        #expect(Clipboard.isMove(cutAt: 7, now: 7))
        #expect(!Clipboard.isMove(cutAt: 7, now: 8))
        #expect(!Clipboard.isMove(cutAt: nil, now: 7))
    }
}
