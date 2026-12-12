using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace Dualis;

/// Where a place chosen in the navigation opens.
public enum OpenIn { Own, Other, NewTab }

/// The keyboard in the navigation. The control itself holds the focus and draws a cursor on one row; the rows
/// are rebuilt often, so the cursor is remembered by what the row stands for, not by the row.
public sealed partial class NavigationView
{
    private sealed record Item(string Id, string? Volume, string? Path, string Name, int Depth, Button Button, bool Current, Action Activate);

    private readonly List<Item> items = [];
    private int cursor = -1;
    private string? cursorId;
    private bool focused;
    private string typed = "";
    private DateTime typedAt;

    /// Raised when the keyboard leaves the navigation (Esc), so the window can give it back to the pane.
    public event Action? Leave;

    public void FocusCursor()
    {
        if (items.Count == 0) return;
        if (cursor < 0 || cursor >= items.Count)
        {
            var here = items.FindIndex(i => i.Current);
            SetCursor(here < 0 ? 0 : here, reveal: true);
        }
        Focus(FocusState.Keyboard);
    }

    private void Nav_GotFocus(object sender, RoutedEventArgs e)
    {
        focused = true;
        PaintCursor();
    }

    private void Nav_LostFocus(object sender, RoutedEventArgs e)
    {
        focused = false;
        PaintCursor();
    }

    private void SetCursor(int index, bool reveal)
    {
        if (index < 0 || index >= items.Count) return;
        cursor = index;
        cursorId = items[index].Id;
        PaintCursor();
        if (reveal) items[index].Button.StartBringIntoView();
    }

    /// After a rebuild the cursor goes to the row that stands for the same place, the nearest one if it shows twice.
    private void PlaceCursor()
    {
        if (cursorId is not null)
        {
            var same = Enumerable.Range(0, items.Count).Where(i => items[i].Id == cursorId).OrderBy(i => Math.Abs(i - cursor)).ToList();
            cursor = same.Count > 0 ? same[0] : Math.Min(cursor, items.Count - 1);
            cursorId = cursor >= 0 ? items[cursor].Id : null;
        }
        PaintCursor();
    }

    private void PaintCursor()
    {
        for (var i = 0; i < items.Count; i++)
        {
            var item = items[i];
            item.Button.Background = focused && i == cursor ? Themed("Cursor") : item.Current ? Themed("Bg3") : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        }
    }

    private static bool Held(VirtualKey key) =>
        Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

    private void Nav_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (items.Count == 0) return;
        if (cursor < 0 || cursor >= items.Count) SetCursor(0, reveal: true);
        var item = items[cursor];
        var canExpand = item.Volume is not null && item.Path is not null;
        var isOpen = canExpand && expanded.Contains(Key(item.Volume!, item.Path!));
        var page = Math.Max(1, (int)(Scroll.ViewportHeight / 27) - 1);
        e.Handled = true;
        switch (e.Key)
        {
            case VirtualKey.Up: SetCursor(Math.Max(0, cursor - 1), true); break;
            case VirtualKey.Down: SetCursor(Math.Min(items.Count - 1, cursor + 1), true); break;
            case VirtualKey.PageUp: SetCursor(Math.Max(0, cursor - page), true); break;
            case VirtualKey.PageDown: SetCursor(Math.Min(items.Count - 1, cursor + page), true); break;
            case VirtualKey.Home: SetCursor(0, true); break;
            case VirtualKey.End: SetCursor(items.Count - 1, true); break;
            case VirtualKey.Right:
                if (canExpand && !isOpen) Toggle(item.Volume!, item.Path!);
                else if (cursor + 1 < items.Count && items[cursor + 1].Depth > item.Depth) SetCursor(cursor + 1, true);
                break;
            case VirtualKey.Left:
                if (isOpen) Toggle(item.Volume!, item.Path!);
                else if (item.Depth > 0)
                {
                    var parent = cursor - 1;
                    while (parent > 0 && items[parent].Depth >= item.Depth) parent--;
                    SetCursor(parent, true);
                }
                break;
            case VirtualKey.Space:
                if (canExpand) Toggle(item.Volume!, item.Path!);
                break;
            case VirtualKey.Enter:
                if (item.Volume is not null && item.Path is not null)
                    Open?.Invoke(item.Volume, item.Path, Held(VirtualKey.Control) ? OpenIn.Other : Held(VirtualKey.Shift) ? OpenIn.NewTab : OpenIn.Own);
                else item.Activate();
                break;
            case VirtualKey.F10 when Held(VirtualKey.Shift):
            case VirtualKey.Application:
                item.Button.ContextFlyout?.ShowAt(item.Button);
                break;
            case VirtualKey.Escape: Leave?.Invoke(); break;
            default: e.Handled = false; break;
        }
    }

    /// Letters typed within a second build one prefix, as in the panes; the search starts below the cursor and wraps.
    private void Nav_CharacterReceived(UIElement sender, CharacterReceivedRoutedEventArgs e)
    {
        var c = e.Character;
        if (char.IsControl(c) || c == ' ' || Held(VirtualKey.Control) || Held(VirtualKey.Menu)) return;
        var fresh = DateTime.UtcNow - typedAt > TimeSpan.FromSeconds(1);
        typed = fresh ? c.ToString() : typed + c;
        typedAt = DateTime.UtcNow;
        // A longer prefix may stay on the row it is on; a fresh letter moves on to the next match.
        var start = fresh ? cursor + 1 : cursor;
        for (var step = 0; step < items.Count; step++)
        {
            var i = (start + step + items.Count) % items.Count;
            if (!items[i].Name.StartsWith(typed, StringComparison.CurrentCultureIgnoreCase)) continue;
            SetCursor(i, true);
            break;
        }
        e.Handled = true;
    }

    // MARK: Menu

    /// The menu of a row that stands for a folder. `more` adds what only a volume has.
    private MenuFlyout RowMenu(string? volume, string? path, Action<MenuFlyout>? more)
    {
        var menu = new MenuFlyout();
        void Add(string text, Action action, bool enabled = true)
        {
            var entry = new MenuFlyoutItem { Text = text, IsEnabled = enabled };
            entry.Click += (_, _) => action();
            menu.Items.Add(entry);
        }
        if (volume is not null && path is not null)
        {
            var isOpen = expanded.Contains(Key(volume, path));
            Add("Open", () => Open?.Invoke(volume, path, OpenIn.Own));
            Add("Open in Other Pane", () => Open?.Invoke(volume, path, OpenIn.Other));
            Add("Open in New Tab", () => Open?.Invoke(volume, path, OpenIn.NewTab));
            menu.Items.Add(new MenuFlyoutSeparator());
            Add(isOpen ? "Collapse" : "Expand", () => Toggle(volume, path));
            Add("Refresh", () => _ = Load(Key(volume, path)), isOpen);
            menu.Items.Add(new MenuFlyoutSeparator());
            Add("Copy Path", () => FileClipboard.SetText(volume == "local" ? CorePath.Display(path) : path));
            if (volume == "local") Add("Show in Explorer", () => Reveal(CorePath.Display(path)));
        }
        if (more is not null)
        {
            if (menu.Items.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
            more(menu);
        }
        return menu;
    }

    private static void Reveal(string folder)
    {
        _ = Task.Run(() =>
        {
            try
            {
                // One argument, quoted by the runtime, so a folder name cannot add options of its own.
                var start = new System.Diagnostics.ProcessStartInfo("explorer.exe") { UseShellExecute = false };
                start.ArgumentList.Add(folder);
                System.Diagnostics.Process.Start(start)?.Dispose();
            }
            catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException)
            {
            }
        });
    }
}
