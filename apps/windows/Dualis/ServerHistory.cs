using System.Text.Json;

namespace Dualis;

/// A server the connect sheet offers again. Never a password: that lives in the Windows Credential Manager under
/// the mapped volume, and has to be typed again for a server that is mapped anew.
public sealed record SavedServer(string Url, string? Name, string? KeyPath, DateTime LastUsed, bool Favorite)
{
    public string Shown => string.IsNullOrEmpty(Name) ? Url : Name + "  ·  " + Url;
}

/// Favourites and the servers used last, with the rules of the core's `Volumes.ServerHistory` (one entry per
/// server, five recent ones, favourites by name). Kept by this front end, as the Mac app keeps its own.
public static class ServerHistory
{
    public const int RecentLimit = 5;

    private static readonly string Store = System.IO.Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Dualis", "windows-servers.json");

    public static Task<List<SavedServer>> Load() => Task.Run(() =>
    {
        try
        {
            return JsonSerializer.Deserialize<List<SavedServer>>(File.ReadAllText(Store)) ?? [];
        }
        catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException)
        {
            return [];
        }
    });

    public static Task Save(List<SavedServer> entries) => Task.Run(() =>
    {
        try
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Store)!);
            File.WriteAllText(Store, JsonSerializer.Serialize(entries));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
        }
    });

    /// The address as it may be written down: a password someone pasted inside the address is cut out.
    public static string WithoutPassword(string url) =>
        Uri.TryCreate(url, UriKind.Absolute, out var uri) && uri.UserInfo.Contains(':') ? new UriBuilder(uri) { Password = "" }.Uri.AbsoluteUri : url;

    private static bool Same(string a, string b) => string.Equals(a.TrimEnd('/'), b.TrimEnd('/'), StringComparison.OrdinalIgnoreCase);

    /// Called when a server was connected: it moves to the front and keeps its star.
    public static List<SavedServer> Note(List<SavedServer> entries, string url, string? name, string? keyPath)
    {
        url = WithoutPassword(url);
        var favorite = entries.Any(e => Same(e.Url, url) && e.Favorite);
        var kept = entries.Where(e => !Same(e.Url, url)).Append(new SavedServer(url, name, keyPath, DateTime.UtcNow, favorite)).ToList();
        return Prune(kept);
    }

    public static List<SavedServer> ToggleFavorite(List<SavedServer> entries, string url) =>
        Prune(entries.Select(e => Same(e.Url, url) ? e with { Favorite = !e.Favorite } : e).ToList());

    public static List<SavedServer> Forget(List<SavedServer> entries, string url) => entries.Where(e => !Same(e.Url, url)).ToList();

    public static IEnumerable<SavedServer> Favorites(List<SavedServer> entries) =>
        entries.Where(e => e.Favorite).OrderBy(e => e.Shown, StringComparer.CurrentCultureIgnoreCase);

    public static IEnumerable<SavedServer> Recents(List<SavedServer> entries) =>
        entries.Where(e => !e.Favorite).OrderByDescending(e => e.LastUsed).Take(RecentLimit);

    private static List<SavedServer> Prune(List<SavedServer> entries)
    {
        var keep = Recents(entries).ToHashSet();
        return entries.Where(e => e.Favorite || keep.Contains(e)).ToList();
    }
}
