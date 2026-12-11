namespace Dualis.Core;

/// The core addresses every folder as "/a/b". On Windows a drive is "/C:/Users/x", a share "/\\server/share/x"
/// and "/" is the list of drives (docs/context/DECISIONS.md, D48). Shown to the user in the Windows form.
public static class CorePath
{
    public const string Root = "/";

    public static string FromNative(string native) =>
        native.StartsWith(@"\\") ? @"/\\" + native[2..].Replace('\\', '/').TrimEnd('/') : "/" + native.Replace('\\', '/').TrimEnd('/');

    public static string Display(string path)
    {
        if (path == Root) return "This PC";
        var body = path[1..];
        if (body.StartsWith(@"\\")) return body.Replace('/', '\\');
        return body.Length == 2 ? body + "\\" : body.Replace('/', '\\');
    }

    public static string Child(string path, string name) => path == Root ? "/" + name : path + "/" + name;

    public static string Parent(string path)
    {
        var slash = path.LastIndexOf('/');
        return slash <= 0 ? Root : path[..slash];
    }

    public static string LastComponent(string path) => path == Root ? "" : path[(path.LastIndexOf('/') + 1)..];
}
