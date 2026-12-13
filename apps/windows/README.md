# Dualis for Windows

The Windows front end: C# and WinUI 3 (Windows App SDK). It contains no file-system or network code. It starts the
shared Swift core as a child process (`dualisd.exe`) and speaks JSON-RPC with it over the child's standard input and
output; the methods are the table in [docs/HEADLESS.md](../../docs/HEADLESS.md).

Read [docs/context/WINDOWS.md](../../docs/context/WINDOWS.md) first.

## Needs
- Swift 6.4 for Windows and Visual Studio with the C++ workload (for the core).
- .NET SDK 11. The Windows App SDK comes as a NuGet package on the first build.

## Build and run
```powershell
.\apps\windows\scripts\build.ps1 -Run
```
The app looks for the core in this order: `DUALIS_CORE`, `dualisd.exe` next to `Dualis.exe`, the newest
`core\.build\...\dualisd.exe` of this repository. `DUALIS_START` sets the folder the left pane opens. `DUALIS_HOME` points the core at another support folder (a scratch profile for tests).

## A package for another PC
```powershell
.\apps\windows\scripts\make-dist.ps1
```
makes `build\Dualis-<version>-win-x64.zip`: the app, the core and their runtimes, with `Install.ps1` and `Uninstall.ps1`
for one user. Nothing has to be installed on the other PC. The programs are not signed.

## Checking a build without the mouse
`scripts\inspect-window.ps1` reads the running window through UI Automation (path line, status line, rows), can type
keys into it, and saves a picture: `.\apps\windows\scripts\inspect-window.ps1 -Keys "DOWN DOWN ENTER text:abc" -Picture out.png`.
Keys are only sent while Dualis is the window in front.

## Layout
- `Dualis/Core/CoreClient.cs`: starts the core, JSON-RPC client. `Core/CorePath.cs`: the core's path form (`/C:/Users/x`) and the Windows form shown to the user.
- `Dualis/MainWindow.xaml(.cs)`: the window with its two panes. `Dualis/PaneView.xaml(.cs)`: one pane. `Dualis/FileRow.cs`: one line of a pane. `Dualis/Session.cs`: what is remembered between starts. `Dualis/JobRow.cs`: one line of the transfers strip. `Dualis/PaneTab.cs`, `Dualis/WrapPanel.cs`: a tab and the wrapping tab bar. `Dualis/NavigationView.xaml(.cs)`: the navigation beside a pane. `Dualis/ConnectSheet.cs`: the Connect to Server sheet. `Dualis/ViewerWindow.cs`: the F3 viewer. `Dualis/Tools.cs`, `Dualis/FindWindow.cs`, `Dualis/SyncWindow.cs`: the tools. `Dualis/AppSettings.cs`: the settings and `Palette`, the colours for the theme in use. `Dualis/FileClipboard.cs`: cut, copy and paste of files. `Dualis/GlobalHotkey.cs`: the system-wide key. `Dualis/FileIcons.cs`: the program icon of a kind of file. `Dualis/Favorites.cs`: the user's own favourite folders.
- `Dualis/App.xaml`: the palette of `design/canvas/Main.dc.html`, dark and light.

## State
Two panes with tabs on local folders, keyboard navigation, marking, new folder, and copy / move / delete as background jobs with a transfers strip. See `docs/context/STATUS.md` for what works and what was checked.
