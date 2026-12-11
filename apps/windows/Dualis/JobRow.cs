using System.ComponentModel;
using System.Text.Json;
using Microsoft.UI.Xaml;

namespace Dualis;

/// One background job as the transfers strip shows it. Updated in place from the core's `jobs.changed` events.
public sealed class JobRow : INotifyPropertyChanged
{
    public long Id { get; init; }
    public string Title { get; private set; } = "";
    public string State { get; private set; } = "";
    public double Fraction { get; private set; }
    public string Detail { get; private set; } = "";
    public string Errors { get; private set; } = "";
    public int ErrorCount { get; private set; }
    private bool skippedAny;

    public bool IsActive => State is "queued" or "running" or "paused";
    public bool EndedCleanly => State == "finished" && ErrorCount == 0 && !skippedAny;

    public Visibility PauseVisibility => State is "queued" or "running" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility ResumeVisibility => State == "paused" ? Visibility.Visible : Visibility.Collapsed;
    public Visibility CancelVisibility => IsActive ? Visibility.Visible : Visibility.Collapsed;
    public Visibility DismissVisibility => IsActive ? Visibility.Collapsed : Visibility.Visible;
    public Visibility ErrorVisibility => ErrorCount > 0 ? Visibility.Visible : Visibility.Collapsed;
    public double Percent => Fraction * 100;

    public event PropertyChangedEventHandler? PropertyChanged;

    public void Update(JsonElement job)
    {
        long Number(string key) => job.TryGetProperty(key, out var v) && v.TryGetDouble(out var d) ? (long)d : 0;
        Title = job.TryGetProperty("title", out var title) ? title.GetString() ?? "" : "";
        State = job.TryGetProperty("state", out var state) ? state.GetString() ?? "" : "";
        long filesDone = Number("filesDone"), filesTotal = Number("filesTotal"), bytesDone = Number("bytesDone"), bytesTotal = Number("bytesTotal"), skipped = Number("skipped");
        skippedAny = skipped > 0;
        Fraction = bytesTotal > 0 ? Math.Min(1, (double)bytesDone / bytesTotal) : filesTotal > 0 ? Math.Min(1, (double)filesDone / filesTotal) : State == "finished" ? 1 : 0;
        var errors = job.TryGetProperty("errors", out var list) && list.ValueKind == JsonValueKind.Array
            ? list.EnumerateArray().Select(e => e.GetString() ?? "").ToList() : [];
        ErrorCount = errors.Count;
        Errors = string.Join("\n", errors.Take(20)) + (errors.Count > 20 ? $"\n… and {errors.Count - 20} more" : "");

        var parts = new List<string> { State };
        if (filesTotal > 0) parts.Add($"{filesDone} of {filesTotal}");
        if (bytesTotal > 0) parts.Add($"{FileRow.FormatSize(bytesDone)} of {FileRow.FormatSize(bytesTotal)}");
        if (skipped > 0) parts.Add($"{skipped} skipped (already there)");
        if (ErrorCount > 0) parts.Add(ErrorCount == 1 ? "1 error" : $"{ErrorCount} errors");
        Detail = string.Join(" · ", parts);
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(""));
    }
}
