# Windows version — brief for the Windows session

_Written 2026-12-10 on the Mac. Nothing here has been compiled or run on Windows; every statement about Windows is an expectation to verify._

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

## Step 2 — after the spike
1. Headless host executable in `core/` (shared, also useful on the Mac).
2. `apps/windows/`: WinUI 3 solution, RPC client, then in this order: one pane listing a local folder → two panes + keyboard → copy/move/delete jobs → tabs → navigation with volumes → connect sheet → the rest of `STATUS.md`.
3. Windows-only pieces: global hotkey, clipboard, drag and drop, shell context menu/open-with, installer (MSIX or similar).

## Rules for this work
- Everything in `AGENTS.md` applies. In addition:
- Platform differences in `core/` go behind `#if os(Windows)` / `#if canImport(...)` or a small protocol; never change Mac behaviour to make Windows compile.
- After any change in `core/`, the Mac must still pass: the owner or the Mac session runs `cd core && swift test` and `./apps/macos/scripts/make-app.sh` there. Say in the session log that this check is pending.
- Windows build output, `bin/`, `obj/` and `.build/` stay out of git.
- Passwords only in Windows Credential Manager/DPAPI; nothing secret in `%APPDATA%\Dualis` files.
