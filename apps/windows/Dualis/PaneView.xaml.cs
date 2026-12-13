using System.Text.Json;
using Dualis.Core;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Windows.UI.Core;

namespace Dualis;

/// One file list with its path line and status line. It only knows the core through `CoreClient`.
public sealed partial class PaneView : UserControl
{
    private CoreClient? core;
    private List<FileRow> rows = [];
    // A listing that arrives after the user has moved on must not replace the newer one.
    private int generation;
    private string typed = "";
    private DateTime typedAt;

    public string Path { get; private set; } = CorePath.Root;
    /// "local" or the id of the mapped volume the pane is on.
    public string Volume { get; private set; } = "local";
    /// Gives the name of a volume for the path line; set by the window, which knows the volumes.
    public Func<string, string?>? VolumeName { get; set; }
    public bool IsLocal => Volume == "local";

    /// The row under the cursor, the row of a name, and how the core is told about this folder or an item in it.
    public FileRow? Cursor => FileList.SelectedItem as FileRow is { IsParent: false } row ? row : null;
    public FileRow? Row(string name) => rows.FirstOrDefault(r => !r.IsParent && r.Name.Equals(name, StringComparison.OrdinalIgnoreCase));
    public object Here => new { volume = Volume, path = Path };
    public object At(string name) => new { volume = Volume, path = CorePath.Child(Path, name) };
    public string Shown(string name) => Shown(Volume, CorePath.Child(Path, name));
    public string ShownPath => Shown(Volume, Path);

    private string Shown(string volume, string path) =>
        volume == "local" ? CorePath.Display(path) : (VolumeName?.Invoke(volume) ?? volume) + ":" + path;

    private readonly List<PaneTab> tabs = [new PaneTab()];
    private int current;
    public IReadOnlyList<PaneTab> Tabs => tabs;
    public int CurrentTab => current;

    /// Raised when the pane gets the keyboard or is clicked, so the window can make it the active one.
    public event Action<PaneView>? Entered;
    /// Raised after a folder has been shown.
    public event Action<PaneView>? Navigated;
    /// Raised for the keys that start a file operation; the window knows the other pane and runs it.
    public event Action<PaneView, FileOperation>? OperationRequested;
    /// Raised when this pane itself added or renamed a folder (not through a job), so the trees can look again.
    public event Action<PaneView>? FoldersChanged;
    /// Raised when something is dropped on this pane: on a folder row, or on the pane itself (its folder).
    public event Action<PaneView, DropTarget, Windows.ApplicationModel.DataTransfer.DataPackageView, bool>? Dropped;
    /// Raised by F9: a terminal in this folder. The window knows how to reach a volume's server.
    public event Action<PaneView>? TerminalRequested;
    /// Raised by Ctrl+H; hidden items are a setting of the whole app, so the window switches it.
    public event Action? HiddenToggled;
    /// Raised by Ctrl+V and the Paste command; the window runs it, since it ends in the same sheet as F5 and F6.
    public event Action<PaneView>? PasteRequested;

