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
    private readonly TextBox name = Field("NameBox", "shown in the navigation; empty = the server's name");
    private readonly TextBlock hint = new() { FontSize = 11, TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock result = new() { FontSize = 12, TextWrapping = TextWrapping.Wrap };
    private readonly Button test = new() { Content = "Test Connection" };
    private readonly Button connect = new() { Content = "Connect", Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
    private readonly Button addAnyway = new() { Content = "Add Anyway", Visibility = Visibility.Collapsed };
    private bool busy;

    /// The volume that was mapped, or null when the sheet was cancelled.
    public VolumeInfo? Added { get; private set; }

    private static Brush Themed(string key) => (Brush)Application.Current.Resources[key];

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
            Title = "Connect to Server",
            CloseButtonText = "Cancel",
            Content = new StackPanel
            {
                Spacing = 10,
                Width = 440,
                Children =
                {
                    Labeled("Address", address), hint, Labeled("User", user), Labeled("Password", password), Labeled("Name", name),
                    new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 4, 0, 0), Children = { connect, test, addAnyway } },
                    result,
                },
            },
        };
        // Enter in a field connects, as the default button of a sheet would.
        foreach (UIElement field in new UIElement[] { address, user, password, name })
        {
            field.KeyDown += (_, e) =>
            {
                if (e.Key != Windows.System.VirtualKey.Enter) return;
                e.Handled = true;
                _ = Run(add: true, force: false);
            };
        }
    }

    public async Task<VolumeInfo?> Show()
    {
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
                hint.Text = "https://server/path for WebDAV. Paste the address your server gives you.";
                break;
            case "https" or "webdav" or "davs":
                hint.Text = "WebDAV over HTTPS. The server's certificate must be one Windows trusts.";
                break;
            case "http" or "dav":
                hint.Text = "WebDAV over plain HTTP: the password and all files travel unencrypted. Only for a network you trust.";
                hint.Foreground = Themed("Mark");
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
        object Request() => new { url, secret, name = label.Length > 0 ? label : null };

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
