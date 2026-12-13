using System.Text.Json;
using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI.Text;

namespace Dualis;

/// A place on this PC: one of the user's folders or a drive.
public sealed record Place(string Name, string Path, bool IsDrive, bool IsCloud = false);

/// A mapped network volume as the core reports it.
public sealed record VolumeInfo(string Id, string Name, string Protocol, string Url, string State, string? Detail)
{
    public bool IsOnline => State == "online";

    /// A name the user gave: one that differs from the server's own, which is what a volume is called otherwise.
    public bool HasCustomName => Uri.TryCreate(Url, UriKind.Absolute, out var uri) && uri.Host.Length > 0 && !string.Equals(Name, uri.Host, StringComparison.OrdinalIgnoreCase);

    public static VolumeInfo From(JsonElement v)
    {
        string Text(string key) => v.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() ?? "" : "";
        var detail = Text("detail");
        return new VolumeInfo(Text("id"), Text("name"), Text("protocol"), Text("url"), Text("state"), detail.Length == 0 ? null : detail);
    }
}

/// The navigation beside a pane: favourites, drives and network volumes, each of which opens into its folder tree.
/// A click opens the place in its own pane, and the place the pane is in carries a blue bar.
public sealed partial class NavigationView : UserControl
{
    public bool ShowsLegend
    {
        get => Legend.Visibility == Visibility.Visible;
        set => Legend.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
    }

    /// A level of the tree shows at most this many folders; a folder with thousands must not stall the window.
    private const int LevelLimit = 150;

    private CoreClient? core;
    private IReadOnlyList<Place> places = [];
    private IReadOnlyList<VolumeInfo> volumes = [];
    private IReadOnlyList<FavoriteFolder> favorites = [];
    private string currentVolume = "local";
    private string currentPath = CorePath.Root;
    // Keys are "volume\npath" for folders and "section:Name" for a collapsed section.
    private readonly HashSet<string> expanded = [];
    private readonly HashSet<string> collapsedSections = [];
    private readonly Dictionary<string, List<string>?> children = [];
    private readonly Dictionary<string, int> hiddenCount = [];

    public event Action<string, string, OpenIn>? Open;
    public event Action<VolumeInfo>? Retry;
    public event Action<VolumeInfo>? Remove;
    public event Action<VolumeInfo>? Rename;
    /// Raised by the menu of a folder or a favourite: add (true) or remove the folder as a favourite.
    public event Action<string, string, bool>? Favorite;
    /// Raised when something is dropped on a place, a folder of the tree or an online volume.
    public event Action<DropTarget, Windows.ApplicationModel.DataTransfer.DataPackageView, bool>? Dropped;
    /// Raised when a branch or section is opened or closed, so the window can remember it.
    public event Action? TreeChanged;

    public NavigationView()
    {
        InitializeComponent();
    }

    public void Attach(CoreClient client) => core = client;

    /// What is open, for the session file; and the same back after a start.
    public List<string> TreeState => [.. expanded, .. collapsedSections.Select(s => "section:" + s)];

    public void RestoreTree(IEnumerable<string>? state)
    {
        foreach (var key in state ?? [])
        {
            if (key.StartsWith("section:")) collapsedSections.Add(key[8..]); else expanded.Add(key);
        }
        foreach (var key in expanded) _ = Load(key);
        Rebuild();
    }

