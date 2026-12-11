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
    private string path = CorePath.Root;
    // A listing that arrives after the user has moved on must not replace the newer one.
    private int generation;

    public MainWindow()
    {
        InitializeComponent();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBarArea);
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1100, 760));
        Closed += (_, _) => core?.Dispose();
        Activated += (_, e) =>
        {
            if (e.WindowActivationState != WindowActivationState.Deactivated) FocusCursor();
        };
        Root.Loaded += (_, _) => Start();
    }

    private void Start()
    {
        var corePath = CoreClient.FindCore();
        if (corePath is null)
        {
            StatusText.Text = "dualisd.exe was not found. Build the core (apps/windows/scripts/build.ps1) or set DUALIS_CORE.";
            return;
        }
        try
        {
            core = new CoreClient(corePath);
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            StatusText.Text = "The core could not be started: " + error.Message;
            return;
        }
        core.Exited += () => DispatcherQueue.TryEnqueue(() => StatusText.Text = "The core has stopped.");
        var start = Environment.GetEnvironmentVariable("DUALIS_START") ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        _ = Navigate(CorePath.FromNative(start), null);
    }

    /// Lists a folder and shows it; `select` names the row the cursor should land on.
    private async Task Navigate(string target, string? select)
    {
        if (core is null) return;
        var mine = ++generation;
        StatusText.Text = "Reading " + CorePath.Display(target) + " …";
        List<FileRow> rows;
        try
        {
            var reply = await core.CallAsync("fs.list", new { path = target });
            // Parsing and sorting a large folder stays off the UI thread.
            rows = await Task.Run(() => Rows(reply, target));
        }
        catch (RpcException error)
        {
            if (mine == generation) StatusText.Text = CorePath.Display(target) + ": " + error.Message;
            return;
        }
        if (mine != generation) return;

        path = target;
        PathText.Text = CorePath.Display(path);
        FileList.ItemsSource = rows;
        var index = select is null ? -1 : rows.FindIndex(r => r.Name == select);
        FileList.SelectedIndex = rows.Count == 0 ? -1 : Math.Max(index, 0);
        FocusCursor();
        var folders = rows.Count(r => r.IsDirectory && !r.IsParent);
        var files = rows.Count(r => !r.IsDirectory);
        StatusText.Text = $"{folders} folders, {files} files";
    }

    /// Puts the keyboard on the cursor row. A list that was just filled has no row elements yet, so they are
    /// laid out first; focusing the list itself would leave the arrow keys without a row to start from.
    private void FocusCursor()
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

    private static List<FileRow> Rows(JsonElement reply, string folder)
    {
        var rows = new List<FileRow>();
        if (reply.TryGetProperty("entries", out var entries))
        {
            foreach (var entry in entries.EnumerateArray()) rows.Add(FileRow.From(entry));
        }
        // Folders first, then by name without regard to case.
        rows.Sort((a, b) => a.IsDirectory != b.IsDirectory
            ? (a.IsDirectory ? -1 : 1)
            : string.Compare(a.Name, b.Name, StringComparison.CurrentCultureIgnoreCase));
        if (folder != CorePath.Root) rows.Insert(0, FileRow.Parent);
        return rows;
    }

    private void Open(FileRow row)
    {
        if (row.IsParent) GoUp();
        else if (row.IsDirectory) _ = Navigate(CorePath.Child(path, row.Name), null);
    }

    private void GoUp()
    {
        if (path == CorePath.Root) return;
        // Going up puts the cursor on the folder one came from.
        _ = Navigate(CorePath.Parent(path), CorePath.LastComponent(path));
    }

    private void FileList_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (FileList.SelectedItem is FileRow row) Open(row);
    }

    private void FileList_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter when FileList.SelectedItem is FileRow row:
                Open(row);
                e.Handled = true;
                break;
            case VirtualKey.Back:
                GoUp();
                e.Handled = true;
                break;
            case VirtualKey.R when Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down):
                _ = Navigate(path, (FileList.SelectedItem as FileRow)?.Name);
                e.Handled = true;
                break;
        }
    }
}
