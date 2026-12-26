using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Dualis;

/// The icon Windows shows for a kind of file: that of the program that opens it. Asked by extension only, so no
/// file is touched and rows on a server get the same icons as rows on this PC; one lookup per extension, kept
/// for the life of the app (D54). A file with an icon of its own (a program, a shortcut) shows the icon of its kind.
public static class FileIcons
{
    public const string Folder = "<dir>";
    private const int Side = 32;

    // Both are used on the UI thread only.
    private static readonly Dictionary<string, ImageSource?> Cache = new(StringComparer.OrdinalIgnoreCase);
    private static readonly HashSet<string> Pending = new(StringComparer.OrdinalIgnoreCase);

    /// Raised on the UI thread when the icon for a key has been found (or is known not to exist).
    public static event Action<string>? Arrived;

    /// The key of a row: `Folder`, or the extension in lower case ("" when there is none).
    /// The extension comes from a file name, possibly a server's: only a short plain one is handed to the shell.
    public static string Key(bool isDirectory, string ext) =>
        isDirectory ? Folder : ext.Length <= 16 && ext.All(char.IsLetterOrDigit) ? ext.ToLowerInvariant() : "";

    public static ImageSource? Cached(string key) => Cache.GetValueOrDefault(key);

    // The shell wants COM on the thread that asks and does not answer reliably to several threads at once: with the
    // lookups on pool threads an icon now and then stayed away for good while the PC was busy. One thread of its own,
    // in a single-threaded apartment, does them in turn.
    private static readonly System.Collections.Concurrent.BlockingCollection<Action> Lookups = new();
    private static readonly Dictionary<string, int> Failures = new(StringComparer.OrdinalIgnoreCase);
    private const int Tries = 3;

    static FileIcons()
    {
        var worker = new Thread(() => { foreach (var lookup in Lookups.GetConsumingEnumerable()) lookup(); }) { IsBackground = true, Name = "Icons" };
        worker.SetApartmentState(ApartmentState.STA);
        worker.Start();
    }

    /// Starts the lookup for a key unless it is known or under way. Call on the UI thread.
    public static void Want(string key, DispatcherQueue queue)
    {
        if (Cache.ContainsKey(key) || !Pending.Add(key)) return;
        Lookups.Add(() =>
        {
            var pixels = Render(key);
            queue.TryEnqueue(() =>
            {
                Pending.Remove(key);
                // A lookup that failed is not kept as "no icon" at once: the next listing asks again, a few times.
                if (pixels is null && (Failures[key] = Failures.GetValueOrDefault(key) + 1) < Tries) return;
                Cache[key] = pixels is null ? null : Bitmap(pixels);
                Arrived?.Invoke(key);
            });
        });
    }

    private static WriteableBitmap Bitmap(byte[] pixels)
    {
        var bitmap = new WriteableBitmap(Side, Side);
        using (var stream = bitmap.PixelBuffer.AsStream()) stream.Write(pixels, 0, pixels.Length);
        bitmap.Invalidate();
        return bitmap;
    }

    /// The icon as 32×32 BGRA pixels, or null. Runs off the UI thread: the shell may load a program's file for it.
    private static byte[]? Render(string key)
    {
        var info = new SHFILEINFO();
        var directory = key == Folder;
        // SHGFI_USEFILEATTRIBUTES: the name is only a pattern; nothing on disk is looked at.
        var found = SHGetFileInfo(directory ? "folder" : key.Length == 0 ? "file" : "file." + key, directory ? 0x10u : 0x80u,
                                  ref info, (uint)Marshal.SizeOf<SHFILEINFO>(), 0x100 | 0x10);
        if (found == IntPtr.Zero || info.hIcon == IntPtr.Zero) return null;
        var dc = CreateCompatibleDC(IntPtr.Zero);
        try
        {
            var header = new BITMAPINFOHEADER { biSize = 40, biWidth = Side, biHeight = -Side, biPlanes = 1, biBitCount = 32 };
            var dib = CreateDIBSection(dc, ref header, 0, out var bits, IntPtr.Zero, 0);
            if (dib == IntPtr.Zero || bits == IntPtr.Zero) return null;
            var before = SelectObject(dc, dib);
            DrawIconEx(dc, 0, 0, info.hIcon, Side, Side, 0, IntPtr.Zero, 3);
            var pixels = new byte[Side * Side * 4];
            Marshal.Copy(bits, pixels, 0, pixels.Length);
            SelectObject(dc, before);
            DeleteObject(dib);
            // An old icon without an alpha channel leaves every alpha at 0: make what was drawn opaque.
            var hasAlpha = false;
            for (var i = 3; i < pixels.Length && !hasAlpha; i += 4) hasAlpha = pixels[i] != 0;
            if (!hasAlpha)
            {
                for (var i = 0; i < pixels.Length; i += 4)
                {
                    if (pixels[i] != 0 || pixels[i + 1] != 0 || pixels[i + 2] != 0) pixels[i + 3] = 255;
                }
            }
            return pixels;
        }
        finally
        {
            DeleteDC(dc);
            DestroyIcon(info.hIcon);
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct SHFILEINFO
    {
        public IntPtr hIcon;
        public int iIcon;
        public uint dwAttributes;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szDisplayName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 80)] public string szTypeName;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BITMAPINFOHEADER
    {
        public uint biSize;
        public int biWidth;
        public int biHeight;
        public ushort biPlanes;
        public ushort biBitCount;
        public uint biCompression;
        public uint biSizeImage;
        public int biXPelsPerMeter;
        public int biYPelsPerMeter;
        public uint biClrUsed;
        public uint biClrImportant;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr SHGetFileInfo(string path, uint attributes, ref SHFILEINFO info, uint size, uint flags);
    [DllImport("user32.dll")] private static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll")] private static extern bool DrawIconEx(IntPtr dc, int x, int y, IntPtr icon, int width, int height, uint step, IntPtr brush, uint flags);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateDIBSection(IntPtr dc, ref BITMAPINFOHEADER info, uint usage, out IntPtr bits, IntPtr section, uint offset);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr dc, IntPtr item);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr item);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr dc);
}
