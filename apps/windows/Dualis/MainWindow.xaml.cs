using System.Collections.ObjectModel;
using System.Text.Json;
using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace Dualis;

public sealed partial class MainWindow : Window
{
    private CoreClient? core;
    private GlobalHotkey? hotkey;
    private bool hotkeyTaken;

    [System.Runtime.InteropServices.DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [System.Runtime.InteropServices.DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    private PaneView active;
    private readonly ObservableCollection<JobRow> jobs = [];
    private IReadOnlyList<Place> places = [];
    private IReadOnlyList<VolumeInfo> volumes = [];
    private List<FavoriteFolder> favorites = [];

    public MainWindow()
    {
        InitializeComponent();
        active = LeftPane;
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBarArea);
        Closed += (_, _) =>
        {
            hotkey?.Dispose();
            core?.Dispose();
            // Viewer, find and synchronize windows cannot work without the core; they go with the main window.
            Application.Current.Exit();
        };
        Activated += (_, e) =>
        {
            if (e.WindowActivationState == WindowActivationState.Deactivated) return;
            active.FocusCursor();
            // A stick may have been plugged in or pulled while the window was in the background.
            _ = LoadPlaces();
        };
        foreach (var pane in Panes)
        {
            pane.Entered += Activate;
            pane.Navigated += p =>
            {
                Nav(p).Follow(p.Volume, p.Path);
                SaveSession();
            };
            // An open archive is shown by its file name.
            pane.VolumeName = id => id.StartsWith(PaneView.ArchivePrefix, StringComparison.Ordinal) ? CorePath.LastComponent(id[PaneView.ArchivePrefix.Length..]) : volumes.FirstOrDefault(v => v.Id == id)?.Name;
            var nav = Nav(pane);
            nav.Open += (volume, path, where) =>
            {
                var target = where == OpenIn.Other ? (pane == LeftPane ? RightPane : LeftPane) : pane;
                Activate(target);
                if (where == OpenIn.NewTab) target.NewTab();
                _ = target.Navigate(path, null, volume: volume);
            };
            nav.Leave += () => { Activate(pane); pane.FocusCursor(); };
            nav.Retry += volume => _ = VolumeCall("volumes.retry", volume);
            nav.Remove += volume => _ = RemoveVolume(volume);
            nav.Rename += volume => _ = Sheet(() => RenameVolume(volume));
            nav.Favorite += SetFavorite;
            pane.IsFavorite = (volume, path) => Favorites.Contains(favorites, volume, path);
            pane.FavoriteRequested += SetFavorite;
            pane.TerminalRequested += OpenTerminal;
            pane.RemoteOpenRequested += (p, name, edit) => _ = OpenRemote(p, name, edit);
            nav.TreeChanged += SaveSession;
            nav.Dropped += (target, data, move) => _ = Drop(target, data, move, pane);
            pane.OperationRequested += (p, operation) => _ = Run(operation, p);
            pane.PasteRequested += p => _ = Paste(p);
            pane.Dropped += (p, target, data, move) => _ = Drop(target, data, move, p);
            pane.HiddenToggled += () => SetShowHidden(!AppSettings.Current.ShowHidden);
            pane.FoldersChanged += _ => { LeftNav.RefreshTree(); RightNav.RefreshTree(); };
        }
        Activate(LeftPane);
        Transfers.ItemsSource = jobs;
        FileClipboard.Changed += () => DispatcherQueue.TryEnqueue(() => { foreach (var pane in Panes) pane.ShowCut(); });
        Root.Loaded += (_, _) =>
        {
            SizeToScreen();
            _ = Start();
        };
        var icon = System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "Dualis.ico");
        AppWindow.SetIcon(icon);
        TitleIcon.Source = Picture;
        WireDividers();
        // Size and position are remembered; written a moment after the last change, not on every pixel of a drag.
        placementTimer = DispatcherQueue.CreateTimer();
        placementTimer.Interval = TimeSpan.FromMilliseconds(600);
        placementTimer.IsRepeating = false;
        placementTimer.Tick += (_, _) => SaveSession();
        AppWindow.Changed += (_, e) =>
        {
            if (e.DidSizeChange || e.DidPositionChange || e.DidPresenterChange) placementTimer.Start();
        };
    }

    private readonly Microsoft.UI.Dispatching.DispatcherQueueTimer placementTimer;
    private SavedWindow? lastNormal;

    // MARK: Dividers

    private const double NavDefault = 190, NavMin = 120, NavMax = 460;
    private double split = 0.5;

    private void SetSplit(double share)
    {
        split = Math.Clamp(share, 0.2, 0.8);
        LeftPaneColumn.Width = new GridLength(split, GridUnitType.Star);
        RightPaneColumn.Width = new GridLength(1 - split, GridUnitType.Star);
    }

    private static void SetNav(ColumnDefinition column, double width) =>
        column.Width = new GridLength(Math.Clamp(width, NavMin, NavMax), GridUnitType.Pixel);

    /// Navigations between 120 and 460 units wide, the panes between 20 and 80 percent; a double click resets.
    private void WireDividers()
    {
        double start = 0, panes = 0;
        LeftGrip.DragStarted += () => start = LeftNavColumn.ActualWidth;
        LeftGrip.Dragged += dx => SetNav(LeftNavColumn, start + dx);
        LeftGrip.ResetRequested += () => { SetNav(LeftNavColumn, NavDefault); SaveSession(); };
        RightGrip.DragStarted += () => start = RightNavColumn.ActualWidth;
        RightGrip.Dragged += dx => SetNav(RightNavColumn, start - dx);
        RightGrip.ResetRequested += () => { SetNav(RightNavColumn, NavDefault); SaveSession(); };
        MiddleGrip.DragStarted += () => { start = LeftPaneColumn.ActualWidth; panes = LeftPaneColumn.ActualWidth + RightPaneColumn.ActualWidth; };
        MiddleGrip.Dragged += dx => { if (panes > 0) SetSplit((start + dx) / panes); };
        MiddleGrip.ResetRequested += () => { SetSplit(0.5); SaveSession(); };
        foreach (var grip in new[] { LeftGrip, MiddleGrip, RightGrip }) grip.DragEnded += SaveSession;
    }

