using Dualis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace Dualis;

public sealed partial class MainWindow : Window
{
    private CoreClient? core;
    private PaneView active;

    public MainWindow()
    {
        InitializeComponent();
        active = LeftPane;
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBarArea);
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1400, 820));
        Closed += (_, _) => core?.Dispose();
        Activated += (_, e) =>
        {
            if (e.WindowActivationState != WindowActivationState.Deactivated) active.FocusCursor();
        };
        foreach (var pane in Panes)
        {
            pane.Entered += Activate;
            pane.Navigated += _ => SaveSession();
        }
        Activate(LeftPane);
        Root.Loaded += (_, _) => _ = Start();
    }

    private PaneView[] Panes => [LeftPane, RightPane];
    private PaneView Other => active == LeftPane ? RightPane : LeftPane;

    private void Activate(PaneView pane)
    {
        active = pane;
        foreach (var p in Panes) p.IsActive = p == pane;
    }

    private async Task Start()
    {
        var corePath = CoreClient.FindCore();
        if (corePath is null)
        {
            LeftPane.ShowMessage("dualisd.exe was not found. Build the core (apps/windows/scripts/build.ps1) or set DUALIS_CORE.");
            return;
        }
        try
        {
            core = new CoreClient(corePath);
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            LeftPane.ShowMessage("The core could not be started: " + error.Message);
            return;
        }
        core.Exited += () => DispatcherQueue.TryEnqueue(() =>
        {
            foreach (var pane in Panes) pane.ShowMessage("The core has stopped.");
        });
        foreach (var pane in Panes) pane.Attach(core);

        var session = await Session.Load();
        var home = CorePath.FromNative(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        var forced = Environment.GetEnvironmentVariable("DUALIS_START");
        var left = forced is not null ? CorePath.FromNative(forced) : session?.Left ?? home;
        var right = session?.Right ?? home;
        if (session?.ActiveRight == true && forced is null) Activate(RightPane);
        restoring = true;
        await Task.WhenAll(Open(LeftPane, left, home), Open(RightPane, right, home));
        restoring = false;
        active.FocusCursor();
    }

    private bool restoring;

    /// A remembered folder may be gone; the pane then opens the user's folder instead of staying empty.
    private static async Task Open(PaneView pane, string path, string fallback)
    {
        await pane.Navigate(path, null, takeFocus: false);
        if (pane.Path != path && path != fallback) await pane.Navigate(fallback, null, takeFocus: false);
    }

    private void SaveSession()
    {
        if (restoring) return;
        Session.Save(new Session(LeftPane.Path, RightPane.Path, active == RightPane));
    }

    private void Root_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        // Tab changes the pane; it must not wander through the controls of the window.
        if (e.Key != VirtualKey.Tab || FocusManager.GetFocusedElement(Root.XamlRoot) is Microsoft.UI.Xaml.Controls.TextBox) return;
        Activate(Other);
        active.FocusCursor();
        SaveSession();
        e.Handled = true;
    }
}
