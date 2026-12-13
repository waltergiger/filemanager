using System.Text.Json;
using System.Text.Json.Serialization;

namespace Dualis;

public sealed class FavoritePath
{
    [JsonPropertyName("volume")] public string Volume { get; init; } = "local";
    [JsonPropertyName("path")] public string Path { get; init; } = "/";
}

/// A folder the user added to Favorites: where it is and what it is called in the navigation.
public sealed class FavoriteFolder
{
    [JsonPropertyName("path")] public FavoritePath At { get; init; } = new();
    [JsonPropertyName("name")] public string Name { get; init; } = "";
}

/// The user's own favourite folders, with the rules of the core's `PaneCore.FavoriteFolders` (no folder twice, a
/// blank name becomes the folder's) and the same file shape as the Mac app's `favorites.json` (D53). A view
/// preference of this front end; the core does not know it. The fixed places (Home, Desktop, …) are not in it.
public static class Favorites
{
    private sealed class Stored
    {
        [JsonPropertyName("items")] public List<FavoriteFolder> Items { get; init; } = [];
    }

    private static readonly string Store = System.IO.Path.Combine(AppFiles.Folder, "windows-favorites.json");
    private static readonly SemaphoreSlim Gate = new(1, 1);

    public static Task<List<FavoriteFolder>> Load() => Task.Run(() =>
    {
        try
        {
            return JsonSerializer.Deserialize<Stored>(File.ReadAllText(Store))?.Items ?? [];
        }
        catch (Exception error) when (error is IOException or JsonException or UnauthorizedAccessException)
        {
            return [];
        }
    });

    /// Written in the background, one write at a time so the newest list is the one that stays.
    public static void Save(List<FavoriteFolder> items)
    {
        var text = JsonSerializer.Serialize(new Stored { Items = items });
        _ = Task.Run(async () =>
        {
            await Gate.WaitAsync();
            try
            {
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Store)!);
                File.WriteAllText(Store, text);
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

    private static string Plain(string path) => path.Length > 1 ? path.TrimEnd('/') : path;

    // Names on this PC do not differ by case; on a server they may.
    private static bool Same(FavoritePath at, string volume, string path) =>
        at.Volume == volume && string.Equals(Plain(at.Path), Plain(path), volume == "local" ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);

    public static bool Contains(List<FavoriteFolder> items, string volume, string path) => items.Any(i => Same(i.At, volume, path));

    public static List<FavoriteFolder> Add(List<FavoriteFolder> items, string volume, string path, string name)
    {
        if (Contains(items, volume, path)) return items;
        path = Plain(path);
        var shown = name.Trim();
        if (shown.Length == 0) shown = path == "/" ? "/" : path[(path.LastIndexOf('/') + 1)..];
        return [.. items, new FavoriteFolder { At = new FavoritePath { Volume = volume, Path = path }, Name = shown }];
    }

    public static List<FavoriteFolder> Remove(List<FavoriteFolder> items, string volume, string path) =>
        items.Where(i => !Same(i.At, volume, path)).ToList();

    public static List<FavoriteFolder> RemoveVolume(List<FavoriteFolder> items, string volume) =>
        items.Where(i => i.At.Volume != volume).ToList();
}
