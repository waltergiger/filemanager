using System.ComponentModel;
using System.Globalization;
using System.Text.Json;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Windows.UI.Text;

namespace Dualis;

/// One line of a pane.
public sealed class FileRow : INotifyPropertyChanged
{
    private bool isMarked;

    public string Name { get; init; } = "";
    public bool IsDirectory { get; init; }
    public bool IsParent { get; init; }
    public long Size { get; init; }
    public double Modified { get; init; }

    public event PropertyChangedEventHandler? PropertyChanged;

    private bool isCut;

    /// A row that was cut is drawn faded until it is pasted.
    public bool IsCut
    {
        get => isCut;
        set
        {
            if (isCut == value) return;
            isCut = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(RowOpacity)));
        }
    }

    public double RowOpacity => isCut ? 0.4 : 1;

    public bool IsMarked
    {
        get => isMarked;
        set
        {
            if (isMarked == value) return;
            isMarked = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(NameBrush)));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(DetailBrush)));
        }
    }

    // A leading dot is part of the name, not an extension (the same rule as Entry.ext in the core).
    private int Dot => IsDirectory ? -1 : Name.LastIndexOf('.');
    public string Stem => Dot > 0 ? Name[..Dot] : Name;
    public string Ext => Dot > 0 ? Name[(Dot + 1)..] : "";

    public string SizeText => IsParent ? "" : IsDirectory ? "<DIR>" : FormatSize(Size);
    public string ModifiedText => Modified > 0
        ? DateTimeOffset.FromUnixTimeMilliseconds((long)(Modified * 1000)).LocalDateTime.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)
        : "";

    private static Brush Themed(string key) => Palette.Brush(key);
    public Brush NameBrush => Themed(isMarked ? "Mark" : IsDirectory ? "DirectoryNameBrush" : "FileNameBrush");
    public Brush DetailBrush => Themed(isMarked ? "Mark" : "Fg2");
    public FontWeight NameWeight => IsDirectory ? FontWeights.SemiBold : FontWeights.Normal;

    public static FileRow Parent => new() { Name = "..", IsDirectory = true, IsParent = true };

    public static FileRow From(JsonElement entry) => new()
    {
        Name = entry.GetProperty("name").GetString() ?? "",
        IsDirectory = entry.TryGetProperty("kind", out var kind) && kind.GetString() == "dir",
        Size = entry.TryGetProperty("size", out var size) && size.TryGetInt64(out var bytes) ? bytes : 0,
        Modified = entry.TryGetProperty("modified", out var modified) && modified.TryGetDouble(out var seconds) ? seconds : 0,
    };

    public static string FormatSize(long bytes)
    {
        if (bytes < 1000) return bytes + " B";
        string[] units = ["KB", "MB", "GB", "TB", "PB"];
        double value = bytes;
        var unit = -1;
        do { value /= 1000; unit++; } while (value >= 1000 && unit < units.Length - 1);
        return value.ToString(value < 10 ? "0.0" : "0", CultureInfo.InvariantCulture) + " " + units[unit];
    }
}
