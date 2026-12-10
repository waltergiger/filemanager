import DualisKit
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

/// Moving tabs by drag and drop. `slot` is the gap a tab is dropped into, counted before anything is removed:
/// 0 is in front of the first tab, `tabs.count` behind the last.
public enum TabMove {
    public static func reorder(_ pane: inout PaneSession, from: Int, toSlot slot: Int) {
        guard pane.tabs.indices.contains(from) else { return }
        let target = min(max(slot > from ? slot - 1 : slot, 0), pane.tabs.count - 1)
        guard target != from else { return }
        let activeTab = pane.active
        let tab = pane.tabs.remove(at: from)
        pane.tabs.insert(tab, at: target)
        // The pane keeps showing the folder it showed, wherever that tab now sits.
        if activeTab == from {
            pane.active = target
        } else {
            var index = activeTab
            if from < index { index -= 1 }
            if target <= index { index += 1 }
            pane.active = index
        }
    }

    /// Returns false when nothing was done. A pane never gives away its last tab: that one is copied instead, and
    /// the copy is not pinned, so one drag cannot create a second permanent tab.
    @discardableResult
    public static func transfer(_ index: Int, from source: inout PaneSession, to destination: inout PaneSession, slot: Int) -> Bool {
        guard source.tabs.indices.contains(index) else { return false }
        var tab = source.tabs[index]
        if source.tabs.count == 1 {
            tab.pinned = false
        } else {
            source.tabs.remove(at: index)
            if index < source.active || source.active >= source.tabs.count { source.active = max(0, source.active - 1) }
        }
        let target = min(max(slot, 0), destination.tabs.count)
        destination.tabs.insert(tab, at: target)
        destination.active = target
        return true
    }
}

/// Limits for the dividers the user can drag.
public enum SplitRules {
    public static let sidebarRange = 120.0...460.0
    public static let defaultSidebar = 190.0
    /// Share of the left pane in the width both panes have together.
    public static let splitRange = 0.2...0.8

    public static func sidebarWidth(_ proposed: Double) -> Double {
        proposed.isFinite ? min(max(proposed, sidebarRange.lowerBound), sidebarRange.upperBound) : defaultSidebar
    }

    public static func split(left: Double, total: Double) -> Double {
        guard total > 0, left.isFinite else { return 0.5 }
        return min(max(left / total, splitRange.lowerBound), splitRange.upperBound)
    }
}

/// The path line of a pane as clickable parts: the volume's root, then one part per folder.
public struct PathCrumb: Equatable, Sendable {
    public var title: String
    public var path: VFSPath
    /// The folder inside `path` that leads on to the folder shown, so going up can put the cursor on it.
    public var next: String?

    public init(title: String, path: VFSPath, next: String?) {
        self.title = title
        self.path = path
        self.next = next
    }
}

public enum PathCrumbs {
    public static func crumbs(for path: VFSPath, rootTitle: String) -> [PathCrumb] {
        let parts = path.path.split(separator: "/").map(String.init)
        var out = [PathCrumb(title: rootTitle, path: VFSPath(volume: path.volume, path: "/"), next: parts.first)]
        var walked = ""
        for (i, part) in parts.enumerated() {
            walked += "/" + part
            out.append(PathCrumb(title: part, path: VFSPath(volume: path.volume, path: walked), next: i + 1 < parts.count ? parts[i + 1] : nil))
        }
        return out
    }

    /// How many leading parts must be left out so the rest fits. The last part always stays.
    public static func hiddenCount(widths: [Double], separator: Double, ellipsis: Double, available: Double) -> Int {
        guard !widths.isEmpty else { return 0 }
        func total(_ from: Int) -> Double {
            widths[from...].reduce(0, +) + separator * Double(max(0, widths.count - from - 1)) + (from > 0 ? ellipsis : 0)
        }
        return (0..<widths.count).first { total($0) <= available } ?? widths.count - 1
    }
}

/// Where tabs go when they no longer fit in one line: they continue on the next line instead of widening the pane.
public enum TabFlow {
    /// The indexes of the items on each line. An item wider than the line gets a line to itself.
    public static func rows(widths: [Double], available: Double, spacing: Double) -> [[Int]] {
        var rows: [[Int]] = []
        var used = 0.0
        for (i, width) in widths.enumerated() {
            if let last = rows.indices.last, used + spacing + width <= available {
                rows[last].append(i)
                used += spacing + width
            } else {
                rows.append([i])
                used = width
            }
        }
        return rows
    }
}