    public PaneView()
    {
        InitializeComponent();
        GotFocus += (_, _) => Entered?.Invoke(this);
        AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) => Entered?.Invoke(this)), true);
        // Shift+click and Ctrl+click mark. The list moves its cursor on its own between press and tap, so the
        // cursor is noted at the press and the marks are set at the tap.
        FileList.AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) =>
        {
            extending = Down(VirtualKey.Shift) || Down(VirtualKey.Control);
            pressCursor = FileList.SelectedIndex;
        }), true);
        FileList.Tapped += FileList_Tapped;
        FileList.SelectionChanged += (_, _) => { if (!extending) gesture.Reset(); };
        FileIcons.Arrived += key =>
        {
            if (FileIcons.Cached(key) is not { } icon) return;
            foreach (var row in rows) if (row.Icon is null && row.IconKey == key) row.Icon = icon;
        };
    }

    /// Gives every row the icon of its kind; kinds not seen before are looked up in the background and arrive later.
    private void ShowIcons()
    {
        var missing = new HashSet<string>();
        foreach (var row in rows)
        {
            row.Icon = FileIcons.Cached(row.IconKey);
            if (row.Icon is null) missing.Add(row.IconKey);
        }
        foreach (var key in missing) FileIcons.Want(key, DispatcherQueue);
    }

    private readonly MarkGesture gesture = new();
    // True while a Shift or Ctrl gesture moves the cursor; any other move of the cursor ends the range.
    private bool extending;
    private int pressCursor = -1;

    private void FileList_Tapped(object sender, TappedRoutedEventArgs e)
    {
        bool shift = Down(VirtualKey.Shift), control = Down(VirtualKey.Control);
        if (shift == control || (e.OriginalSource as FrameworkElement)?.DataContext is not FileRow row)
        {
            extending = false;
            return;
        }
        var index = rows.IndexOf(row);
        if (shift) gesture.Extend(pressCursor, index, rows); else gesture.Toggle(pressCursor, index, rows);
        // In a single-selection list Ctrl+click takes the cursor off the row; it belongs on the row clicked.
        FileList.SelectedIndex = index;
        extending = false;
        UpdateStatus();
    }

    /// Shift with a key that moves the cursor marks everything it passes.
    private void ExtendMarks(int target)
    {
        if (rows.Count == 0) return;
        target = Math.Clamp(target, 0, rows.Count - 1);
        gesture.Extend(FileList.SelectedIndex, target, rows);
        extending = true;
        FileList.SelectedIndex = target;
        extending = false;
        FocusCursor();
        UpdateStatus();
    }

    private int PageRows => Math.Max(1, (int)(FileList.ActualHeight / Math.Max(1, AppSettings.RowHeight)) - 1);

    /// Says whether a folder is one of the user's favourites; set by the window, which keeps the list.
    public Func<string, string, bool>? IsFavorite { get; set; }
    /// Raised by the menu: add (true) or remove a folder as a favourite.
    public event Action<string, string, bool>? FavoriteRequested;

    public void Attach(CoreClient client) => core = client;

    /// True while the volume is offline and the pane shows the last listing seen; nothing can be changed then.
    public bool IsStale { get; private set; }

    private bool isActive;

    public bool IsActive
    {
        set
        {
            isActive = value;
            PathBar.BorderBrush = Themed(value ? "ActiveBarBrush" : "InactiveBarBrush");
        }
    }

    /// Draws again what was built in code or depends on a setting: tab chips, the active bar, and the rows
    /// (their colours and their size). Marks and the cursor stay.
    public void Restyle()
    {
        IsActive = isActive;
        ShowTabs();
        ShowTitles();
        ShowCrumbs();
        ApplyColumns();
        var cursor = FileList.SelectedIndex;
        FileList.ItemsSource = null;
        FileList.ItemsSource = rows;
        FileList.SelectedIndex = Math.Min(cursor, rows.Count - 1);
    }

    public void ShowMessage(string text) => StatusText.Text = text;

    /// Lists a folder and shows it; `select` names the row the cursor should land on.
    public async Task Navigate(string target, string? select, bool takeFocus = true, string? volume = null)
    {
        if (core is null) return;
        var on = volume ?? Volume;
        var mine = ++generation;
        StatusText.Text = "Reading " + Shown(on, target) + " …";
        List<FileRow> listed;
        int hiddenLeftOut;
        bool stale;
        try
        {
            var reply = await core.CallAsync("fs.list", new { path = new { volume = on, path = target } });
            stale = reply.TryGetProperty("stale", out var flag) && flag.ValueKind == JsonValueKind.True;
            // Parsing and sorting a large folder stays off the UI thread.
            var (key, descending) = (sortKey, sortDescending);
            (listed, hiddenLeftOut) = await Task.Run(() => Rows(reply, target, key, descending, on.StartsWith(ArchivePrefix, StringComparison.Ordinal)));
        }
        catch (RpcException error)
        {
            if (mine == generation) StatusText.Text = Shown(on, target) + ": " + error.Message;
            return;
        }
        if (mine != generation) return;

        Volume = on;
        IsStale = stale;
        leftOut = hiddenLeftOut;
        Path = target;
        rows = listed;
        gesture.Reset();
        foreach (var row in rows) row.Layout = columns;
        ShowIcons();
        ShowCut();
        // A pinned tab always shows the folder it was pinned on: going anywhere else opens a tab right beside it (D52).
        if (tabs[current].Pinned && (tabs[current].Path != target || tabs[current].Volume != on))
        {
            tabs.Insert(current + 1, new PaneTab());
            current++;
        }
        tabs[current].Path = target;
        tabs[current].Volume = on;
        tabs[current].VolumeName = on == "local" ? null : VolumeName?.Invoke(on);
        ShowTabs();
        PathText.Text = Shown(Volume, Path);
        ShowCrumbs();
        FileList.ItemsSource = rows;
        var index = select is null ? -1 : rows.FindIndex(r => r.Name == select);
        FileList.SelectedIndex = rows.Count == 0 ? -1 : Math.Max(index, 0);
        if (takeFocus) FocusCursor();
        else if (FileList.SelectedItem is not null) FileList.ScrollIntoView(FileList.SelectedItem);
        UpdateStatus();
        Navigated?.Invoke(this);
    }

    /// The marked rows, or the row under the cursor when nothing is marked. Never the ".." row.
    public List<FileRow> Chosen()
    {
        // A menu opened on a row that is not marked acts on that row alone.
        if (only is not null) return [only];
        var marked = rows.Where(r => r.IsMarked).ToList();
        if (marked.Count > 0) return marked;
        return FileList.SelectedItem is FileRow row && !row.IsParent ? [row] : [];
    }

    public Task Reload() => Navigate(Path, (FileList.SelectedItem as FileRow)?.Name, takeFocus: false);

    /// Puts the keyboard on the cursor row. A list that was just filled has no row elements yet, so they are
    /// laid out first; focusing the list itself would leave the arrow keys without a row to start from.
    public void FocusCursor()
    {
        if (FileList.SelectedItem is null)
        {
            FileList.Focus(FocusState.Programmatic);
            return;
        }
        FileList.ScrollIntoView(FileList.SelectedItem);
        FileList.UpdateLayout();
        if (FileList.ContainerFromIndex(FileList.SelectedIndex) is ListViewItem item) item.Focus(FocusState.Programmatic);
        else FileList.Focus(FocusState.Programmatic);
    }

    private int leftOut;

    // MARK: Columns

    private readonly ColumnLayout columns = new();

    public IReadOnlyCollection<string> HiddenColumns => columns.Hidden;

    public void HideColumns(IEnumerable<string>? hidden)
    {
        columns.Hidden.Clear();
        foreach (var column in hidden ?? []) if (column is "ext" or "size" or "modified") columns.Hidden.Add(column);
        ApplyColumns();
    }

    private void ApplyColumns()
    {
        ExtHeader.Width = columns.ExtWidth;
        SizeHeader.Width = columns.SizeWidth;
        ModifiedHeader.Width = columns.ModifiedWidth;
        // A title in a column of no width would still draw over its neighbours.
        ExtTitle.Visibility = columns.Hidden.Contains("ext") ? Visibility.Collapsed : Visibility.Visible;
        SizeTitle.Visibility = columns.Hidden.Contains("size") ? Visibility.Collapsed : Visibility.Visible;
        ModifiedTitle.Visibility = columns.Hidden.Contains("modified") ? Visibility.Collapsed : Visibility.Visible;
        foreach (var row in rows) row.Layout = columns;
    }

    /// Right-click on the column titles: Ext, Size and Modified can be hidden for this pane; Name always stays.
    private void TitleRow_ContextRequested(UIElement sender, ContextRequestedEventArgs e)
    {
        var menu = new MenuFlyout();
        foreach (var (key, text) in new[] { ("ext", "Ext"), ("size", "Size"), ("modified", "Modified") })
        {
            var item = new ToggleMenuFlyoutItem { Text = text, IsChecked = !columns.Hidden.Contains(key) };
            item.Click += (_, _) =>
            {
                if (!columns.Hidden.Remove(key)) columns.Hidden.Add(key);
                Restyle();
                Navigated?.Invoke(this);
            };
            menu.Items.Add(item);
        }
        if (e.TryGetPosition(TitleRow, out var point)) menu.ShowAt(TitleRow, new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions { Position = point });
        else menu.ShowAt(TitleRow);
        e.Handled = true;
    }

    // MARK: Sorting

    private string sortKey = "name";
    private bool sortDescending;

    public string SortKey => sortKey;
    public bool SortDescending => sortDescending;

    /// Folders always come first; within folders and within files the chosen column decides, names break ties.
    private static int Compare(FileRow a, FileRow b, string key, bool descending)
    {
        if (a.IsDirectory != b.IsDirectory) return a.IsDirectory ? -1 : 1;
        var byName = string.Compare(a.Name, b.Name, StringComparison.CurrentCultureIgnoreCase);
        var order = key switch
        {
            "ext" => string.Compare(a.Ext, b.Ext, StringComparison.CurrentCultureIgnoreCase),
            "size" => a.Size.CompareTo(b.Size),
            "modified" => a.Modified.CompareTo(b.Modified),
            _ => byName,
        };
        if (order == 0) return byName;
        return descending ? -order : order;
    }

    /// Sorts by a column; the same column again turns the order round. The cursor stays on its row.
    public void SortBy(string key, bool? descending = null)
    {
        sortDescending = descending ?? (key == sortKey && !sortDescending);
        sortKey = key;
        var cursor = FileList.SelectedItem as FileRow;
        var parent = rows.Where(r => r.IsParent).ToList();
        var sorted = rows.Where(r => !r.IsParent).ToList();
        sorted.Sort((a, b) => Compare(a, b, sortKey, sortDescending));
        rows = [.. parent, .. sorted];
        FileList.ItemsSource = rows;
        if (cursor is not null) FileList.SelectedItem = cursor;
        ShowTitles();
        Navigated?.Invoke(this);
    }

    private void ShowTitles()
    {
        foreach (var (title, key, text) in new[] { (NameTitle, "name", "Name"), (ExtTitle, "ext", "Ext"), (SizeTitle, "size", "Size"), (ModifiedTitle, "modified", "Modified") })
        {
            title.Text = key != sortKey ? text : text + (sortDescending ? " ▼" : " ▲");
            title.Foreground = Themed(key == sortKey ? "Fg1" : "Dim");
        }
    }

    private void Title_Tapped(object sender, TappedRoutedEventArgs e)
    {
        if (sender is TextBlock { Tag: string key }) SortBy(key);
        FocusCursor();
    }

    // MARK: Path line

    /// Draws the path as links: the drive or volume, then every folder down to the current one.
    private void ShowCrumbs()
    {
        Crumbs.Children.Clear();
        var separator = IsLocal ? System.IO.Path.DirectorySeparatorChar.ToString() : "/";
        void Add(string text, string target, string? cameFrom, bool last)
        {
            var link = new TextBlock
            {
                Text = text,
                FontFamily = (FontFamily)Application.Current.Resources["Mono"],
                FontSize = 12,
                Foreground = Themed(last ? "Fg0" : "Link"),
                VerticalAlignment = VerticalAlignment.Center,
            };
            // Going up by a link puts the cursor on the folder one came from, as Backspace does.
            link.Tapped += (_, e) => { e.Handled = true; _ = Navigate(target, cameFrom); };
            Crumbs.Children.Add(link);
        }
        void Separator(string text) => Crumbs.Children.Add(new TextBlock
        {
            Text = text,
            FontFamily = (FontFamily)Application.Current.Resources["Mono"],
            FontSize = 12,
            Foreground = Themed("Off"),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(1, 0, 1, 0),
        });

        var parts = Path.Split('/', StringSplitOptions.RemoveEmptyEntries);
        if (IsLocal)
        {
            Add("This PC", CorePath.Root, parts.Length > 0 ? parts[0] : null, parts.Length == 0);
            if (parts.Length > 0) Separator("›");
        }
        else
        {
            Add((VolumeName?.Invoke(Volume) ?? Volume) + ":", "/", parts.Length > 0 ? parts[0] : null, parts.Length == 0);
        }
        var soFar = "";
        for (var i = 0; i < parts.Length; i++)
        {
            soFar += "/" + parts[i];
            if (i > 0 || !IsLocal) Separator(separator);
            Add(parts[i], soFar, i + 1 < parts.Length ? parts[i + 1] : null, i == parts.Length - 1);
        }
        // A path longer than the pane keeps its end in view; the front scrolls out.
        Crumbs.UpdateLayout();
        CrumbScroll.ChangeView(double.MaxValue, null, null, true);
    }

    private void PathLine_Tapped(object sender, TappedRoutedEventArgs e) => EditPath();

    /// Ctrl+L, or a click beside the links: the path becomes a field. Enter goes there, Esc leaves it.
    public void EditPath()
    {
        PathBox.Text = IsLocal ? (Path == CorePath.Root ? "" : CorePath.Display(Path)) : Path;
        CrumbScroll.Visibility = Visibility.Collapsed;
        PathBox.Visibility = Visibility.Visible;
        PathBox.Focus(FocusState.Programmatic);
        PathBox.SelectAll();
    }

    private void ClosePathBox()
    {
        if (PathBox.Visibility == Visibility.Collapsed) return;
        PathBox.Visibility = Visibility.Collapsed;
        CrumbScroll.Visibility = Visibility.Visible;
    }

    private void PathBox_LostFocus(object sender, RoutedEventArgs e) => ClosePathBox();

    private void PathBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Escape)
        {
            e.Handled = true;
            ClosePathBox();
            FocusCursor();
            return;
        }
        if (e.Key != VirtualKey.Enter) return;
        e.Handled = true;
        var text = PathBox.Text.Trim().Trim('"');
        ClosePathBox();
        if (text.Length == 0)
        {
            FocusCursor();
            return;
        }
        // A Windows path ("C:" with a separator, or a share) is on this PC; "/x/y" is on the volume the pane is on.
        var native = text.Length >= 2 && (text[1] == ':' || text.StartsWith(new string(System.IO.Path.DirectorySeparatorChar, 2)));
        if (native) _ = Navigate(CorePath.FromNative(text), null, volume: "local");
        else if (text.StartsWith('/')) _ = Navigate(text.Length > 1 ? text.TrimEnd('/') : text, null);
        else
        {
            StatusText.Text = "Not a path: " + text;
            FocusCursor();
        }
    }

    private static (List<FileRow> Rows, int Hidden) Rows(JsonElement reply, string folder, string sortKey, bool sortDescending, bool inArchive)
    {
        var rows = new List<FileRow>();
        var hidden = 0;
        var showHidden = AppSettings.Current.ShowHidden;
        if (reply.TryGetProperty("entries", out var entries))
        {
            foreach (var entry in entries.EnumerateArray())
            {
                var row = FileRow.From(entry);
                if (row.IsHidden && !showHidden) hidden++; else rows.Add(row);
            }
        }
        rows.Sort((a, b) => Compare(a, b, sortKey, sortDescending));
        // The top of an archive still has a way out: back to the folder the archive file is in.
        if (folder != CorePath.Root || inArchive) rows.Insert(0, FileRow.Parent);
        return (rows, hidden);
    }

    private void UpdateStatus()
    {
        var marked = rows.Where(r => r.IsMarked).ToList();
        if (marked.Count > 0)
        {
            StatusText.Text = $"{marked.Count} marked · {FileRow.FormatSize(marked.Where(r => !r.IsDirectory).Sum(r => r.Size))}";
            return;
        }
        var folders = rows.Count(r => r.IsDirectory && !r.IsParent);
        StatusText.Text = $"{folders} folders, {rows.Count(r => !r.IsDirectory)} files"
            + (leftOut > 0 ? $" · {leftOut} hidden (Ctrl+H shows)" : "") + (IsStale ? " · offline: the last listing seen" : "");
    }

    // MARK: Tabs

    /// Opens the tabs of the last session. A folder that is gone is replaced by `fallback`.
    public async Task Restore(IEnumerable<PaneTab> saved, int active, string fallback, string? sort = null, bool descending = false)
    {
        if (sort is "name" or "ext" or "size" or "modified") (sortKey, sortDescending) = (sort, descending);
        ShowTitles();
        tabs.Clear();
        tabs.AddRange(saved);
        if (tabs.Count == 0) tabs.Add(new PaneTab { Path = fallback });
        current = Math.Clamp(active, 0, tabs.Count - 1);
        var wanted = tabs[current];
        ShowTabs();
        await Navigate(wanted.Path, null, takeFocus: false, volume: wanted.Volume);
        // A folder that is gone, or a volume that no longer exists, gives way to the user's folder.
        if ((Path != wanted.Path || Volume != wanted.Volume) && !(wanted.Volume == "local" && wanted.Path == fallback))
        {
            await Navigate(fallback, null, takeFocus: false, volume: "local");
        }
    }

    /// A new tab starts as a copy of the current one, cursor included, and is never pinned.
    public void NewTab()
    {
        tabs[current].Cursor = (FileList.SelectedItem as FileRow)?.Name;
        tabs.Insert(current + 1, new PaneTab { Volume = Volume, Path = Path, Cursor = tabs[current].Cursor, VolumeName = tabs[current].VolumeName });
        current++;
        ShowTabs();
        Navigated?.Invoke(this);
    }

    public void CloseTab(int index)
    {
        if (index < 0 || index >= tabs.Count) return;
        if (tabs[index].Pinned || tabs.Count == 1)
        {
            StatusText.Text = tabs[index].Pinned ? "Pinned tabs stay open. Unpin the tab to close it." : "The last tab stays open.";
            return;
        }
        var wasCurrent = index == current;
        tabs.RemoveAt(index);
        if (index < current || current >= tabs.Count) current--;
        ShowTabs();
        if (wasCurrent) _ = Navigate(tabs[current].Path, tabs[current].Cursor, volume: tabs[current].Volume);
        else Navigated?.Invoke(this);
    }

    public void SwitchTab(int index)
    {
        if (index == current || index < 0 || index >= tabs.Count) return;
        tabs[current].Cursor = (FileList.SelectedItem as FileRow)?.Name;
        current = index;
        ShowTabs();
        _ = Navigate(tabs[current].Path, tabs[current].Cursor, volume: tabs[current].Volume);
    }

    public void CycleTab(int step) => SwitchTab((current + step + tabs.Count) % tabs.Count);

    /// Gives a tab a label of the user's own; an empty one brings the folder's name back.
    public async Task RenameTab(int index)
    {
        if (index < 0 || index >= tabs.Count) return;
        var tab = tabs[index];
        var box = new TextBox { Text = tab.Name ?? tab.Title, PlaceholderText = "empty = the folder's name", IsSpellCheckEnabled = false };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(box, "TabNameBox");
        box.Loaded += (_, _) => box.SelectAll();
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = "Rename tab",
            Content = box,
            PrimaryButtonText = "Rename",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            RequestedTheme = ActualTheme,
        };
        var answer = await dialog.ShowAsync();
        if (answer == ContentDialogResult.Primary && tabs.Contains(tab))
        {
            var name = box.Text.Trim();
            // The folder's own name typed back is no label either.
            tab.Name = name.Length == 0 || name == tab.Title ? null : name;
            ShowTabs();
            Navigated?.Invoke(this);
        }
        FocusCursor();
    }

    public Task RenameCurrentTab() => RenameTab(current);

    private void TogglePin(int index)
    {
        tabs[index].Pinned = !tabs[index].Pinned;
        ShowTabs();
        Navigated?.Invoke(this);
    }

    private static Brush Themed(string key) => Palette.Brush(key);

    /// Rebuilds the chips. There are only a handful, so nothing is reused.
    private void ShowTabs()
    {
        TabStrip.Children.Clear();
        for (var i = 0; i < tabs.Count; i++)
        {
            var index = i;
            var tab = tabs[i];
            var isCurrent = i == current;
            var closable = !tab.Pinned && tabs.Count > 1;
            var parts = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            if (tab.Pinned)
            {
                var pin = new FontIcon { Glyph = "\uE718", FontSize = 10, Foreground = Themed(isCurrent ? "Fg0" : "Dim") };
                Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(pin, "Pinned tab");
                parts.Children.Add(pin);
            }
            var title = new TextBlock { Text = tab.Shown, FontSize = 12, Foreground = Themed(isCurrent ? "Fg0" : "Fg2"), VerticalAlignment = VerticalAlignment.Center };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(title, (isCurrent ? "TabActive" : "Tab") + (tab.Pinned ? "Pinned" : ""));
            parts.Children.Add(title);
            var close = new TextBlock { Text = "\u2715", FontSize = 10, Foreground = Themed("Dim"), VerticalAlignment = VerticalAlignment.Center, Opacity = 0 };
            if (closable)
            {
                close.Tapped += (_, e) => { CloseTab(index); e.Handled = true; };
                parts.Children.Add(close);
            }
            var chip = new Border
            {
                Child = parts,
                Padding = new Thickness(9, 3, 9, 3),
                Margin = new Thickness(0, 0, 0, 4),
                CornerRadius = new CornerRadius(5),
                BorderThickness = new Thickness(1),
                BorderBrush = Themed(isCurrent ? "Accent" : "Line"),
                Background = Themed(isCurrent ? "Bg3" : "Bg1"),
            };
            // The close mark only shows under the pointer, so the bar stays quiet.
            chip.PointerEntered += (_, _) => close.Opacity = 1;
            chip.PointerExited += (_, _) => close.Opacity = 0;
            chip.Tapped += (_, _) => { SwitchTab(index); FocusCursor(); };
            var menu = new MenuFlyout();
            var pinItem = new MenuFlyoutItem { Text = tab.Pinned ? "Unpin Tab" : "Pin Tab Permanently" };
            pinItem.Click += (_, _) => TogglePin(index);
            var closeItem = new MenuFlyoutItem { Text = "Close Tab", IsEnabled = closable };
            closeItem.Click += (_, _) => CloseTab(index);
            var nameItem = new MenuFlyoutItem { Text = "Rename Tab…" };
            nameItem.Click += (_, _) => _ = RenameTab(index);
            menu.Items.Add(nameItem);
            menu.Items.Add(pinItem);
            menu.Items.Add(closeItem);
            chip.ContextFlyout = menu;
            chip.CanDrag = true;
            chip.DragStarting += (_, e) =>
            {
                draggedTab = (this, index);
                e.Data.SetText(tab.Title);
                e.Data.RequestedOperation = Windows.ApplicationModel.DataTransfer.DataPackageOperation.Move;
            };
            chip.DropCompleted += (_, _) => draggedTab = null;
            TakeTabDrops(chip, index);
            TabStrip.Children.Add(chip);
        }
        var plus = new Border
        {
            Child = new TextBlock { Text = "+", FontSize = 13, Foreground = Themed("Dim") },
            Padding = new Thickness(8, 2, 8, 3),
            Margin = new Thickness(0, 0, 0, 4),
            CornerRadius = new CornerRadius(5),
            BorderThickness = new Thickness(1),
            BorderBrush = Themed("Line"),
            Background = Themed("Bg1"),
        };
        ToolTipService.SetToolTip(plus, "New tab (Ctrl+T)");
        plus.Tapped += (_, _) => { NewTab(); FocusCursor(); };
        TakeTabDrops(plus, tabs.Count);
        TabStrip.Children.Add(plus);
    }

    // The tab being dragged, of either pane. Only tabs are taken here; files dropped on the bar are not.
    private static (PaneView Pane, int Index)? draggedTab;

    private void TakeTabDrops(Border place, int index)
    {
        place.AllowDrop = true;
        place.DragOver += (_, e) =>
        {
            if (draggedTab is not { } dragged) return;
            e.AcceptedOperation = Windows.ApplicationModel.DataTransfer.DataPackageOperation.Move;
            e.DragUIOverride.Caption = dragged.Pane == this ? "Move tab here" : dragged.Pane.tabs.Count == 1 ? "Copy tab to this pane" : "Move tab to this pane";
            e.Handled = true;
        };
        place.Drop += (_, e) =>
        {
            if (draggedTab is not { } dragged) return;
            draggedTab = null;
            e.Handled = true;
            DropTab(dragged.Pane, dragged.Index, index);
        };
    }

    /// Puts a dragged tab before the tab at `index` (or at the end). From the other pane the tab moves over;
    /// a pane's last tab stays where it is and arrives here as an unpinned copy.
    private void DropTab(PaneView source, int from, int index)
    {
        if (from < 0 || from >= source.tabs.Count) return;
        var shown = tabs[current];
        if (source == this)
        {
            var tab = tabs[from];
            tabs.RemoveAt(from);
            tabs.Insert(Math.Clamp(from < index ? index - 1 : index, 0, tabs.Count), tab);
            current = tabs.IndexOf(shown);
            ShowTabs();
            FocusCursor();
            Navigated?.Invoke(this);
            return;
        }
        shown.Cursor = (FileList.SelectedItem as FileRow)?.Name;
        var moved = source.tabs[from];
        if (from == source.current) moved.Cursor = (source.FileList.SelectedItem as FileRow)?.Name;
        if (source.tabs.Count == 1)
        {
            moved = new PaneTab { Volume = moved.Volume, Path = moved.Path, Cursor = moved.Cursor, VolumeName = moved.VolumeName, Name = moved.Name };
        }
        else
        {
            var sourceShown = source.tabs[source.current];
            source.tabs.RemoveAt(from);
            if (sourceShown == moved)
            {
                source.current = Math.Min(from, source.tabs.Count - 1);
                source.ShowTabs();
                _ = source.Navigate(source.tabs[source.current].Path, source.tabs[source.current].Cursor, takeFocus: false, volume: source.tabs[source.current].Volume);
            }
            else
            {
                source.current = source.tabs.IndexOf(sourceShown);
                source.ShowTabs();
                source.Navigated?.Invoke(source);
            }
        }
        tabs.Insert(Math.Clamp(index, 0, tabs.Count), moved);
        current = tabs.IndexOf(moved);
        ShowTabs();
        _ = Navigate(moved.Path, moved.Cursor, volume: moved.Volume);
    }

    // MARK: Opening

    private void Open(FileRow row)
    {
        if (row.IsParent) GoUp();
        else if (row.IsDirectory) _ = Navigate(CorePath.Child(Path, row.Name), null);
        // An archive on this PC opens like a folder (read-only); the core addresses its inside as a volume of its own.
        else if (IsLocal && IsArchiveName(row.Name)) _ = Navigate(CorePath.Root, null, volume: ArchivePrefix + CorePath.Child(Path, row.Name));
        else Launch(row, edit: false);
    }

    public const string ArchivePrefix = "archive:";
    private static readonly string[] ArchiveEndings =
        [".zip", ".jar", ".tar", ".tgz", ".tbz", ".tbz2", ".txz", ".7z", ".rar", ".iso", ".cpio", ".xar", ".cab", ".lha", ".lzh", ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"];

    /// The same list as the core's `VFSPath.isArchiveName`.
    private static bool IsArchiveName(string name) => ArchiveEndings.Any(e => name.Length > e.Length && name.EndsWith(e, StringComparison.OrdinalIgnoreCase));

    /// The archive file on this PC the pane is inside of, or null.
    private string? ArchiveFile => Volume.StartsWith(ArchivePrefix, StringComparison.Ordinal) ? Volume[ArchivePrefix.Length..] : null;

    private void GoUp()
    {
        if (Path == CorePath.Root)
        {
            if (ArchiveFile is { } file) _ = Navigate(CorePath.Parent(file), CorePath.LastComponent(file), volume: "local");
            return;
        }
        // Going up puts the cursor on the folder one came from.
        _ = Navigate(CorePath.Parent(Path), CorePath.LastComponent(Path));
    }

    private void FileList_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (FileList.SelectedItem is FileRow row) Open(row);
    }

    // MARK: Keys

    private static bool ShiftOnly => Down(VirtualKey.Shift) && !Down(VirtualKey.Control) && !Down(VirtualKey.Menu);

    private static bool Down(VirtualKey key) => InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    private void FileList_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter when FileList.SelectedItem is FileRow row:
                Open(row);
                break;
            case VirtualKey.Back:
                GoUp();
                break;
            case VirtualKey.L when Down(VirtualKey.Control):
                EditPath();
                break;
            case VirtualKey.Down when ShiftOnly:
                ExtendMarks(FileList.SelectedIndex + 1);
                break;
            case VirtualKey.Up when ShiftOnly:
                ExtendMarks(FileList.SelectedIndex - 1);
                break;
            case VirtualKey.Home when ShiftOnly:
                ExtendMarks(0);
                break;
            case VirtualKey.End when ShiftOnly:
                ExtendMarks(rows.Count - 1);
                break;
            case VirtualKey.PageUp when ShiftOnly:
                ExtendMarks(FileList.SelectedIndex - PageRows);
                break;
            case VirtualKey.PageDown when ShiftOnly:
                ExtendMarks(FileList.SelectedIndex + PageRows);
                break;
            case VirtualKey.A when Down(VirtualKey.Control):
                MarkAll(!Down(VirtualKey.Shift));
                break;
            // The Total Commander keys for sorting.
            case VirtualKey.F3 when Down(VirtualKey.Control):
                SortBy("name");
                break;
            case VirtualKey.F4 when Down(VirtualKey.Control):
                SortBy("ext");
                break;
            case VirtualKey.F5 when Down(VirtualKey.Control):
                SortBy("modified");
                break;
            case VirtualKey.F6 when Down(VirtualKey.Control):
                SortBy("size");
                break;
            case VirtualKey.R when Down(VirtualKey.Control):
                _ = Reload();
                break;
            case VirtualKey.H when Down(VirtualKey.Control):
                HiddenToggled?.Invoke();
                break;
            case VirtualKey.C when Down(VirtualKey.Control):
                Take(cut: false);
                break;
            case VirtualKey.X when Down(VirtualKey.Control):
                Take(cut: true);
                break;
            case VirtualKey.V when Down(VirtualKey.Control):
                PasteRequested?.Invoke(this);
                break;
            case VirtualKey.T when Down(VirtualKey.Control):
                NewTab();
                break;
            case VirtualKey.W when Down(VirtualKey.Control):
                CloseTab(current);
                break;
            case VirtualKey.Insert:
                ToggleMark(moveDown: true);
                break;
            case VirtualKey.Space when typed.Length == 0 || Expired:
                ToggleMark(moveDown: false);
                break;
            case VirtualKey.F7:
                _ = NewFolder();
                break;
            case VirtualKey.F9:
                TerminalRequested?.Invoke(this);
                break;
            case VirtualKey.F2:
            case VirtualKey.F6 when Down(VirtualKey.Shift):
                _ = Rename();
                break;
            case VirtualKey.F3 when FileList.SelectedItem is FileRow { IsDirectory: false } file:
                _ = View(file);
                break;
            case VirtualKey.F4 when FileList.SelectedItem is FileRow { IsDirectory: false } file:
                Launch(file, edit: true);
                break;
            case VirtualKey.F5:
                OperationRequested?.Invoke(this, FileOperation.Copy);
                break;
            case VirtualKey.F6:
                OperationRequested?.Invoke(this, FileOperation.Move);
                break;
            case VirtualKey.F8 or VirtualKey.Delete:
                OperationRequested?.Invoke(this, Down(VirtualKey.Shift) ? FileOperation.Delete : FileOperation.Trash);
                break;
            default:
                return;
        }
        e.Handled = true;
    }

    /// What a button of the function-key bar asks for: the same as the key, on the row under the cursor.
    public void Run(string command)
    {
        var file = FileList.SelectedItem is FileRow { IsDirectory: false } row ? row : null;
        switch (command)
        {
            case "View" when file is not null: _ = View(file); break;
            case "Edit" when file is not null: Launch(file, edit: true); break;
            case "View" or "Edit": StatusText.Text = (command == "View" ? "F3 views" : "F4 edits") + " files. Put the cursor on a file."; break;
            case "Copy": OperationRequested?.Invoke(this, FileOperation.Copy); break;
            case "Move": OperationRequested?.Invoke(this, FileOperation.Move); break;
            case "NewFolder": _ = NewFolder(); break;
            case "Delete": OperationRequested?.Invoke(this, FileOperation.Trash); break;
            case "Terminal": TerminalRequested?.Invoke(this); break;
        }
    }

    private void ToggleMark(bool moveDown)
    {
        if (FileList.SelectedItem is FileRow row && !row.IsParent)
        {
            row.IsMarked = !row.IsMarked;
            UpdateStatus();
        }
        if (moveDown && FileList.SelectedIndex < rows.Count - 1)
        {
            FileList.SelectedIndex++;
            FocusCursor();
        }
    }

    /// Ctrl+A marks every row but "..", Ctrl+Shift+A clears the marks; F5, F6, F8, cut, copy and drag then act on them.
    public void MarkAll(bool on)
    {
        foreach (var row in rows) if (!row.IsParent) row.IsMarked = on;
        gesture.Reset();
        UpdateStatus();
    }

    private bool Expired => DateTime.UtcNow - typedAt > TimeSpan.FromSeconds(1);

    /// Typing letters jumps to the first name that starts with them; a pause of a second starts over.
    private void FileList_CharacterReceived(UIElement sender, CharacterReceivedRoutedEventArgs e)
    {
        var c = e.Character;
        if (char.IsControl(c) || Down(VirtualKey.Control) || Down(VirtualKey.Menu)) return;
        if (c == ' ' && (typed.Length == 0 || Expired)) return;
        typed = Expired ? c.ToString() : typed + c;
        typedAt = DateTime.UtcNow;
        var index = rows.FindIndex(r => !r.IsParent && r.Name.StartsWith(typed, StringComparison.CurrentCultureIgnoreCase));
        if (index < 0) return;
        FileList.SelectedIndex = index;
        FocusCursor();
        e.Handled = true;
    }

    // MARK: Clipboard and menu

    private FileRow? only;

    /// Ctrl+C and Ctrl+X: the chosen rows go to the clipboard; cut rows are shown faded until they are pasted.
    private void Take(bool cut)
    {
        var chosen = Chosen();
        if (chosen.Count == 0 || IsStale || (IsLocal && Path == CorePath.Root))
        {
            StatusText.Text = "Nothing to " + (cut ? "cut" : "copy") + " here";
            return;
        }
        _ = FileClipboard.Set(new ClipItems(Volume, chosen.Select(r => (CorePath.Child(Path, r.Name), r.IsDirectory)).ToList(), cut));
        StatusText.Text = (chosen.Count == 1 ? $"\"{chosen[0].Name}\"" : $"{chosen.Count} items") + (cut ? " cut" : " copied") + "; paste with Ctrl+V";
    }

    /// Fades the rows of this folder that are cut. Called after a listing and whenever the clipboard changes.
    public void ShowCut()
    {
        var cut = FileClipboard.CutPaths(Volume);
        foreach (var row in rows) row.IsCut = !row.IsParent && cut.Count > 0 && cut.Contains(CorePath.Child(Path, row.Name));
    }

    private void FileList_ContextRequested(UIElement sender, ContextRequestedEventArgs e)
    {
        // With the mouse the menu belongs to the row under the pointer; from the keyboard to the cursor row.
        FileRow? row;
        if (e.TryGetPosition(FileList, out var point))
        {
            row = (e.OriginalSource as FrameworkElement)?.DataContext as FileRow;
            if (row is not null) FileList.SelectedItem = row;
        }
        else
        {
            row = FileList.SelectedItem as FileRow;
            point = FileList.ContainerFromItem(row) is ListViewItem item
                ? item.TransformToVisual(FileList).TransformPoint(new Windows.Foundation.Point(40, item.ActualHeight))
                : new Windows.Foundation.Point(40, 40);
        }
        if (row is { IsParent: true }) row = null;
        only = row is { IsMarked: false } ? row : null;

        var menu = new MenuFlyout();
        void Add(string text, string? key, Action run, bool enabled = true)
        {
            var item = new MenuFlyoutItem { Text = text, IsEnabled = enabled, KeyboardAcceleratorTextOverride = key ?? "" };
            item.Click += (_, _) => run();
            menu.Items.Add(item);
        }
        void Line() => menu.Items.Add(new MenuFlyoutSeparator());
        var writable = !IsStale && !(IsLocal && Path == CorePath.Root);
        if (row is not null)
        {
            var file = !row.IsDirectory;
            Add("Open", "Enter", () => Open(row));
            Add("View", "F3", () => _ = View(row), file);
            Add("Edit", "F4", () => Launch(row, edit: true), file && IsLocal);
            Line();
            Add("Cut", "Ctrl+X", () => Take(cut: true), writable);
            Add("Copy", "Ctrl+C", () => Take(cut: false), writable);
        }
        Add("Paste", "Ctrl+V", () => PasteRequested?.Invoke(this), writable);
        Line();
        if (row is not null)
        {
            Add("Copy to Other Pane…", "F5", () => OperationRequested?.Invoke(this, FileOperation.Copy), writable);
            Add("Move to Other Pane…", "F6", () => OperationRequested?.Invoke(this, FileOperation.Move), writable);
            Add("Rename…", "F2", () => _ = Rename(), writable);
        }
        Add("New Folder…", "F7", () => _ = NewFolder(), writable);
        if (row is not null)
        {
            Add(IsLocal ? "Move to Recycle Bin…" : "Delete…", "F8", () => OperationRequested?.Invoke(this, FileOperation.Trash), writable);
            if (IsLocal) Add("Delete Permanently…", "Shift+F8", () => OperationRequested?.Invoke(this, FileOperation.Delete), writable);
        }
        Line();
        Add("Mark All", "Ctrl+A", () => MarkAll(true), rows.Any(r => !r.IsParent));
        Add("Unmark All", "Ctrl+Shift+A", () => MarkAll(false), rows.Any(r => r.IsMarked));
        // A favourite is one folder: the folder row the menu is on, else the folder the pane shows.
        var several = row is not null && Chosen().Count > 1;
        var folder = row is null ? Path : row.IsDirectory ? CorePath.Child(Path, row.Name) : null;
        if (folder is { } target && !several && ArchiveFile is null && !(IsLocal && target == CorePath.Root))
        {
            var already = IsFavorite?.Invoke(Volume, target) == true;
            Add(already ? "Remove from Favorites" : "Add to Favorites", null, () => FavoriteRequested?.Invoke(Volume, target, !already));
        }
        Line();
        Add("Copy Path", null, () =>
        {
            var chosen = row is null ? [] : Chosen();
            FileClipboard.SetText(chosen.Count == 0 ? ShownPath : string.Join("\r\n", chosen.Select(r => Shown(r.Name))));
        });
        Add("Show in Explorer", null, () => Reveal(row), IsLocal && Path != CorePath.Root);
        Add("Refresh", "Ctrl+R", () => _ = Reload());
        // The "this row alone" rule ends with the menu; the commands above have read it by then.
        menu.Closed += (_, _) => only = null;
        menu.ShowAt(FileList, new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions { Position = point });
        e.Handled = true;
    }

    private void Reveal(FileRow? row)
    {
        var target = CorePath.Display(row is null ? Path : CorePath.Child(Path, row.Name));
        var queue = DispatcherQueue;
        _ = Task.Run(() =>
        {
            try
            {
                // One argument, quoted by the runtime; "/select," makes Explorer open the folder with the item selected.
                var start = new System.Diagnostics.ProcessStartInfo("explorer.exe") { UseShellExecute = false };
                start.ArgumentList.Add(row is null ? target : "/select," + target);
                System.Diagnostics.Process.Start(start)?.Dispose();
            }
            catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException)
            {
                queue.TryEnqueue(() => StatusText.Text = error.Message);
            }
        });
    }

    // MARK: Drag and drop

    /// Dragging a marked row takes all marked rows; dragging any other row takes that row alone.
    private void FileList_DragItemsStarting(object sender, DragItemsStartingEventArgs e)
    {
        var dragged = e.Items.OfType<FileRow>().FirstOrDefault(r => !r.IsParent);
        if (dragged is null || IsStale || (IsLocal && Path == CorePath.Root))
        {
            e.Cancel = true;
            return;
        }
        var chosen = dragged.IsMarked ? rows.Where(r => r.IsMarked).ToList() : [dragged];
        DragPayload.Begin(new ClipItems(Volume, chosen.Select(r => (CorePath.Child(Path, r.Name), r.IsDirectory)).ToList(), false), e.Data);
    }

    private void FileList_DragItemsCompleted(ListViewBase sender, DragItemsCompletedEventArgs args) => DragPayload.End();

    /// The folder a drop at this point would go into: the folder row under the pointer, else the pane's own folder.
    private DropTarget? TargetAt(DragEventArgs e)
    {
        if (IsStale) return null;
        var point = e.GetPosition(null);
        var row = Microsoft.UI.Xaml.Media.VisualTreeHelper.FindElementsInHostCoordinates(point, FileList)
            .OfType<ListViewItem>().Select(item => item.Content as FileRow).FirstOrDefault(r => r is not null);
        if (row is { IsParent: true }) return Path == CorePath.Root ? null : new DropTarget(Volume, CorePath.Parent(Path));
        if (row is { IsDirectory: true }) return new DropTarget(Volume, CorePath.Child(Path, row.Name));
        return new DropTarget(Volume, Path);
    }

    private void FileList_DragOver(object sender, DragEventArgs e)
    {
        var target = TargetAt(e);
        e.AcceptedOperation = DragPayload.Operation(e.Modifiers, target);
        if (target is not null && e.AcceptedOperation != Windows.ApplicationModel.DataTransfer.DataPackageOperation.None)
        {
            var move = e.AcceptedOperation == Windows.ApplicationModel.DataTransfer.DataPackageOperation.Move;
            e.DragUIOverride.Caption = (move ? "Move to " : "Copy to ") + (target.Path == Path ? "this folder" : CorePath.LastComponent(target.Path));
        }
        e.Handled = true;
    }

    private void FileList_Drop(object sender, DragEventArgs e)
    {
        var target = TargetAt(e);
        if (target is null) return;
        var move = e.Modifiers.HasFlag(Windows.ApplicationModel.DataTransfer.DragDrop.DragDropModifiers.Shift);
        Dropped?.Invoke(this, target, e.DataView, move);
        e.Handled = true;
    }

    // MARK: View, edit, open

    private async Task View(FileRow row)
    {
        if (core is null) return;
        var viewer = new ViewerWindow(row.Name, ActualTheme);
        viewer.Activate();
        await viewer.Load(core, Volume, CorePath.Child(Path, row.Name), row.Size);
    }

    /// Enter opens a file with the program Windows has for it; F4 opens it in the editor. Only files on this PC:
    /// a file on a server would have to be fetched first.
    /// Raised for Enter or F4 on a file that is not on this PC; the window fetches a copy and opens that.
    public event Action<PaneView, string, bool>? RemoteOpenRequested;

    private void Launch(FileRow row, bool edit)
    {
        if (!IsLocal) RemoteOpenRequested?.Invoke(this, row.Name, edit);
        else LaunchFile(CorePath.Display(CorePath.Child(Path, row.Name)), row.Name, edit);
    }

    /// Opens a file of this PC with its program, or with the editor from the settings.
    public void LaunchFile(string file, string name, bool edit)
    {
        var editor = string.IsNullOrWhiteSpace(AppSettings.Current.Editor) ? "notepad.exe" : AppSettings.Current.Editor.Trim();
        var queue = DispatcherQueue;
        // Starting a program can take a while (first use, slow disk); it must not hold the window.
        _ = Task.Run(() =>
        {
            try
            {
                var start = edit
                    ? new System.Diagnostics.ProcessStartInfo(editor) { UseShellExecute = false, ArgumentList = { file } }
                    : new System.Diagnostics.ProcessStartInfo(file) { UseShellExecute = true };
                System.Diagnostics.Process.Start(start)?.Dispose();
            }
            catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException)
            {
                queue.TryEnqueue(() => StatusText.Text = name + ": " + error.Message);
            }
        });
    }

    // MARK: Rename

    private static readonly char[] Forbidden = ['/', '\\', ':', '*', '?', '"', '<', '>', '|'];

    private async Task Rename()
    {
        if (core is null || IsStale || FileList.SelectedItem is not FileRow row || row.IsParent || (IsLocal && Path == CorePath.Root)) return;
        var box = new TextBox { Text = row.Name, FontFamily = (FontFamily)Application.Current.Resources["Mono"], IsSpellCheckEnabled = false };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(box, "RenameBox");
        // The stem is selected, so typing keeps the extension.
        box.Loaded += (_, _) => box.Select(0, row.Stem.Length);
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = "Rename",
            Content = box,
            PrimaryButtonText = "Rename",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            RequestedTheme = ActualTheme,
        };
        var answer = await dialog.ShowAsync();
        var name = box.Text.Trim();
        if (answer != ContentDialogResult.Primary || name.Length == 0 || name == row.Name)
        {
            FocusCursor();
            return;
        }
        if (name.IndexOfAny(Forbidden) >= 0 || name is "." or "..")
        {
            StatusText.Text = $"\"{name}\" cannot be used as a name";
            FocusCursor();
            return;
        }
        try
        {
            var reply = await core.CallAsync("tools.rename.apply", new
            {
                folder = new { volume = Volume, path = Path },
                proposals = new[] { new { old = row.Name, @new = name } },
            });
            var failures = reply.GetProperty("failures").EnumerateArray().Select(f => f.GetString()).ToList();
            if (failures.Count > 0)
            {
                StatusText.Text = failures[0] ?? "The name could not be changed";
                FocusCursor();
                return;
            }
        }
        catch (RpcException error)
        {
            StatusText.Text = error.Message;
            FocusCursor();
            return;
        }
        await Navigate(Path, name);
        FoldersChanged?.Invoke(this);
    }


    private async Task NewFolder()
    {
        if (core is null || IsStale || (IsLocal && Path == CorePath.Root)) return;
        var box = new TextBox { PlaceholderText = "Name", FontFamily = (FontFamily)Application.Current.Resources["Mono"] };
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = "New folder in " + Shown(Volume, Path),
            Content = box,
            PrimaryButtonText = "Create",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            RequestedTheme = ActualTheme,
        };
        var answer = await dialog.ShowAsync();
        var name = box.Text.Trim();
        if (answer != ContentDialogResult.Primary || name.Length == 0)
        {
            FocusCursor();
            return;
        }
        // A name with a separator would create somewhere else than the pane shows.
        if (name.IndexOfAny(Forbidden) >= 0 || name is "." or "..")
        {
            StatusText.Text = $"\"{name}\" cannot be used as a name";
            FocusCursor();
            return;
        }
        try
        {
            await core.CallAsync("fs.mkdir", new { path = new { volume = Volume, path = CorePath.Child(Path, name) } });
        }
        catch (RpcException error)
        {
            StatusText.Text = name + ": " + error.Message;
            FocusCursor();
            return;
        }
        await Navigate(Path, name);
        FoldersChanged?.Invoke(this);
    }
}
