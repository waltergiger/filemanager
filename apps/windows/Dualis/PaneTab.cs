using Dualis.Core;

namespace Dualis;

/// One tab of a pane: a folder, the row the cursor was on, and whether the tab is permanent.
public sealed class PaneTab
{
    public string Path { get; set; } = CorePath.Root;
    public string? Cursor { get; set; }
    /// A pinned tab cannot be closed and comes back after a restart.
    public bool Pinned { get; set; }

    public string Title => Path == CorePath.Root ? "This PC" : CorePath.LastComponent(Path);
}