    /// Puts the window where it was, if that place is still on a screen, and the dividers where they were.
    private void RestoreWindow(SavedWindow? saved)
    {
        if (saved is null) return;
        SetNav(LeftNavColumn, saved.NavLeft);
        SetNav(RightNavColumn, saved.NavRight);
        SetSplit(saved.Split);
        var rect = new Windows.Graphics.RectInt32(saved.X, saved.Y, saved.Width, saved.Height);
        var area = Microsoft.UI.Windowing.DisplayArea.GetFromRect(rect, Microsoft.UI.Windowing.DisplayAreaFallback.Nearest).WorkArea;
        // A screen that is gone (a second monitor unplugged) must not leave the window out of reach.
        var visible = rect.X < area.X + area.Width - 100 && rect.X + rect.Width > area.X + 100 && rect.Y >= area.Y - 10 && rect.Y < area.Y + area.Height - 100;
        if (visible && saved.Width >= 600 && saved.Height >= 400) AppWindow.MoveAndResize(rect);
        lastNormal = saved;
        if (saved.Maximized && AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter presenter) presenter.Maximize();
    }

    private SavedWindow CurrentWindow()
    {
        var presenter = AppWindow.Presenter as Microsoft.UI.Windowing.OverlappedPresenter;
        var state = presenter?.State ?? Microsoft.UI.Windowing.OverlappedPresenterState.Restored;
        var normal = state == Microsoft.UI.Windowing.OverlappedPresenterState.Restored;
        // While maximized or minimized the remembered rectangle stays the last normal one, so "restore" has a size to go back to.
        var x = normal ? AppWindow.Position.X : lastNormal?.X ?? AppWindow.Position.X;
        var y = normal ? AppWindow.Position.Y : lastNormal?.Y ?? AppWindow.Position.Y;
        var w = normal ? AppWindow.Size.Width : lastNormal?.Width ?? AppWindow.Size.Width;
        var h = normal ? AppWindow.Size.Height : lastNormal?.Height ?? AppWindow.Size.Height;
        var now = new SavedWindow(x, y, w, h, state == Microsoft.UI.Windowing.OverlappedPresenterState.Maximized,
                                  LeftNavColumn.Width.Value, RightNavColumn.Width.Value, split);
        if (normal) lastNormal = now;
        return now;
    }

