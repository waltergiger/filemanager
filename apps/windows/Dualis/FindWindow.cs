using System.Collections.Concurrent;
using System.Collections.ObjectModel;
using System.Text.Json;
using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace Dualis;

/// Find files: by name pattern and by text inside files, below the folder of the pane it was opened from.
/// Hits stream in while the search runs; Enter on one makes the pane go to it.
public sealed class FindWindow : Window
{
    private readonly CoreClient core;
    private readonly string volume;
    private readonly string folder;
    private readonly Action<string, string> goTo;
    private readonly ObservableCollection<string> hits = [];
    private readonly ConcurrentQueue<string> arrived = new();
    private readonly Microsoft.UI.Dispatching.DispatcherQueueTimer flush;
    private readonly TextBox name = new() { PlaceholderText = "*.pdf;*.docx  (empty = every name)", IsSpellCheckEnabled = false };
    private readonly TextBox text = new() { PlaceholderText = "text inside the files (optional)", IsSpellCheckEnabled = false };
    private readonly CheckBox regex = new() { Content = "Name is a regular expression" };
    private readonly CheckBox matchCase = new() { Content = "Match case" };
    private readonly CheckBox subfolders = new() { Content = "Subfolders", IsChecked = true };
    private readonly CheckBox hidden = new() { Content = "Hidden" };
    private readonly Button start = new() { Content = "Find", Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
    private readonly Button stop = new() { Content = "Stop", IsEnabled = false };
    private readonly TextBlock status = new() { FontSize = 11 };
    private readonly ListView list = new() { SelectionMode = ListViewSelectionMode.Single };
    private CancellationTokenSource? running;

    public FindWindow(CoreClient core, string volume, string folder, string shownFolder, ElementTheme theme, Action<string, string> goTo)
    {
        this.core = core;
        this.volume = volume;
        this.folder = folder;
        this.goTo = goTo;
        Title = "Find Files – Dualis";
        var resources = Application.Current.Resources;
        var mono = (FontFamily)resources["Mono"];
        name.FontFamily = text.FontFamily = mono;
        list.FontFamily = mono;
        list.ItemsSource = hits;
        status.Foreground = (Brush)resources["Dim"];
        AutomationProperties.SetAutomationId(name, "ToolFindName");
        AutomationProperties.SetAutomationId(text, "ToolFindText");
        AutomationProperties.SetAutomationId(status, "ToolFindStatus");

        var fields = new StackPanel { Spacing = 8, Padding = new Thickness(14, 12, 14, 10) };
        var where = new TextBlock { Text = "In " + shownFolder, FontSize = 12, FontFamily = mono, Foreground = (Brush)resources["Link"], TextTrimming = TextTrimming.CharacterEllipsis };
        fields.Children.Add(where);
        fields.Children.Add(name);
        fields.Children.Add(text);
        fields.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14, Children = { regex, matchCase, subfolders, hidden } });
        fields.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { start, stop } });

        var root = new Grid { RequestedTheme = theme, Background = (Brush)resources["Bg1"] };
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

        start.Click += (_, _) => _ = Search();
        stop.Click += (_, _) => running?.Cancel();
        foreach (var box in new[] { name, text })
        {
            box.KeyDown += (_, e) =>
            {
                if (e.Key != VirtualKey.Enter) return;
                e.Handled = true;
                _ = Search();
            };
        }
        list.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Enter || list.SelectedItem is not string hit) return;
            e.Handled = true;
            Go(hit);
        };
        list.DoubleTapped += (_, _) => { if (list.SelectedItem is string hit) Go(hit); };
        root.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Escape) return;
            e.Handled = true;
            // Esc stops a running search first; a second Esc closes the window.
            if (running is not null) running.Cancel(); else Close();
        };

        // Hits arrive on the core's reader thread, possibly thousands per second; they are handed over in bundles.
        flush = DispatcherQueue.CreateTimer();
        flush.Interval = TimeSpan.FromMilliseconds(120);
        flush.Tick += (_, _) => Drain();
        core.Notification += OnNotification;
        Closed += (_, _) =>
        {
            core.Notification -= OnNotification;
            running?.Cancel();
            flush.Stop();
        };
        root.Loaded += (_, _) => name.Focus(FocusState.Programmatic);
    }

    private void OnNotification(string method, JsonElement data)
    {
        if (method != "tools.find.hit" || running is null) return;
        // On this PC a hit is shown the Windows way; on a volume it stays "name:/x/y".
        if (data.TryGetProperty("path", out var path) && path.GetString() is { } hit) arrived.Enqueue(hit.StartsWith('/') ? CorePath.Display(hit) : hit);
    }

    private void Drain()
    {
        while (arrived.TryDequeue(out var hit)) hits.Add(hit);
        if (running is not null) status.Text = $"Searching … {hits.Count} found";
    }

    private async Task Search()
    {
        if (running is not null) return;
        hits.Clear();
        arrived.Clear();
        var cancel = running = new CancellationTokenSource();
        start.IsEnabled = false;
        stop.IsEnabled = true;
        status.Text = "Searching …";
        flush.Start();
        try
        {
            var reply = await core.CallAsync("tools.find", new
            {
                root = new { volume, path = folder },
                name = name.Text.Trim(),
                text = text.Text,
                regex = regex.IsChecked == true,
                caseSensitive = matchCase.IsChecked == true,
                hidden = hidden.IsChecked == true,
                depth = subfolders.IsChecked == true ? (int?)null : 0,
                stream = true,
            }, cancel.Token);
            Drain();
            long Number(string key) => reply.TryGetProperty(key, out var v) && v.TryGetDouble(out var d) ? (long)d : 0;
            var note = $"{hits.Count} found in {Number("folders")} folders";
            if (Number("skipped") > 0) note += $", {Number("skipped")} folders could not be read";
            if (reply.TryGetProperty("truncated", out var cut) && cut.ValueKind == JsonValueKind.True) note += " (stopped at the limit)";
            status.Text = note + " · Enter goes to the file";
        }
        catch (RpcException error)
        {
            Drain();
            status.Text = cancel.IsCancellationRequested ? $"Stopped. {hits.Count} found so far" : error.Message;
        }
        finally
        {
            flush.Stop();
            running = null;
            start.IsEnabled = true;
            stop.IsEnabled = false;
            if (hits.Count > 0)
            {
                // The keyboard must sit on a row, not on the list, or the arrow keys and Enter have nothing to act on.
                list.SelectedIndex = 0;
                list.UpdateLayout();
                if (list.ContainerFromIndex(0) is ListViewItem first) first.Focus(FocusState.Programmatic);
            }
        }
    }

    /// A hit is a Windows path on this PC and "name:/x/y" on a volume; the pane wants the folder and the name in it.
    private void Go(string hit)
    {
        var path = volume == "local" ? CorePath.FromNative(hit) : hit[(hit.IndexOf(":/", StringComparison.Ordinal) + 1)..];
        goTo(CorePath.Parent(path), CorePath.LastComponent(path));
    }
}
