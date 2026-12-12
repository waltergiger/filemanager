using Microsoft.UI.Xaml;

namespace Dualis;

/// Which columns a pane shows besides the name, and how wide they are. One per pane; its rows read it.
public sealed class ColumnLayout
{
    public HashSet<string> Hidden { get; } = [];

    private GridLength Width(string column, GridLength shown) => Hidden.Contains(column) ? new GridLength(0, GridUnitType.Pixel) : shown;

    public GridLength ExtWidth => Width("ext", AppSettings.ExtWidth);
    public GridLength SizeWidth => Width("size", AppSettings.SizeWidth);
    public GridLength ModifiedWidth => Width("modified", AppSettings.ModifiedWidth);
}