    /// The first size: wide enough for two panes with their navigations, measured in the units the layout uses
    /// (the system wants physical pixels), and never larger than the screen's work area.
    private void SizeToScreen()
    {
        var scale = Root.XamlRoot.RasterizationScale;
        var area = Microsoft.UI.Windowing.DisplayArea.GetFromWindowId(AppWindow.Id, Microsoft.UI.Windowing.DisplayAreaFallback.Nearest).WorkArea;
        var width = (int)Math.Min(1500 * scale, area.Width);
        var height = (int)Math.Min(900 * scale, area.Height);
        AppWindow.MoveAndResize(new Windows.Graphics.RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
    }

    private PaneView[] Panes => [LeftPane, RightPane];
    private PaneView Other => active == LeftPane ? RightPane : LeftPane;

    private void Activate(PaneView pane)
    {
        active = pane;
        foreach (var p in Panes) p.IsActive = p == pane;
    }

    private async Task Start()
    {
        var corePath = CoreClient.FindCore();
        if (corePath is null)
        {
            LeftPane.ShowMessage("dualisd.exe was not found. Build the core (apps/windows/scripts/build.ps1) or set DUALIS_CORE.");
            return;
        }
        try
        {
            core = new CoreClient(corePath);
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            LeftPane.ShowMessage("The core could not be started: " + error.Message);
            return;
        }
        ClearOpenCache();
        core.Exited += () => DispatcherQueue.TryEnqueue(() =>
        {
            foreach (var pane in Panes) pane.ShowMessage("The core has stopped.");
        });
        foreach (var pane in Panes)
        {
            pane.Attach(core);
            Nav(pane).Attach(core);
        }
        core.Notification += (method, data) =>
        {
            if (method == "jobs.changed") DispatcherQueue.TryEnqueue(() => ShowJobs(data));
            if (method == "volumes.changed") DispatcherQueue.TryEnqueue(() => ShowVolumes(data));
        };
        // Runs for as long as the core lives; its answer never comes, the events do.
        _ = core.CallAsync("events.subscribe", new { topics = new[] { "jobs", "volumes" } });
        await LoadPlaces();

        await AppSettings.Load();
        favorites = await Favorites.Load();
        ApplyAppearance();
        hotkey = new GlobalHotkey(WinRT.Interop.WindowNative.GetWindowHandle(this));
        hotkey.Pressed += Summon;
        ApplyHotkey();
        var session = await Session.Load();
        RestoreWindow(session?.Window);
        LeftPane.HideColumns(session?.Left?.HiddenColumns);
        RightPane.HideColumns(session?.Right?.HiddenColumns);
        var home = CorePath.FromNative(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        var forced = Environment.GetEnvironmentVariable("DUALIS_START");
        if (session?.ActiveRight == true && forced is null) Activate(RightPane);
        restoring = true;
        LeftNav.RestoreTree(session?.LeftTree);
        RightNav.RestoreTree(session?.RightTree);
        var left = forced is not null ? [new PaneTab { Path = CorePath.FromNative(forced) }] : Tabs(session?.Left);
        await Task.WhenAll(LeftPane.Restore(left, forced is null ? session?.Left?.Active ?? 0 : 0, home, session?.Left?.Sort, session?.Left?.SortDescending ?? false),
                           RightPane.Restore(Tabs(session?.Right), session?.Right?.Active ?? 0, home, session?.Right?.Sort, session?.Right?.SortDescending ?? false));
        restoring = false;
        active.FocusCursor();
        // A key that silently does nothing would be a puzzle; say so once, where the eye is.
        if (hotkeyTaken) active.ShowMessage($"The key {AppSettings.Current.Hotkey} is used by another program and will not bring Dualis to the front; choose another in Settings");
    }

    private static List<PaneTab> Tabs(SavedPane? saved) =>
        saved?.Tabs?.Where(t => !string.IsNullOrEmpty(t.Path)).Select(t => new PaneTab { Volume = t.Volume ?? "local", Path = t.Path, Pinned = t.Pinned, Name = t.Title }).ToList() ?? [];

    /// Only pinned tabs are permanent; the active tab is kept too so the pane reopens where it was (as on the Mac).
    private static SavedPane Saved(PaneView pane)
    {
        var kept = pane.Tabs.Select((tab, i) => (tab, i)).Where(x => x.tab.Pinned || x.i == pane.CurrentTab).ToList();
        return new SavedPane(kept.Select(x => new SavedTab(x.tab.Path, x.tab.Pinned, x.tab.Volume == "local" ? null : x.tab.Volume, x.tab.Name)).ToList(), kept.FindIndex(x => x.i == pane.CurrentTab), pane.SortKey, pane.SortDescending, [.. pane.HiddenColumns]);
    }

    // True until the saved session has been applied: nothing may be written over it before it was read.
    private bool restoring = true;

    private void SaveSession()
    {
        if (restoring) return;
        Session.Save(new Session(Saved(LeftPane), Saved(RightPane), active == RightPane, LeftNav.TreeState, RightNav.TreeState, CurrentWindow()));
    }

    private static bool Held(VirtualKey key) =>
        Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

    private void Root_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        // Tab changes the pane; it must not wander through the controls of the window.
        if (!dialogOpen && FocusManager.GetFocusedElement(Root.XamlRoot) is not TextBox)
        {
            // The tools and the connect sheet; checked here so they win over the pane's own keys (F7 alone is New Folder).
            Action? command = e.Key switch
            {
                VirtualKey.K when Held(VirtualKey.Control) && Held(VirtualKey.Shift) => () => _ = Sheet(() => Tools.Checksums(core!, active, Root.XamlRoot, Root.ActualTheme)),
                VirtualKey.K when Held(VirtualKey.Control) => () => _ = Connect(),
                (VirtualKey)188 when Held(VirtualKey.Control) => () => _ = Sheet(ShowSettings),
                VirtualKey.F7 when Held(VirtualKey.Menu) => FindFiles,
                // As in Total Commander, where these open the drive lists of the two sides.
                VirtualKey.F1 when Held(VirtualKey.Menu) => () => { Activate(LeftPane); LeftNav.FocusCursor(); },
                VirtualKey.F2 when Held(VirtualKey.Menu) => () => { Activate(RightPane); RightNav.FocusCursor(); },
                VirtualKey.M when Held(VirtualKey.Control) => () => _ = Sheet(() => Tools.MultiRename(core!, active, Root.XamlRoot, Root.ActualTheme)),
                VirtualKey.Y when Held(VirtualKey.Control) => SyncFolders,
                VirtualKey.D when Held(VirtualKey.Control) && Held(VirtualKey.Shift) => ToggleFavorite,
                VirtualKey.D when Held(VirtualKey.Control) => () => _ = Sheet(() => Tools.Compare(core!, active, Other, Root.XamlRoot, Root.ActualTheme)),
                _ => null,
            };
            if (command is not null && core is not null)
            {
                command();
                e.Handled = true;
                return;
            }
        }
        if (e.Key != VirtualKey.Tab || FocusManager.GetFocusedElement(Root.XamlRoot) is TextBox || dialogOpen) return;
        if (FocusManager.GetFocusedElement(Root.XamlRoot) is NavigationView from)
        {
            var own = from == LeftNav ? LeftPane : RightPane;
            Activate(own);
            own.FocusCursor();
            e.Handled = true;
            return;
        }
        if (Held(VirtualKey.Control))
        {
            active.CycleTab(Held(VirtualKey.Shift) ? -1 : 1);
            e.Handled = true;
            return;
        }
        Activate(Other);
        active.FocusCursor();
        SaveSession();
        e.Handled = true;
    }

    // MARK: File operations

    private bool dialogOpen;

    private static object At(string volume, string path) => new { volume, path };

    /// F5, F6, F8: the chosen rows of a pane; copy and move go to the other pane's folder.
    private Task Run(FileOperation operation, PaneView source)
    {
        var chosen = source.Chosen();
        // Servers have no Recycle Bin; there F8 deletes for good, and says so.
        if (operation == FileOperation.Trash && !source.IsLocal) operation = FileOperation.Delete;
        if (chosen.Count == 0 || source.IsStale || (source.IsLocal && source.Path == CorePath.Root))
        {
            source.ShowMessage(source.IsStale ? "The volume is offline; this is the last listing seen" : "Nothing to " + operation.ToString().ToLowerInvariant() + " here");
            return Task.CompletedTask;
        }
        var items = chosen.Select(row => (CorePath.Child(source.Path, row.Name), row.IsDirectory)).ToList();
        var other = source == LeftPane ? RightPane : LeftPane;
        return Transfer(operation, source.Volume, items, new DropTarget(other.Volume, other.Path), other.IsStale, source);
    }

    /// Ctrl+V: what is on the clipboard goes into this pane's folder, as a copy, or as a move after a cut.
    private async Task Paste(PaneView into)
    {
        var clip = await FileClipboard.Get();
        if (clip is null)
        {
            into.ShowMessage("Nothing to paste: no files were cut or copied");
            return;
        }
        var done = await Transfer(clip.Cut ? FileOperation.Move : FileOperation.Copy, clip.Volume, clip.Items, new DropTarget(into.Volume, into.Path), into.IsStale, into);
        if (done && clip.Cut) FileClipboard.Clear();
    }

    /// Asks once, then hands the work to the core as a background job. True when a job was started.
    /// A drop from a pane, a tree or another program: the same sheet as F5 and F6, then a background job.
    private async Task Drop(DropTarget target, Windows.ApplicationModel.DataTransfer.DataPackageView data, bool move, PaneView report)
    {
        var items = await DragPayload.Read(data);
        if (items is null)
        {
            report.ShowMessage("Nothing that can be dropped here: only files and folders");
            return;
        }
        var offline = target.Volume != "local" && volumes.FirstOrDefault(v => v.Id == target.Volume)?.IsOnline != true;
        await Transfer(move ? FileOperation.Move : FileOperation.Copy, items.Volume, items.Items, target, offline, report);
    }

    private string ShownAt(DropTarget target) =>
        target.Volume == "local" ? CorePath.Display(target.Path) : (volumes.FirstOrDefault(v => v.Id == target.Volume)?.Name ?? target.Volume) + ":" + target.Path;

    private async Task<bool> Transfer(FileOperation operation, string volume, IReadOnlyList<(string Path, bool IsDirectory)> items, DropTarget target, bool targetOffline, PaneView report)
    {
        if (core is null || dialogOpen) return false;
        var transfers = operation is FileOperation.Copy or FileOperation.Move;
        if (transfers)
        {
            var problem = targetOffline ? "The volume is offline; nothing can be put there now" : DragPayload.Refusal(volume, items, target);
            if (problem is not null)
            {
                report.ShowMessage(problem);
                return false;
            }
        }

        var what = items.Count == 1 ? $"\"{CorePath.LastComponent(items[0].Path)}\"" : $"{items.Count} items";
        var conflict = new RadioButtons { Header = "If a name is already there", SelectedIndex = 0, Items = { "Skip", "Overwrite", "Keep both" } };
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.ActualTheme,
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
        };
        switch (operation)
        {
            case FileOperation.Copy:
            case FileOperation.Move:
                dialog.Title = $"{operation} {what}";
                dialog.PrimaryButtonText = operation.ToString();
                dialog.Content = new StackPanel
                {
                    Spacing = 12,
                    Children = { new TextBlock { Text = "to " + ShownAt(target), TextWrapping = TextWrapping.Wrap }, conflict },
                };
                break;
            case FileOperation.Trash:
                dialog.Title = $"Move {what} to the Recycle Bin?";
                dialog.PrimaryButtonText = "Move to Recycle Bin";
                break;
            case FileOperation.Delete:
                dialog.Title = $"Delete {what} permanently?";
                dialog.Content = new TextBlock { Text = "This cannot be undone.", TextWrapping = TextWrapping.Wrap };
                dialog.PrimaryButtonText = "Delete";
                break;
        }
        dialogOpen = true;
        ContentDialogResult answer;
        try { answer = await dialog.ShowAsync(); } finally { dialogOpen = false; }
        report.FocusCursor();
        if (answer != ContentDialogResult.Primary) return false;

        var sources = items.Select(item => At(volume, item.Path)).ToArray();
        try
        {
            if (transfers)
            {
                await core.CallAsync("jobs.submit", new
                {
                    kind = operation == FileOperation.Copy ? "copy" : "move",
                    sources,
                    destination = At(target.Volume, target.Path),
                    conflict = new[] { "skip", "overwrite", "keepBoth" }[Math.Max(conflict.SelectedIndex, 0)],
                });
            }
            else
            {
                await core.CallAsync("jobs.submit", new { kind = operation == FileOperation.Trash ? "trash" : "delete", sources });
            }
            return true;
        }
        catch (RpcException error)
        {
            report.ShowMessage(error.Message);
            return false;
        }
    }

