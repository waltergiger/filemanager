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

    /// A label of the user's own; null shows the folder's name.
    public string? Name { get; set; }

    /// What the tab's chip shows: the user's label, marked with a star like renamed volumes, or the folder's name.
    public string Shown => Name is null ? Title : Name + " *";

    public string Title => Path != CorePath.Root ? CorePath.LastComponent(Path) : Volume == "local" ? "This PC" : VolumeName ?? Volume;
    /// Set by the pane for the root of a network volume, whose folder has no name of its own.
    public string? VolumeName { get; set; }
}
