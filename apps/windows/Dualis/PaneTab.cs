using Dualis.Core;

namespace Dualis;

/// One tab of a pane: a folder, the row the cursor was on, and whether the tab is permanent.
public sealed class PaneTab
{
    /// "local" or the id of a mapped volume.
    public string Volume { get; set; } = "local";
    public string Path { get; set; } = CorePath.Root;
    public string? Cursor { get; set; }
    /// A pinned tab cannot be closed and comes back after a restart.
    public bool Pinned { get; set; }

    public string Title => Path != CorePath.Root ? CorePath.LastComponent(Path) : Volume == "local" ? "This PC" : VolumeName ?? Volume;
    /// Set by the pane for the root of a network volume, whose folder has no name of its own.
    public string? VolumeName { get; set; }
}