    /// Why a copy or move makes no sense, or null. The same rules as the Mac app's drops (PaneCore.DropRules).
    // MARK: Navigation

    private NavigationView Nav(PaneView pane) => pane == LeftPane ? LeftNav : RightNav;

    private void ShowNavigation()
    {
        foreach (var pane in Panes)
        {
            Nav(pane).Show(places, volumes, favorites);
            Nav(pane).Follow(pane.Volume, pane.Path);
        }
    }

    /// Adds or removes one of the user's own favourite folders and shows the list in both navigations.
    private void SetFavorite(string volume, string path, bool add)
    {
        var name = CorePath.LastComponent(path);
        if (name.Length == 0) name = volume == "local" ? CorePath.Display(path) : volumes.FirstOrDefault(v => v.Id == volume)?.Name ?? volume;
        favorites = add ? Favorites.Add(favorites, volume, path, name) : Favorites.Remove(favorites, volume, path);
        Favorites.Save(favorites);
        ShowNavigation();
        active.ShowMessage(add ? "Added to Favorites." : "Removed from Favorites.");
    }

    /// Ctrl+Shift+D: the active pane's folder becomes a favourite, or stops being one.
    private void ToggleFavorite()
    {
        if (active.Volume.StartsWith(PaneView.ArchivePrefix, StringComparison.Ordinal) || (active.IsLocal && active.Path == CorePath.Root))
        {
            active.ShowMessage("This place cannot be a favourite.");
            return;
        }
        SetFavorite(active.Volume, active.Path, !Favorites.Contains(favorites, active.Volume, active.Path));
    }

    private async Task LoadPlaces()
    {
        if (core is null) return;
        try
        {
            var reply = await core.CallAsync("places.list");
            var listed = reply.EnumerateArray().Select(p => new Place(p.GetProperty("name").GetString() ?? "", p.GetProperty("path").GetString() ?? "",
                                                                       p.GetProperty("group").GetString() == "volume", p.GetProperty("group").GetString() == "cloud")).ToList();
            if (listed.SequenceEqual(places)) return;
            places = listed;
            ShowNavigation();
        }
        catch (RpcException)
        {
        }
    }

