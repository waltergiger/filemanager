import Foundation

/// Marking with Shift and with Ctrl/⌘, as file lists do it everywhere: Shift (click or arrow keys) marks the range
/// from an anchor to the target, Ctrl/⌘+click adds or removes single rows. The result is ordinary marks, so every
/// command that acts on marked rows (copy, move, delete, cut, drag) acts on them.
public struct MarkGesture: Sendable {
    /// The row a range starts from; set by the first Shift step or by a Ctrl/⌘+click, kept until `reset()`.
    public private(set) var anchor: Int?
    /// What the current range itself marked. A range that shrinks gives these back, and nothing marked before.
    private var swept: Set<String> = []

    public init() {}

    /// Call when the cursor moves without Shift, or the list changes.
    public mutating func reset() {
        anchor = nil
        swept = []
    }

    /// Marks every row from the anchor (the cursor, if there is none yet) to `target`. `unmarkable` is the ".." row.
    public mutating func extend(cursor: Int, to target: Int, names: [String], marked: inout Set<String>, unmarkable: String) {
        guard names.indices.contains(target) else { return }
        let from = anchor.flatMap { names.indices.contains($0) ? $0 : nil } ?? (names.indices.contains(cursor) ? cursor : target)
        anchor = from
        marked.subtract(swept)
        swept = Set(names[min(from, target)...max(from, target)]).subtracting([unmarkable]).subtracting(marked)
        marked.formUnion(swept)
    }

    /// Adds `row` to the marks or takes it out. With nothing marked yet, the row under the cursor joins the group,
    /// as the selected item does in Explorer and Finder; otherwise click, Ctrl+click would act on one file only.
    public mutating func toggle(cursor: Int, row: Int, names: [String], marked: inout Set<String>, unmarkable: String) {
        guard names.indices.contains(row), names[row] != unmarkable else { return }
        if marked.isEmpty, cursor != row, names.indices.contains(cursor), names[cursor] != unmarkable { marked.insert(names[cursor]) }
        if !marked.insert(names[row]).inserted { marked.remove(names[row]) }
        anchor = row
        swept = []
    }
}
