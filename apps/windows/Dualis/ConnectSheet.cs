using System.Text.Json;
using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Dualis;

/// The "Connect to Server" sheet: an address, who signs in, and a test before the volume is mapped for good.
/// The password only travels inwards, down the pipe to the core, which puts it into the Windows Credential Manager.
public sealed class ConnectSheet
{
    private readonly CoreClient core;
    private readonly ContentDialog dialog;
    private readonly TextBox address = Field("AddressBox", "https://server.example/remote.php/dav");
    private readonly TextBox user = Field("UserBox", "");
    private readonly PasswordBox password = new();
    private readonly TextBox keyFile = Field("KeyFileBox", "SFTP only: path of a private key file; empty = sign in with the password");
    private readonly TextBox name = Field("NameBox", "shown in the navigation; empty = the server's name");
    private readonly TextBlock hint = new() { FontSize = 11, TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock result = new() { FontSize = 12, TextWrapping = TextWrapping.Wrap };
    private readonly Button test = new() { Content = "Test Connection" };
    private readonly Button connect = new() { Content = "Connect", Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
    private readonly Button addAnyway = new() { Content = "Add Anyway", Visibility = Visibility.Collapsed };
    private bool busy;
    private readonly StackPanel saved = new() { Spacing = 2 };
    private List<SavedServer> history = [];

    /// The volume that was mapped, or null when the sheet was cancelled.
    public VolumeInfo? Added { get; private set; }

    private static Brush Themed(string key) => Palette.Brush(key);

    private static TextBox Field(string id, string placeholder)
    {
        var box = new TextBox { PlaceholderText = placeholder, IsSpellCheckEnabled = false };
        AutomationProperties.SetAutomationId(box, id);
        return box;
    }

    private static FrameworkElement Labeled(string label, FrameworkElement field) => new StackPanel
    {
        Spacing = 3,
        Children = { new TextBlock { Text = label, FontSize = 11, Foreground = Themed("Dim") }, field },
    };

    /// Two fields side by side, so the sheet stays short enough to show its result line without scrolling.
    private static Grid Pair(FrameworkElement left, FrameworkElement right)
    {
        var grid = new Grid { ColumnSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.Children.Add(left);
        Grid.SetColumn(right, 1);
        grid.Children.Add(right);
        return grid;
    }

    public ConnectSheet(CoreClient core, XamlRoot root, ElementTheme theme)
    {
        this.core = core;
        AutomationProperties.SetAutomationId(password, "PasswordBox");
        AutomationProperties.SetAutomationId(result, "ConnectResult");
        AutomationProperties.SetAutomationId(hint, "ConnectHint");
        hint.Foreground = Themed("Dim");
        address.TextChanged += (_, _) => Describe();
        test.Click += (_, _) => _ = Run(add: false, force: false);
        connect.Click += (_, _) => _ = Run(add: true, force: false);
        addAnyway.Click += (_, _) => _ = Run(add: true, force: true);
        Describe();
        dialog = new ContentDialog
        {
            XamlRoot = root,
            RequestedTheme = theme,
            // The stock sheet is narrower than its content and would cut off the right edge.
            Resources = { ["ContentDialogMaxWidth"] = 600.0 },
            Title = "Connect to Server",
            CloseButtonText = "Cancel",
            Content = new StackPanel
            {
                Spacing = 8,
                Width = 520,
                Children =
                {
                    new ScrollViewer { Content = saved, MaxHeight = 132, VerticalScrollBarVisibility = ScrollBarVisibility.Auto },
                    Labeled("Address", address), hint, Pair(Labeled("User", user), Labeled("Password", password)), Labeled("Key file", keyFile), Labeled("Name", name),
                    new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 4, 0, 0), Children = { connect, test, addAnyway } },
                    result,
                },
            },
        };
        // Enter in a field connects, as the default button of a sheet would.
        foreach (UIElement field in new UIElement[] { address, user, password, keyFile, name })
        {
            field.KeyDown += (_, e) =>
            {
                if (e.Key != Windows.System.VirtualKey.Enter) return;
                e.Handled = true;
                _ = Run(add: true, force: false);
            };
        }
    }

    /// Draws the servers offered again: favourites first, then the ones used last. A click fills the fields.
    private void ShowSaved()
    {
        saved.Children.Clear();
        void Group(string title, IEnumerable<SavedServer> entries)
        {
            var list = entries.ToList();
            if (list.Count == 0) return;
            saved.Children.Add(new TextBlock { Text = title, FontSize = 11, Foreground = Themed("Dim"), Margin = new Thickness(0, 2, 0, 0) });
            foreach (var entry in list)
            {
                var pick = new Button
                {
                    Content = new TextBlock { Text = entry.Shown, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis },
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Left,
                    Padding = new Thickness(8, 3, 8, 3),
                    IsTabStop = false,
                };
                AutomationProperties.SetAutomationId(pick, "SavedServer");
                pick.Click += (_, _) =>
                {
                    address.Text = entry.Url;
                    user.Text = "";
                    keyFile.Text = entry.KeyPath ?? "";
                    name.Text = entry.Name ?? "";
                    password.Focus(FocusState.Programmatic);
                };
                var star = new Button { Content = entry.Favorite ? "\u2605" : "\u2606", Padding = new Thickness(7, 2, 7, 3), IsTabStop = false };
                AutomationProperties.SetName(star, entry.Favorite ? "Remove from favourites" : "Add to favourites");
                star.Click += (_, _) => Change(ServerHistory.ToggleFavorite(history, entry.Url));
                var forget = new Button { Content = "\u2715", FontSize = 10, Padding = new Thickness(7, 4, 7, 4), IsTabStop = false };
                AutomationProperties.SetName(forget, "Forget this server");
                forget.Click += (_, _) => Change(ServerHistory.Forget(history, entry.Url));
                var row = new Grid { ColumnSpacing = 4 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.Children.Add(pick);
                Grid.SetColumn(star, 1);
                row.Children.Add(star);
                Grid.SetColumn(forget, 2);
                row.Children.Add(forget);
                saved.Children.Add(row);
            }
        }
        Group("Favourites", ServerHistory.Favorites(history));
        Group("Used last", ServerHistory.Recents(history));
    }

    private void Change(List<SavedServer> changed)
    {
        history = changed;
        _ = ServerHistory.Save(history);
        ShowSaved();
    }

    public async Task<VolumeInfo?> Show()
    {
        history = await ServerHistory.Load();
        ShowSaved();
        await dialog.ShowAsync();
        return Added;
    }

    private Uri? Parsed => Uri.TryCreate(address.Text.Trim(), UriKind.Absolute, out var uri) && uri.Host.Length > 0 ? uri : null;

    /// Says what the address means before anything is sent, above all when the password would travel in the clear.
    private void Describe()
    {
        var uri = Parsed;
        hint.Foreground = Themed("Dim");
        switch (uri?.Scheme.ToLowerInvariant())
        {
            case null:
                hint.Text = "https://server/path for WebDAV, sftp://server/path for SFTP, ftps://server/path for FTP. Paste the address your server gives you.";
                break;
            case "https" or "webdav" or "davs":
                hint.Text = "WebDAV over HTTPS. The server's certificate must be one Windows trusts.";
                break;
            case "sftp" or "ssh" or "scp":
                hint.Text = "SFTP over SSH. Sign in with the password, or name a key file (the password is then the key's passphrase).";
                break;
            case "http" or "dav":
                hint.Text = "WebDAV over plain HTTP: the password and all files travel unencrypted. Only for a network you trust.";
                hint.Foreground = Themed("Mark");
                break;
            case "ftps" or "ftpes":
                hint.Text = "FTP over TLS. Port 990 means TLS from the first byte, any other port switches to TLS after connecting.";
                break;
            case "ftp":
                hint.Text = "Plain FTP: the password and all files travel unencrypted. Only for a network you trust; use ftps:// where the server offers it.";
                hint.Foreground = Themed("Mark");
                break;
            case "smb" or "cifs":
                hint.Text = "Windows file sharing under a user of its own: smb://server or smb://server/share. Windows keeps one sign-in per server; with no user the server sees your Windows account. A share Windows already reaches needs no volume: type \\\\server in a pane's path line.";
                break;
            case "nfs":
                hint.Text = "NFS version 3: nfs://server/export. There is no password; the server decides by this PC's address. User, where the server expects one, is its numbers uid:gid (1026:100). Files travel unencrypted.";
                break;
            default:
                hint.Text = $"\"{uri.Scheme}\" is not available in the Windows version yet; the volume would stay offline.";
                hint.Foreground = Themed("Mark");
                break;
        }
    }

    /// The address with the user from its own field, unless the address already names one.
    private string? Url()
    {
        var uri = Parsed;
        if (uri is null) return null;
        var who = user.Text.Trim();
        if (who.Length == 0 || uri.UserInfo.Length > 0) return uri.AbsoluteUri;
        return new UriBuilder(uri) { UserName = Uri.EscapeDataString(who) }.Uri.AbsoluteUri;
    }

    private async Task Run(bool add, bool force)
    {
        if (busy) return;
        var url = Url();
        if (url is null)
        {
            Say("Enter an address like https://server/path", bad: true);
            return;
        }
        var secret = password.Password.Length > 0 ? password.Password : null;
        var label = name.Text.Trim();
        // For SFTP the core signs in with a key file unless told that the secret is a password.
        var key = keyFile.Text.Trim().Trim('"');
        object Request() => new { url, secret, name = label.Length > 0 ? label : null, keyPath = key.Length > 0 ? key : null, passwordAuth = key.Length == 0 && secret is not null ? true : (bool?)null };

        // The buttons stay enabled while a try runs (`busy` ignores a second press): disabling the one that has the
        // keyboard would move the focus to Cancel, and the next Enter would close the sheet.
        busy = true;
        Say("Trying " + new Uri(url).Host + " …", bad: false);
        try
        {
            if (!force)
            {
                var tried = VolumeInfo.From(await core.CallAsync("volumes.test", Request()));
                if (!tried.IsOnline)
                {
                    Say(Reason(tried), bad: true);
                    // The keyboard goes to what most likely needs correcting.
                    if (tried.State == "needsAuth") password.Focus(FocusState.Programmatic); else address.Focus(FocusState.Programmatic);
                    // A server that is switched off right now may still be mapped; a rejected sign-in is first put right.
                    addAnyway.Visibility = add && tried.State == "offline" ? Visibility.Visible : Visibility.Collapsed;
                    return;
                }
                if (!add)
                {
                    Say("Connected. The server answers and accepts the sign-in.", bad: false);
                    return;
                }
            }
            Added = VolumeInfo.From(await core.CallAsync("volumes.add", Request()));
            await ServerHistory.Save(ServerHistory.Note(history, url, label.Length > 0 ? label : null, key.Length > 0 ? key : null));
            dialog.Hide();
        }
        catch (RpcException error)
        {
            Say(error.Message, bad: true);
        }
        finally
        {
            busy = false;
        }
    }

    private static string Reason(VolumeInfo volume) => volume.State switch
    {
        "needsAuth" => volume.Detail ?? "Sign-in was rejected",
        // "Volume is offline" is what the core says about a mapped volume; here nothing is mapped yet.
        _ => volume.Detail is null or "Volume is offline" ? "The server cannot be reached" : volume.Detail,
    };

    private void Say(string text, bool bad)
    {
        result.Text = text;
        result.Foreground = Themed(bad ? "Mark" : "Ok");
    }
}
