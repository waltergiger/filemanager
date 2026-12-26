# Session log

## 2026-12-08 — Design and architecture kickoff
- Researched the Total Commander feature set from ghisler.com (feature list, plugins, what's new).
- Built the visual design canvas; applied owner feedback: configurable hotkey, font and size, light and dark mode, background operations, terminal in selected folder, permanently pinned tabs.
- Wrote the proposed solution architecture and decisions D1–D6.
- Design was fit-checked from source only, not rendered.

## 2026-12-08 — M0 implementation
- Owner confirmed Swift/AppKit and the native + rclone hybrid (D2, D4).
- Added the SwiftPM package: `DualisKit`, `VFSCore`, `ProviderLocal`, `PaneCore`, `ServiceAPI`, `DualisApp`.
- Local provider uses `getattrlistbulk`; note that `ATTR_CMN_ACCESSMASK` carries file-type bits and must be masked with `0o7777`.
- AppKit gotcha: a `CGColor` taken from a dynamic `NSColor` is a snapshot; resolve it inside `performAsCurrentDrawingAppearance` or in `updateLayer`.
- Gitea remote added and pushed.

## 2026-12-08 — M1 implementation
- Provider protocol gained mkdir, remove, trash, rename, positional read/write and an optional native copy fast path.
- Read/write are positional and stateless on purpose: back-pressure comes for free and SFTP/HTTP resume maps onto it directly.
- New `Operations` target with the `OperationEngine` actor; the UI reaches it only through `ServiceAPI`.
- Local copies use `copyfile` with `COPYFILE_CLONE` (instant on APFS, keeps metadata); cross-volume copies use the chunked path.
- Linked folders are copied and deleted as links, never descended into.

## 2026-12-08 — M2, part 1: permanent volumes and SFTP
- New targets `Volumes` (registry, state machine, Keychain store, listing cache) and `ProviderSFTP` (Citadel on swift-nio-ssh).
- `Deadline.run` races work against a timer and never awaits the loser; this is what keeps a hung server from holding a caller.
- Bug found by the integration test: `Data` slices keep their parent's indices; chunking must start at `startIndex`.
- SFTP servers return short reads; the provider loops until the requested length or end of file.
- `stat` follows links, so link detection compares `realpath(parent)/name` with `realpath(path)`; recursive copy/delete never descend through a link.
- Test server recipe: user-level `sshd -D -f <config>` on 127.0.0.1:2222 with `UsePAM no`, key auth only, `Subsystem sftp internal-sftp`.
- AppKit: text labels need a low horizontal compression resistance or a long path widens the window.

## 2026-12-08 — M2, part 2: SMB
- New target `ProviderSMB` on AMSMB2 (libsmb2). Paths are `/share/folder/file`; the root lists shares; one session per share, opened lazily.
- AMSMB2 is a dynamic library (libsmb2 is LGPL): `make-app.sh` now copies it to `Contents/Frameworks`, adds the rpath and re-signs ad hoc. Without the re-sign Apple silicon refuses to launch the app.
- libsmb2 reports a rejected logon as `ECONNREFUSED`, the same code as a closed port; the provider tells them apart by the status text.
- Server-side copy (`FSCTL_SRV_COPYCHUNK` via `copyItem`) is refused by Samba and leaves the session unusable, so it was removed; same-share copies use the streamed path.
- Removing a non-empty folder "succeeds" silently over SMB (delete-on-close); the provider checks for emptiness first and returns `ENOTEMPTY`.
- `write(data:toPath:)` refuses an existing file; offset 0 therefore removes the target first.
- Connect sheet: a pasted URL's port was overwritten by the protocol's default; fixed. SMB shows "Share" and a "Require encryption" toggle instead of the SSH key fields.
- New `ServiceAPITests` target: volume → probe → copy up → list → copy back → delete, through the same door the UI uses.
- Test server recipe: `docker run -d -p 127.0.0.1:4450:445 -e NAME=test -e USER=dualis -e PASS=<random> dockurr/samba`.

## 2026-12-08 — M3: WebDAV, FTP/FTPS, rclone bridge, archives
- Provider protocol gained `finishWrite(path, commit:)`: upload-only protocols (WebDAV PUT, rclone multipart) spool chunks to a 0600 temp file and send on commit. The engine calls it after the last chunk and with `commit: false` on failure.
- `ConnectableProvider.signInAllowance` + `Reachability.tcp`: servers delay the answer to a wrong password by seconds; treating that as "unreachable" made the retry timer repeat the bad sign-in (lock-out risk). FTP now checks the port within 3 s and gives the login 8 s more.
- New targets: `ProviderWebDAV` (URLSession), `CCurlShim` + `ProviderFTP` (system libcurl; its setter is variadic, hence the C shim), `ProviderRclone`, `CArchiveShim` + `ProviderArchive` (system libarchive; the SDK ships the library but no headers, so the few prototypes are declared in the shim).
- Found by tests: Swift treats CR+LF as one `Character`, so the FTP command-injection guard must look at unicode scalars. vsftpd demands TLS session reuse on the data channel, which the system curl only manages up to TLS 1.2. After a ranged download over TLS the control connection can get out of step (curl 13/14): reconnect and retry once. rclone's WebDAV server answers MKCOL on an existing folder with success, so `mkdir` checks first. Go's multipart parser wants backslash-escaped quotes in file names.
- Archive volumes are addressed as `archive:<local file>`; entry names with `..` are ignored and extraction never uses a name from the archive as an output path.
- Connect sheet has six protocols; the canvas `Connect` board is now behind the app (no rclone tab there).
- Test servers, all bound to 127.0.0.1: `rclone/rclone serve webdav` (plain and with a self-signed certificate), `delfer/alpine-ftp-server` (vsftpd, plain and TLS), `rclone/rclone serve ftp` (MLSD), `rclone/rclone rcd --rc-serve`.

## 2026-12-08 — M4: find files, multi-rename, sync, compare, checksums
- New `Tools` module (depends on `VFSCore` only): `FileSearch`, `MultiRename`, `SyncPlanner`, `Checksum`, `ContentCompare`. Pure planning plus provider reads, so it runs on any volume and is unit-tested without UI.
- `ServiceAPI` exposes it: `findFiles`, `renameItems` (two-phase, safe for swaps), `scanSync` / `applySync` (turns the plan into ordinary engine jobs), `checksum`, `firstDifference`.
- Provider contract gained `setModified`; the engine applies the source time after a copy (best effort). Without it a sync would report every copied file as different on the next scan.
- UI: Tools menu and four SwiftUI sheets in `Tools+UI.swift`; panes expose `targetEntries` and `siblingNames`.
- 64 tests pass without servers; server-backed suites were not re-run. Checked in the app on a scratch folder (see STATUS).
- Decisions D24–D26.

## 2026-12-08 — M5: JSON-RPC socket, CLI, plugin host
- New `RPC` module: `JSONValue`, bidirectional `RPCPeer` (newline-delimited JSON-RPC 2.0, cancel, notifications, message size cap), owner-only `UnixSocketServer` with peer-UID check, error mapping to and from `VFSError`.
- `ServiceAPI`: `ServiceDispatcher` (the method table) and `ServiceSocket`. The app starts the socket at launch.
- New `dualisctl` executable: talks to the socket, or runs the core in-process when nothing answers; `serve` is the headless host.
- New `ProviderPlugin` module: `PluginRegistry` (discovery and safety checks), `PluginProvider` (host side, child process over stdio), `PluginServer` (Swift SDK). Sample: `dualis-plugin-memory`. `VolumeRecord.Proto` gained `.plugin`.
- `make-app.sh` bundles the CLI and the sample plugin.
- 80 tests pass without servers (RPC 6, plugin 4, headless end to end 4 new). Checked headless and against the running app (see STATUS).
- Decisions D27–D30. Docs: `docs/HEADLESS.md`.

## 2026-12-08 — Socket switch and app icon
- Settings › Automation: "Let the command line tool and other apps control Dualis" (`controlSocket`, default on). Off closes the socket and hangs up on connected clients immediately; `ServiceSocket` now tracks its clients for that.
- App icon: original mark in the spirit of the classic commanders (two panes, copy arrow, blue and amber), not derived from Total Commander's artwork. Generated by script so it can be changed in code.
- 81 tests pass. Decision D31.

## 2026-12-08 — NFS and sidebar tree
- New `Vendor/CNFS` local package: libnfs 8.1.0 sources (LGPL, commit in `UPSTREAM`), a hand-written `config.h` for macOS and a flat C shim (`dualis_nfs_*`) so Swift never touches libnfs structs. Built as `libCNFS.dylib`; `make-app.sh` copies and signs it.
- New `ProviderNFS`: one context on a serial queue, TCP preflight, errno → `VFSError`, dead handle dropped on offline/timeout. Port 2049 goes through the portmapper (v3); any other port is used directly.
- `VolumeRecord`: `.nfs`, `nfsVersion`, URL form `nfs://[uid:gid@]host[:port]/export`. Dispatcher param `nfsVersion`, CLI `--nfs-version`. Connect sheet: NFS layout with a caution text and no password row.
- Test server notes: Debian has no unfs3, so nfs-ganesha; it needs `--privileged`, `allow_set_io_flusher_fail`, an `/etc/mtab` link and a real Docker volume (VFS FSAL fails on overlayfs; MEM FSAL returns filler bytes). `CLOCK_MONOTONIC_COARSE` does not exist on macOS, hence `HAVE_CLOCK_GETTIME` stays undefined.
- Sidebar rewritten as `SidebarView` (tree, see D34); `MainWindowController` only wires callbacks. `SidebarState` lives in `PaneCore`.
- 84 tests pass without servers; NFS suite passes with the server. Decisions D32–D34 (D22 superseded).

## 2026-12-08 — Sidebar keyboard navigation and context menu
- `PaneCore/TreeNavigation.swift`: outline cursor rules and type-ahead as pure functions over `TreeRow` (6 tests); the view only maps key codes and applies the result.
- `SidebarView`: is a first responder with a cursor that survives redraws (row key + nearest index); one shared `NSMenu` filled in `menuNeedsUpdate` for the row under the mouse or, from the keyboard, the cursor row; rows are full width (`RowView` draws the cursor bar).
- `onOpen` now carries a target (active pane, other pane, new tab); ⌘-click on a row opens in the other pane. Go › Sidebar (⌥⌘S).
- 90 tests pass. Decision D35.

## 2026-12-08 — Drag and drop
- `PaneCore/DropRules.swift`: refusals (onto itself, into itself, already there) and copy-unless-⌘ as pure functions (4 tests).
- `DragPayload` (app): private pasteboard type with volume + path, plus a file URL for local items; Finder's file-reference URLs are resolved off the main thread.
- Panes: `NSTableView` drag source (marked rows travel together) and drop target (pane folder or a folder row). Sidebar: `RowButton` tracks the mouse itself so a folder row can be clicked or dragged; `SidebarView` is the drop target with a ring on the row and spring-loaded branches.
- `confirmTransfer` is now the single entry for F5/F6 and drops; `paneDropped` checks rules, offline volumes and archives first.
- Note: in the file table a vertical first movement moves the cursor before the drag starts, so the dragged row is the one under the mouse at that moment (AppKit behaviour).
- Automation: background `app_drag` does not start a drag session; the check needed full-screen control.
- 94 tests pass. Decision D36.

## 2026-12-08 — Version 0.6.0
- `VERSION` file read by `make-app.sh`; build number = commit count. Tagged `v0.6.0` (first tag; 0.1.0 was never bumped before).

## 2026-12-08 — Sidebar file operations and About window
- `PaneCore/FileNames.swift`: one name check and clash test for new folder and rename (3 tests).
- `Operations+UI`: `promptNewFolder`, `promptRename`, `confirmDelete` and `transfer` are shared by panes, drops and the sidebar menu; new names are checked against the folder's listing before anything is renamed or created.
- `SidebarView`: `onFile` actions in the menu; `renamed(_:to:)` carries the expanded state over.
- `AboutWindow.swift` (SwiftUI) and Dualis › About Dualis; `make-app.sh` writes `DualisCommit`, `DualisBuildDate`, `DualisAuthor`.
- 97 tests pass. Decision D37 (replaces the "no file operations" half of D35).

## 2026-12-08 — Version 0.7.0
- Tagged `v0.7.0`: sidebar file operations and the About window since 0.6.0.

## 2026-12-08 — Sidebar file-operation keys, theme switch, architecture whiteboard
- `SidebarView`: one `availability(action, row)` decides for both the menu and the keys; F-keys act on the cursor row; menu items carry key badges; a renamed row keeps the cursor once its parent is read again.
- `ThemeToggleView` at the foot of the sidebar (same `theme` setting as Settings).
- Architecture drawn on a Claude whiteboard (link in `docs/ARCHITECTURE.md`).
- Automation note: background key delivery covers arrows, Return, Esc etc. but no function keys; those needed full-screen control.
- 97 tests pass.

## 2026-12-08 — Version 0.8.0
- Tagged `v0.8.0`: sidebar file-operation keys and the theme switch since 0.7.0.

## 2026-12-09 — Pane context menu, file clipboard, rename in place
- `PaneViewController`: right-click menu built per click (`ActionItem` carries its closure); targets pinned for the length of a command so marks elsewhere are not touched.
- Cut/copy/paste of files (new Edit menu, ⌘X/⌘C/⌘V); cut is remembered by pasteboard change count (`PaneCore.Clipboard`), paste goes through `transfer` and the usual sheet.
- Rename in place: `SlowClick` rule in `PaneCore`, editor placed on the pane view (not inside the table, which hides it from accessibility), F2 / ⇧F6 as keys.
- Checked in the running app on scratch folders: slow second click → editor with stem selected → renamed; menu on a file and on the empty area; Cut → faded row → Paste → Move sheet → file moved. Not checked: ⌘X/⌘C/⌘V as keys, Share, paste from/to Finder, marked rows through the menu, remote volumes.
- A system prompt (SecurityAgent) appeared after relaunching the rebuilt app; most likely the Keychain asking again because the ad-hoc signature changed. Left for the owner to answer.
- 102 tests pass. Decisions D38, D39.

## 2026-12-09 — Disk image for other Macs
- `scripts/make-dmg.sh`: rebuilds the app, checks its signature, packs app + Applications link + first-start note into a compressed image, verifies it, prints the SHA-256.
- Found while checking the image: the binaries load `libswiftCompatibilitySpan.dylib`, which macOS 14/15 only have inside Xcode. `make-app.sh` now copies it into the bundle; the sample plugin got the matching search path.
- Checked: image mounts, bundle signature verifies from the image, bundled `dualisctl` runs from it. Not checked: a second Mac, macOS 14/15, the Gatekeeper path.
- Decision D40.

## 2026-12-09 — Two navigations, tab drag and drop, clickable path, row height, open from servers
- `MainWindowController`: two `SidebarView`s, one per pane, grouped with their pane under a shared bar; `SidebarView` got a state file name and a `here` marker.
- `TabBarView`: tabs are drag sources and the bar a drop target; rules in `PaneCore.TabMove`.
- `PathBarView` replaces the path label; parts come from `PaneCore.PathCrumbs`.
- `AppSettings.rowScale` with View menu commands; table columns autosaved per pane.
- Opening a non-local file: copy job into `~/Library/Caches/dev.dualis.app/Open/<uuid>/` (0700), file set to 0400, opened with NSWorkspace; the folder is emptied at launch.
- Checked in the running app on scratch folders: layout with both navigations and the lit bar; click on a path part; dragging a tab to the other pane; opening a file from inside a zip (copy 0400, TextEdit started); Taller Rows. Not checked: reordering tabs within one bar, the last-tab copy, a real server (SMB/SFTP) for opening, the read-only note after the last fix, the `here` marker, column widths surviving a restart.
- "Rows should be resizable" was read as row height (plus remembered column widths); confirmed by the owner.
- 109 tests pass. Decisions D41, D42.

## 2026-12-09 — Version 0.9.0
- Tagged `v0.9.0`. Since 0.8.0: pane context menu, file clipboard, rename in place; DMG script and bundled Swift compatibility library; a navigation per pane, tab drag and drop, clickable path, row height, opening files from servers and archives.

## 2026-12-10 — Draggable dividers, saved servers, framed tabs, column choice, volume names
- `SplitHandle` (Theme.swift) for the three dividers; limits in `PaneCore.SplitRules`; widths in UserDefaults.
- `Volumes.ServerHistory` (pure, tested) + `ServerHistoryStore` actor in the app; the connect sheet lists favourites and the last five.
- `TabItemView` replaces the plain tab button: frame, hover, close button; drag behaviour unchanged.
- Columns: header menu and View › Columns; hidden set per pane in UserDefaults. Column fitting no longer runs while a pane has no width.
- `VolumeManager.rename`, `DualisService.renameVolume`, RPC `volumes.rename`; `VolumeRecord.hasCustomName`; star in the navigation.
- Checked in the running app with scratch folders and made-up servers: dragging a navigation divider and the gutter, both surviving a restart; hiding a column from View › Columns; the saved-server list, its star, and a click filling the fields; framed tabs. Not checked: the ✕ on hover and closing with it, the header right-click menu, renaming a volume and the star in the navigation (would have changed the owner's real volumes), an actual connect from a saved server.
- Found on the way: the saved-server row and its star were one accessibility element, so pressing the row toggled the star; they are separate buttons now.
- 116 tests pass. Decisions D43, D44.

## 2026-12-10 — Tabs wrap onto further lines
- The tab bar used a stack view tied to the bar's edges, so many tabs widened the pane and pushed the other one aside. Tabs are now placed by hand in rows (`PaneCore.TabFlow`, 5 tests); the bar's height follows the number of rows. The drop marker follows the row under the pointer.
- Checked in the app with scratch folders: five tabs in the left pane wrap onto a second line, the right pane stays where it is. Not checked: dragging a tab onto a second line, more than two lines, the right pane.
- Planned next (owner agreed): Windows version, way A (Swift core + WinUI front end over JSON-RPC); repo split into core/ and apps/ still to be confirmed.
- 121 tests pass.

## 2026-12-10 — Repo split for a Windows version
- `core/` (package DualisCore), `apps/macos/` (package Dualis, depends on `../../core`), `apps/windows/` (placeholder). Scripts moved to `apps/macos/scripts/`; output stays in `build/` at the root.
- `make-app.sh` builds the app from `apps/macos` and `dualisctl` + sample plugin from `core` (two build folders).
- Brief for the Windows session: `docs/context/WINDOWS.md`. Decisions D45, D46.
- On the Mac after the split: core builds, 121 tests pass, `make-app.sh` produces a signed bundle, bundled `dualisctl` runs. The rebuilt app starts and creates its socket; a `dualisctl volumes` call against it did not return within two minutes and was stopped, cause not looked into. Not done: `make-dmg.sh`, anything on Windows.

## 2026-12-11 — Windows feasibility spike (Windows session)
- Way A confirmed: the core builds on Windows (Swift 6.4.3) with local provider, jobs, tools, volumes, RPC, plugin host, rclone and `dualisctl`; SFTP, SMB, FTP, Archive, NFS and WebDAV are left out there by the manifest. Details, test numbers and effort guesses are in `WINDOWS.md`.
- `dualisctl` on real folders: list, stat, copy, move, checksum, compare, Recycle Bin, a 351-character path. `serve --stdio` answered a second process over pipes.
- Tests on Windows: 103 run, 76 pass, 7 skipped, 20 fail (socket stub 10, plugins refused 4, symbolic links need Developer Mode 4, archive provider 1, Unix paths in a test 1).
- Gotchas: Visual Studio 2026's C++ library refuses Clang 21, build with `-Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH`; `wincred.h` is not in Swift's WinSDK module (header-only target `CWinCred`); `_IOLBF` is invalid for `setvbuf` on Windows; a Windows build rewrites `Package.resolved`, which must not be committed; FindFirstFile below a file says "path not found", not "not a directory".
- The antivirus (Avira) removed `git.exe` and the Swift compiler programs mid-session; the owner restored them.
- Proposed D47 (stdio transport) and D48 (Windows path shape).
- **Pending: the Mac has not built or tested these `core/` changes.** Run `cd core && swift test` and `./apps/macos/scripts/make-app.sh` there.

## 2026-12-11 — Windows step 2, part 1: core host and first pane (Windows session)
- Owner accepted D47 (stdio transport) and D48 (path form).
- `core/`: `ServiceAPI/StdioHost.swift` (shared by `dualisctl serve --stdio`) and the new executable `dualisd` (`Sources/DualisDaemon`).
- `apps/windows/Dualis`: WinUI 3, unpackaged, Windows App SDK 2.7.2 on .NET 11; builds with plain `dotnet build -p:Platform=x64`, no Visual Studio project needed. `CoreClient` starts `dualisd` and matches answers to calls by id; listing is parsed and sorted off the UI thread; a generation counter drops listings that arrive late.
- WinUI gotchas: colour overrides for controls must sit in a dictionary merged *after* `XamlControlsResources`, the app's own theme dictionaries lose against it; a ListView that was just filled must lay out and focus the row container, focusing the list leaves the arrow keys dead; `UseSystemFocusVisuals=False` on the row removes the second focus mark.
- Checking without the mouse: `apps/windows/scripts/inspect-window.ps1` reads the window through UI Automation and takes its picture with `PrintWindow`. WinUI ignores posted key messages; real key input is only sent after confirming Dualis is the foreground window.
- Pending: Mac build and tests of the `core/` changes. Next: second pane and keyboard (Tab, F-keys), then jobs.

## 2026-12-11 — Windows step 2, part 2: two panes and keyboard (Windows session)
- `PaneView` (UserControl) holds list, path line and status line; `MainWindow` hosts two of them, tracks the active one and handles Tab before the controls see it.
- Marking (Insert, Space), type-ahead through `CharacterReceived`, F7 through a `ContentDialog`, session file written in the background after every navigation.
- `inspect-window.ps1` now prints both panes, which one has the keyboard, and open dialogs; `text:abc` types letters.
- Tooling gotcha in this session: the shell's `/tmp` is not the `/tmp` Python sees on Windows; a docs update silently missed a commit because of it.
- Next: copy, move and delete as jobs (F5, F6, F8) with the transfers strip. Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows step 2, part 3: copy, move, delete as jobs (Windows session)
- F5 / F6 / F8 / Shift+F8 in `PaneView` raise `OperationRequested`; `MainWindow.Run` asks once (ContentDialog) and submits `jobs.submit` with `{volume: "local", path}` objects, so no name can be misread as a volume prefix.
- One `events.subscribe` call for the life of the core feeds the transfers strip (`JobRow`, updated in place by id).
- The job JSON has no `touched` list, so the front end reloads both panes whenever a job ends. Worth adding to the wire format when volumes arrive.
- `inspect-window.ps1`: `-Press <label>` invokes a button through UI Automation; `raw:+{F8}` sends a chord; job lines are printed.
- Next in the brief's order: tabs, then navigation with volumes. Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows step 2, part 4: tabs (Windows session)
- `PaneTab` (folder, cursor row, pinned) and the tab list live in `PaneView`; one listing is shown at a time and a tab change lists again. `WrapPanel` is a small own panel, since WinUI has none; it gives the wrapping the Mac gets from `PaneCore.TabFlow`.
- Session file now holds tabs per pane (`SavedPane`), saving pinned tabs plus the active one, the rule of `PaneCore` `Session.persistable`.
- Ctrl+Tab is handled in the window before the plain Tab that changes panes.
- `inspect-window.ps1` prints the tab bar per pane: `src*  [dst]` (star = pinned, brackets = active).
- PowerShell gotcha: `... | Select-Object -First n` stops the script upstream, so its later steps (the picture) never run; capture the output in a variable first.
- Next in the brief's order: navigation with volumes. Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows step 2, part 5: navigation and volume-aware panes (Windows session)
- `core/`: `places.list` in the dispatcher (the Mac app calls `localPlaces()` in-process; a front end on RPC needs the method), documented in HEADLESS.md, with `PlacesTests`.
- `NavigationView`: rows are Buttons so UI Automation can press them (`inspect-window.ps1 -Press Documents`); the app runs against a scratch profile with `DUALIS_HOME`, which `dualisd` inherits.
- A location in the front end is now volume id + path (`PaneView.Volume`, `PaneTab.Volume`, `SavedTab.Volume`); all RPC calls pass `{volume, path}`.
- Limits of this step are in STATUS.md: nothing on an online network volume could be run on Windows.
- Next in the brief's order: the connect sheet. It only becomes useful once a network provider builds on Windows; SFTP or WebDAV would be the first candidates. Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows: WebDAV as the first network provider (Windows session)
- Owner chose a network provider before the connect sheet. WebDAV was taken because it needs no extra library on Windows; FTP needs libcurl headers (vcpkg), SFTP needs swift-nio.
- Port: `FoundationXML` for XMLParser; the server-trust case is compiled only with the Security framework (`NSURLAuthenticationMethodServerTrust` is unavailable in swift-corelibs-foundation), so on Windows certificates are judged by the system alone and pinning is not possible; `waitsForConnectivity` is read-only there; a TCP probe in `connect()` on Windows because URLSession reports a closed port as a timeout.
- Test double `core/Tests/Support/dav_test_server.py` (standard library, loopback, Basic sign-in). Run it, set `DUALIS_DAV_TEST=127.0.0.1:<port>:<user>` and `DUALIS_DAV_TEST_PASSWORD`, then `swift test --filter WebDAV`.
- Build gotcha: after a target is added to or removed from the Windows build, `#if canImport(...)` in `ServiceAPI` is not re-evaluated by an incremental build; touch `DualisService.swift` (or clean) or the provider stays "not available".
- Bug found by running the app on an empty volume: an empty ListView took no keyboard focus, so the keys went to the other pane. The list is now a tab stop itself.
- Next: the connect sheet (now testable end to end against the WebDAV test server). Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows step 2, part 6: connect sheet (Windows session)
- `ConnectSheet` builds a ContentDialog in code; its own Connect / Test Connection / Add Anyway buttons sit in the content so the dialog only closes when a volume was mapped. `volumes.test` runs before `volumes.add`, so a typo does not leave a dead mapping behind.
- Bug found by running it: disabling the buttons during a try moved the focus to Cancel, and the next Enter closed the sheet. The buttons now stay enabled and a `busy` flag ignores a second press; after a failure the focus goes to the field to correct.
- The address is the single source: the core's `VolumeRecord.parse` decides the protocol, the sheet only adds the user from its own field when the address has none.
- Still open from the brief's list: the rest of STATUS.md (rename, view/edit, tools, settings, light-mode switch, folder tree, drag and drop) and the Windows-only pieces (global hotkey, clipboard, shell menu, installer). Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows app: rename, viewer, editor, open (Windows session)
- Rename goes through `tools.rename.apply` with one proposal, so the core's clash check and case-only rule apply; the front end only rejects characters Windows forbids.
- `ViewerWindow` is a second window of the same process built in code; it reads `fs.head` (1 MB) and renders a hex dump off the UI thread when the bytes are not UTF-8 or contain a zero byte.
- Programs are started on a worker thread (`Process.Start`), F4 with `notepad.exe` and the file as one argument, Enter through the shell.
- `inspect-window.ps1`: finds the main window by its title (a second window made `MainWindowHandle` point at the viewer), accepts keys while any window of the app is in front, and prints the viewer's note and the start of its text.
- Test hygiene: Enter on a file starts whatever Windows has for it; the test closed the Notepad and the "Open with" dialog it had caused, after checking that no Notepad was open before.
- Next candidates: tools (find, multi-rename, sync, compare, checksums), settings with the light-mode switch, folder tree, drag and drop, then the Windows-only pieces. Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows app: tools (Windows session)
- `Tools.cs` holds the three sheets (checksums, compare, multi-rename); `FindWindow` and `SyncWindow` are windows of their own built in code. All five only call `tools.*` methods.
- Find: hits arrive as `tools.find.hit` notifications on the reader thread and are handed to the UI in bundles by a timer; Stop sends `$/cancel` through the call's cancellation token.
- The same focus lesson a third time: after filling a ListView, focus its first row container, not the list, or Enter lands in the text field and starts the search again.
- The tool keys are handled in the window's PreviewKeyDown, before the pane sees them (Alt+F7 against F7); they are ignored while a text field or a sheet has the keyboard.
- Closing the main window now ends the app, so viewer, find and sync windows cannot outlive the core.
- `inspect-window.ps1` prints the status lines and first rows of the app's other windows and can press their buttons.
- Next candidates: settings with the light-mode switch (project rule, unchecked so far), folder tree, drag and drop, Windows-only pieces. Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows app: settings and light mode (Windows session)
- `AppSettings` (theme, text size, editor) with its JSON file; `Palette.Brush(key)` picks the colour from the theme dictionary of `App.xaml` that matches the setting. Needed because `Application.Current.Resources[key]` always answers for the theme the app started with, and much of the UI (tabs, navigation, rows, tool windows) is built in code.
- `MainWindow.ApplyAppearance` sets the root's theme, the caption button ink, and has panes and navigations draw their code-built parts again (`PaneView.Restyle`).
- Row template binds text size, row height and column widths to static properties of `AppSettings` with `x:Bind`; rows are rebuilt on a change.
- A wrong turn worth remembering: the columns looked "star-sized" after scaling. They were correct; the window was only 1133 layout units wide because `AppWindow.Resize` takes physical pixels and the display runs at 150 %. The window is now sized in layout units from `XamlRoot.RasterizationScale`.
- `inspect-window.ps1`: prints the theme, `-PictureOf <title part>` pictures another window of the app.
- Next candidates: folder tree in the navigation, drag and drop, clipboard, global hotkey, installer. Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows app: clipboard and pane menu (Windows session)
- `FileClipboard` keeps what was cut or copied (volume, paths, cut flag) and, for local items, puts storage items plus the paths as text on the Windows clipboard. A private format marks the content as ours; when `ContentChanged` finds the marker gone, a pending cut is dropped.
- `MainWindow.Transfer` is now the one place that asks and submits a job; F5/F6/F8 (`Run`) and paste (`Paste`) both end there, with the same refusal rules (now including "already in this folder").
- The pane menu is built on `ContextRequested`, which covers right-click and Shift+F10; `only` makes the commands act on the clicked row when it is not marked and is cleared when the menu closes.
- Testing touched the Windows clipboard. It held no text beforehand (anything else on it, an image for example, could not be kept) and was cleared afterwards.
- A cleanup command of the previous step hung because of nested shell quoting; cleanup now runs in PowerShell directly and pushes have a time limit.
- Next candidates: folder tree in the navigation, drag and drop, global hotkey, installer. Mac check of the `core/` changes still pending.

## 2026-12-11 — Windows app: folder tree in the navigation (Windows session)
- `NavigationView` was rewritten around a small tree model: `expanded` keys (`volume\npath`), a cache of folder names per key, and a rebuild that walks the open branches. Loading is lazy through `fs.list`, filtered and sorted off the UI thread.
- The arrow in front of a row is its own button (named "Expand <name>" / "Collapse <name>" for UI Automation), so the row itself keeps its meaning: open in the pane.
- Session file gained `LeftTree` / `RightTree`; `PaneView.FoldersChanged` tells the window when a pane made or renamed a folder without a job.
- UI Automation leaves out rows scrolled out of view, so `inspect-window.ps1` only lists the visible part of a long navigation; rows are assigned to a side by their position, tree levels show as leading dots.
- The missing file attributes (first noted in the spike) now show in daily use: hidden legacy links in the user's folder appear everywhere. Worth doing next in `core/`: attributes in `Entry` and the wire format.
- Mac check of the `core/` changes still pending.

## 2026-12-11 — Handover: Mac check of the core changes made on Windows (Windows session)
- Nothing in `core/` changed on Windows today has been compiled on the Mac. The owner chose to check that before more core work.
- On the Mac: `git pull`, then `cd core && swift build && swift test`, then `./apps/macos/scripts/make-app.sh` and start `build/Dualis.app` once.
- Expected: 122 tests pass without servers (121 before, plus `PlacesOverTheDispatcher`); `core/Package.resolved` unchanged (swift-crypto is now a direct dependency but was already pinned at 3.15.1 through Citadel).
- Read through on Windows for Mac risks, without compiling: every Windows branch sits behind `#if os(Windows)` or `#if canImport(...)` and the Mac branch is the old code, with these exceptions that are new code on the Mac too: `RPC/Descriptor.swift` (RPCPeer now reads, writes, closes and shuts down through it), `ServiceAPI/StdioHost.swift` and the target `dualisd`, the `places.list` case in the dispatcher, `SystemSecretStore` as the default of `InProcessService.init`, `dualisctl serve --stdio`, and the helper functions and conditions in `Package.swift`. If one of them fails to compile, that is the place to look first.
- Worth one manual look in the Mac app after the build: a network volume connects (the RPC peer and the secret store are on its path) and `dualisctl ls ~` answers through the running app (the socket path).
- Windows work pauses on `core/` until this is back; the next core change planned is file attributes in `Entry` and the wire format.

## 2026-12-11 — Mac check of the core changes made on Windows (Mac session)
- Pulled up to 023529e. `cd core && swift build && swift test`: builds, 122 tests pass without servers; `core/Package.resolved` unchanged.
- `./apps/macos/scripts/make-app.sh`: bundle built, signature verifies. Dualis restarted from it.
- Through the running app's socket: `dualisctl ls ~` lists the home folder; `dualisctl volumes` shows the three SMB volumes online, so the RPC peer and the default secret store work on the Mac. The `dualisctl volumes` call that hung on 2026-12-10 answered at once this time; the cause of that hang was not found (a Keychain prompt after the rebuild is the likeliest).
- Not checked: the app's windows by eye, `dualisd` and `dualisctl serve --stdio` on the Mac, `make-dmg.sh`, connecting a new volume.
- Core work on Windows can continue.

## 2026-12-11 — File attributes in the core, hidden items in the Windows app (Windows session)
- Owner agreed after the Mac check. `Entry.Flags` is an option set; `Entry` decodes by hand so that cached listings without `flags` stay readable. `WireEntry` gained `hidden` (the core's whole rule, dot names included), `system`, `readOnly`, each only when true, so existing clients and plugins see no difference.
- Only `LocalProvider+Windows.swift` sets flags. The Mac local provider is untouched (rule: never change Mac behaviour to serve Windows); reporting `UF_HIDDEN` there would be a decision for the Mac side.
- Windows app: `AppSettings.ShowHidden`, filtering when rows are built, Ctrl+H, a checkbox in Settings; the navigation tree now uses the `hidden` field instead of guessing from a leading dot or dollar sign.
- Tooling: a shell here-document turned `\\` into `\` inside a Swift test once more; paths in tests are now written with forward slashes.
- Windows tests: 81 pass, 10 skipped (the WebDAV suites need their server), 20 fail for the known reasons.
- **Pending: Mac check of the core changes after 023529e** (`cd core && swift test`, `./apps/macos/scripts/make-app.sh`). Expected on the Mac: 125 tests (122 plus three; the fourth new test is Windows-only).

## 2026-12-12 — Mac check of the core changes after 023529e (Mac session)
- Pulled up to a980988. `cd core && swift build && swift test`: builds, 125 tests pass without servers, as expected.
- `./apps/macos/scripts/make-app.sh`: bundle built, signature verifies. Dualis restarted from it; `dualisctl ls ~` answers through its socket; the three SMB volumes come online within about half a minute of the start.
- Not checked: the app's windows by eye, that the Mac listing looks the same as before with the new `flags` field (only the tests speak for it), `make-dmg.sh`.
- Core work on Windows can continue.

## 2026-12-12 — Windows app: global hotkey (Windows session)
- `GlobalHotkey`: `RegisterHotKey` on the main window plus a window subclass (comctl32) that picks `WM_HOTKEY` out of the messages; `HotkeySpec` parses and prints combinations and refuses ones that would swallow typing, the rule of the Mac's `Hotkey`.
- First default was Ctrl+Alt+Space. On this PC another program (the Claude desktop app's quick entry) already holds it, so registration failed silently and the test presses toggled that program's window instead. Two fixes: the default is now Alt+Shift+Space (D49, proposed), and a taken key is reported at start and in Settings.
- Test method worth keeping: "is the combination free?" is asked from outside by trying to register it, before the app starts and after; only when it turns from free to taken is the key pressed. A failed registration alone does not say who holds the key.
- Summon minimizes rather than hides, since a hidden window without a tray icon could only come back through the key.
- Next candidates: drag and drop, installer, more providers. No core change in this step.

## 2026-12-12 — Windows distribution: self-contained folder, zip, per-user install (Windows session)
- `make-dist.ps1` in `apps/windows/scripts`, with `dist/Install.ps1`, `dist/Uninstall.ps1`, `dist/README.txt` copied into the package. Output goes to `build/`, which git ignores.
- `dotnet publish` of the unpackaged WinUI app leaves out the compiled XAML (`*.xbf`); the published program dies in Microsoft.UI.Xaml.dll before a window appears (event log: exception 0xc000027b). The package is therefore made from `dotnet build -c Release -r win-x64 --self-contained`, and the script stops if `MainWindow.xbf`, `Dualis.pri` or `coreclr.dll` is missing.
- The core needs the Swift runtime DLLs (the whole runtime folder is copied, found through `swiftCore.dll` on the path) and `vcruntime140.dll`, `vcruntime140_1.dll`, `msvcp140.dll` from System32.
- Proof of independence used here: start the unpacked program with `PATH` reduced to the Windows folders and read from the running processes where each runtime was loaded from. It is not a substitute for a clean PC.
- No setup program: Inno Setup, WiX, makeappx and signtool are not installed, and an MSIX needs a certificate the owner would have to trust on every PC. The per-user script install is the Windows counterpart of the Mac's unsigned disk image for now.
- No core change in this step.

## 2026-12-12 — Windows app: drag and drop (Windows session)
- Owner reported that the distribution zip runs on a second PC.
- `DragPayload`: the dragged items (volume, paths) for drops inside the app, and for local items text plus storage items supplied on demand (`SetDataProvider`), so other programs can take them. The refusal rules moved here from `MainWindow` and are used by F5/F6, paste and drops alike; `MainWindow.Transfer` now takes a `DropTarget` (volume, path) instead of a pane.
- Panes use the ListView's own item dragging (`CanDragItems`, `DragItemsStarting`); the row under the pointer is found with `FindElementsInHostCoordinates`. Navigation rows are buttons with `AllowDrop`; a timer started on `DragEnter` opens a closed branch after 0.8 s.
- Testing: `inspect-window.ps1 -DragFrom <row> -DragTo <row or navigation name> [-DragShift]` moves the real pointer in small steps. It refuses unless Dualis is in front and both ends of the drag lie on its window; `DUALIS_DRAG_REST` (ms) holds the pointer on the target before releasing.
- A test artefact, not a bug: type-ahead keeps its letters for a second, so two names typed quickly in a row do not find the second row.
- No core change in this step.

## 2026-12-12 — SFTP on Windows: builds (Windows session)
- Tried the existing provider first instead of a new library. With `core.symlinks=false` for SwiftPM's git (three `GIT_CONFIG_*` variables, no change to the user's git settings) the checkouts work; `NIOCore`, `NIOPosix` and `NIOSSH` compile on Windows unchanged. The spike's guess (3–6 days, swift-nio incomplete on Windows) was too pessimistic for the build.
- Citadel failed in three places: BSD names and headers in its bcrypt C code, raw socket-option constants in two Swift files, and pipe descriptors in the server-side exec handler. Fixed in a vendored copy, `core/Vendor/Citadel` (sources and licence only, own `Package.swift`, `WINDOWS-CHANGES.md`); the Windows branch of `core/Package.swift` uses it by path.
- `ProviderSFTP` itself needed no change.
- Run-time evidence without a server is limited to connecting: closed port and silent listener behave as the volume state machine expects.
- Open: a real server. Windows has no sshd here (Git for Windows ships `sftp-server.exe` but no `sshd.exe`). Asked the owner how to get one.
- **Pending: Mac check** of `core/Package.swift` (expected to be a no-op there).

## 2026-12-12 — SFTP on Windows: first contact with a server (Windows session)
- The owner answered the server question with the option "enable OpenSSH here" and the address `user@lan-host`. OpenSSH Server is not installed on this PC (no `sshd.exe`, no service, nothing listening on 22); the address is another machine, which answers with `SSH-2.0-OpenSSH_10.3`. Treated as: test against that machine.
- One attempt with a throwaway key (expected to be refused) was made to see the handshake. It crashed: `NIOSSH/CSPRNG.swift: Fatal error: Platform does not have a supported CSPRNG`, in the middle of the key exchange. Building had not shown this; only running against a real server did.
- Fix: Windows added to the systems where swift-nio-ssh uses `SystemRandomNumberGenerator`. This is the one security-relevant change in the vendored code; the reasoning (the Swift runtime draws from `BCryptGenRandom` there) is written into `core/Vendor/swift-nio-ssh/WINDOWS-CHANGES.md` and the source comment. The owner should know about it.
- `core/Vendor/swift-nio-ssh` holds the library target of the fork Citadel uses (0.3.8, revision 053c2aa); `Vendor/Citadel/Package.swift` points at it by path. Both are used by the Windows build only.
- A crash inside a provider takes the whole core down and with it every pane. Worth remembering for the design: providers are in-process on purpose (speed), so a fatal error in a dependency is fatal for the app.
- Test key for the next step: `%LOCALAPPDATA%\Dualis-test\sftp_test_key` (private, stays on this PC) and `.pub`. Nothing was written on the server.
- **Pending: Mac check** of `core/Package.swift` (Windows branch only).

## 2026-12-12 — SFTP in the connect sheet; sign-in still open (Windows session)
- The owner chose a read-only test. Sign-in was still refused; a cross-check with `ssh -i <test key> -o BatchMode=yes` gave "Permission denied (publickey,password,keyboard-interactive)", so the key is simply not in `authorized_keys` there.
- So that the owner can sign in without handing over a password, the connect sheet learned SFTP: hint, Key file field, and `passwordAuth` when a password is given without a key file (the core defaults SFTP to key sign-in otherwise).
- The sheet had grown too tall: its result line scrolled out of view and UI Automation no longer reported it. User and Password now share a row.
- While a test has Dualis in front, keystrokes meant for other windows land in it. Seen as stray characters in the password field. Tests that need the window in front should be short, and nothing typed by chance may be submitted (the test pressed Esc).
- No core change in this step.

## 2026-12-12 — SFTP on Windows: read-only test by the owner (Windows session)
- The test key never became effective on the server: `ssh -o BatchMode=yes -o PreferredAuthentications=publickey` is refused although the key is offered. An earlier "works" from the owner came from a check command that still allowed the password. Lesson for check commands: forbid the fallback (`BatchMode=yes`) or the check proves nothing.
- To rule out the provider, two temporary debug lines showed: host key fingerprint received, key file parsed to the right public key, signature valid; Citadel then reports `allAuthenticationOptionsFailed`, which is the server's refusal. The debug lines were removed again.
- A password was pasted into the chat by mistake. It was not used; the owner was told to change it and to type passwords only at the terminal prompt or in the app.
- The owner then signed in themself in the app with the password: connected, volume opened, folders listed, F3 showed a file. That is the first successful SFTP session of the Windows build.
- Still open for SFTP on Windows: key sign-in through Dualis, all writing, the test suite. **Pending: Mac check** of `core/Package.swift` (Windows branch only).

## 2026-12-12 — SFTP on Windows: write test through the owner's session (Windows session)
- The test key stayed ineffective on the server, so the owner allowed the write test through the volume they were signed in to in the running app. The password was never seen or used by the session; the app used its stored credential.
- Driven by keyboard through `inspect-window.ps1` (new `-PressSide left|right` to pick a navigation entry on one side). Before each delete the script checked the pane's path, the row under the cursor and the title of the sheet, and would have stopped otherwise.
- Result: mkdir, upload, rename, download (byte-identical), delete file, delete folder all work over SFTP on Windows; the server was left as found.
- The app has no "go to path" field; reaching `/tmp` meant going to the volume root and typing the name. Worth adding (the Mac's clickable path line covers part of it).
- **Pending: Mac check** of `core/Package.swift` (Windows branch only).

## 2026-12-12 — Windows app: clickable path line, path field, sorting by column (Windows session)
- The owner postponed the Mac check and said to go on. Chosen next: the two gaps the SFTP test had made obvious (no way to type a path) and the most basic missing pane feature (sorting).
- Path line: text blocks per part inside a horizontal ScrollViewer that is scrolled to its end, plus a TextBox shown on Ctrl+L. A 1-pixel transparent text keeps the whole path readable for UI Automation.
- Sorting: `PaneView.Compare` (folders first, chosen column, name as tie-break), `SortBy` re-sorts the rows in place; `SavedPane` gained `Sort` and `SortDescending`.
- `inspect-window.ps1 -Click <text>` clicks a text with the real pointer under the same guard as dragging.
- No core change in this step. Mac check of `core/Package.swift` still pending.

## 2026-12-12 — Windows app: window and layout batch (Windows session)
- The owner asked why features came one at a time and approved working through the remaining list without check-ins, and the vcpkg download for FTP and archives. Order agreed: small usability gaps, files on servers, core gaps on Windows, FTP and archives.
- `Grip` (a Grid subclass, so it may set the resize cursor) reports drag distances; `MainWindow` turns them into column widths. `ColumnLayout` gives each pane its own column widths, read by its rows through `x:Bind Layout.…`.
- `SavedWindow` in the session file. Bug found by the test: `AppWindow.Changed` fired during start and saved defaults over the session before it had been read; `restoring` now starts as true.
- Icon: `Assets/Dualis.ico` built with Pillow from the 1024 px PNG; the SDK already includes `Assets/*` as content, so the project file only updates the item.
- Coordinates seen from a script that is not DPI-aware are scaled (1.5 here); comparisons must use the same view for both sides.

## 2026-12-12 — Windows app: navigation by keyboard and menu, tab dragging (Windows session)
- `NavigationView.Keys.cs`: the control itself takes the focus (its row buttons cannot, they are not tab stops) and paints a cursor; rows are rebuilt often, so the cursor is kept by what the row stands for and placed again after each rebuild. `OpenIn` (Own, Other, NewTab) rides on the `Open` event.
- Tabs: a static `draggedTab` in `PaneView` names the tab in flight; chips and the + accept it. Files dropped on the tab bar are still not taken.
- `inspect-window.ps1`: `-DragFrom tab:Title` / `-DragTo tab:Title`.
- A menu opened from the keyboard is its own window, so the window picture does not show it; it was checked by choosing an entry through UI Automation.
- No core change.

## 2026-12-12 — Windows app: opening files on servers (Windows session)
- `RemoteOpen.cs` (part of `MainWindow`): `jobs.submit` copy with `overwrite` into a fresh folder below `%LOCALAPPDATA%\Dualis\Open`, then `jobs.wait`, then read-only + mark of the web, then the pane's `LaunchFile`. The Mac removes the execute bit from such a copy; Windows has no such bit, so runnable types are refused by extension and the copy carries the zone mark.
- The test in the window could not run: the PC's screen was locked (`LockApp` in front) and `inspect-window.ps1` rightly sent nothing. The core's part was checked with a small JSON-RPC script against `dualisd` and `core/Tests/Support/dav_test_server.py`; the test volume and its stored test password were removed again.
- No core change.

## 2026-12-12 — Windows app: saved servers in the connect sheet (Windows session)
- `ServerHistory.cs` (records + pure functions + file) and a list in `ConnectSheet`. No RPC method was added for it: the Mac app's `ServerHistoryStore` also lives in the app, so the core stays untouched.
- Still locked screen: nothing checked in the window. Open window checks so far: opening files on servers, saved servers.

## 2026-12-12 — Core on Windows: plugins with an access check, named pipe for dualisctl (Windows session)
- `ProviderPlugin/PluginAccess+Windows.swift`: `GetNamedSecurityInfoW` + a walk over the access list. Inherit-only and deny rules are skipped, allow rules with a changing right must belong to the user, SYSTEM or Administrators. First run failed with `.offline`: the plugin could not load the Swift runtime with the minimal search path; it now gets the folder `swiftCore.dll` was loaded from.
- `RPC/NamedPipe+Windows.swift`: `PipeChannel` gives a pipe end a descriptor number above 0x40000000 so `RPCPeer` and `Descriptor` stay as they are. Overlapped reads and writes, because a synchronous handle would make a blocked read hold up every write. Found by the tests: after `close` the reader thread asked again with the old number, which reached the C runtime and ended the process; numbers of this table now never reach it. Events are closed in `deinit`, not in `close`.
- Tests: Windows branches in `PluginTests`, `RPCTests`, `HeadlessEndToEndTests` (products folder beside the test runner, `.exe`, temp folder, `sort.exe` as the program that never answers, `icacls` for "others may change it"). The Mac branches are the old code.
- The screen was still locked; nothing in the app window was tried.

## 2026-12-12 — Core on Windows: share listing, network watch (Windows session)
- `WinPath.server` / `WinPath.shares` in `LocalProvider+Windows.swift`; `Volumes/NetworkWatch+Windows.swift` (a thread blocked in `NotifyAddrChange`). Both libraries (netapi32, iphlpapi) link without a change to the manifest.
- Mistake to remember: `dualisctl --standalone` without `DUALIS_HOME` uses the owner's real profile; the core in it signed in to the owner's saved SFTP volume as the app does at every start. Nothing was changed there, but test runs of `dualisctl` must set a scratch `DUALIS_HOME`.
- Seen on the way: Citadel writes an info line to standard error when an SFTP connection opens; in `dualisctl` that shows up between the output. Not changed.
- `IFileOperation` for the Recycle Bin was left: it needs COM (a C shim target) and whether it takes long paths without a long-path-aware manifest is not certain.

## 2026-12-12 — Core on Windows: FTP and archives through vcpkg (Windows session)
- The Visual Studio vcpkg only works with a manifest that names a baseline; `builtin-baseline` is the commit embedded in that vcpkg. Build took about ten minutes (curl with Schannel, libarchive without its default features to avoid OpenSSL).
- Manifest: `vcpkg` is the folder if `include/curl/curl.h` exists there; header and library paths go in as unsafe flags, which is allowed for the root package. On Windows libcurl's import library is `libcurl`, libarchive's is `archive` as on the Mac.
- C `long` is 32 bits on Windows: three places in the Swift providers needed an explicit conversion.
- Archive shim on Windows: wide paths (`archive_read_open_filename_w`, `_wopen` with `_O_EXCL`), accepts the core's `/C:/…` form. Found by the zip test: a name with `ü` came out as U+0081, because zips written by Windows tools store names in the OEM code page without the UTF-8 mark; the shim now sets `hdrcharset` for zip to `CP<GetOEMCP()>`.
- Windows' own `tar.exe` writes zips (`-a`) but has no `-s`; the hostile-names test is skipped there.
- App: `PaneView` enters an archive as volume `archive:<core path of the file>`; the window names it by the file.

## 2026-12-12 — Windows: package rebuilt, end of the unattended run (Windows session)
- `make-dist.ps1` built `build\Dualis-0.9.0-win-x64` and its zip (142 MB) with the release core, `dualisctl`, the Swift runtime and the vcpkg DLLs. The packaged `dualisd.exe` was started with a search path of only `C:\Windows\System32`: it answers, lists the drives and knows FTP.
- `make-dist.ps1` must not be run with PowerShell's own stream redirection (`*>`): with `$ErrorActionPreference = "Stop"` a compiler warning on standard error then ends the script. Redirect from outside instead.
- **Open window checks** (the screen was locked from the third step on): opening a file on a server from the pane (fetch, opened program, refusal of a `.bat`), the saved servers in the connect sheet, entering and leaving an archive, `\\server` in the path field. **Open for the owner:** the Mac check of every `core/` change since a980988 (expected: `swift build && swift test` green, 125 tests or more; `make-app.sh` builds), an FTP/FTPS server or the permission to install `pyftpdlib` for a live FTP test, D50.
- Not done from the list: Recycle Bin through `IFileOperation`, rename in the row, a password field for a volume that needs sign-in again, NFS and SMB on Windows (to be asked).

## 2026-12-12 — Windows: the open window checks, done (Windows session)
- With the screen unlocked, in the running app against a scratch core profile (`DUALIS_HOME`) and the local WebDAV test server: **archives** (Enter on a zip opens it, a folder inside, `..` back to the top and out to the file with the cursor on it; a name with an umlaut reads right; F4 on a file inside opens the fetched read-only copy), **`\\localhost` in the path field** (lists `Users`, enters it, `..` leads back to the server and then to This PC), **files on a server** (Enter on a `.bat` is refused with the status text and nothing is fetched or run; Enter on a `.txt` fetches a read-only copy with the internet-zone mark into `%LOCALAPPDATA%\Dualis\Open\<id>` and hands it to Windows; F4 opens it in the editor; the folder is emptied at the next start), **saved servers** (after connecting the address with the user and without a password is listed under "Used last"; the star moves it to "Favourites"; a click fills the address and puts the cursor in the empty password field; the cross forgets it; the file holds no password).
- On this PC Enter on the fetched `.txt` brought up Windows' own "Open with" chooser: that is the system's answer to the default handler set here, the same as a double click in Explorer would give.
- **Found and fixed:** the connect sheet and the checksum sheet were wider than the stock dialog allows, so their right edge was cut off (in the connect sheet the "forget" cross of a saved server could not be reached, and the plain-HTTP warning lost its last letters). Both now raise the dialog's `ContentDialogMaxWidth`. Checked by picture in dark mode.
- Test notes: the Store's `python.exe` is a launcher, so stopping the process that `Start-Process` returned leaves the real server running on its port; stop by command line instead. A `\\` typed through Git Bash into `powershell -File` loses one backslash. The first start of a freshly copied `dualisd.exe` took about 25 seconds before the window filled (the second start about 5); not looked into.
- Cleaned up: test volume and its credential removed, the owner's session and settings restored, `windows-servers.json` and the open cache removed, test server stopped.

## 2026-12-12 — Core on Windows: FTP run live, SMB and NFS volumes (Windows session)
- Owner: pyftpdlib may be installed; NFS and SMB are needed on Windows.
- **FTP.** pyftpdlib's servers share one event loop; two `serve_forever` in two threads killed the process at the first TLS handshake without a word. One loop, two listeners. First run: every transfer of a file's last part failed (curl code 18 on plain FTP, 56 over TLS, all bytes received). Cause and fix in STATUS. Uploads, appends and Schannel worked at once.
- **SMB.** Decision (D51, proposed): on Windows the provider uses the system's SMB client rather than porting AMSMB2/libsmb2. Reasons: Windows already has a complete client (Kerberos, SMB3, signing), the port would have meant vendoring and patching another package, and the result is about 200 lines. The price is in STATUS (one sign-in per server, session-wide, port 445, no way to require encryption). `ProviderSMB` depends on `ProviderLocal` on Windows and links `mpr`.
- **NFS.** libnfs' Windows files were not in the vendored copy; fetched `win32_compat.c`, `win32_errnowrapper.h` and `include/win32/win32_compat.h` from the pinned commit. Built at the first try with `WIN32` defined; Swift needed one constant (`EHOSTDOWN` does not exist in Microsoft's C library). A DLL exports nothing unless told, hence the export mark in `dualis_nfs.h`. No NFS server here and none in the owner's WSL (nothing was installed there), so the test server was written: RFC 1813 by hand, about 400 lines.
- **Found on the way:** `.py` and other interpreter scripts were not on the app's refusal list for files opened from a server (fixed). `ServiceAPI` must be touched after a provider target is added, or `canImport` stays false in the incremental build.
- Test notes: `DUALIS_FTP_TEST`, `DUALIS_FTPM_TEST` = `127.0.0.1:2121:tester`, `DUALIS_FTPS_TEST` = `127.0.0.1:2122:tester`, `DUALIS_NFS_TEST=127.0.0.1:20490:/export` with `DUALIS_NFS_TEST_VERSIONS=3`; the vcpkg `bin` folder must be on the search path for `swift test`.

## 2026-12-12 — Mac check of the core changes up to 0e9d0fa (Mac session)
- Pulled 27 commits. `cd core && swift build && swift test`: builds, 125 tests pass without servers; `core/Package.resolved` unchanged, so the Mac still resolves upstream Citadel and AMSMB2.
- `./apps/macos/scripts/make-app.sh`: bundle built, signature verifies. Dualis restarted from it; `dualisctl ls ~` answers; the three SMB volumes are online and a listing of one volume's root comes back.
- Not checked: the suites that need servers (SMB, SFTP, FTP/FTPS, NFS, WebDAV) — so the FTP end-of-file fix and the provider changes are untested on the Mac; an SFTP, FTP or NFS volume in the app; the app's windows by eye; `make-dmg.sh`.
- Core work on Windows can continue.

## 2026-12-12 — Windows: owner's check of SMB, NFS left as it is (Windows session)
- The owner first saw "not available" for SMB and NFS: the copy in `C:\Program Files\Dualis` was build 49 from the night before (installed by hand, writable for administrators only). After copying the current package (build 70) over it, **the owner reports that SMB works** against their own server. Which details were tried (user and password, a wrong password) was not said.
- **NFS against a real server:** the owner cannot really test it and decided to leave it as it is. It stays checked against the project's own NFS version 3 test server only.
- D50 and D51 accepted by the owner the same day.

## 2026-12-12 — Windows app: function-key bar, About with date and author (Windows session)
- Owner: the function keys are not shown at the bottom; where is About with version and author. The bar existed on the Mac only; About existed under Tools but showed only the version line.
- Bar: a fourth row in `MainWindow.xaml`, eight equal columns, `PaneView.Run(command)` for what the buttons ask. F3 or F4 with the cursor on a folder says so in the status line, as the Mac does.
- About: `VERSION.txt` gains `Date:` and `Author:` lines; the first line is unchanged.
- Test note: `inspect-window.ps1 -Press Close` presses the window's own close button before a dialog's; send ESC instead.

## 2026-12-12 — Windows app: icon in the title bar and About (Windows session)
- Owner asked for the icon. The `.ico` was already wired for Windows itself; missing was the picture inside the window.
- **Mistake in this session:** the owner's installed Dualis was running while the test build was started, and `inspect-window.ps1` took the first Dualis it found: it opened Tools, About in the owner's window. Nothing else was touched there. The script now prefers the build-folder copy; closing the test build is done by process, not by keys.

## 2026-12-12 — Mac app: own tab names, pinned tabs keep their folder (Mac session)
- Core (`PaneCore/Settings.swift`): `TabSession.title` (optional, old sessions load unchanged), `setTitle`, `PaneSession.navigate(toVolume:path:)` — leaving a pinned tab opens a tab beside it. 7 new tests, 132 pass.
- Mac app: Rename Tab… (tab menu, File menu), star on named tabs, legend "* Custom Name" above the theme switch, pane navigation goes through the new rule.
- Checked in the app on scratch folders: a pinned tab named in the session file shows with pin and star; Enter on a folder in it opens a second tab and the pinned one stays; File › Rename Tab… names the new tab and the star appears; the legend is visible. Not checked: the tab's own right-click menu, clearing a name, navigating a pinned tab from the navigation or path bar (same code path), light mode.
- **For the Windows session:** `core/` changed only in `PaneCore` (pure Swift, no platform code); the Windows app keeps its own session and has neither feature yet.

## 2026-12-12 — Windows app: tab names, pinned tabs keep their folder, star legend (Windows session)
- Owner: check the server for features already on the Mac, then build them. One new Mac commit (20857f1): own tab names, the star legend, pinned tabs keep their folder. `core/` changed only in `PaneCore`; its tests pass on Windows.
- Windows: `PaneTab.Name`, `SavedTab.Title`, the rule sits in `PaneView.Navigate` (the one place every change of folder passes), `RenameTab` as a sheet. The legend is at the bottom of the left navigation: the Mac has it above the theme switch, which on Windows lives in the title bar.
- **Trouble with two copies running:** the owner's installed Dualis was running again, and the session file written for the test was overwritten by it before the test build read it. Hence `AppFiles`: `DUALIS_HOME` now moves the app's own files too. Tests no longer need to save and restore the owner's settings.

## 2026-12-12 — Version 1.0.0 (Windows session)
- Owner's request. Tagged `v1.0.0`. Since 0.9.0: the Windows version (WinUI 3 front end over the shared core as `dualisd`; local files, SFTP, WebDAV, FTP/FTPS, SMB through the system's client, NFS, archives, plugins; tools, tabs, navigation with keyboard and menu, function-key bar, About, package script), the core on Windows (named pipe for `dualisctl`, share listing, network watch), and on the Mac own tab names and pinned tabs that keep their folder.
- `VERSION` is shared: the Mac app shows 1.0.0 from its next build. The Mac build and its tests were not run for this commit (the last Mac check covered the core up to 0e9d0fa plus the tab-name change made there).
- Still unchecked at this version: NFS against a real server, FTPS with TLS session reuse, the open points listed under "Not checked" in STATUS.md.

## 2026-12-12 — Mac build of version 1.0.0 (Mac session)
- On d6d6732: `cd core && swift test` 132 pass. `./apps/macos/scripts/make-dmg.sh` built `build/Dualis.app` (1.0.0, build 80) and `build/Dualis-1.0.0-arm64.dmg`, SHA-256 `64dcc2541be49b4ea8339899d4cfaaaf928ec494ae8a52390f8da62d88050dd8`.
- Checked: the image mounts, holds the app, the Applications link and the note; version 1.0.0 in the bundle; signature verifies; the bundled `dualisctl` runs from the image; Dualis restarted from the new build and answers on its socket.
- Not checked: the image on another Mac, macOS 14/15, the Gatekeeper path, About window by eye. Ad-hoc signed, not notarized, Apple silicon only (D40).

## 2026-12-12 — Overview document and three whiteboards (Mac session)
- Made outside the repo, private to the owner: one document "Dualis – Overview, architecture and repository" with three drawn diagrams (app overview, architecture, repository layout), and one whiteboard for each of the three. Links are at the top of `docs/ARCHITECTURE.md`.
- They describe the app as built at 1.0.0: Mac app in-process, Windows app through `dualisd` over stdio, `dualisctl` over socket or named pipe.
- Checked: the three diagrams in the document, as rendered. Not checked: the three whiteboards by eye.
- No code changed.

## 2026-12-12 — ARCHITECTURE.md rewritten as built (Mac session)
- `docs/ARCHITECTURE.md` now describes version 1.0.0 instead of the proposal of 2026-12-08: processes on both systems, the module table from `core/Package.swift`, the real `FileProvider` protocol, volume states and retry steps, the job engine, both front ends, the differences inside the core, security, tests. Section 11 lists what was proposed and not built (agent process over XPC, `Index` module, persisted jobs, speed limit, SCP, command palette, notarization, conformance suite).
- Checked against the code by search: protocol signatures, retry steps, socket mode and peer check, named-pipe peer check, plugin owner check, rclone on loopback, WebDAV redirect refusal, hotkey calls, that no job persistence, speed limit, SCP or command palette exists. Not checked: the mermaid diagrams as rendered; Windows-side statements are taken from STATUS and WINDOWS.md, not from a run.
- `AGENTS.md`: the pointer to the file no longer says "proposed". No code changed, no new decision.

## 2026-12-13 — Mac app: mark all, program icons, own favourites (Mac session)
- Mark all: `FileTableView` answers `selectAll` / `deselectAll` by marking (⌘A, ⇧⌘A through the Edit menu; Ctrl+A, Ctrl+Shift+A as keys). The menu items had to be enabled by hand, NSTableView switches them off for a single-selection list.
- Program icons: new `FileIcons` (per-extension cache, lookup off the main thread, one redraw of the visible name cells when icons arrive), D54.
- Favourites: new `PaneCore/FavoriteFolders` with 7 tests; Mac side `FavoritesStore` (`favorites.json`), a row kind in `SidebarView`, entries in the pane and navigation menus, Go › Add or Remove Favorite (⌘D), D53.
- Checked: core 146 tests pass; in the running app on scratch folders: program icons for pdf, txt, html, xlsx, png and the plain symbol for an unknown type; Ctrl+A marking 18 of 18 (not ".."), Edit › Deselect All and Select All, F5 then offering "Copy 18 items"; Go › Add or Remove Favorite adding the folder to both navigations and to `favorites.json`, and removing it again. Not checked: see STATUS.
- The user's `session.json`, `settings.json`, `sidebar.json` were swapped for the test and restored; the test `favorites.json` was deleted. Dualis now runs from this build.
- Core changed (`PaneCore` only, plain Swift): **Pending: Windows check** of `swift build` / `swift test`. The Windows app does not have these three features yet.

## 2026-12-13 — Mac app: Cloud section in the navigation (Mac session)
- `LocalPlace.Group` has a third value `cloud`; on macOS `LocalVolumes.places()` adds iCloud Drive and the folders of `~/Library/CloudStorage`, named by `cloudName(folder:)` ("OneDrive-Personal" → "OneDrive – Personal"). `places.list` reports `group: cloud`. `SidebarView` draws the section CLOUD when there is at least one (D55).
- Checked: all core tests pass, 2 new (`CloudPlacesTests`); in the running app both navigations list iCloud Drive, Dropbox, OneDrive – Personal, and Dropbox opens into its folders. Not checked: see STATUS.
- Seen while testing, not changed: the right pane's tab "xxTemp" points at a volume id that is no longer in `volumes.json` and shows "Unknown volume".
- Core changed (`ProviderLocal`, `ServiceAPI` dispatcher): **Pending: Windows check** of `swift build` / `swift test`; Windows returns no cloud places, and its app should treat an unknown group as before.

## 2026-12-13 — Windows app: mark all, program icons, own favourites, written on the Mac (Mac session)
- Owner asked for the three Mac features in the Windows app. Written on the Mac, where neither .NET nor WinUI exists: **nothing of it was compiled or run.**
- New `apps/windows/Dualis/FileIcons.cs` (shell icon by extension through `SHGetFileInfo`, drawn into a 32×32 bitmap, cache per extension, lookup off the UI thread) and `Favorites.cs` (list, rules and `windows-favorites.json`). Changed: `FileRow.cs` (`Icon`, `IconKey`), `PaneView.xaml` (icon column of 22 before the name), `PaneView.xaml.cs` (Ctrl+A / Ctrl+Shift+A, `MarkAll`, menu entries, icons after each listing), `NavigationView.xaml.cs` (favourite rows, menu entries, `Show` takes the favourites), `MainWindow.xaml.cs` (list, Ctrl+Shift+D, removal with a volume).
- Checked on the Mac: only that the XAML is well-formed and brackets balance. No core change in this step.
- **Pending on Windows:** build, fix compile errors, run the three features; plus the still open core check of `PaneCore` and `ProviderLocal` / `ServiceAPI` from the two entries above. Places most likely to need a fix: `WriteableBitmap.PixelBuffer.AsStream()` (needs the WindowsRuntime buffer extensions), the icon's alpha for old icons without an alpha channel, the name title now standing 22 px left of the names.

## 2026-12-13 — Shift/Ctrl marking on both systems, Cloud section for Windows (Mac session)
- New `PaneCore/MarkGesture.swift` with 8 tests (D56). Mac: `FileTableView.mouseDown` hands ⇧+click and ⌘+click to the pane (`markClick`), `handleKey` takes ⇧ with the cursor keys (`extendMarks`), `tableViewSelectionDidChange` ends a range when the cursor moves otherwise.
- Windows (written on the Mac, **not compiled, not run**): `MarkGesture.cs`; `PaneView.xaml.cs` (press notes the cursor, tap sets the marks, Shift with cursor keys); `NavigationView.xaml.cs` and `MainWindow.xaml.cs` (`Place.IsCloud`, section Cloud); `LocalVolumes.swift` Windows branch `cloudPlaces(home:environment:)`.
- Checked: core builds, all tests pass on the Mac (175 passed lines, no failure), Mac app builds. The gestures were **not** run in the Mac window: the key tool was refused because a password field somewhere on the Mac had secure input active, and modifier clicks cannot be sent. The user's `session.json`, `settings.json`, `sidebar.json` were swapped for the attempt and restored.
- **Pending on Windows:** build core and app, fix compile errors (the Windows branch of `LocalVolumes.swift` and all C# of today are unbuilt), then check mark all, icons, favourites, Shift/Ctrl marking and the Cloud section in the window.

## 2026-12-24 — Mac app: Open With, icons follow the default program, Finder shortcuts (Mac session)
- Owner asked for: Open and Open With in the right-click menu; icons that update after the default program of a type was changed; all Finder shortcuts.
- New: `apps/macos/…/OpenWith.swift` (`OpenWithMenu`), `FinderCommands.swift` (`FinderInfo`, Go to Folder…), `PaneCore/FolderHistory.swift` with 4 tests. Changed: `FileIcons` (`refresh()` in place of the never-called `forget()`; called on app activation and after "Always Open With"), `PaneViewController` (`PaneCommand` through the responder chain, Quick Look, history, open of several marked files, tab cycling, menu entries), `AppDelegate` (menus rebuilt, Window menu, shortcuts moved, D57), `Operations+UI` (duplicate, Move Item Here), `Theme.swift` (`DUALIS_HOME`), `make-app.sh` (`NSAppleEventsUsageDescription`).
- Core: `OperationEngine` lets a keep-both copy into the same folder duplicate (D59); found by the new test `keepBothInTheSameFolderDuplicates`, which failed first. All core tests pass on the Mac.
- Checked in a copy of the bundle with its own bundle identifier and `DUALIS_HOME`, on a scratch folder, beside the owner's running Dualis (which was not touched): see STATUS. The automation addresses an app by bundle identifier, so a second instance of the same bundle cannot be told apart; hence the copy.
- Not checked: see STATUS. The owner's running Dualis still shows the old build until it is restarted.
- Core changed (`PaneCore`, `Operations`, plain Swift): **Pending: Windows check** of `swift build` / `swift test`. The Windows app has none of today's features.

## 2026-12-25 — Mac app: hidden-files switch at the foot of the sidebar (Mac session)
- Owner asked for a "show hidden files" toggle beside the light/dark switch, bottom left.
- `ThemeToggle.swift`: `ThemeToggleView` now also carries eye · switch; it writes `SettingsStore.shared.value.showHidden` and is refreshed by the existing `settingsChanged` → `sync()`. No core change, no new decision.
- Checked in a bundle copy with its own identifier and `DUALIS_HOME`: the switch doubles the home listing (42 → 84), View › Show Hidden Files turns it back off and the switch follows, both modes look right. The owner's running Dualis was not touched and shows the old build until restarted.

## 2026-12-25 — Windows app: hidden-files toggle beside the theme button (Mac session)
- Owner asked for the Mac's hidden-files switch in the Windows app. Written on the Mac: **not compiled, not run.**
- `MainWindow.xaml`: `ToggleButton` "Hidden" right of the theme button in the header (the Windows theme control sits there, not at the foot of the navigation). `MainWindow.xaml.cs`: `HiddenButton_Click` → the existing `SetShowHidden`; `SetShowHidden` and `ApplyAppearance` set its checked state, so Ctrl+H and the Settings check box keep it in step.
- Checked on the Mac: XAML is well-formed only. **Pending on Windows:** build and try the button, with the other open Windows checks.

## 2026-12-25 — Version 1.1.0, first Gitea release with the Mac disk image (Mac session)
- Owner asked for the DMG as a release on Gitea. No release existed; tag `v1.0.0` stands 10 commits behind, so the image built from today's source got its own version: `VERSION` 1.1.0, tag `v1.1.0`, release `v1.1.0` with `Dualis-1.1.0-arm64.dmg`.
- The release was made through the Gitea API with the credential git already keeps in the Keychain; nothing of it is in the repo. The Windows app is unbuilt at this version.

## 2026-12-25 — Keychain asked for every share password after each build (Mac session)
- Owner: at start Dualis asks for the passwords of all file shares. Cause: `make-app.sh` signed ad hoc, so each build was a new program to the Keychain and every item's "Always Allow" was void (D61).
- `make-app.sh` now signs with a certificate from this Mac's Keychain when there is one. Checked: the bundle verifies, its designated requirement names identifier and certificate instead of a build hash, and the signed build starts. Not checked: the Keychain dialogs themselves; the items saved by earlier builds ask once more and need "Always Allow".
- Later the same day, on the owner's word: the signed build was installed in `/Applications`, and the image on the Gitea release `v1.1.0` was replaced by the signed one (same name, new checksum in the notes; the download was compared). Tag `v1.1.0` was then moved (forced) from `06ab218` to the signing commit `0ca85ae`; the release kept its notes and image.

## 2026-12-25 — Public GitHub repo as second push target (Mac session)
- Owner opened the public repo `waltergiger/filemanager` and asked for pushes to go there as well as to Gitea. Scan before publishing: no secret in the tree or the history. On the owner's choice the LAN address and account name of the SSH test server were replaced in the docs by `user@lan-host`; earlier commits keep them.
- `origin` has two push URLs (local git config, not in the repo). Then on the owner's choice: `LICENSE` (MIT) and `THIRD-PARTY.md` (libnfs LGPL 2.1 / BSD, AMSMB2 LGPL, the rest MIT and Apache 2.0). `make-app.sh` now puts them with the libnfs LGPL and BSD texts into `Contents/Resources/Licences`, `make-dmg.sh` copies that folder onto the image; the image on the Gitea release `v1.1.0` was replaced again (download compared). Tag `v1.1.0` stays at `0ca85ae`, so the image is three commits of scripts and docs ahead of it; `/Applications` still has the build without the folder.

## 2026-12-26 — Shift marking checked in the Mac app (Mac session)
- Owner asked to test the Shift/⌘ marking again. Run in a copy of `build/Dualis.app` with its own bundle identifier and `DUALIS_HOME` on scratch files; the owner's Dualis was not touched. The bundle was the one another session had built at 22:13 from the working tree, so it contained that session's uncommitted changes.
- Works: ⇧ with Down, Up and End marks and gives back as the rule says; a second range keeps the first; F5 on the six marked files copied exactly those six.
- Not checked: ⇧+click and ⌘+click. Full-screen control was approved but held by another Claude session; mouse events posted to the process by a script did not reach the table. No code changed.
- Later the same evening full-screen control was free: ⇧+click, ⌘+click (add, remove, cursor row joining the first one), a range after a ⌘+click, ⇧+Home and the F5 key on the marks all behave as the rule says; details in STATUS. Not checked: ⇧+Page Up/Down. Other apps were hidden by the screen control while it ran.

## 2026-12-26 — Jobs in parallel, speed per job, collapsible jobs panel (Mac session)
- Owner asked for: copies/moves/deletes that really run side by side in the background, fast; the strip at the bottom collapsible with a sign of life when collapsed; KB/s or MB/s per job.
- Core: `OperationEngine` (8 jobs, parallel files through a task group, read-ahead, chunk size by time, `SpeedMeter`, names reserved for "keep both", priority user-initiated), `Job.swift` (`bytesPerSecond`, `itemsPerSecond`, `removed`, `secondsLeft`, `FileProgress`), `FileProvider.parallelTransfers`, `LocalProvider` (4; `copyfile` no longer at utility priority), `Format.rate` / `Format.timeLeft`, jobs JSON gets the three new fields (D62). 10 new engine tests, 1 format test; all core tests pass on the Mac.
- Mac: `TransfersView` replaced by `JobsPanel` + `JobRowView` in `Operations+UI.swift`; `MainWindowController.holdAwake` (D63).
- Two faults found and fixed while testing: `removeArrangedSubview` on a row that was not yet in the stack ended the update loop after the first snapshot; and the napping described in D63.
- A second Claude session ran its own test copy with the same test bundle identifier (`dev.dualis.app.test`) at the same time, so that identifier pointed at its window; one screenshot of it was taken, nothing was clicked. A test copy needs an identifier of its own per session.
- **Not checked / pending:** see STATUS. `LocalProvider+Windows.swift` got the same two edits unbuilt; **Pending: Windows check** of `swift build` / `swift test`. The owner's Dualis runs from `build/Dualis.app` and shows the old build until restarted.
- Same day, after the owner granted access to the test copy: the panel was looked at and clicked through in dark and light; the flaws listed in STATUS were fixed, `JobSnapshot.cancelling` added with a test (21 engine tests). The meter's window is now 5 s.
- Same day, on the owner's word: new disk image built from `0074c07`, put on the Gitea release `v1.1.0` in place of the old one (download compared, notes updated) and installed into `/Applications` from the image. Version and tag were left at 1.1.0 / `0ca85ae`, so the image is now well ahead of its tag.
- Same day, on the owner's word: version 1.2.0 for the job engine and the jobs panel. `VERSION`, tag `v1.2.0`, Gitea release `v1.2.0` with `Dualis-1.2.0-arm64.dmg`. Release `v1.1.0` keeps the image it got earlier that day, which already holds the same code under the old number.
- Same day, on the owner's word: the jobs panel written for the Windows app (`JobRow.cs`, `MainWindow.xaml(.cs)`, `AppSettings.cs`), no compiler here, so unbuilt. The list of what to do on the Windows notebook is at the end of `WINDOWS.md`. The Windows build of the core changes for 1.2.0 is pending too.

## 2026-12-26 — Windows build and check of 1.2.0 (Windows session)
- Pulled 23 commits (1.0.0 to 1.2.0). The owner chose: build core and app, fix errors, run the tests, check the new features in the window.
- Build: the core (`swift build --build-tests`) and the app both built as they were written on the Mac; nothing had to be changed to compile. One doc comment in `LocalProvider+Windows.swift` that had been separated from its function was put back.
- Tests: 146 pass, 23 skipped (need servers), 5 fail as before (4 symbolic links, 1 Unix path). The 21 engine tests are among them: 20 pass, the one with links fails as before. The first run was short of two groups without saying so (see WINDOWS.md, `PATH`).
- Window: a test copy on a scratch profile (`DUALIS_HOME`), driven by keys, real mouse clicks and `dualisctl`. What was checked and what was not is in STATUS.
- Found and fixed:
  - Stall with several large copies (D64): the core reported nothing new for 12 s and held a third job back while the copies ran. `CopyFileExW` now runs on a thread of its own (`ProviderLocal/OffPool.swift`). Shown by measuring reported against written bytes before and after, one run each; the total time (34 s before, 29 s after, 31 GB) is weak evidence because the disk was not in the same state.
  - Icons missing for good after a failed lookup (D65), `FileIcons.cs`.
  - The title "Name" 22 px left of the names, `PaneView.xaml`.
- Tried and dropped: a unit test for the stall. Three versions (waiting stand-ins, the engine's priority, busy stand-ins) all passed against the old code, so the test proved nothing and was removed. The cause is therefore known only as far as the measurement goes.
- The Mac file `LocalProvider+Write.swift` was not touched. **Pending: Mac check** of `swift build`, `swift test` and `make-app.sh` for the new `OffPool.swift`.
- The owner's own profile in `%APPDATA%\Dualis` was not touched. The test data (up to about 70 GB) was in the session's temporary folder and is deleted; the helper scripts were there too and are not in the repo.
- Same day, on the owner's word: `make-dist.ps1` built `build\Dualis-1.2.0-win-x64` and its zip (143 MB, SHA-256 `B8531E0017F01B571DF869C2DCFA08BE9CAD4B9678C957A521279F08F40B9236`) from `f2076b2`, build 105. Checked: the zip unpacked into another folder; the app started from there with a search path of only the Windows folders and a scratch profile; both processes loaded nothing from outside the package and Windows; panes, icons and the Cloud section were there; a copy of 839 MB and a failed copy showed in the jobs panel; About says 1.2.0 (build 105, f2076b2). The first start of the fresh files took more than 6 s until the panes filled. Not checked: `Install.ps1` and `Uninstall.ps1`, another PC. The package is not on a release page; the tag `v1.2.0` still points at the Mac's commit, which lacks the two fixes of this day.
- Same day, on the owner's word: `Install.ps1` run from the package in the owner's own terminal (a folder made under `%LOCALAPPDATA%` from inside the Claude app is private to that app). Checked: the program is in `%LOCALAPPDATA%\Programs\Dualis`, the entry under "Installed apps" says 1.2.0, and a start through the Start menu shortcut brought up the window on the owner's own profile with its pinned tabs, the mapped volume and the Cloud section; both processes run from the install folder. Left running. Not checked: `Uninstall.ps1`, the SmartScreen path of a downloaded zip.
- Same day, on the owner's word: `Dualis-1.2.0-win-x64.zip` put on the Gitea release `v1.2.0` beside the Mac image, through the Gitea API with the credential git already keeps in Windows Credential Manager; nothing of it is in the repo. The download was compared (same SHA-256). In the release notes the sentence "The Windows app is not built at this version" was replaced by a paragraph on the Windows package and its checksum. The tag was not moved.
- 2026-12-27, Mac: pulled the Windows session's commits (up to 6f3dbc3), fetched `Dualis-1.2.0-win-x64.zip` from release `v1.2.0` into `build/` (checksum as in the notes), ran the Mac check: core tests green, app builds. See STATUS for the open point on `copyNative`.
- 2026-12-27, Mac: the stall the Windows session fixed was reproduced on the Mac and fixed the same way (`copyNative` through `offPool`, D66); numbers in STATUS. Tests green, app builds. `/Applications/Dualis.app` and the release image are still without it.
- 2026-12-27, Mac, on the owner's word: version 1.2.1 for the fix of D66. `VERSION`, tag `v1.2.1`, Gitea release `v1.2.1` with `Dualis-1.2.1-arm64.dmg`, installed into `/Applications`. No Windows package at 1.2.1.
- 2026-12-27, Mac, on the owner's word: GitHub release `v1.2.1` created with `Dualis-1.2.1-arm64.dmg` (download compared). First release on GitHub; earlier versions and the Windows package are on Gitea only.

