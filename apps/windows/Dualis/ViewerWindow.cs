using System.Text;
using System.Text.Json;
using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace Dualis;

/// F3: shows the beginning of a file, as text when it is text and as a hex dump otherwise. It reads through the
/// core, so it works on any volume, and it never changes the file.
public sealed class ViewerWindow : Window
{
    private const int Limit = 1 << 20;
    private const int HexLimit = 64 << 10;

    private readonly TextBox text = new()
    {
        IsReadOnly = true,
        AcceptsReturn = true,
        TextWrapping = TextWrapping.NoWrap,
        FontSize = 12,
        BorderThickness = new Thickness(0),
        Padding = new Thickness(12, 8, 12, 8),
    };
    private readonly TextBlock note = new() { FontSize = 11, Margin = new Thickness(12, 5, 12, 5) };

    public ViewerWindow(string title, ElementTheme theme)
    {
        Title = title + " – Dualis";
        var resources = Application.Current.Resources;
        text.FontFamily = (FontFamily)resources["Mono"];
        text.Background = (Brush)resources["Bg0"];
        note.Foreground = (Brush)resources["Dim"];
        ScrollViewer.SetHorizontalScrollBarVisibility(text, ScrollBarVisibility.Auto);
        ScrollViewer.SetVerticalScrollBarVisibility(text, ScrollBarVisibility.Auto);
        AutomationProperties.SetAutomationId(text, "ViewerText");
        AutomationProperties.SetAutomationId(note, "ViewerNote");
        var root = new Grid { RequestedTheme = theme, Background = (Brush)resources["Bg0"] };
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.Children.Add(text);
        var foot = new Border { Child = note, Background = (Brush)resources["Bg1"], BorderBrush = (Brush)resources["Line"], BorderThickness = new Thickness(0, 1, 0, 0) };
        Grid.SetRow(foot, 1);
        root.Children.Add(foot);
        root.PreviewKeyDown += (_, e) =>
        {
            if (e.Key is not (VirtualKey.Escape or VirtualKey.F3)) return;
            e.Handled = true;
            Close();
        };
        Content = root;
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1000, 760));
    }

    public async Task Load(CoreClient core, string volume, string path, long size)
    {
        note.Text = "Reading …";
        try
        {
            var reply = await core.CallAsync("fs.head", new { path = new { volume, path }, maxBytes = Limit });
            var shown = await Task.Run(() => Render(reply));
            text.Text = shown.Text;
            var cut = size > shown.Bytes;
            note.Text = (shown.IsText ? "Text" : "Not text: hex view") + " · " + FileRow.FormatSize(size)
                + (cut ? $" · showing the first {FileRow.FormatSize(shown.Bytes)}" : "") + " · Esc closes";
        }
        catch (RpcException error)
        {
            note.Text = error.Message;
        }
        text.Focus(FocusState.Programmatic);
    }

    private static (string Text, bool IsText, long Bytes) Render(JsonElement reply)
    {
        var data = Convert.FromBase64String(reply.GetProperty("base64").GetString() ?? "");
        // The core says whether the bytes are valid UTF-8; a zero byte still means "not a text file".
        if (reply.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String && Array.IndexOf(data, (byte)0) < 0)
        {
            return (t.GetString()!.Replace("\r\n", "\n").Replace('\n', '\r'), true, data.Length);
        }
        var count = Math.Min(data.Length, HexLimit);
        var dump = new StringBuilder(count * 5);
        for (var offset = 0; offset < count; offset += 16)
        {
            dump.Append(offset.ToString("x8")).Append("  ");
            for (var i = 0; i < 16; i++)
            {
                dump.Append(offset + i < count ? data[offset + i].ToString("x2") : "  ").Append(i == 7 ? "  " : " ");
            }
            dump.Append(' ');
            for (var i = 0; i < 16 && offset + i < count; i++)
            {
                var b = data[offset + i];
                dump.Append(b is >= 32 and < 127 ? (char)b : '.');
            }
            dump.Append('\r');
        }
        return (dump.ToString(), false, count);
    }
}
