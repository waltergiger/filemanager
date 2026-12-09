import Foundation

/// A second, unhurried click on the name under the cursor starts renaming, as in Finder.
public enum SlowClick {
    /// `sinceLastClick` is nil when this row has not been clicked before.
    public static func startsRename(onCursorRow: Bool, paneHadFocus: Bool, onName: Bool, clickCount: Int, modifiers: Bool,
                                    sinceLastClick: TimeInterval?, doubleClickInterval: TimeInterval) -> Bool {
        // The click that brings the focus to a pane, or moves the cursor, must never open an editor.
        guard onCursorRow, paneHadFocus, onName, clickCount == 1, !modifiers else { return false }
        // Faster than this and it is the first half of a double click, which opens the item.
        if let gap = sinceLastClick, gap <= doubleClickInterval { return false }
        return true
    }

    /// The part of a name that is selected when editing starts: the stem, so typing keeps the extension.
    public static func selectionLength(name: String, isDirectory: Bool) -> Int {
        let whole = (name as NSString).length
        guard !isDirectory, let dot = name.lastIndex(of: "."), dot != name.startIndex else { return whole }
        return (String(name[..<dot]) as NSString).length
    }
}

/// The system pasteboard has no notion of "cut" for files. Dualis remembers the pasteboard's change count at the
/// moment of the cut; a paste moves only while that count is unchanged, so anything copied since wins.
public enum Clipboard {
    public static func isMove(cutAt: Int?, now: Int) -> Bool {
        cutAt != nil && cutAt == now
    }
}
