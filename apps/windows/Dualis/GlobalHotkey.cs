using System.Runtime.InteropServices;
using Windows.System;

namespace Dualis;

/// A key combination as Windows registers it, and as it is shown and stored ("Ctrl+Alt+Space").
public sealed record HotkeySpec(uint Modifiers, uint Key, string Display)
{
    private const uint Alt = 1, Control = 2, Shift = 4, Win = 8;

    /// Builds the combination from a key press. Null when it would swallow normal typing: a key without Ctrl, Alt
    /// or Win is only accepted if it is a function key.
    public static HotkeySpec? From(VirtualKey key, bool control, bool alt, bool shift, bool win)
    {
        if (key is VirtualKey.Control or VirtualKey.Menu or VirtualKey.Shift or VirtualKey.LeftWindows or VirtualKey.RightWindows
            or VirtualKey.LeftControl or VirtualKey.RightControl or VirtualKey.LeftMenu or VirtualKey.RightMenu or VirtualKey.LeftShift or VirtualKey.RightShift)
        {
            return null;
        }
        var function = key is >= VirtualKey.F1 and <= VirtualKey.F24;
        if (!control && !alt && !win && !function) return null;
        var parts = new List<string>();
        uint modifiers = 0;
        if (control) { modifiers |= Control; parts.Add("Ctrl"); }
        if (alt) { modifiers |= Alt; parts.Add("Alt"); }
        if (shift) { modifiers |= Shift; parts.Add("Shift"); }
        if (win) { modifiers |= Win; parts.Add("Win"); }
        parts.Add(key.ToString());
        return new HotkeySpec(modifiers, (uint)key, string.Join("+", parts));
    }

    public static HotkeySpec? Parse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var parts = text.Split('+', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 0 || !Enum.TryParse<VirtualKey>(parts[^1], ignoreCase: true, out var key)) return null;
        var names = parts[..^1].Select(p => p.ToLowerInvariant()).ToHashSet();
        return From(key, names.Contains("ctrl"), names.Contains("alt"), names.Contains("shift"), names.Contains("win"));
    }
}

/// One system-wide key that reaches the app whatever program is in front. Windows delivers it as a message to the
/// window it was registered for, so the window's message handling is extended by one case.
public sealed class GlobalHotkey : IDisposable
{
    private const uint WmHotkey = 0x0312;
    private const int Id = 0x4455;
    // Holding the key down must not fire again and again.
    private const uint NoRepeat = 0x4000;

    private delegate IntPtr SubclassProc(IntPtr window, uint message, IntPtr wParam, IntPtr lParam, UIntPtr id, UIntPtr data);

    [DllImport("user32.dll", SetLastError = true)] private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr window, int id);
    [DllImport("comctl32.dll")] private static extern bool SetWindowSubclass(IntPtr window, SubclassProc procedure, UIntPtr id, UIntPtr data);
    [DllImport("comctl32.dll")] private static extern bool RemoveWindowSubclass(IntPtr window, SubclassProc procedure, UIntPtr id);
    [DllImport("comctl32.dll")] private static extern IntPtr DefSubclassProc(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);

    private readonly IntPtr window;
    // Kept in a field: the system holds only a raw pointer to it.
    private readonly SubclassProc procedure;
    private bool registered;

    public event Action? Pressed;

    public GlobalHotkey(IntPtr window)
    {
        this.window = window;
        procedure = Handle;
        SetWindowSubclass(window, procedure, 1, 0);
    }

    /// False when the combination could not be taken, usually because another program already has it.
    public bool Register(HotkeySpec? spec)
    {
        if (registered) UnregisterHotKey(window, Id);
        registered = spec is not null && RegisterHotKey(window, Id, spec.Modifiers | NoRepeat, spec.Key);
        return registered || spec is null;
    }

    private IntPtr Handle(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam, UIntPtr id, UIntPtr data)
    {
        if (message == WmHotkey && wParam.ToInt32() == Id)
        {
            Pressed?.Invoke();
            return IntPtr.Zero;
        }
        return DefSubclassProc(hwnd, message, wParam, lParam);
    }

    public void Dispose()
    {
        if (registered) UnregisterHotKey(window, Id);
        RemoveWindowSubclass(window, procedure, 1);
    }
}
