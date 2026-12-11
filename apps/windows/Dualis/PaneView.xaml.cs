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

    /// Raised when the pane gets the keyboard or is clicked, so the window can make it the active one.
    public event Action<PaneView>? Entered;
    /// Raised after a folder has been shown.
    public event Action<PaneView>? Navigated;
    /// Raised for the keys that start a file operation; the window knows the other pane and runs it.
    public event Action<PaneView, FileOperation>? OperationRequested;

    public PaneView()
    {
        InitializeComponent();
        GotFocus += (_, _) => Entered?.Invoke(this);
        AddHandler(PointerPressedEvent, new PointerEventHandler((_, _) => Entered?.Invoke(this)), true);
    }

    public void Attach(CoreClient client) => core = client;

    public bool IsActive
    {
        set => PathBar.BorderBrush = (Brush)Application.Current.Resources[value ? "ActiveBarBrush" : "InactiveBarBrush"];
    }

    public void ShowMessage(string text) => StatusText.Text = text;

    /// Lists a folder and shows it; `select` names the row the cursor should land on.
    public async Task Navigate(string target, string? select, bool takeFocus = true)
    {
        if (core is null) return;
        var mine = ++generation;
        StatusText.Text = "Reading " + CorePath.Display(target) + " …";
        List<FileRow> listed;
        try
        {
            var reply = await core.CallAsync("fs.list", new { path = target });
            // Parsing and sorting a large folder stays off the UI thread.
            listed = await Task.Run(() => Rows(reply, target));
        }
        catch (RpcException error)
        {
            if (mine == generation) StatusText.Text = CorePath.Display(target) + ": " + error.Message;
            return;
        }
        if (mine != generation) return;

        Path = target;
        rows = listed;
        PathText.Text = CorePath.Display(Path);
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

    private void UpdateStatus()
    {
        var marked = rows.Where(r => r.IsMarked).ToList();
        if (marked.Count > 0)
        {
            StatusText.Text = $"{marked.Count} marked · {FileRow.FormatSize(marked.Where(r => !r.IsDirectory).Sum(r => r.Size))}";
            return;
        }
        var folders = rows.Count(r => r.IsDirectory && !r.IsParent);
        StatusText.Text = $"{folders} folders, {rows.Count(r => !r.IsDirectory)} files";
    }

    // MARK: Opening

    private void Open(FileRow row)
    {
        if (row.IsParent) GoUp();
        else if (row.IsDirectory) _ = Navigate(CorePath.Child(Path, row.Name), null);
    }

    private void GoUp()
    {
        if (Path == CorePath.Root) return;
        // Going up puts the cursor on the folder one came from.
        _ = Navigate(CorePath.Parent(Path), CorePath.LastComponent(Path));
    }

    private void FileList_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (FileList.SelectedItem is FileRow row) Open(row);
    }

    // MARK: Keys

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
            case VirtualKey.R when Down(VirtualKey.Control):
                _ = Reload();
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

    // MARK: New folder

    private async Task NewFolder()
    {
        if (core is null || Path == CorePath.Root) return;
        var box = new TextBox { PlaceholderText = "Name", FontFamily = (FontFamily)Application.Current.Resources["Mono"] };
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = "New folder in " + CorePath.Display(Path),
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
        if (name.IndexOfAny(['/', '\\', ':', '*', '?', '"', '<', '>', '|']) >= 0 || name is "." or "..")
        {
            StatusText.Text = $"\"{name}\" cannot be used as a name";
            FocusCursor();
            return;
        }
        try
        {
            await core.CallAsync("fs.mkdir", new { path = CorePath.Child(Path, name) });
        }
        catch (RpcException error)
        {
            StatusText.Text = name + ": " + error.Message;
            FocusCursor();
            return;
        }
        await Navigate(Path, name);
    }
}
