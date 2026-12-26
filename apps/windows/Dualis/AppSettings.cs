using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Windows.UI.ViewManagement;

namespace Dualis;

/// Where this front end keeps its own files. `DUALIS_HOME` moves them together with the core's, so a second copy
/// started for a test never reads or writes the files of the copy the user works with.
public static class AppFiles
{
    private static readonly string? Moved = Environment.GetEnvironmentVariable("DUALIS_HOME") is { Length: > 0 } home ? home : null;

    public static string Folder { get; } = Moved ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Dualis");

    /// Throwaway files (copies fetched for opening).
    public static string Cache { get; } = Moved is not null ? Path.Combine(Moved, "cache-app") : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Dualis");
}

/// What the user has chosen for this front end, kept in `%APPDATA%\Dualis\windows-settings.json`. No secrets here.
public sealed class AppSettings
{
    /// "dark" (the default), "light" or "system".
    public string Theme { get; set; } = "dark";
    public double FontSize { get; set; } = 12;
    /// The program F4 starts with the file as its one argument.
    public string Editor { get; set; } = "notepad.exe";
    /// Shows what the file system marks as hidden and names that start with a dot. Off: they are left out everywhere.
    public bool ShowHidden { get; set; }
    /// The jobs panel shows only its header.
    public bool JobsCollapsed { get; set; }
    /// The system-wide key that brings the window to the front; empty switches it off. Alt+Space, the Mac's
    /// default, opens the window menu on Windows, and Ctrl+Alt+Space is taken by other assistants' quick-entry
    /// windows, hence this combination.
    public string Hotkey { get; set; } = "Alt+Shift+Space";
    /// Pressing the key while the window is in front puts it away again.
    public bool HotkeyTogglesHide { get; set; } = true;

    public static AppSettings Current { get; private set; } = new();

    // Read by the row template of a pane; rows are rebuilt after a change.
    public static double ListFontSize => Math.Clamp(Current.FontSize, 9, 24);
    public static double RowHeight => Math.Round(ListFontSize * 2);
    // The columns grow with the text, or a larger size would cut the date off.
    private static Microsoft.UI.Xaml.GridLength Pixels(double at12) => new(Math.Round(at12 * ListFontSize / 12), Microsoft.UI.Xaml.GridUnitType.Pixel);
    public static Microsoft.UI.Xaml.GridLength ExtWidth => Pixels(56);
    public static Microsoft.UI.Xaml.GridLength SizeWidth => Pixels(80);
    public static Microsoft.UI.Xaml.GridLength ModifiedWidth => Pixels(140);

    private static readonly string File = Path.Combine(AppFiles.Folder, "windows-settings.json");
    private static readonly SemaphoreSlim Gate = new(1, 1);

    public static async Task Load()
    {
        Current = await Task.Run(() =>
        {
            try
            {
                return JsonSerializer.Deserialize<AppSettings>(System.IO.File.ReadAllText(File)) ?? new AppSettings();
            }
            catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException)
            {
                return new AppSettings();
            }
        });
    }

    public static void Save()
    {
        var text = JsonSerializer.Serialize(Current, new JsonSerializerOptions { WriteIndented = true });
        _ = Task.Run(async () =>
        {
            await Gate.WaitAsync();
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(File)!);
                System.IO.File.WriteAllText(File, text);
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
}

/// The colours of design/canvas/Main.dc.html for the theme in use. Controls built in code ask here, because a lookup
/// in the application's resources would always answer for the theme the app started with.
public static class Palette
{
    public static bool IsLight => AppSettings.Current.Theme switch
    {
        "light" => true,
        "system" => SystemIsLight(),
        _ => false,
    };

    public static ElementTheme Element => IsLight ? ElementTheme.Light : ElementTheme.Dark;

    private static bool SystemIsLight()
    {
        // Windows reports the colour it paints window backgrounds with; a bright one means the light mode is on.
        var background = new UISettings().GetColorValue(UIColorType.Background);
        return background.R + background.G + background.B > 382;
    }

    public static Brush Brush(string key)
    {
        var theme = IsLight ? "Light" : "Default";
        foreach (var dictionary in Application.Current.Resources.MergedDictionaries)
        {
            if (dictionary.ThemeDictionaries.TryGetValue(theme, out var found) && found is ResourceDictionary colours && colours.TryGetValue(key, out var brush))
            {
                return (Brush)brush;
            }
        }
        return (Brush)Application.Current.Resources[key];
    }
}
