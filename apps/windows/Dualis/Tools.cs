using System.Text.Json;
using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Dualis;

/// The small tools that fit into a sheet: checksums, compare by content, multi-rename. The work is the core's;
/// these only ask and show.
public static class Tools
{
    private static Brush Themed(string key) => Palette.Brush(key);
    private static FontFamily Mono => (FontFamily)Application.Current.Resources["Mono"];

    private static TextBlock Line(string id, string text = "") 
    {
        var line = new TextBlock { Text = text, FontSize = 12, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        AutomationProperties.SetAutomationId(line, id);
        return line;
    }

    private static TextBlock Label(string text) => new() { Text = text, FontSize = 11, Foreground = Themed("Dim") };

    // MARK: Checksums

    /// MD5 and SHA-1 are offered because published checksums still use them; they show a download is intact, not that
    /// it is authentic.
    public static async Task Checksums(CoreClient core, PaneView pane, XamlRoot root, ElementTheme theme)
    {
        if (pane.Cursor is not { IsDirectory: false } row)
        {
            pane.ShowMessage("Checksums need a file under the cursor");
            return;
        }
        var results = new Dictionary<string, TextBlock>();
        var verify = new TextBox { PlaceholderText = "Paste a published checksum to verify it", FontFamily = Mono, FontSize = 12, IsSpellCheckEnabled = false };
        AutomationProperties.SetAutomationId(verify, "ToolVerifyBox");
        var verdict = Line("ToolVerdict");
        var panel = new StackPanel { Spacing = 6, Width = 560 };
        foreach (var algorithm in new[] { "SHA-256", "SHA-1", "MD5" })
        {
            var value = Line("Tool" + algorithm.Replace("-", ""), "…");
            value.FontFamily = Mono;
            results[algorithm] = value;
            panel.Children.Add(Label(algorithm));
            panel.Children.Add(value);
        }
        panel.Children.Add(verify);
        panel.Children.Add(verdict);

        void Judge()
        {
            var wanted = verify.Text.Trim().ToLowerInvariant();
            var match = results.FirstOrDefault(r => r.Value.Text == wanted).Key;
            var pending = results.Values.Any(v => v.Text == "…");
            verdict.Text = wanted.Length == 0 ? "" : match is not null ? $"Matches {match}" : pending ? "Still computing …" : "Does not match any of the three";
            verdict.Foreground = Themed(match is not null ? "Ok" : "Mark");
        }
        verify.TextChanged += (_, _) => Judge();

        using var cancel = new CancellationTokenSource();
        async Task Fill(string algorithm)
        {
            try
            {
                var reply = await core.CallAsync("tools.checksum", new { path = pane.At(row.Name), algorithm }, cancel.Token);
                results[algorithm].Text = reply.GetProperty("hex").GetString() ?? "";
            }
            catch (RpcException error)
            {
                results[algorithm].Text = error.Message;
            }
            Judge();
        }
        foreach (var algorithm in results.Keys.ToList()) _ = Fill(algorithm);

        var dialog = new ContentDialog { XamlRoot = root, RequestedTheme = theme, Resources = { ["ContentDialogMaxWidth"] = 640.0 }, Title = "Checksums of " + row.Name, Content = panel, CloseButtonText = "Close" };
        await dialog.ShowAsync();
        // Closing the sheet stops a checksum of a large file that is still running.
        cancel.Cancel();
    }

    // MARK: Compare by content

    public static async Task Compare(CoreClient core, PaneView pane, PaneView other, XamlRoot root, ElementTheme theme)
    {
        if (pane.Cursor is not { IsDirectory: false } row)
        {
            pane.ShowMessage("Compare needs a file under the cursor");
            return;
        }
        // The partner is the file of the same name in the other pane, else the file under its cursor.
        var partner = other.Row(row.Name) is { IsDirectory: false } same ? same : other.Cursor is { IsDirectory: false } pointed ? pointed : null;
        if (partner is null)
        {
            pane.ShowMessage($"No partner file: the other pane has no \"{row.Name}\" and no file under its cursor");
            return;
        }
        var verdict = Line("ToolCompare", "Comparing …");
        var dialog = new ContentDialog
        {
            XamlRoot = root,
            RequestedTheme = theme,
            Title = "Compare by content",
            Content = new StackPanel { Spacing = 8, Width = 480, Children = { Line("ToolCompareA", pane.Shown(row.Name)), Line("ToolCompareB", other.Shown(partner.Name)), verdict } },
            CloseButtonText = "Close",
        };
        using var cancel = new CancellationTokenSource();
        async Task Work()
        {
            try
            {
                var reply = await core.CallAsync("tools.compare", new { a = pane.At(row.Name), b = other.At(partner.Name) }, cancel.Token);
                var identical = reply.GetProperty("identical").ValueKind == JsonValueKind.True;
                verdict.Text = identical ? "The two files are identical." : $"The files differ, first at byte {reply.GetProperty("firstDifference").GetDouble():0}.";
                verdict.Foreground = Themed(identical ? "Ok" : "Mark");
            }
            catch (RpcException error)
            {
                verdict.Text = error.Message;
                verdict.Foreground = Themed("Mark");
            }
        }
        _ = Work();
        await dialog.ShowAsync();
        cancel.Cancel();
    }

    // MARK: Multi-rename

    /// Renames the marked rows (or the one under the cursor) by masks and search/replace, with a live preview.
    /// Nothing is renamed while any new name clashes or is invalid.
    public static async Task MultiRename(CoreClient core, PaneView pane, XamlRoot root, ElementTheme theme)
    {
        var names = pane.Chosen().Select(r => r.Name).ToArray();
        if (names.Length == 0 || pane.IsStale)
        {
            pane.ShowMessage("Nothing to rename here");
            return;
        }
        TextBox Box(string id, string text, string placeholder = "")
        {
            var box = new TextBox { Text = text, PlaceholderText = placeholder, FontFamily = Mono, FontSize = 12, IsSpellCheckEnabled = false };
            AutomationProperties.SetAutomationId(box, id);
            return box;
        }
        var nameMask = Box("ToolRenameName", "[N]");
        var extMask = Box("ToolRenameExt", "[E]");
        var search = Box("ToolRenameSearch", "", "search");
        var replace = Box("ToolRenameReplace", "", "replace with");
        var regex = new CheckBox { Content = "Regular expression" };
        var casing = new ComboBox { ItemsSource = new[] { "unchanged", "lower", "upper", "title" }, SelectedIndex = 0, Width = 130 };
        var preview = new ListView { Height = 220, SelectionMode = ListViewSelectionMode.None, IsTabStop = false, Background = Themed("Bg0") };
        var status = Line("ToolRenameStatus");
        var masks = new Grid { ColumnSpacing = 8 };
        masks.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2, GridUnitType.Star) });
        masks.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        masks.Children.Add(nameMask);
        Grid.SetColumn(extMask, 1);
        masks.Children.Add(extMask);
        var replaceRow = new Grid { ColumnSpacing = 8 };
        replaceRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        replaceRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        replaceRow.Children.Add(search);
        Grid.SetColumn(replace, 1);
        replaceRow.Children.Add(replace);

        var dialog = new ContentDialog
        {
            XamlRoot = root,
            RequestedTheme = theme,
            Title = names.Length == 1 ? "Multi-rename 1 item" : $"Multi-rename {names.Length} items",
            PrimaryButtonText = "Rename",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            IsPrimaryButtonEnabled = false,
            Content = new StackPanel
            {
                Spacing = 8,
                Width = 620,
                Children =
                {
                    Label("Name mask and extension mask:  [N] name  [N2-5] part of it  [E] extension  [C] counter  [Y][M][D][h][m][s] file date"),
                    masks, replaceRow,
                    new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16, Children = { regex, new TextBlock { Text = "Case", VerticalAlignment = VerticalAlignment.Center, FontSize = 12 }, casing } },
                    preview, status,
                },
            },
        };

        var generation = 0;
        List<(string Old, string New)> changing = [];
        async Task Plan()
        {
            var mine = ++generation;
            object rule = new { name = nameMask.Text, ext = extMask.Text, search = search.Text, replace = replace.Text, regex = regex.IsChecked == true, @case = (string)casing.SelectedItem };
            try
            {
                var plan = await core.CallAsync("tools.rename.plan", new { folder = pane.Here, names, rule });
                if (mine != generation) return;
                var lines = new List<string>();
                var problems = 0;
                changing = [];
                foreach (var p in plan.EnumerateArray())
                {
                    string old = p.GetProperty("old").GetString() ?? "", now = p.GetProperty("new").GetString() ?? "";
                    var problem = p.TryGetProperty("problem", out var why) && why.ValueKind == JsonValueKind.String ? why.GetString() : null;
                    if (problem is not null) problems++;
                    if (old != now) changing.Add((old, now));
                    lines.Add(old == now ? $"{old}   (unchanged)" : $"{old}   →   {now}" + (problem is null ? "" : $"      ! {problem}"));
                }
                preview.ItemsSource = lines;
                status.Text = problems > 0 ? $"{problems} name(s) cannot be used; nothing will be renamed" : changing.Count == 0 ? "Nothing changes" : $"{changing.Count} of {lines.Count} will be renamed";
                status.Foreground = Themed(problems > 0 ? "Mark" : "Dim");
                dialog.IsPrimaryButtonEnabled = problems == 0 && changing.Count > 0;
            }
            catch (RpcException error)
            {
                if (mine != generation) return;
                status.Text = error.Message;
                status.Foreground = Themed("Mark");
                dialog.IsPrimaryButtonEnabled = false;
            }
        }
        foreach (var box in new[] { nameMask, extMask, search, replace }) box.TextChanged += (_, _) => _ = Plan();
        regex.Click += (_, _) => _ = Plan();
        casing.SelectionChanged += (_, _) => _ = Plan();
        _ = Plan();

        if (await dialog.ShowAsync() != ContentDialogResult.Primary || changing.Count == 0)
        {
            pane.FocusCursor();
            return;
        }
        try
        {
            var reply = await core.CallAsync("tools.rename.apply", new { folder = pane.Here, proposals = changing.Select(c => new { old = c.Old, @new = c.New }).ToArray() });
            var failures = reply.GetProperty("failures").EnumerateArray().Select(f => f.GetString()).ToList();
            await pane.Navigate(pane.Path, changing[0].New);
            if (failures.Count > 0) pane.ShowMessage($"{failures.Count} could not be renamed: {failures[0]}");
        }
        catch (RpcException error)
        {
            pane.ShowMessage(error.Message);
        }
    }
}
