using System.Text.Json;
using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI.Text;

namespace Dualis;

/// A place on this PC: one of the user's folders or a drive.
public sealed record Place(string Name, string Path, bool IsDrive);

/// A mapped network volume as the core reports it.
public sealed record VolumeInfo(string Id, string Name, string Protocol, string Url, string State, string? Detail)
{
    public bool IsOnline => State == "online";

    public static VolumeInfo From(JsonElement v)
    {
        string Text(string key) => v.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() ?? "" : "";
        var detail = Text("detail");
        return new VolumeInfo(Text("id"), Text("name"), Text("protocol"), Text("url"), Text("state"), detail.Length == 0 ? null : detail);
    }
}

/// The navigation beside a pane: favourites, drives and network volumes. A click opens the place in its own pane,
/// and the place the pane is in carries a blue bar.
public sealed partial class NavigationView : UserControl
{
    private IReadOnlyList<Place> places = [];
    private IReadOnlyList<VolumeInfo> volumes = [];
    private string currentVolume = "local";
    private string currentPath = CorePath.Root;

    public event Action<string, string>? Open;
    public event Action<VolumeInfo>? Retry;
    public event Action<VolumeInfo>? Remove;

    public NavigationView()
    {
        InitializeComponent();
    }

    public void Show(IReadOnlyList<Place> places, IReadOnlyList<VolumeInfo> volumes)
    {
        this.places = places;
        this.volumes = volumes;
        Rebuild();
    }

    /// Tells the navigation where its pane is, so it can mark that place.
    public void Follow(string volume, string path)
    {
        if (volume == currentVolume && path == currentPath) return;
        currentVolume = volume;
        currentPath = path;
        Rebuild();
    }

    private static Brush Themed(string key) => (Brush)Application.Current.Resources[key];

    private static bool Contains(string place, string path) =>
        path.Equals(place, StringComparison.OrdinalIgnoreCase) || path.StartsWith(place + "/", StringComparison.OrdinalIgnoreCase);

    private void Rebuild()
    {
        Rows.Children.Clear();
        // Of all places that contain the pane's folder the deepest one is marked: Documents, not its drive.
        var here = currentVolume != "local" ? null
            : places.Where(p => Contains(p.Path, currentPath)).OrderByDescending(p => p.Path.Length).FirstOrDefault();

        Header("Favorites");
        foreach (var place in places.Where(p => !p.IsDrive)) Rows.Children.Add(Row(place.Name, null, place == here, "online", () => Open?.Invoke("local", place.Path), CorePath.Display(place.Path)));
        Header("Drives");
        foreach (var place in places.Where(p => p.IsDrive)) Rows.Children.Add(Row(place.Name, null, place == here, "online", () => Open?.Invoke("local", place.Path), CorePath.Display(place.Path)));
        Header("Network");
        foreach (var volume in volumes)
        {
            var row = Row(volume.Name, volume.Protocol, currentVolume == volume.Id, volume.State,
                          () => { if (volume.IsOnline) Open?.Invoke(volume.Id, "/"); else Retry?.Invoke(volume); },
                          volume.Url + (volume.Detail is null ? "" : "\n" + volume.Detail));
            var menu = new MenuFlyout();
            var retry = new MenuFlyoutItem { Text = "Reconnect Now", IsEnabled = !volume.IsOnline };
            retry.Click += (_, _) => Retry?.Invoke(volume);
            var remove = new MenuFlyoutItem { Text = "Remove Volume…" };
            remove.Click += (_, _) => Remove?.Invoke(volume);
            menu.Items.Add(retry);
            menu.Items.Add(remove);
            row.ContextFlyout = menu;
            Rows.Children.Add(row);
        }
        if (volumes.Count == 0)
        {
            Rows.Children.Add(new TextBlock { Text = "No servers yet", FontSize = 11, Foreground = Themed("Off"), Margin = new Thickness(10, 3, 0, 0), FontStyle = FontStyle.Italic });
        }
    }

    private void Header(string title)
    {
        Rows.Children.Add(new TextBlock
        {
            Text = title.ToUpperInvariant(),
            FontSize = 10.5,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            CharacterSpacing = 80,
            Foreground = Themed("Dim"),
            Margin = new Thickness(10, 12, 0, 5),
        });
    }

    /// `state` is a volume state: online, offline, needsAuth, connecting or unknown. An unreachable volume is only
    /// drawn pale and italic; it never raises a dialog.
    private Button Row(string name, string? tag, bool current, string state, Action open, string tip)
    {
        var pale = state is "offline" or "unknown" or "connecting";
        var dot = new Border
        {
            Width = 7,
            Height = 7,
            CornerRadius = new CornerRadius(4),
            VerticalAlignment = VerticalAlignment.Center,
            Background = state == "online" ? Themed("Ok") : state == "needsAuth" ? Themed("Mark") : null,
            BorderBrush = Themed(state == "online" ? "Ok" : state == "needsAuth" ? "Mark" : "Off"),
            BorderThickness = new Thickness(1.5),
        };
        var label = new TextBlock
        {
            Text = name,
            FontSize = 12.5,
            Foreground = Themed(pale ? "Off" : current ? "Fg0" : "Fg1"),
            FontStyle = pale ? FontStyle.Italic : FontStyle.Normal,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var content = new Grid { ColumnSpacing = 9 };
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        content.Children.Add(dot);
        Grid.SetColumn(label, 1);
        content.Children.Add(label);
        if (tag is not null)
        {
            var mark = new TextBlock { Text = tag, FontSize = 10, FontFamily = (FontFamily)Application.Current.Resources["Mono"], Foreground = Themed("Off"), VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(mark, 2);
            content.Children.Add(mark);
        }
        var row = new Button
        {
            Content = content,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Height = 27,
            Padding = new Thickness(8, 0, 8, 0),
            CornerRadius = new CornerRadius(5),
            Background = current ? Themed("Bg3") : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            // The blue bar says: this pane is in here.
            BorderBrush = current ? Themed("Accent") : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(2, 0, 0, 0),
            IsTabStop = false,
        };
        AutomationProperties.SetName(row, name);
        AutomationProperties.SetAutomationId(row, "Nav" + (current ? "Current" : "") + (state == "online" ? "" : "-" + state));
        ToolTipService.SetToolTip(row, tip);
        row.Click += (_, _) => open();
        return row;
    }
}