    private void ShowVolumes(JsonElement all)
    {
        if (all.ValueKind != JsonValueKind.Array) return;
        var before = volumes;
        volumes = all.EnumerateArray().Select(VolumeInfo.From).ToList();
        ShowNavigation();
        // A pane on a volume that just went away or came back shows the matching state: stale listing or live again.
        foreach (var pane in Panes.Where(p => !p.IsLocal))
        {
            var was = before.FirstOrDefault(v => v.Id == pane.Volume)?.IsOnline;
            var now = volumes.FirstOrDefault(v => v.Id == pane.Volume)?.IsOnline;
            if (was != now) _ = pane.Reload();
        }
    }

    // MARK: Appearance and settings

    /// Puts theme and sizes into effect: the XAML parts follow the root's theme, the parts built in code are drawn again.
    private void ApplyAppearance()
    {
        Root.RequestedTheme = Palette.Element;
        ThemeButton.Content = Palette.IsLight ? "Dark" : "Light";
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(ThemeButton, Palette.IsLight ? "Switch to dark" : "Switch to light");
        HiddenButton.IsChecked = AppSettings.Current.ShowHidden;
        // The caption buttons are drawn by the system on top of our header and need the matching ink.
        var ink = Palette.IsLight ? Microsoft.UI.Colors.Black : Microsoft.UI.Colors.White;
        AppWindow.TitleBar.ButtonForegroundColor = ink;
        AppWindow.TitleBar.ButtonHoverForegroundColor = ink;
        foreach (var pane in Panes) pane.Restyle();
        foreach (var job in jobs) job.Restyle();
        ShowJobsHeader();
        ShowNavigation();
    }

    /// Takes the key of the settings; remembers when another program already holds it, for the Settings sheet.
    private void ApplyHotkey()
    {
        var spec = HotkeySpec.Parse(AppSettings.Current.Hotkey);
        hotkeyTaken = hotkey is not null && !hotkey.Register(spec);
    }

    /// The global key: brings the window to the front from anywhere; pressed while it is in front, puts it away.
    private void Summon()
    {
        var handle = WinRT.Interop.WindowNative.GetWindowHandle(this);
        var presenter = AppWindow.Presenter as Microsoft.UI.Windowing.OverlappedPresenter;
        var minimized = presenter?.State == Microsoft.UI.Windowing.OverlappedPresenterState.Minimized;
        if (!minimized && GetForegroundWindow() == handle && AppSettings.Current.HotkeyTogglesHide)
        {
            presenter?.Minimize();
            return;
        }
        if (minimized) presenter?.Restore();
        AppWindow.Show();
        SetForegroundWindow(handle);
        active.FocusCursor();
    }

    /// Hidden items are shown or left out everywhere at once: both panes and both trees read again.
    private void SetShowHidden(bool show)
    {
        if (AppSettings.Current.ShowHidden == show) return;
        AppSettings.Current.ShowHidden = show;
        AppSettings.Save();
        HiddenButton.IsChecked = show;
        foreach (var pane in Panes)
        {
            _ = pane.Reload();
            Nav(pane).RefreshTree();
        }
    }

    private void ThemeButton_Click(object sender, RoutedEventArgs e)
    {
        AppSettings.Current.Theme = Palette.IsLight ? "dark" : "light";
        AppSettings.Save();
        ApplyAppearance();
        active.FocusCursor();
    }

    private void HiddenButton_Click(object sender, RoutedEventArgs e)
    {
        SetShowHidden(HiddenButton.IsChecked == true);
        active.FocusCursor();
    }

    private void SettingsButton_Click(object sender, RoutedEventArgs e) => _ = Sheet(ShowSettings);

