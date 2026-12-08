import Foundation

/// One visible line of an outline, reduced to what cursor movement needs. Kept free of AppKit so the rules are testable.
public struct TreeRow: Sendable, Equatable {
    public var depth: Int
    public var title: String
    /// False for filler lines such as "Loading…"; the cursor skips them.
    public var selectable: Bool
    public var expandable: Bool
    public var expanded: Bool

    public init(depth: Int, title: String, selectable: Bool = true, expandable: Bool = false, expanded: Bool = false) {
        self.depth = depth
        self.title = title
        self.selectable = selectable
        self.expandable = expandable
        self.expanded = expanded
    }
}

public enum TreeKey: Sendable {
    case up, down, left, right, home, end, pageUp, pageDown
}

public enum TreeMove: Sendable, Equatable {
    case cursor(Int)
    case expand(Int)
    case collapse(Int)
    case none
}

public enum TreeNavigation {
    /// Standard outline keys: right opens a closed branch and otherwise steps into it, left closes an open branch
    /// and otherwise jumps to the parent.
    public static func move(_ key: TreeKey, from cursor: Int?, in rows: [TreeRow], page: Int = 10) -> TreeMove {
        guard let first = rows.firstIndex(where: \.selectable), let last = rows.lastIndex(where: \.selectable) else { return .none }
        guard let at = cursor, rows.indices.contains(at) else {
            return .cursor(key == .up || key == .end || key == .pageUp ? last : first)
        }
        func step(_ from: Int, _ by: Int, times: Int = 1) -> Int {
            var index = from, left = times, probe = from + by
            while left > 0, rows.indices.contains(probe) {
                if rows[probe].selectable { index = probe; left -= 1 }
                probe += by
            }
            return index
        }
        func to(_ index: Int) -> TreeMove { index == at ? .none : .cursor(index) }

        switch key {
        case .up: return to(step(at, -1))
        case .down: return to(step(at, 1))
        case .home: return to(first)
        case .end: return to(last)
        case .pageUp: return to(step(at, -1, times: max(1, page)))
        case .pageDown: return to(step(at, 1, times: max(1, page)))
        case .right:
            guard rows[at].expandable else { return .none }
            if !rows[at].expanded { return .expand(at) }
            let next = at + 1
            return rows.indices.contains(next) && rows[next].selectable && rows[next].depth > rows[at].depth ? .cursor(next) : .none
        case .left:
            if rows[at].expandable && rows[at].expanded { return .collapse(at) }
            return parent(of: at, in: rows).map { .cursor($0) } ?? .none
        }
    }

    public static func parent(of index: Int, in rows: [TreeRow]) -> Int? {
        guard rows.indices.contains(index) else { return nil }
        return rows[..<index].lastIndex { $0.selectable && $0.depth < rows[index].depth }
    }

    /// Type-ahead: the next row after the cursor whose title starts with the typed text, wrapping around. A longer
    /// text that still fits the cursor's own row keeps the cursor there.
    public static func match(prefix: String, from cursor: Int?, in rows: [TreeRow]) -> Int? {
        guard !prefix.isEmpty, !rows.isEmpty else { return nil }
        func fits(_ i: Int) -> Bool {
            rows[i].selectable && rows[i].title.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
        let start = cursor.flatMap { rows.indices.contains($0) ? $0 : nil }
        if let start, prefix.count > 1, fits(start) { return start }
        let order = (0..<rows.count).map { (($0 + (start ?? -1) + 1) % rows.count + rows.count) % rows.count }
        return order.first(where: fits)
    }
}
