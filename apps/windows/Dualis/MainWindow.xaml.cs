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
    private PaneView active;
    private readonly ObservableCollection<JobRow> jobs = [];

    public MainWindow()
    {
        InitializeComponent();
        active = LeftPane;
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBarArea);
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1400, 820));
        Closed += (_, _) => core?.Dispose();
        Activated += (_, e) =>
        {
            if (e.WindowActivationState != WindowActivationState.Deactivated) active.FocusCursor();
        };
        foreach (var pane in Panes)
        {
            pane.Entered += Activate;
            pane.Navigated += _ => SaveSession();
            pane.OperationRequested += (p, operation) => _ = Run(operation, p);
        }
        Activate(LeftPane);
        Transfers.ItemsSource = jobs;
        Root.Loaded += (_, _) => _ = Start();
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
        core.Exited += () => DispatcherQueue.TryEnqueue(() =>
        {
            foreach (var pane in Panes) pane.ShowMessage("The core has stopped.");
        });
        foreach (var pane in Panes) pane.Attach(core);
        core.Notification += (method, data) =>
        {
            if (method == "jobs.changed") DispatcherQueue.TryEnqueue(() => ShowJobs(data));
        };
        // Runs for as long as the core lives; its answer never comes, the events do.
        _ = core.CallAsync("events.subscribe", new { topics = new[] { "jobs" } });

        var session = await Session.Load();
        var home = CorePath.FromNative(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        var forced = Environment.GetEnvironmentVariable("DUALIS_START");
        if (session?.ActiveRight == true && forced is null) Activate(RightPane);
        restoring = true;
        var left = forced is not null ? [new PaneTab { Path = CorePath.FromNative(forced) }] : Tabs(session?.Left);
        await Task.WhenAll(LeftPane.Restore(left, forced is null ? session?.Left?.Active ?? 0 : 0, home),
                           RightPane.Restore(Tabs(session?.Right), session?.Right?.Active ?? 0, home));
        restoring = false;
        active.FocusCursor();
    }

    private static List<PaneTab> Tabs(SavedPane? saved) =>
        saved?.Tabs?.Where(t => !string.IsNullOrEmpty(t.Path)).Select(t => new PaneTab { Path = t.Path, Pinned = t.Pinned }).ToList() ?? [];

    /// Only pinned tabs are permanent; the active tab is kept too so the pane reopens where it was (as on the Mac).
    private static SavedPane Saved(PaneView pane)
    {
        var kept = pane.Tabs.Select((tab, i) => (tab, i)).Where(x => x.tab.Pinned || x.i == pane.CurrentTab).ToList();
        return new SavedPane(kept.Select(x => new SavedTab(x.tab.Path, x.tab.Pinned)).ToList(), kept.FindIndex(x => x.i == pane.CurrentTab));
    }

    private bool restoring;

    private void SaveSession()
    {
        if (restoring) return;
        Session.Save(new Session(Saved(LeftPane), Saved(RightPane), active == RightPane));
    }

    private static bool Held(VirtualKey key) =>
        Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

    private void Root_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        // Tab changes the pane; it must not wander through the controls of the window.
        if (e.Key != VirtualKey.Tab || FocusManager.GetFocusedElement(Root.XamlRoot) is TextBox || dialogOpen) return;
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

    private static object Local(string path) => new { volume = "local", path };

    /// F5, F6, F8: asks once, then hands the work to the core as a background job.
    private async Task Run(FileOperation operation, PaneView source)
    {
        if (core is null || dialogOpen) return;
        var target = source == LeftPane ? RightPane : LeftPane;
        var chosen = source.Chosen();
        if (chosen.Count == 0 || source.Path == CorePath.Root)
        {
            source.ShowMessage("Nothing to " + operation.ToString().ToLowerInvariant() + " here");
            return;
        }
        var transfers = operation is FileOperation.Copy or FileOperation.Move;
        if (transfers)
        {
            var problem = Refusal(source.Path, chosen, target.Path);
            if (problem is not null)
            {
                source.ShowMessage(problem);
                return;
            }
        }

        var what = chosen.Count == 1 ? $"\"{chosen[0].Name}\"" : $"{chosen.Count} items";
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
                    Children = { new TextBlock { Text = "to " + CorePath.Display(target.Path), TextWrapping = TextWrapping.Wrap }, conflict },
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
        source.FocusCursor();
        if (answer != ContentDialogResult.Primary) return;

        var sources = chosen.Select(row => Local(CorePath.Child(source.Path, row.Name))).ToArray();
        try
        {
            if (transfers)
            {
                await core.CallAsync("jobs.submit", new
                {
                    kind = operation == FileOperation.Copy ? "copy" : "move",
                    sources,
                    destination = Local(target.Path),
                    conflict = new[] { "skip", "overwrite", "keepBoth" }[Math.Max(conflict.SelectedIndex, 0)],
                });
            }
            else
            {
                await core.CallAsync("jobs.submit", new { kind = operation == FileOperation.Trash ? "trash" : "delete", sources });
            }
        }
        catch (RpcException error)
        {
            source.ShowMessage(error.Message);
        }
    }

    /// Why a copy or move makes no sense, or null. The same rules as the Mac app's drops (PaneCore.DropRules).
    private static string? Refusal(string from, List<FileRow> chosen, string to)
    {
        if (to == CorePath.Root) return "The other pane shows the drive list; open a folder there first";
        if (to == from) return "Both panes show the same folder";
        foreach (var row in chosen.Where(r => r.IsDirectory))
        {
            var folder = CorePath.Child(from, row.Name);
            if (to == folder || to.StartsWith(folder + "/", StringComparison.OrdinalIgnoreCase)) return $"\"{row.Name}\" cannot go into itself";
        }
        return null;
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
        // The core does not say which folders a job touched, so both panes look again.
        if (ended) foreach (var pane in Panes) _ = pane.Reload();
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
