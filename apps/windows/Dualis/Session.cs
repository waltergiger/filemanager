using System.Text.Json;

namespace Dualis;

public sealed record SavedTab(string Path, bool Pinned, string? Volume = null);
public sealed record SavedPane(List<SavedTab> Tabs, int Active, string? Sort = null, bool SortDescending = false, List<string>? HiddenColumns = null);
/// Where the window was, in physical pixels, and the widths the dividers were dragged to (navigations in layout
/// units, the pane split as the left pane's share).
public sealed record SavedWindow(int X, int Y, int Width, int Height, bool Maximized, double NavLeft = 190, double NavRight = 190, double Split = 0.5);

/// What the window shows, kept between starts. Only UI state of this front end; the core has its own files.
public sealed record Session(SavedPane? Left, SavedPane? Right, bool ActiveRight, List<string>? LeftTree = null, List<string>? RightTree = null, SavedWindow? Window = null)
{
    private static readonly string File = System.IO.Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Dualis", "windows-session.json");
    private static readonly SemaphoreSlim Gate = new(1, 1);

    public static Task<Session?> Load() => Task.Run(() =>
    {
        try
        {
            return JsonSerializer.Deserialize<Session>(System.IO.File.ReadAllText(File));
        }
        catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException)
        {
            return null;
        }
    });

    /// Written in the background; the newest state wins.
    public static void Save(Session session) => _ = Task.Run(async () =>
    {
        await Gate.WaitAsync();
        try
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(File)!);
            System.IO.File.WriteAllText(File, JsonSerializer.Serialize(session));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
        }
        finally
        {
            Gate.Release();
        }
    });
}