    private async Task ShowSettings()
    {
        var settings = AppSettings.Current;
        var theme = new RadioButtons { Header = "Appearance", MaxColumns = 3, Items = { "Dark", "Light", "As Windows" }, SelectedIndex = settings.Theme switch { "light" => 1, "system" => 2, _ => 0 } };
        var size = new ComboBox { Header = "Text size of the file lists", ItemsSource = new[] { 10.0, 11.0, 12.0, 13.0, 14.0, 16.0, 18.0 }, SelectedItem = settings.FontSize, Width = 220 };
        var hidden = new CheckBox { Content = "Show hidden files and folders (Ctrl+H)", IsChecked = settings.ShowHidden };
        hidden.Click += (_, _) => SetShowHidden(hidden.IsChecked == true);
        var editor = new TextBox { Header = "Editor for F4 (program, started with the file)", Text = settings.Editor, IsSpellCheckEnabled = false };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(editor, "SettingsEditor");
        // The field takes the next key combination pressed in it; Backspace or Delete switches the key off.
        var summon = new TextBox { Header = "Key that brings Dualis to the front, from any program", Text = settings.Hotkey, IsReadOnly = true, PlaceholderText = "none (press a combination)" };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(summon, "SettingsHotkey");
        var summonNote = new TextBlock { FontSize = 11, TextWrapping = TextWrapping.Wrap, Foreground = Palette.Brush("Dim") };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(summonNote, "ToolHotkeyNote");
        void Describe()
        {
            summonNote.Text = settings.Hotkey.Length == 0 ? "Switched off." : hotkeyTaken ? "Another program already uses this combination; it will not work until you choose a different one." : "Click the field and press the keys. Needs Ctrl, Alt or Win, or a function key.";
            summonNote.Foreground = Palette.Brush(hotkeyTaken ? "Mark" : "Dim");
        }
        Describe();
        summon.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is VirtualKey.Tab or VirtualKey.Escape) return;
            e.Handled = true;
            if (e.Key is VirtualKey.Back or VirtualKey.Delete && !Held(VirtualKey.Control) && !Held(VirtualKey.Menu))
            {
                settings.Hotkey = "";
            }
            else
            {
                var spec = HotkeySpec.From(e.Key, Held(VirtualKey.Control), Held(VirtualKey.Menu), Held(VirtualKey.Shift), Held(VirtualKey.LeftWindows) || Held(VirtualKey.RightWindows));
                if (spec is null) return;
                settings.Hotkey = spec.Display;
            }
            summon.Text = settings.Hotkey;
            ApplyHotkey();
            Describe();
        };
        var toggles = new CheckBox { Content = "Pressing it again puts the window away", IsChecked = settings.HotkeyTogglesHide };
        toggles.Click += (_, _) => settings.HotkeyTogglesHide = toggles.IsChecked == true;
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.ActualTheme,
            Title = "Settings",
            CloseButtonText = "Done",
            Content = new StackPanel { Spacing = 14, Width = 420, Children = { theme, size, hidden, editor, summon, summonNote, toggles } },
        };
        // Appearance changes show at once, behind the sheet; there is nothing to confirm or to take back.
        theme.SelectionChanged += (_, _) =>
        {
            settings.Theme = new[] { "dark", "light", "system" }[Math.Max(theme.SelectedIndex, 0)];
            ApplyAppearance();
            dialog.RequestedTheme = Palette.Element;
        };
        size.SelectionChanged += (_, _) =>
        {
            if (size.SelectedItem is double chosen) settings.FontSize = chosen;
            ApplyAppearance();
        };
        await dialog.ShowAsync();
        settings.Editor = editor.Text.Trim().Length == 0 ? "notepad.exe" : editor.Text.Trim();
        AppSettings.Save();
    }

    // MARK: Tools

    /// Runs a tool that shows a sheet; the keyboard goes back to the pane when the sheet closes.
    private async Task Sheet(Func<Task> tool)
    {
        if (core is null || dialogOpen) return;
        dialogOpen = true;
        try { await tool(); } finally { dialogOpen = false; }
        active.FocusCursor();
    }

    private void FindFiles()
    {
        if (core is null) return;
        var pane = active;
        var window = new FindWindow(core, pane.Volume, pane.Path, pane.ShownPath, Root.ActualTheme, (folder, name) =>
        {
            Activate();
            Activate(pane);
            _ = pane.Navigate(folder, name);
        });
        window.Activate();
    }

    private void SyncFolders()
    {
        if (core is null) return;
        if (LeftPane.IsStale || RightPane.IsStale || (LeftPane.IsLocal && LeftPane.Path == CorePath.Root) || (RightPane.IsLocal && RightPane.Path == CorePath.Root))
        {
            active.ShowMessage("Synchronize needs a folder in both panes");
            return;
        }
        if (LeftPane.Volume == RightPane.Volume && LeftPane.Path == RightPane.Path)
        {
            active.ShowMessage("Both panes show the same folder");
            return;
        }
        new SyncWindow(core, LeftPane.Here, RightPane.Here, LeftPane.ShownPath, RightPane.ShownPath, Root.ActualTheme).Activate();
    }

    private void ToolFind_Click(object sender, RoutedEventArgs e) => FindFiles();
    private void ToolSync_Click(object sender, RoutedEventArgs e) => SyncFolders();
    private void ToolRename_Click(object sender, RoutedEventArgs e) => _ = Sheet(() => Tools.MultiRename(core!, active, Root.XamlRoot, Root.ActualTheme));
    private void ToolCompare_Click(object sender, RoutedEventArgs e) => _ = Sheet(() => Tools.Compare(core!, active, Other, Root.XamlRoot, Root.ActualTheme));
    private void ToolChecksums_Click(object sender, RoutedEventArgs e) => _ = Sheet(() => Tools.Checksums(core!, active, Root.XamlRoot, Root.ActualTheme));

    private async Task RenameVolume(VolumeInfo volume)
    {
        var box = new TextBox { Text = volume.Name, PlaceholderText = "empty = the server's own name" };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(box, "VolumeNameBox");
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.ActualTheme,
            Title = "Rename volume",
            Content = new StackPanel { Spacing = 8, Children = { new TextBlock { Text = volume.Url, TextWrapping = TextWrapping.Wrap, Foreground = Palette.Brush("Dim") }, box } },
            PrimaryButtonText = "Rename",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || core is null) return;
        // Only the label changes; the connection stays as it is.
        try { await core.CallAsync("volumes.rename", new { volume = volume.Id, name = box.Text.Trim() }); }
        catch (RpcException error) { active.ShowMessage(error.Message); }
    }

    /// F9: a terminal in the pane's folder; on an SFTP volume an SSH session to its server.
    private void OpenTerminal(PaneView pane)
    {
        string? folder = null;
        var arguments = new List<string>();
        if (pane.IsLocal)
        {
            if (pane.Path == CorePath.Root) { pane.ShowMessage("Open a folder first"); return; }
            folder = CorePath.Display(pane.Path);
        }
        else
        {
            var volume = volumes.FirstOrDefault(v => v.Id == pane.Volume);
            if (volume?.Protocol != "sftp" || !Uri.TryCreate(volume.Url, UriKind.Absolute, out var url))
            {
                pane.ShowMessage("A terminal is only available on this PC and on SFTP volumes");
                return;
            }
            arguments.Add("ssh");
            arguments.Add(url.UserInfo.Length > 0 ? url.UserInfo + "@" + url.Host : url.Host);
            if (!url.IsDefaultPort && url.Port > 0) { arguments.Add("-p"); arguments.Add(url.Port.ToString()); }
        }
        var queue = DispatcherQueue;
        _ = Task.Run(() =>
        {
            // Windows Terminal when it is installed, else the classic console; each argument is passed on its own.
            foreach (var program in new[] { "wt.exe", arguments.Count > 0 ? "ssh.exe" : "powershell.exe" })
            {
                try
                {
                    var start = new System.Diagnostics.ProcessStartInfo(program) { UseShellExecute = program != "wt.exe" && arguments.Count == 0 };
                    if (program == "wt.exe")
                    {
                        if (folder is not null) { start.ArgumentList.Add("-d"); start.ArgumentList.Add(folder); }
                        foreach (var a in arguments) start.ArgumentList.Add(a);
                    }
                    else
                    {
                        foreach (var a in arguments.Skip(1)) start.ArgumentList.Add(a);
                        start.UseShellExecute = true;
                    }
                    if (folder is not null) start.WorkingDirectory = folder;
                    System.Diagnostics.Process.Start(start)?.Dispose();
                    return;
                }
                catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException)
                {
                    if (program != "wt.exe") queue.TryEnqueue(() => pane.ShowMessage("No terminal could be started: " + error.Message));
                }
            }
        });
    }

    private void ToolTerminal_Click(object sender, RoutedEventArgs e) => OpenTerminal(active);
    private void ToolAbout_Click(object sender, RoutedEventArgs e) => _ = Sheet(ShowAbout);
    private void ToolRenameTab_Click(object sender, RoutedEventArgs e) => _ = Sheet(() => active.RenameCurrentTab());

    private void FKey_Click(object sender, RoutedEventArgs e)
    {
        if (core is null || dialogOpen || sender is not Button { Tag: string command }) return;
        // The click must not leave the keyboard on the bar: the next key belongs to the pane again.
        active.FocusCursor();
        if (command == "Connect") _ = Connect(); else active.Run(command);
    }

    /// The app's icon as a picture, for the title bar and About (the .ico beside it is what Windows itself shows).
    private static Microsoft.UI.Xaml.Media.Imaging.BitmapImage Picture =>
        new(new Uri(System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "Dualis-192.png")));

    private async Task ShowAbout()
    {
        var version = System.Reflection.Assembly.GetExecutingAssembly().GetName().Version;
        var stamp = System.IO.Path.Combine(AppContext.BaseDirectory, "VERSION.txt");
        // A packaged copy carries version, build, commit, date and author in VERSION.txt (written by make-dist.ps1 from
        // git, so nothing personal is in the sources); a development build only knows its version.
        var built = await Task.Run(() => System.IO.File.Exists(stamp) ? System.IO.File.ReadAllLines(stamp) : []);
        string Stamped(string key) => built.Skip(1).Select(l => l.Split(": ", 2)).FirstOrDefault(p => p.Length == 2 && p[0] == key)?[1].Trim() is { Length: > 0 } value ? value : "—";
        var date = Stamped("Date");
        if (DateTime.TryParseExact(date, "yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.None, out var day)) date = day.ToLongDateString();
        var facts = new Grid { ColumnSpacing = 16, RowSpacing = 7, Padding = new Thickness(14, 11, 14, 12), CornerRadius = new CornerRadius(8),
                               Background = Palette.Brush("Bg2"), BorderBrush = Palette.Brush("Line"), BorderThickness = new Thickness(1) };
        facts.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        facts.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        void Fact(string label, string value)
        {
            var row = facts.RowDefinitions.Count;
            facts.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var name = new TextBlock { Text = label, FontSize = 12, Foreground = Palette.Brush("Dim") };
            var text = new TextBlock { Text = value, FontSize = 12, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(text, "About" + label);
            Grid.SetRow(name, row);
            Grid.SetRow(text, row);
            Grid.SetColumn(text, 1);
            facts.Children.Add(name);
            facts.Children.Add(text);
        }
        Fact("Version", built.Length > 0 ? built[0].Trim() : $"{version?.Major}.{version?.Minor}.{version?.Build} (development build)");
        Fact("Date", date);
        Fact("Author", Stamped("Author"));
        var lines = new List<string>();
        if (core is not null)
        {
            try
            {
                var info = await core.CallAsync("core.info");
                lines.Add($"Core: protocol {info.GetProperty("protocol").GetDouble():0}, process {info.GetProperty("pid").GetDouble():0}");
                lines.Add(core.CorePath);
            }
            catch (RpcException)
            {
                lines.Add("The core does not answer.");
            }
        }
        var text = new TextBlock { Text = string.Join(Environment.NewLine, lines), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, FontSize = 11, Foreground = Palette.Brush("Dim") };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(text, "ToolAbout");
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.ActualTheme,
            Title = "Dualis",
            Content = new StackPanel
            {
                Spacing = 12, Width = 460,
                Children = { new Image { Source = Picture, Width = 80, Height = 80, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(-6, -4, 0, 0) },
                             new TextBlock { Text = "A fast dual-pane file manager for Windows with permanent network volumes that never get in the way.", TextWrapping = TextWrapping.Wrap }, facts, text },
            },
            CloseButtonText = "Close",
        };
        await dialog.ShowAsync();
    }

    private void ConnectButton_Click(object sender, RoutedEventArgs e) => _ = Connect();

    /// Ctrl+K: maps a server. A volume that connects is opened in the active pane at once.
    private async Task Connect()
    {
        if (core is null || dialogOpen) return;
        dialogOpen = true;
        VolumeInfo? added;
        try { added = await new ConnectSheet(core, Root.XamlRoot, Root.ActualTheme).Show(); } finally { dialogOpen = false; }
        if (added is null || !added.IsOnline)
        {
            active.FocusCursor();
            return;
        }
        // The event with the new volume may still be on its way; the pane needs the name for its path line now.
        if (volumes.All(v => v.Id != added.Id))
        {
            volumes = [.. volumes, added];
            ShowNavigation();
        }
        await active.Navigate("/", null, volume: added.Id);
    }

    private async Task VolumeCall(string method, VolumeInfo volume)
    {
        if (core is null) return;
        try { await core.CallAsync(method, new { volume = volume.Id }); } catch (RpcException error) { active.ShowMessage(error.Message); }
    }

    private async Task RemoveVolume(VolumeInfo volume)
    {
        if (dialogOpen) return;
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.ActualTheme,
            Title = $"Remove \"{volume.Name}\"?",
            Content = new TextBlock { Text = volume.Url + "\nThe mapping and its stored password are removed. Nothing on the server changes.", TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = "Remove",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        dialogOpen = true;
        ContentDialogResult answer;
        try { answer = await dialog.ShowAsync(); } finally { dialogOpen = false; }
        active.FocusCursor();
        if (answer != ContentDialogResult.Primary) return;
        var home = CorePath.FromNative(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        foreach (var pane in Panes.Where(p => p.Volume == volume.Id)) _ = pane.Navigate(home, null, takeFocus: false, volume: "local");
        await VolumeCall("volumes.remove", volume);
        // A favourite on a volume that no longer exists could never be opened again.
        if (favorites.Any(f => f.At.Volume == volume.Id))
        {
            favorites = Favorites.RemoveVolume(favorites, volume.Id);
            Favorites.Save(favorites);
            ShowNavigation();
        }
    }

    // MARK: Transfers strip

    private void ShowJobs(JsonElement all)
    {
        if (all.ValueKind != JsonValueKind.Array) return;
        var seen = new HashSet<long>();
        var ended = false;
        foreach (var job in all.EnumerateArray())
        {
            var id = job.TryGetProperty("id", out var value) && value.TryGetDouble(out var number) ? (long)number : 0;
            seen.Add(id);
            var row = jobs.FirstOrDefault(j => j.Id == id);
            var wasActive = row?.IsActive ?? true;
            if (row is null)
            {
                row = new JobRow { Id = id };
                jobs.Add(row);
            }
            row.Update(job);
            if (wasActive && !row.IsActive)
            {
                ended = true;
                // A job that went through without a problem needs no click; anything else stays until dismissed.
                if (row.EndedCleanly) _ = DismissLater(id);
            }
        }
        for (var i = jobs.Count - 1; i >= 0; i--)
        {
            if (!seen.Contains(jobs[i].Id)) jobs.RemoveAt(i);
        }
        ShowJobsHeader();
        // The core does not say which folders a job touched, so both panes look again.
        if (ended)
        {
            foreach (var pane in Panes)
            {
                _ = pane.Reload();
                Nav(pane).RefreshTree();
            }
        }
    }

    private bool pulsing;

    private void ShowJobsHeader()
    {
        JobsPanel.Visibility = jobs.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        var running = jobs.Where(j => j.IsRunning).ToList();
        // Begin starts the animation over, so it is called only when the state changes.
        if (running.Count > 0 != pulsing)
        {
            pulsing = running.Count > 0;
            if (pulsing) JobsPulse.Begin(); else { JobsPulse.Stop(); JobsDot.Opacity = 1; }
        }
        if (jobs.Count == 0) return;

        var open = jobs.Where(j => j.IsActive).ToList();
        int cancelling = open.Count(j => j.Cancelling), paused = open.Count(j => j.State == "paused" && !j.Cancelling),
            waiting = open.Count(j => j.State == "queued" && !j.Cancelling), troubled = jobs.Count(j => j.Troubled),
            done = jobs.Count - open.Count - troubled;
        var parts = new List<string>();
        if (running.Count > 0) parts.Add(running.Count == 1 ? "1 job running" : $"{running.Count} jobs running");
        if (cancelling > 0) parts.Add($"{cancelling} cancelling");
        if (paused > 0) parts.Add($"{paused} paused");
        if (waiting > 0) parts.Add($"{waiting} waiting");
        double rate = running.Sum(j => j.BytesPerSecond);
        long total = open.Sum(j => j.BytesTotal), reached = open.Sum(j => j.BytesDone);
        var fraction = total > 0 ? Math.Min(1, (double)reached / total) : open.Count > 0 ? open.Average(j => j.Fraction) : 1;
        if (running.Count > 0 && rate >= 1) parts.Add(JobRow.Rate(rate));
        if (open.Count > 0) parts.Add($"{(int)(fraction * 100)}%");
        long left = running.Sum(j => j.BytesTotal - j.BytesDone);
        if (rate >= 1 && left > 0) parts.Add(JobRow.TimeLeft(left / rate));
        if (done > 0) parts.Add($"{done} done");

        // Only the part about trouble is coloured: jobs that run fine must not look alarming because another failed.
        var attention = troubled == 0 ? "" : troubled == 1 ? "1 needs a look" : $"{troubled} need a look";
        JobsSummary.Text = string.Join(" · ", parts);
        JobsAttention.Text = attention.Length == 0 ? "" : (parts.Count > 0 ? " · " : "") + attention;
        JobsAttention.Foreground = Palette.Brush("Mark");
        JobsDot.Fill = Palette.Brush(running.Count > 0 ? "Accent" : troubled > 0 ? "Mark" : "Off");
        JobsOverall.Value = fraction * 100;
        JobsOverall.Visibility = open.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        JobsClear.Visibility = open.Count < jobs.Count ? Visibility.Visible : Visibility.Collapsed;
        var collapsed = AppSettings.Current.JobsCollapsed;
        JobsRows.Visibility = collapsed ? Visibility.Collapsed : Visibility.Visible;
        JobsChevron.Glyph = collapsed ? "\uE76C" : "\uE70D";
    }

    private void JobsHeader_Tapped(object sender, Microsoft.UI.Xaml.Input.TappedRoutedEventArgs e)
    {
        AppSettings.Current.JobsCollapsed = !AppSettings.Current.JobsCollapsed;
        AppSettings.Save();
        ShowJobsHeader();
    }

    private void JobsClear_Click(object sender, RoutedEventArgs e)
    {
        foreach (var id in jobs.Where(j => !j.IsActive).Select(j => j.Id).ToList()) _ = JobCall("jobs.dismiss", id);
    }

    private async Task DismissLater(long id)
    {
        await Task.Delay(TimeSpan.FromSeconds(3));
        await JobCall("jobs.dismiss", id);
    }

    private async Task JobCall(string method, long id)
    {
        if (core is null) return;
        try { await core.CallAsync(method, new { id }); } catch (RpcException) { }
    }

    private void JobPause_Click(object sender, RoutedEventArgs e) => _ = JobCall("jobs.pause", (long)((Button)sender).Tag);
    private void JobResume_Click(object sender, RoutedEventArgs e) => _ = JobCall("jobs.resume", (long)((Button)sender).Tag);
    private void JobCancel_Click(object sender, RoutedEventArgs e) => _ = JobCall("jobs.cancel", (long)((Button)sender).Tag);
    private void JobDismiss_Click(object sender, RoutedEventArgs e) => _ = JobCall("jobs.dismiss", (long)((Button)sender).Tag);
}