    public void Show(IReadOnlyList<Place> places, IReadOnlyList<VolumeInfo> volumes, IReadOnlyList<FavoriteFolder> favorites)
    {
        this.places = places;
        this.volumes = volumes;
        this.favorites = favorites;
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

    /// Reads the open branches again; called when a job has ended, since it may have added or removed folders.
    public void RefreshTree()
    {
        foreach (var key in expanded.ToList()) _ = Load(key);
    }

    private static Brush Themed(string key) => Palette.Brush(key);
    private static string Key(string volume, string path) => volume + "\n" + path;

    private static bool Contains(string place, string path) =>
        place == CorePath.Root || path.Equals(place, StringComparison.OrdinalIgnoreCase) || path.StartsWith(place + "/", StringComparison.OrdinalIgnoreCase);

    // MARK: Tree data

    private void Toggle(string volume, string path)
    {
        var key = Key(volume, path);
        if (!expanded.Remove(key))
        {
            expanded.Add(key);
            if (!children.ContainsKey(key)) _ = Load(key);
        }
        Rebuild();
        TreeChanged?.Invoke();
    }

    /// Lists the folders below a branch. Only folders, and hidden ones only when the app shows hidden items.
    private async Task Load(string key)
    {
        if (core is null) return;
        var split = key.IndexOf('\n');
        string volume = key[..split], path = key[(split + 1)..];
        if (!children.ContainsKey(key)) children[key] = null;
        var showHidden = AppSettings.Current.ShowHidden;
        try
        {
            var reply = await core.CallAsync("fs.list", new { path = new { volume, path } });
            var folders = await Task.Run(() => reply.GetProperty("entries").EnumerateArray()
                .Where(e => e.GetProperty("kind").GetString() == "dir")
                .Where(e => showHidden || !(e.TryGetProperty("hidden", out var hidden) && hidden.ValueKind == JsonValueKind.True))
                .Select(e => e.GetProperty("name").GetString() ?? "")
                .Where(n => n.Length > 0)
                .OrderBy(n => n, StringComparer.CurrentCultureIgnoreCase).ToList());
            hiddenCount[key] = Math.Max(0, folders.Count - LevelLimit);
            children[key] = folders.Take(LevelLimit).ToList();
        }
        catch (RpcException)
        {
            // A branch that cannot be read is shown as empty; the pane says why when the folder is opened.
            children[key] = [];
            hiddenCount[key] = 0;
        }
        Rebuild();
    }

    // MARK: Drawing

    private void Rebuild()
    {
        Rows.Children.Clear();
        items.Clear();
        // The deepest visible row that contains the pane's folder is marked: the subfolder, not its drive.
        var visible = new List<(string Volume, string Path)>();
        void Collect(string volume, string path)
        {
            visible.Add((volume, path));
            if (!expanded.Contains(Key(volume, path)) || children.GetValueOrDefault(Key(volume, path)) is not { } names) return;
            foreach (var name in names) Collect(volume, CorePath.Child(path, name));
        }
        // A favourite on a server that is not reachable keeps its row, pale, and is not opened into a tree.
        bool Reachable(FavoriteFolder f) => f.At.Volume == "local" || volumes.Any(v => v.Id == f.At.Volume && v.IsOnline);
        if (!collapsedSections.Contains("Favorites"))
        {
            foreach (var p in places.Where(p => !p.IsDrive && !p.IsCloud)) Collect("local", p.Path);
            foreach (var f in favorites.Where(Reachable)) Collect(f.At.Volume, f.At.Path);
        }
        if (!collapsedSections.Contains("Drives")) foreach (var p in places.Where(p => p.IsDrive)) Collect("local", p.Path);
        if (!collapsedSections.Contains("Cloud")) foreach (var p in places.Where(p => p.IsCloud)) Collect("local", p.Path);
        if (!collapsedSections.Contains("Network")) foreach (var v in volumes.Where(v => v.IsOnline)) Collect(v.Id, "/");
        var here = visible.Where(r => r.Volume == currentVolume && Contains(r.Path, currentPath)).OrderByDescending(r => r.Path.Length).FirstOrDefault();
        bool IsHere(string volume, string path) => here.Volume == volume && here.Path == path;

        void Branch(string volume, string path, int depth)
        {
            var key = Key(volume, path);
            if (!expanded.Contains(key)) return;
            if (children.GetValueOrDefault(key) is not { } names)
            {
                Rows.Children.Add(Note("Reading …", depth + 1));
                return;
            }
            foreach (var name in names)
            {
                var child = CorePath.Child(path, name);
                Rows.Children.Add(Row(name, null, IsHere(volume, child), "folder", () => Open?.Invoke(volume, child, OpenIn.Own),
                                      volume == "local" ? CorePath.Display(child) : child, depth + 1, (volume, child),
                                      menu =>
                                      {
                                          var already = Favorites.Contains([.. favorites], volume, child);
                                          var item = new MenuFlyoutItem { Text = already ? "Remove from Favorites" : "Add to Favorites" };
                                          item.Click += (_, _) => Favorite?.Invoke(volume, child, !already);
                                          menu.Items.Add(item);
                                      }));
                Branch(volume, child, depth + 1);
            }
            if (hiddenCount.GetValueOrDefault(key) > 0) Rows.Children.Add(Note($"… and {hiddenCount[key]} more", depth + 1));
        }

        if (Header("Favorites"))
        {
            foreach (var place in places.Where(p => !p.IsDrive && !p.IsCloud))
            {
                Rows.Children.Add(Row(place.Name, null, IsHere("local", place.Path), "online", () => Open?.Invoke("local", place.Path, OpenIn.Own), CorePath.Display(place.Path), 0, ("local", place.Path)));
                Branch("local", place.Path, 0);
            }
            foreach (var favorite in favorites)
            {
                var (on, path) = (favorite.At.Volume, favorite.At.Path);
                var server = on == "local" ? null : volumes.FirstOrDefault(v => v.Id == on);
                var reachable = Reachable(favorite);
                Rows.Children.Add(Row(favorite.Name, server?.Protocol, reachable && IsHere(on, path), reachable ? "online" : "offline",
                                      () => { if (reachable) Open?.Invoke(on, path, OpenIn.Own); },
                                      on == "local" ? CorePath.Display(path) : (server?.Name ?? on) + ":" + path, 0, reachable ? (on, path) : null,
                                      menu =>
                                      {
                                          var item = new MenuFlyoutItem { Text = "Remove from Favorites" };
                                          item.Click += (_, _) => Favorite?.Invoke(on, path, false);
                                          menu.Items.Add(item);
                                      }, "favorite:" + Key(on, path)));
                if (reachable) Branch(on, path, 0);
            }
        }
        if (Header("Drives"))
        {
            foreach (var place in places.Where(p => p.IsDrive))
            {
                Rows.Children.Add(Row(place.Name, null, IsHere("local", place.Path), "online", () => Open?.Invoke("local", place.Path, OpenIn.Own), CorePath.Display(place.Path), 0, ("local", place.Path)));
                Branch("local", place.Path, 0);
            }
        }
        // The folders cloud services keep on this PC (OneDrive, Dropbox, iCloud Drive, …); absent when there are none (D55).
        if (places.Any(p => p.IsCloud) && Header("Cloud"))
        {
            foreach (var place in places.Where(p => p.IsCloud))
            {
                Rows.Children.Add(Row(place.Name, null, IsHere("local", place.Path), "online", () => Open?.Invoke("local", place.Path, OpenIn.Own), CorePath.Display(place.Path), 0, ("local", place.Path)));
                Branch("local", place.Path, 0);
            }
        }
        if (Header("Network"))
        {
            foreach (var volume in volumes)
            {
                Rows.Children.Add(Row(volume.Name + (volume.HasCustomName ? " *" : ""), volume.Protocol, volume.IsOnline && IsHere(volume.Id, "/"), volume.State,
                              () => { if (volume.IsOnline) Open?.Invoke(volume.Id, "/", OpenIn.Own); else Retry?.Invoke(volume); },
                              volume.Url + (volume.Detail is null ? "" : "\n" + volume.Detail), 0, volume.IsOnline ? (volume.Id, "/") : null,
                              menu =>
                              {
                                  var retry = new MenuFlyoutItem { Text = "Reconnect Now", IsEnabled = !volume.IsOnline };
                                  retry.Click += (_, _) => Retry?.Invoke(volume);
                                  var rename = new MenuFlyoutItem { Text = "Rename Volume…" };
                                  rename.Click += (_, _) => Rename?.Invoke(volume);
                                  var remove = new MenuFlyoutItem { Text = "Remove Volume…" };
                                  remove.Click += (_, _) => Remove?.Invoke(volume);
                                  menu.Items.Add(retry);
                                  menu.Items.Add(rename);
                                  menu.Items.Add(remove);
                              }, "volume:" + volume.Id));
                if (volume.IsOnline) Branch(volume.Id, "/", 0);
            }
            if (volumes.Count == 0) Rows.Children.Add(Note("No servers yet", 0));
        }
        PlaceCursor();
    }

    private TextBlock Note(string text, int depth) => new()
    {
        Text = text,
        FontSize = 11,
        Foreground = Themed("Off"),
        FontStyle = FontStyle.Italic,
        Margin = new Thickness(28 + depth * 14, 3, 0, 3),
    };

    private Microsoft.UI.Dispatching.DispatcherQueueTimer? springTimer;

    /// A row that takes drops. Resting on a closed branch for a moment opens it, so a drop can go deeper.
    private void MakeDropTarget(Button row, string volume, string path)
    {
        var target = new DropTarget(volume, path);
        row.AllowDrop = true;
        row.DragOver += (_, e) =>
        {
            e.AcceptedOperation = DragPayload.Operation(e.Modifiers, target);
            if (e.AcceptedOperation != Windows.ApplicationModel.DataTransfer.DataPackageOperation.None)
            {
                var move = e.AcceptedOperation == Windows.ApplicationModel.DataTransfer.DataPackageOperation.Move;
                e.DragUIOverride.Caption = (move ? "Move to " : "Copy to ") + (path == "/" ? "this volume" : CorePath.LastComponent(path));
            }
            e.Handled = true;
        };
        row.DragEnter += (_, _) =>
        {
            springTimer?.Stop();
            if (expanded.Contains(Key(volume, path))) return;
            springTimer = DispatcherQueue.CreateTimer();
            springTimer.Interval = TimeSpan.FromMilliseconds(800);
            springTimer.IsRepeating = false;
            springTimer.Tick += (_, _) => { if (!expanded.Contains(Key(volume, path))) Toggle(volume, path); };
            springTimer.Start();
        };
        row.DragLeave += (_, _) => springTimer?.Stop();
        row.Drop += (_, e) =>
        {
            springTimer?.Stop();
            Dropped?.Invoke(target, e.DataView, e.Modifiers.HasFlag(Windows.ApplicationModel.DataTransfer.DragDrop.DragDropModifiers.Shift));
            e.Handled = true;
        };
    }

    /// Draws a section title that folds its section; returns whether the section is open.
    private bool Header(string title)
    {
        var open = !collapsedSections.Contains(title);
        var header = new Button
        {
            Content = new TextBlock
            {
                Text = (open ? "▾  " : "▸  ") + title.ToUpperInvariant(),
                FontSize = 10.5,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                CharacterSpacing = 80,
                Foreground = Themed("Dim"),
            },
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(6, 3, 6, 3),
            Margin = new Thickness(2, 10, 0, 3),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            IsTabStop = false,
        };
        AutomationProperties.SetName(header, (open ? "Collapse section " : "Expand section ") + title);
        header.Click += (_, _) =>
        {
            if (!collapsedSections.Remove(title)) collapsedSections.Add(title);
            Rebuild();
            TreeChanged?.Invoke();
        };
        Rows.Children.Add(header);
        return open;
    }

    /// `state` is a volume state (online, offline, needsAuth, connecting, unknown) or "folder" for a tree row. An
    /// unreachable volume is only drawn pale and italic; it never raises a dialog. `branch` makes the row expandable.
    private Grid Row(string name, string? tag, bool current, string state, Action open, string tip, int depth, (string Volume, string Path)? branch,
                     Action<MenuFlyout>? more = null, string? id = null)
    {
        var pale = state is "offline" or "unknown" or "connecting";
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
        if (state != "folder")
        {
            content.Children.Add(new Border
            {
                Width = 7,
                Height = 7,
                CornerRadius = new CornerRadius(4),
                VerticalAlignment = VerticalAlignment.Center,
                Background = state == "online" ? Themed("Ok") : state == "needsAuth" ? Themed("Mark") : null,
                BorderBrush = Themed(state == "online" ? "Ok" : state == "needsAuth" ? "Mark" : "Off"),
                BorderThickness = new Thickness(1.5),
            });
        }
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
            Padding = new Thickness(6, 0, 8, 0),
            CornerRadius = new CornerRadius(5),
            Background = current ? Themed("Bg3") : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            // The blue bar says: this pane is in here.
            BorderBrush = current ? Themed("Accent") : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(2, 0, 0, 0),
            IsTabStop = false,
        };
        AutomationProperties.SetName(row, name);
        AutomationProperties.SetAutomationId(row, "Nav" + (current ? "Current" : "") + (state is "online" or "folder" ? "" : "-" + state) + (depth > 0 ? "+" + depth : ""));
        ToolTipService.SetToolTip(row, tip);
        var item = new Item(id ?? (branch is { } at ? Key(at.Volume, at.Path) : name), branch?.Volume, branch?.Path, name, depth, row, current, open);
        items.Add(item);
        row.Click += (_, _) =>
        {
            cursorId = item.Id;
            cursor = items.IndexOf(item);
            open();
        };
        row.ContextFlyout = RowMenu(branch?.Volume, branch?.Path, more);
        if (branch is { } place) MakeDropTarget(row, place.Volume, place.Path);
        // Folders of the tree can be dragged like rows of a pane; places and volumes themselves stay where they are.
        if (state == "folder" && branch is { } folder)
        {
            row.CanDrag = true;
            row.DragStarting += (_, e) => DragPayload.Begin(new ClipItems(folder.Volume, [(folder.Path, true)], false), e.Data);
            row.DropCompleted += (_, _) => DragPayload.End();
        }

        var line = new Grid { Margin = new Thickness(depth * 14, 0, 0, 0) };
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        if (branch is { } b)
        {
            var isOpen = expanded.Contains(Key(b.Volume, b.Path));
            var twisty = new Button
            {
                Content = new TextBlock { Text = isOpen ? "▾" : "▸", FontSize = 10, Foreground = Themed("Dim") },
                Width = 18,
                Height = 27,
                Padding = new Thickness(0),
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0),
                IsTabStop = false,
            };
            AutomationProperties.SetName(twisty, (isOpen ? "Collapse " : "Expand ") + name);
            twisty.Click += (_, _) => Toggle(b.Volume, b.Path);
            line.Children.Add(twisty);
        }
        Grid.SetColumn(row, 1);
        line.Children.Add(row);
        return line;
    }
}
