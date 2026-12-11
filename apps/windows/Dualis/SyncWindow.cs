using System.Text.Json;
using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace Dualis;

/// Synchronize folders: the left pane's folder against the right pane's. First a comparison that changes nothing,
/// then, on the user's word, ordinary background jobs.
public sealed class SyncWindow : Window
{
    private sealed record Item(string Path, bool IsDirectory, string State, string Action);

    private const int ShownLimit = 2000;
    private static readonly Dictionary<string, string> Arrows = new() { ["copyRight"] = "→ ", ["copyLeft"] = " ←", ["deleteRight"] = "✕→", ["deleteLeft"] = "←✕", ["none"] = " ·" };

    private readonly CoreClient core;
    private readonly object left, right;
    private readonly ComboBox mode = new() { ItemsSource = new[] { "Both ways", "Update right", "Mirror to right (deletes there)" }, SelectedIndex = 0, Width = 250 };
    private readonly ComboBox compare = new() { ItemsSource = new[] { "Size and date", "Size only", "Content" }, SelectedIndex = 0, Width = 150 };
    private readonly CheckBox subfolders = new() { Content = "Subfolders", IsChecked = true };
    private readonly CheckBox hidden = new() { Content = "Hidden" };
    private readonly Button scan = new() { Content = "Compare", Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
    private readonly Button apply = new() { Content = "Synchronize", IsEnabled = false };
    private readonly TextBlock status = new() { FontSize = 11, TextWrapping = TextWrapping.Wrap };
    private readonly ListView list = new() { SelectionMode = ListViewSelectionMode.None };
    private readonly Grid root = new();
    private List<Item> todo = [];
    private bool busy;

    public SyncWindow(CoreClient core, object left, object right, string shownLeft, string shownRight, ElementTheme theme)
    {
        this.core = core;
        this.left = left;
        this.right = right;
        Title = "Synchronize Folders – Dualis";
        var resources = Application.Current.Resources;
        var mono = (FontFamily)resources["Mono"];
        list.FontFamily = mono;
        status.Foreground = (Brush)resources["Dim"];
        AutomationProperties.SetAutomationId(status, "ToolSyncStatus");

        TextBlock Side(string label, string path) => new() { Text = label + "  " + path, FontSize = 12, FontFamily = mono, Foreground = (Brush)resources["Link"], TextTrimming = TextTrimming.CharacterEllipsis };
        var fields = new StackPanel { Spacing = 8, Padding = new Thickness(14, 12, 14, 10) };
        fields.Children.Add(Side("Left ", shownLeft));
        fields.Children.Add(Side("Right", shownRight));
        fields.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Children = { mode, compare, subfolders, hidden } });
        fields.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { scan, apply } });

        root.RequestedTheme = theme;
        root.Background = (Brush)resources["Bg1"];
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.Children.Add(fields);
        var results = new Border { Child = list, Background = (Brush)resources["Bg0"], BorderBrush = (Brush)resources["Line"], BorderThickness = new Thickness(0, 1, 0, 1) };
        Grid.SetRow(results, 1);
        root.Children.Add(results);
        var foot = new Border { Child = status, Padding = new Thickness(14, 6, 14, 6) };
        Grid.SetRow(foot, 2);
        root.Children.Add(foot);
        Content = root;
        AppWindow.Resize(new Windows.Graphics.SizeInt32(980, 720));

        scan.Click += (_, _) => _ = Scan();
        apply.Click += (_, _) => _ = Apply();
        // A plan made under other options says nothing about these.
        mode.SelectionChanged += (_, _) => Invalidate();
        compare.SelectionChanged += (_, _) => Invalidate();
        subfolders.Click += (_, _) => Invalidate();
        hidden.Click += (_, _) => Invalidate();
        root.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Escape) return;
            e.Handled = true;
            Close();
        };
        status.Text = "Compare shows what would happen; nothing is changed before Synchronize.";
    }

    private void Invalidate()
    {
        todo = [];
        apply.IsEnabled = false;
        list.ItemsSource = null;
        status.Text = "Options changed: compare again.";
    }

    private async Task Scan()
    {
        if (busy) return;
        busy = true;
        apply.IsEnabled = false;
        status.Text = "Comparing …";
        try
        {
            var reply = await core.CallAsync("tools.sync.scan", new
            {
                left,
                right,
                mode = new[] { "both", "updateRight", "mirrorRight" }[mode.SelectedIndex],
                compare = new[] { "sizeAndTime", "sizeOnly", "content" }[compare.SelectedIndex],
                hidden = hidden.IsChecked == true,
                subfolders = subfolders.IsChecked == true,
            });
            var items = await Task.Run(() => reply.GetProperty("items").EnumerateArray().Select(i => new Item(
                i.GetProperty("path").GetString() ?? "", i.GetProperty("dir").ValueKind == JsonValueKind.True,
                i.GetProperty("state").GetString() ?? "", i.GetProperty("action").GetString() ?? "none")).ToList());
            var differing = items.Where(i => i.State != "equal").ToList();
            todo = items.Where(i => i.Action != "none").ToList();
            list.ItemsSource = differing.Take(ShownLimit).Select(i => $"{Arrows.GetValueOrDefault(i.Action, " ·")}  {i.State,-11} {i.Path}{(i.IsDirectory ? "/" : "")}").ToList();
            var deletions = todo.Count(i => i.Action.StartsWith("delete"));
            status.Text = $"{todo.Count} to do, {items.Count - differing.Count} equal"
                + (deletions > 0 ? $", {deletions} would be deleted" : "")
                + (differing.Count > ShownLimit ? $" · showing the first {ShownLimit}" : "");
            apply.IsEnabled = todo.Count > 0;
        }
        catch (RpcException error)
        {
            status.Text = error.Message;
        }
        finally
        {
            busy = false;
        }
    }

    private async Task Apply()
    {
        if (busy || todo.Count == 0) return;
        var deletions = todo.Count(i => i.Action.StartsWith("delete"));
        if (deletions > 0)
        {
            // Deleting is the one part of a sync that cannot be taken back by running it the other way.
            var confirm = new ContentDialog
            {
                XamlRoot = root.XamlRoot,
                RequestedTheme = root.RequestedTheme,
                Title = deletions == 1 ? "Synchronize and delete 1 item?" : $"Synchronize and delete {deletions} items?",
                Content = new TextBlock { Text = "Items that exist only on the right are removed there. On this PC they go to the Recycle Bin; on a server they are deleted for good.", TextWrapping = TextWrapping.Wrap },
                PrimaryButtonText = "Synchronize",
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await confirm.ShowAsync() != ContentDialogResult.Primary) return;
        }
        busy = true;
        apply.IsEnabled = false;
        try
        {
            var reply = await core.CallAsync("tools.sync.apply", new { left, right, items = todo.Select(i => new { path = i.Path, action = i.Action, dir = i.IsDirectory }).ToArray() });
            var jobs = reply.GetProperty("jobs").GetArrayLength();
            status.Text = $"Started {jobs} background job(s); the transfers strip of the main window shows them. Compare again when they are done.";
            todo = [];
        }
        catch (RpcException error)
        {
            status.Text = error.Message;
        }
        finally
        {
            busy = false;
        }
    }
}
