using Dualis.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;

namespace Dualis;

/// Files that were cut or copied in a pane. `Paths` are in the core's form on `Volume`.
public sealed record ClipItems(string Volume, IReadOnlyList<(string Path, bool IsDirectory)> Items, bool Cut);

/// Cut, copy and paste of files. What is taken in a pane is remembered here and, for files on this PC, also put on
/// the Windows clipboard, so Explorer can paste it; what Explorer copied can be pasted here.
public static class FileClipboard
{
    // Marks clipboard content as ours, so a change made by another program can be told apart from our own.
    private const string Marker = "Dualis.FileClipboard";
    private static ClipItems? own;

    public static event Action? Changed;

    static FileClipboard()
    {
        Clipboard.ContentChanged += (_, _) =>
        {
            if (own is null) return;
            bool ours;
            try { ours = Clipboard.GetContent().Contains(Marker); } catch (Exception) { ours = false; }
            if (ours) return;
            // Somebody copied something else: the cut rows are no longer "on the clipboard".
            own = null;
            Changed?.Invoke();
        };
    }

    /// The paths that are cut right now on a volume, for drawing those rows faded.
    public static HashSet<string> CutPaths(string volume) =>
        own is { Cut: true } clip && clip.Volume == volume ? clip.Items.Select(i => i.Path).ToHashSet() : [];

    public static async Task Set(ClipItems clip)
    {
        own = clip;
        Changed?.Invoke();
        var package = new DataPackage { RequestedOperation = clip.Cut ? DataPackageOperation.Move : DataPackageOperation.Copy };
        package.SetData(Marker, clip.Volume);
        if (clip.Volume == "local")
        {
            package.SetText(string.Join("\r\n", clip.Items.Select(i => CorePath.Display(i.Path))));
            var files = new List<IStorageItem>();
            foreach (var (path, isDirectory) in clip.Items)
            {
                try
                {
                    var native = CorePath.Display(path);
                    files.Add(isDirectory ? await StorageFolder.GetFolderFromPathAsync(native) : await StorageFile.GetFileFromPathAsync(native));
                }
                catch (Exception)
                {
                    // An item Windows will not hand out (no access, gone) is left off its clipboard; pasting here still works.
                }
            }
            if (files.Count > 0) package.SetStorageItems(files, readOnly: !clip.Cut);
        }
        try
        {
            Clipboard.SetContent(package);
        }
        catch (Exception)
        {
            // The clipboard is held by another program for a moment; our own copy is enough to paste within the app.
        }
    }

    /// What a paste would bring: our own items, else files another program put on the clipboard.
    public static async Task<ClipItems?> Get()
    {
        if (own is not null) return own;
        try
        {
            var content = Clipboard.GetContent();
            if (!content.Contains(StandardDataFormats.StorageItems)) return null;
            var items = await content.GetStorageItemsAsync();
            var found = items.Where(i => !string.IsNullOrEmpty(i.Path))
                .Select(i => (CorePath.FromNative(i.Path), i.IsOfType(StorageItemTypes.Folder))).ToList();
            return found.Count == 0 ? null : new ClipItems("local", found, content.RequestedOperation.HasFlag(DataPackageOperation.Move));
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// After a cut has been pasted there is nothing left to paste a second time.
    public static void Clear()
    {
        own = null;
        try { Clipboard.Clear(); } catch (Exception) { }
        Changed?.Invoke();
    }

    public static void SetText(string text)
    {
        var package = new DataPackage();
        package.SetText(text);
        try { Clipboard.SetContent(package); } catch (Exception) { }
    }
}
