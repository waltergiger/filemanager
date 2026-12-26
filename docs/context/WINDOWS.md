# Windows version — brief for the Windows session

_Written 2026-12-10 on the Mac as a list of expectations; the spike result below (2026-12-11) is what was actually built and run on Windows._

## Goal
Dualis for Windows with the same behaviour as the Mac app (see `STATUS.md` for the feature list, `design/canvas/` for the look): dual pane, tabs, a navigation per pane, permanent volumes that only turn pale when unreachable, dark mode by default.

## Chosen way (D46)
Way A: reuse the Swift core, build a native Windows front end.

```
apps/windows (C#, WinUI 3)  ──JSON-RPC──▶  dualisd (Swift, from core/)  ──▶  providers, volumes, jobs
        UI only                      same method table as docs/HEADLESS.md
```

- The front end holds no file-system or network code. It speaks the JSON-RPC methods of `ServiceAPI/ServiceDispatcher.swift` (documented in `docs/HEADLESS.md`), exactly like `dualisctl` does.
- The core runs as a child process of the app (a headless host around `InProcessService` + the dispatcher). Transport: stdio pipes or a per-user named pipe; decide in the spike. Any transport must be reachable only by the current user, as the Unix socket is on macOS.
- Fallback if the spike fails badly: way B (core rewritten in C#, protocols and design shared). Do not switch without asking the owner.

## Step 1 — feasibility spike (do this first, report before going on)
In `core/`, on Windows:
1. `swift build` and note what fails. Expected trouble, by module:
   - `Volumes/Secrets.swift`: `import Security`. Add a `SecretStore` for Windows Credential Manager (or DPAPI) behind the existing protocol; `MemorySecretStore` already exists for tests.
   - `ProviderLocal`: `import Darwin`, POSIX calls, Unix permissions. Needs drive letters, UNC paths (`\\server\share`), Windows attributes, long paths.
   - `RPC/UnixSocket.swift`: POSIX sockets. Windows 10+ has AF_UNIX, or use a named pipe.
   - `import Network` in `VFSCore/FileProvider.swift` and `Volumes/VolumeManager.swift` (reachability): Apple-only.
   - `import CryptoKit` in `Tools/Checksum.swift`, `ProviderWebDAV`: use swift-crypto on Windows.
   - `ProviderFTP` (system libcurl), `ProviderArchive` (system libarchive), `ProviderNFS` (vendored libnfs), `ProviderSMB` (AMSMB2/libsmb2), `ProviderSFTP` (Citadel on swift-nio): each may or may not build. SMB can wait: Windows reaches SMB shares natively through UNC paths in the local provider.
   - `core/Package.swift` says `platforms: [.macOS(.v14)]` and links `curl` and `archive` unconditionally; providers that cannot build yet should be excluded on Windows with conditions in the manifest, not deleted.
2. Smallest proof: `DualisKit`, `VFSCore`, `ProviderLocal`, `Operations`, `Tools`, `RPC`, `PaneCore`, `Volumes`, `ServiceAPI`, `dualisctl` build; `dualisctl` lists `C:\` ; `swift test` for those modules.
3. Write the result into this file (what built, what did not, effort guess per provider) and into `SESSION-LOG.md`, push, and tell the owner before starting the UI.

### Spike result, 2026-12-11 (Windows session)
**Verdict: way A works.** The core builds on Windows with the local provider, jobs, tools, volumes, RPC and `dualisctl`; a front end can drive it over JSON-RPC on standard input and output.

Machine: Windows 11 Pro 26200, Swift 6.4.3 (`x86_64-unknown-windows-msvc`), Visual Studio 2026 (MSVC 14.52).

Build and test on Windows:
```
cd core
swift build -Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH
swift test  -Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH
```
The flag is needed because the C++ library of Visual Studio 2026 demands Clang 22 and Swift 6.4.3 ships Clang 21 (hits BoringSSL in swift-crypto). It goes away with a newer toolchain.

**Builds:** `DualisKit`, `VFSCore`, `ProviderLocal`, `PaneCore`, `Operations`, `Volumes`, `Tools`, `RPC`, `ProviderPlugin`, `ProviderRclone`, `ServiceAPI`, `dualisctl`, `dualis-plugin-memory`, and all their test targets.

**Left out on Windows by the manifest at the time of the spike:** `ProviderSMB`, `ProviderFTP`, `ProviderArchive`, `ProviderNFS`. Since 2026-12-12 all four build on Windows (FTP and archives once vcpkg has built their libraries; SMB as its own implementation on the system's SMB client; NFS with libnfs' Windows layer); see STATUS.md. (`ProviderWebDAV` and `ProviderSFTP` were on this list at the time of the spike; WebDAV was ported the same day without certificate pinning, SFTP builds since 2026-12-12 with a vendored Citadel and still has to be run against a server; see STATUS.md.) `ServiceAPI` wires each provider under `#if canImport(...)`; a volume of a missing protocol stays offline with "This protocol is not available yet".

**Checked by running `dualisctl` (standalone):** `ls C:\`, `ls /` (drive list), `stat`, `mkdir`, `cp`, `sum` (SHA-256 equals `Get-FileHash`), `cmp`, `mv --keep-both`, `rm` (the file was then found in the Recycle Bin), a folder 351 characters deep, "Not a folder" / "Folder not found" errors. `serve --stdio` driven from another process: listing of `C:\Windows\System32` (4889 entries) answered in about 200 ms in a debug build, and the core exits when its input closes.

**Tests:** 103 run, 76 pass, 7 skipped (need servers), 20 fail. None of the 20 is a wrong result of ported code:
- 10: the Unix socket is a stub on Windows (`RPCOverUnixSocket` 5, `HeadlessOverTheSocket` 5).
- 4: plugins are refused on Windows on purpose (`PluginHost`), see below.
- 4: the tests create symbolic links, which Windows only allows with Developer Mode or as administrator (`FindFiles` 2, `bulkListingMatchesFileManager`, `permanentDeleteRemovesTreeButNotLinkTargets`).
- 1: needs the archive provider (`archiveUnpacksThroughTheEngine`).
- 1: the test itself uses `/etc/hosts` and `/usr` (`errorsAreMappedNotThrownRaw`).

**What was done in `core/`** (all behind `#if os(Windows)` / `#if canImport(...)`; Mac code paths are the same calls as before):
- `ProviderLocal/LocalProvider+Windows.swift`: Win32 provider. `FindFirstFileExW` (basic info, large fetch) for listing, `CopyFileExW` with progress and cancel, `MoveFileExW`, Recycle Bin through `SHFileOperationW`, every path in the `\\?\` long form. The two Darwin files are wrapped in `#if canImport(Darwin)`.
- `RPC/Descriptor.swift`: read, write, close and interrupt of a descriptor for both systems; `RPCPeer` uses it. `UnixSocket` is a stub on Windows that refuses to connect or listen.
- `Volumes/Secrets.swift`: `CredentialManagerSecretStore` (generic credential `dev.dualis.volume:<id>`, local machine persistence) through the header-only target `CWinCred`; `SystemSecretStore` names the right store per system. Compiles; **not exercised yet** (no network volume could be added).
- `VFSCore`: `Reachability.tcp` on WinSock. `Volumes`: the network-change monitor is Apple-only for now, the retry timer still runs.
- `Tools`, `ProviderWebDAV`: `Crypto` (swift-crypto) where CryptoKit is missing. `ProviderRclone`: FoundationNetworking, WinSock port finder, `rclone.exe` on `PATH`. Compiles; **not run** against rclone.
- `dualisctl`: `serve --stdio`, `%APPDATA%\Dualis` as home, password prompt without echo on the console, UTF-8 console output.

**Decisions taken in the spike (D47, D48, proposed):**
- Transport: standard input and output of the child process. Nothing to secure, since only the parent holds the pipes. A named pipe is only needed if `dualisctl` should reach a running app.
- Local path shape: the core keeps its single form. `C:\Users\x` is `/C:/Users/x`, `\\server\share\x` is `/\\server/share/x`, `/` lists the drives. The RPC methods accept native paths and answer in the core's form; the front end converts for display. A mapped volume therefore cannot be addressed by a one-letter name on Windows.

**Open points found:**
- `Entry` has no Windows attributes. `mode` only carries read-only; hidden and system files are not marked (`isHidden` is still "name starts with a dot"). Needs a field in `Entry` and in the wire format.
- Listing `/\\server` (the shares of a server): done on 2026-12-12 with `NetShareEnum`.
- Recycle Bin: `SHFileOperationW` cannot take long paths (refused with "not supported" above 259 characters and for UNC) and deletes for good on drives without a bin. `IFileOperation` with `FOFX_RECYCLEONDELETE` is the proper call.
- Plugins: done on 2026-12-12 (`ProviderPlugin/PluginAccess+Windows.swift`): owner and access rules are read; only the user, SYSTEM and Administrators may be able to change the plugin's folder and program.
- A Windows build rewrites the tracked `core/Package.resolved` (Mac-only packages drop out). Restore it before committing: `git checkout core/Package.resolved`.
- The unchanged manifest could not even resolve: git cannot create the symbolic links in swift-nio's test data without Developer Mode or `core.symlinks=false`. This returns with the SFTP provider.
- Tests assume Unix paths and symbolic links in a few places.

**Effort guesses (not measured, days of work):**
| Piece | Guess | Note |
|---|---|---|
| Headless host, named `dualisd` | 0.5 | `serve --stdio` already is one |
| `Entry` attributes (hidden, system, read-only) | 1 | touches the wire format and the Mac app's Attr column |
| Recycle Bin through `IFileOperation`, share listing | 1–2 | COM from Swift, or a small C shim |
| Plugin ACL check, plugin tests | done 2026-12-12 | |
| Network-change monitor | done 2026-12-12 | `NotifyAddrChange`; not tried with a real change |
| Named pipe for `dualisctl` ↔ running app | done 2026-12-12 | `RPC/NamedPipe+Windows.swift`; `dualisd` listens unless `--no-socket` |
| Tests portable (paths, links) | 1 | |
| rclone | 0.5 | builds, needs a run |
| Archives (libarchive) | 1–2 | library from vcpkg; shim uses `fcntl`/`unlink` |
| FTP/FTPS (libcurl) | 1–2 | library from vcpkg |
| WebDAV | 2–4 | URLSession exists, but certificate pinning uses Apple's Security framework; needs another TLS hook |
| SFTP | 3–6, uncertain | Citadel sits on swift-nio, whose Windows support is incomplete; fallback libssh2 behind the same provider |
| NFS | 2–3 | vendored libnfs has a Windows port; low priority |
| SMB in userspace | 2–4 | not needed first: UNC paths work through the local provider |

**Incident:** during the session `git.exe` and the compiler programs (`swift.exe`, `swiftc.exe`, `swift-frontend.exe`, `swift-build.exe`, `clang.exe`, `lld-link.exe`) vanished from their folders at 21:25; Avira Security is the active antivirus. The owner restored them. If it happens again, exclude the Git and Swift folders and `core/.build` from scanning.

**Mac check done 2026-12-12** for everything up to commit 0e9d0fa (vendored Citadel/swift-nio-ssh, SMB, NFS, FTP changes included): core builds, 125 tests pass, the app builds and runs (see SESSION-LOG). Later core changes need the check again.

## Step 2 — after the spike
_Progress 2026-12-11: item 1 done (`dualisd`); item 2 has the solution, the RPC client and one pane listing local folders. Two panes + keyboard and copy/move/delete jobs, tabs and the navigation with volumes done; WebDAV is the first network provider on Windows; connect sheet done. Next: the rest of `STATUS.md`, then the Windows-only pieces._

1. Headless host executable in `core/` (shared, also useful on the Mac).
2. `apps/windows/`: WinUI 3 solution, RPC client, then in this order: one pane listing a local folder → two panes + keyboard → copy/move/delete jobs → tabs → navigation with volumes → connect sheet → the rest of `STATUS.md`.
3. Windows-only pieces: global hotkey, clipboard, drag and drop, shell context menu/open-with, installer (MSIX or similar).

## Rules for this work
- Everything in `AGENTS.md` applies. In addition:
- Platform differences in `core/` go behind `#if os(Windows)` / `#if canImport(...)` or a small protocol; never change Mac behaviour to make Windows compile.
- After any change in `core/`, the Mac must still pass: the owner or the Mac session runs `cd core && swift test` and `./apps/macos/scripts/make-app.sh` there. Say in the session log that this check is pending.
- Windows build output, `bin/`, `obj/` and `.build/` stay out of git.
- Passwords only in Windows Credential Manager/DPAPI; nothing secret in `%APPDATA%\Dualis` files.

## To do on Windows next (written on the Mac, 2026-12-26, version 1.2.0)
None of this has been compiled on Windows. In this order:

1. `git pull`, then `.\apps\windows\scripts\build.ps1 -Run`. Fix what does not compile and say what it was in the session log.
   - Core, Windows-only file: `core/Sources/ProviderLocal/LocalProvider+Windows.swift` (`parallelTransfers` 4, task priority). The job engine itself (`core/Sources/Operations`) is shared and tested on the Mac.
   - App: `JobRow.cs` (rewritten), the jobs panel in `MainWindow.xaml` (row 2) with `ShowJobsHeader`, `JobsHeader_Tapped`, `JobsClear_Click` in `MainWindow.xaml.cs`, `AppSettings.JobsCollapsed`. Likely trouble: the `Storyboard` named `JobsPulse` in `Grid.Resources`, the two named `Run`s in the header text, `x:Bind` of a `Brush` and of a nullable string to the tooltip.
   - Also still unbuilt from before: the "Hidden" toggle in the header, and the items STATUS lists as "Written, not built and not run".
2. `cd core; swift test --filter OperationsTests` (21 tests) on Windows.
3. Look at the jobs panel in a scratch profile (`DUALIS_HOME`), dark and light:
   - copy two large files and a folder of many small files at once: three rows, each with bar, text, speed on the right, Pause and Cancel; the header shows count, total speed, percent, time left, and its dot pulses;
   - click the header: rows fold away, header stays and keeps counting; restart keeps the choice;
   - Pause/Resume; Cancel shows "cancelling" with the button greyed, then "cancelled";
   - a copy into a folder that does not exist: the row turns orange, says "ended with problems", has no bar, the header says "1 needs a look" in orange only for these words; "Clear finished" removes it;
   - the click on "Clear finished" must not fold the panel.
4. `.\apps\windows\scripts\make-dist.ps1` for `build\Dualis-1.2.0-win-x64.zip`, if a package is wanted.
5. Update STATUS (move the lines from "written" to "works/checked"), add a SESSION-LOG entry, commit and push. Never commit `core/Package.resolved` changed by a Windows build.

