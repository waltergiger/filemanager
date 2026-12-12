using System.Text.Json;
using Dualis.Core;

namespace Dualis;

/// Opening a file that is not on this PC: it is fetched into a private folder and that copy is opened.
public sealed partial class MainWindow
{
    private static readonly string OpenCache =
        System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Dualis", "Open");

    // Types Windows runs on a double click. A copy fetched from a server must not start as a program just because
    // someone pressed Enter on it; such a file has to be copied to this PC on purpose first.
    private static readonly HashSet<string> Runnable = new(StringComparer.OrdinalIgnoreCase)
    {
        "exe", "com", "scr", "pif", "bat", "cmd", "msi", "msp", "msix", "appx", "ps1", "psm1", "vbs", "vbe", "js", "jse", "wsf", "wsh",
        "hta", "cpl", "msc", "jar", "reg", "lnk", "url", "scf", "inf", "application", "appref-ms", "gadget", "chm", "dll",
        // Scripts of interpreters that may be installed: Windows would hand them to the interpreter, which does not
        // look at the zone mark.
        "py", "pyw", "pyz", "pyzw", "pyc", "rb", "rbw", "pl", "php", "sh", "bash", "tcl", "ahk", "au3", "wsc", "sct", "ws", "psd1", "ps1xml",
        "xbap", "diagcab", "settingcontent-ms", "library-ms", "search-ms", "website", "xll", "wll",
    };

    /// Copies fetched for opening are throwaway; whatever an earlier run left behind goes.
    private static void ClearOpenCache() => _ = Task.Run(() =>
    {
        try
        {
            if (!Directory.Exists(OpenCache)) return;
            foreach (var file in Directory.EnumerateFiles(OpenCache, "*", SearchOption.AllDirectories)) File.SetAttributes(file, FileAttributes.Normal);
            Directory.Delete(OpenCache, recursive: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
        }
    });

    private async Task OpenRemote(PaneView pane, string name, bool edit)
    {
        if (core is null) return;
        var extension = System.IO.Path.GetExtension(name).TrimStart('.');
        if (!edit && Runnable.Contains(extension))
        {
            pane.ShowMessage($"“{name}” is a program or script. It is not started from a server; copy it to this PC first (F3 shows it).");
            return;
        }
        if (volumes.FirstOrDefault(v => v.Id == pane.Volume) is { IsOnline: false })
        {
            pane.ShowMessage("This volume is offline. It reconnects on its own when the server is reachable.");
            return;
        }
        var source = pane.At(name);
        var folder = System.IO.Path.Combine(OpenCache, Guid.NewGuid().ToString("N"));
        var copy = System.IO.Path.Combine(folder, name);
        pane.ShowMessage($"Fetching “{name}” to open it …");
        try
        {
            // Below the user's own profile, so the copy inherits "this user only" from it.
            await Task.Run(() => Directory.CreateDirectory(folder));
            var submitted = await core.CallAsync("jobs.submit", new { kind = "copy", sources = new[] { source }, destination = At("local", CorePath.FromNative(folder)), conflict = "overwrite" });
            var id = (long)submitted.GetProperty("id").GetDouble();
            var ended = await core.CallAsync("jobs.wait", new { id });
            var job = ended.EnumerateArray().First();
            var state = job.GetProperty("state").GetString();
            var errors = job.TryGetProperty("errors", out var list) && list.ValueKind == JsonValueKind.Array ? list.EnumerateArray().Select(e => e.GetString() ?? "").ToList() : [];
            var skipped = job.TryGetProperty("skipped", out var s) && s.TryGetInt64(out var count) ? count : 0;
            if (state != "finished" || errors.Count > 0 || skipped > 0 || !await Task.Run(() => File.Exists(copy)))
            {
                pane.ShowMessage(state == "cancelled" ? $"Opening “{name}” was cancelled." : $"Could not fetch “{name}”: {errors.FirstOrDefault() ?? "nothing was copied"}");
                return;
            }
            await Task.Run(() =>
            {
                // Marked as coming from elsewhere, as a browser download is: programs that honour the mark open
                // the copy in their protected mode. Read-only, because edits to this copy would not reach the server.
                File.WriteAllText(copy + ":Zone.Identifier", "[ZoneTransfer]\r\nZoneId=3\r\n");
                File.SetAttributes(copy, File.GetAttributes(copy) | FileAttributes.ReadOnly);
            });
            pane.LaunchFile(copy, name, edit);
            pane.ShowMessage($"Opened a read-only copy of “{name}”. Changes are not written back; copy the file to edit it.");
        }
        catch (Exception error) when (error is RpcException or IOException or UnauthorizedAccessException or InvalidOperationException)
        {
            pane.ShowMessage($"Could not fetch “{name}”: {error.Message}");
        }
    }
}
