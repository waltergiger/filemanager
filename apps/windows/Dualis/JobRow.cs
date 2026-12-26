using System.ComponentModel;
using System.Globalization;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace Dualis;

/// One background job as a row of the jobs panel. Updated in place from the core's `jobs.changed` events.
public sealed class JobRow : INotifyPropertyChanged
{
    public long Id { get; init; }
    public string State { get; private set; } = "";
    public bool Cancelling { get; private set; }
    public double Fraction { get; private set; }
    public long BytesDone { get; private set; }
    public long BytesTotal { get; private set; }
    public double BytesPerSecond { get; private set; }
    public double ItemsPerSecond { get; private set; }
    public string Line { get; private set; } = "";
    public string Speed { get; private set; } = "";
    /// The tooltip of the row; null without errors, so no empty tooltip appears.
    public string? Errors { get; private set; }
    public int ErrorCount { get; private set; }
    private bool skippedAny;

    public bool IsActive => State is "queued" or "running" or "paused";
    public bool IsRunning => State == "running" && !Cancelling;
    public bool EndedCleanly => State == "finished" && ErrorCount == 0 && !skippedAny;
    /// Ended and wants a look: errors, or cancelled.
    public bool Troubled => !IsActive && (ErrorCount > 0 || State == "cancelled");
    // Bytes are known and none moved, and no file was finished either: the job stands still.
    private bool Stalled => IsRunning && BytesTotal > 0 && BytesPerSecond < 1 && ItemsPerSecond <= 0;

    public Visibility PauseVisibility => State is "queued" or "running" && !Cancelling ? Visibility.Visible : Visibility.Collapsed;
    public Visibility ResumeVisibility => State == "paused" && !Cancelling ? Visibility.Visible : Visibility.Collapsed;
    public Visibility CancelVisibility => IsActive ? Visibility.Visible : Visibility.Collapsed;
    public bool CanCancel => !Cancelling;
    public Visibility DismissVisibility => IsActive ? Visibility.Collapsed : Visibility.Visible;
    // A full bar reads as success, so a job that ended with errors shows none.
    public Visibility BarVisibility => !IsActive && ErrorCount > 0 ? Visibility.Collapsed : Visibility.Visible;
    public double Percent => (IsActive || State == "cancelled" ? Fraction : 1) * 100;
    public Brush LineBrush => Palette.Brush(Troubled ? "Mark" : "Fg1");
    public Brush SpeedBrush => Palette.Brush(Stalled ? "Mark" : "Accent");

    public event PropertyChangedEventHandler? PropertyChanged;

    /// The brushes are read from the palette, which changes with the theme.
    public void Restyle() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(""));

    public void Update(JsonElement job)
    {
        double Value(string key) => job.TryGetProperty(key, out var v) && v.TryGetDouble(out var d) ? d : 0;
        string Text(string key) => job.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";
        var title = Text("title");
        var current = Text("current");
        State = Text("state");
        Cancelling = job.TryGetProperty("cancelling", out var c) && c.ValueKind == JsonValueKind.True;
        long filesDone = (long)Value("filesDone"), filesTotal = (long)Value("filesTotal"), skipped = (long)Value("skipped"), removed = (long)Value("removed");
        BytesDone = (long)Value("bytesDone");
        BytesTotal = (long)Value("bytesTotal");
        BytesPerSecond = Value("bytesPerSecond");
        ItemsPerSecond = Value("itemsPerSecond");
        skippedAny = skipped > 0;
        Fraction = BytesTotal > 0 ? Math.Min(1, (double)BytesDone / BytesTotal) : filesTotal > 0 ? Math.Min(1, (double)filesDone / filesTotal) : 0;
        var errors = job.TryGetProperty("errors", out var list) && list.ValueKind == JsonValueKind.Array
            ? list.EnumerateArray().Select(e => e.GetString() ?? "").ToList() : [];
        ErrorCount = errors.Count;
        Errors = errors.Count == 0 ? null : string.Join("\n", errors.Take(20)) + (errors.Count > 20 ? $"\n… and {errors.Count - 20} more" : "");

        var parts = new List<string> { title };
        switch (State)
        {
            case "queued":
                parts.Add(Cancelling ? "cancelling" : "waiting");
                break;
            case "running" or "paused":
                if (Cancelling) parts.Add("cancelling"); else if (State == "paused") parts.Add("paused");
                if (BytesTotal > 0)
                {
                    parts.Add($"{(int)(Fraction * 100)}%");
                    if (filesTotal > 1) parts.Add($"{filesDone} of {filesTotal}");
                    parts.Add($"{FileRow.FormatSize(BytesDone)} of {FileRow.FormatSize(BytesTotal)}");
                }
                else if (filesTotal > 0) parts.Add($"{filesDone} of {filesTotal}");
                else if (removed > 0) parts.Add($"{removed} removed");
                if (SecondsLeft is { } left && !Cancelling) parts.Add(TimeLeft(left));
                if (current.Length > 0) parts.Add(current);
                break;
            case "finished":
                parts.Add(ErrorCount == 0 ? "done" : "ended with problems");
                break;
            case "cancelled":
                parts.Add("cancelled");
                break;
        }
        if (skipped > 0) parts.Add($"{skipped} skipped (already there)");
        if (ErrorCount == 1) parts.Add(errors[0]);
        else if (ErrorCount > 1) parts.Add($"{ErrorCount} problems, first: {errors[0]}");
        Line = string.Join(" · ", parts);
        Speed = Pace();
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(""));
    }

    public double? SecondsLeft => IsRunning && BytesPerSecond >= 1 && BytesTotal > BytesDone ? (BytesTotal - BytesDone) / BytesPerSecond : null;

    private string Pace()
    {
        if (!IsRunning) return "";
        // Many small files on a slow volume move in items, not in bytes worth showing.
        if (BytesTotal > 0 && (BytesPerSecond >= 1000 || ItemsPerSecond <= 0)) return Rate(BytesPerSecond);
        if (ItemsPerSecond >= 10) return $"{Math.Round(ItemsPerSecond)} items/s";
        if (ItemsPerSecond > 0) return ItemsPerSecond.ToString("0.0", CultureInfo.InvariantCulture) + " items/s";
        return "";
    }

    public static string Rate(double bytesPerSecond) => FileRow.FormatSize((long)Math.Max(0, bytesPerSecond)) + "/s";

    /// Coarse on purpose: an estimate that shows seconds ticking up and down reads as broken.
    public static string TimeLeft(double seconds)
    {
        var s = (long)Math.Ceiling(seconds);
        if (s < 60) return $"{Math.Max(1, s)} s left";
        if (s < 3600) return $"{s / 60}:{s % 60:00} min left";
        return $"{s / 3600} h {s % 3600 / 60} min left";
    }
}
