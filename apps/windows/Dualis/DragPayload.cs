using Dualis.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;

namespace Dualis;

/// Where something is dropped: a folder on a volume.
public sealed record DropTarget(string Volume, string Path);

/// What is being dragged out of a pane or a tree. Kept here for drops inside the app (any volume); files on this PC
/// are also offered to other programs, so they can be dropped on Explorer or the desktop.
public static class DragPayload
{
    public static ClipItems? Current { get; private set; }

    public static void Begin(ClipItems items, DataPackage package)
    {
        Current = items;
        package.RequestedOperation = DataPackageOperation.Copy | DataPackageOperation.Move;
        if (items.Volume != "local") return;
        package.SetText(string.Join("\r\n", items.Items.Select(i => CorePath.Display(i.Path))));
        // Asked for only when the drop lands in another program; Windows needs its own file objects then.
        package.SetDataProvider(StandardDataFormats.StorageItems, async request =>
        {
            var deferral = request.GetDeferral();
            try
            {
                var files = new List<IStorageItem>();
                foreach (var (path, isDirectory) in items.Items)
                {
                    var native = CorePath.Display(path);
                    files.Add(isDirectory ? await StorageFolder.GetFolderFromPathAsync(native) : await StorageFile.GetFileFromPathAsync(native));
                }
                request.SetData(files);
            }
            catch (Exception)
            {
                // An item Windows will not hand out cannot leave the app; drops inside the app do not need this.
            }
            finally
            {
                deferral.Complete();
            }
        });
    }

    public static void End() => Current = null;

    /// What a drop brings: the app's own drag, else files dragged in from another program.
    public static async Task<ClipItems?> Read(DataPackageView data)
    {
        if (Current is not null) return Current;
        try
        {
            if (!data.Contains(StandardDataFormats.StorageItems)) return null;
            var items = await data.GetStorageItemsAsync();
            var found = items.Where(i => !string.IsNullOrEmpty(i.Path)).Select(i => (CorePath.FromNative(i.Path), i.IsOfType(StorageItemTypes.Folder))).ToList();
            return found.Count == 0 ? null : new ClipItems("local", found, false);
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// Why these items cannot go into that folder, or null. The same rules as F5, F6 and paste.
    public static string? Refusal(string volume, IReadOnlyList<(string Path, bool IsDirectory)> items, DropTarget target)
    {
        var to = target.Path;
        if (target.Volume == "local" && to == CorePath.Root) return "The drive list is not a folder; open a folder first";
        if (volume != target.Volume) return null;
        foreach (var (path, isDirectory) in items)
        {
            if (CorePath.Parent(path).Equals(to, StringComparison.OrdinalIgnoreCase)) return $"\"{CorePath.LastComponent(path)}\" is already in this folder";
            if (isDirectory && (to.Equals(path, StringComparison.OrdinalIgnoreCase) || to.StartsWith(path + "/", StringComparison.OrdinalIgnoreCase)))
            {
                return $"\"{CorePath.LastComponent(path)}\" cannot go into itself";
            }
        }
        return null;
    }

    /// Copy unless Shift is held, which moves. Refused targets show the "not here" cursor.
    public static DataPackageOperation Operation(Windows.ApplicationModel.DataTransfer.DragDrop.DragDropModifiers modifiers, DropTarget? target)
    {
        if (target is null) return DataPackageOperation.None;
        if (Current is { } own && Refusal(own.Volume, own.Items, target) is not null) return DataPackageOperation.None;
        return modifiers.HasFlag(Windows.ApplicationModel.DataTransfer.DragDrop.DragDropModifiers.Shift) ? DataPackageOperation.Move : DataPackageOperation.Copy;
    }
}
