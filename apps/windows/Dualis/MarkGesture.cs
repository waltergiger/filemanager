namespace Dualis;

/// Marking with Shift and with Ctrl: Shift (click or arrow keys) marks the range from an anchor to the target,
/// Ctrl+click adds or removes single rows. A copy of the core's `PaneCore.MarkGesture`; the result is ordinary
/// marks, so copy, move, delete, cut and drag act on them.
public sealed class MarkGesture
{
    private int? anchor;
    // What the current range itself marked; a range that shrinks gives these back, and nothing marked before.
    private readonly HashSet<FileRow> swept = [];

    /// Call when the cursor moves without Shift, or the list changes.
    public void Reset()
    {
        anchor = null;
        swept.Clear();
    }

    public void Extend(int cursor, int target, IReadOnlyList<FileRow> rows)
    {
        if (target < 0 || target >= rows.Count) return;
        var from = anchor is { } a && a >= 0 && a < rows.Count ? a : cursor >= 0 && cursor < rows.Count ? cursor : target;
        anchor = from;
        foreach (var row in swept) row.IsMarked = false;
        swept.Clear();
        for (var i = Math.Min(from, target); i <= Math.Max(from, target); i++)
        {
            var row = rows[i];
            if (row.IsParent || row.IsMarked) continue;
            row.IsMarked = true;
            swept.Add(row);
        }
    }

    /// With nothing marked yet, the row under the cursor joins the group, as the selected item does in Explorer.
    public void Toggle(int cursor, int index, IReadOnlyList<FileRow> rows)
    {
        if (index < 0 || index >= rows.Count || rows[index].IsParent) return;
        if (!rows.Any(r => r.IsMarked) && cursor != index && cursor >= 0 && cursor < rows.Count && !rows[cursor].IsParent) rows[cursor].IsMarked = true;
        rows[index].IsMarked = !rows[index].IsMarked;
        anchor = index;
        swept.Clear();
    }
}
