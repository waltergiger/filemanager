using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace Dualis.Core;

public sealed class RpcException(int code, string message, string? kind) : Exception(message)
{
    public int Code { get; } = code;
    /// The cause of a file-system error as the core names it: notFound, offline, permissionDenied, …
    public string? Kind { get; } = kind;
}

/// Starts the core (dualisd) as a child process and speaks JSON-RPC 2.0 with it, one JSON document per line,
/// over the child's standard input and output. This is the front end's only way to files and servers.
public sealed class CoreClient : IDisposable
{
    private readonly Process process;
    private readonly Stream input;
    private readonly SemaphoreSlim writeLock = new(1, 1);
    private readonly ConcurrentDictionary<int, TaskCompletionSource<JsonElement>> pending = new();
    private int nextId;

    public event Action<string, JsonElement>? Notification;
    public event Action? Exited;

    public string CorePath { get; }

    public CoreClient(string corePath)
    {
        CorePath = corePath;
        var info = new ProcessStartInfo(corePath)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        process = Process.Start(info) ?? throw new InvalidOperationException("The core could not be started.");
        input = process.StandardInput.BaseStream;
        process.ErrorDataReceived += (_, e) => { if (e.Data is not null) Debug.WriteLine("dualisd: " + e.Data); };
        process.BeginErrorReadLine();
        _ = Task.Run(ReadLoop);
    }

    /// DUALIS_CORE, then next to this program, then the core's build folder when run from the repository.
    public static string? FindCore()
    {
        var fromEnvironment = Environment.GetEnvironmentVariable("DUALIS_CORE");
        if (!string.IsNullOrEmpty(fromEnvironment) && File.Exists(fromEnvironment)) return fromEnvironment;
        var beside = Path.Combine(AppContext.BaseDirectory, "dualisd.exe");
        if (File.Exists(beside)) return beside;
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            var products = Path.Combine(dir.FullName, "core", ".build", "out", "Products");
            if (!Directory.Exists(products)) continue;
            return Directory.EnumerateFiles(products, "dualisd.exe", SearchOption.AllDirectories)
                .OrderByDescending(File.GetLastWriteTimeUtc).FirstOrDefault();
        }
        return null;
    }

    public async Task<JsonElement> CallAsync(string method, object? parameters = null, CancellationToken cancel = default)
    {
        var id = Interlocked.Increment(ref nextId);
        var answer = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        pending[id] = answer;
        await SendAsync(new { jsonrpc = "2.0", id, method, @params = parameters }).ConfigureAwait(false);
        // The core stops the work and answers "cancelled"; that answer ends the call here.
        using var registration = cancel.Register(() => _ = SendAsync(new { jsonrpc = "2.0", method = "$/cancel", @params = new { id } }));
        return await answer.Task.ConfigureAwait(false);
    }

    private async Task SendAsync(object message)
    {
        var bytes = JsonSerializer.SerializeToUtf8Bytes(message);
        await writeLock.WaitAsync().ConfigureAwait(false);
        try
        {
            await input.WriteAsync(bytes).ConfigureAwait(false);
            input.WriteByte((byte)'\n');
            await input.FlushAsync().ConfigureAwait(false);
        }
        catch (IOException)
        {
            // The core is gone; the read loop fails everything that is waiting.
        }
        finally
        {
            writeLock.Release();
        }
    }

    private async Task ReadLoop()
    {
        try
        {
            using var reader = new StreamReader(process.StandardOutput.BaseStream, new UTF8Encoding(false), false, 1 << 16);
            while (await reader.ReadLineAsync().ConfigureAwait(false) is { } line)
            {
                if (line.Length == 0) continue;
                JsonElement message;
                try
                {
                    using var document = JsonDocument.Parse(line);
                    message = document.RootElement.Clone();
                }
                catch (JsonException)
                {
                    continue;
                }
                Receive(message);
            }
        }
        catch (IOException)
        {
        }
        foreach (var id in pending.Keys)
        {
            if (pending.TryRemove(id, out var waiting)) waiting.TrySetException(new RpcException(-32000, "The core has stopped.", "offline"));
        }
        Exited?.Invoke();
    }

    private void Receive(JsonElement message)
    {
        if (message.TryGetProperty("method", out var method))
        {
            Notification?.Invoke(method.GetString() ?? "", message.TryGetProperty("params", out var p) ? p : default);
            return;
        }
        if (!message.TryGetProperty("id", out var idValue) || !idValue.TryGetInt32(out var id) || !pending.TryRemove(id, out var waiting)) return;
        if (message.TryGetProperty("error", out var error) && error.ValueKind == JsonValueKind.Object)
        {
            var kind = error.TryGetProperty("data", out var data) && data.ValueKind == JsonValueKind.Object && data.TryGetProperty("kind", out var k) ? k.GetString()
                : error.TryGetProperty("kind", out var k2) ? k2.GetString() : null;
            waiting.TrySetException(new RpcException(error.TryGetProperty("code", out var c) ? c.GetInt32() : -32603,
                error.TryGetProperty("message", out var m) ? m.GetString() ?? "Error" : "Error", kind));
        }
        else
        {
            waiting.TrySetResult(message.TryGetProperty("result", out var result) ? result : default);
        }
    }

    public void Dispose()
    {
        // Closing its input is how the core is told to leave; it then stops its helpers and exits.
        try { input.Close(); } catch (IOException) { }
        if (!process.WaitForExit(2000))
        {
            try { process.Kill(); } catch (InvalidOperationException) { }
        }
        process.Dispose();
    }
}
