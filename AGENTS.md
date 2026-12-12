# Dualis — macOS dual-pane file manager

Working name "Dualis". A Total Commander-class file manager for macOS: very fast, summoned by a
global hotkey, permanent volume mappings (SMB, SFTP, SCP, FTP/S, WebDAV, NFS, S3, cloud), silent
pale state for unreachable volumes.

## Start of session
1. `git pull` (once a remote exists).
2. Read `docs/context/STATUS.md` and the latest entry in `docs/context/SESSION-LOG.md`.

## Where things are
- `docs/ARCHITECTURE.md` — solution architecture as built (1.0.0), with links to the diagrams.
- `docs/HEADLESS.md` — CLI, JSON-RPC methods, plugin protocol.
- `docs/context/` — STATUS, DECISIONS, SESSION-LOG, ENVIRONMENT, PROJECT.
- `design/canvas/` — sources of the visual design boards (mirror of the Claude design canvas).

## Repo layout
- `core/` — Swift package `DualisCore`, shared by every front end: all modules up to `ServiceAPI`, `dualisctl`, the sample plugin, all tests. No UI code.
- `apps/macos/` — the AppKit app (own Swift package, depends on `../../core`) and its build scripts.
- `apps/windows/` — the Windows front end (planned). **On Windows, read `docs/context/WINDOWS.md` first.**
- `docs/`, `design/`, `VERSION` — shared.

## Build and test
- Core: `cd core && swift build && swift test`.
- Mac app: `./apps/macos/scripts/make-app.sh` (creates `build/Dualis.app`), `./apps/macos/scripts/make-dmg.sh` (disk image for other Macs).
- Core targets: `DualisKit` (types) → `VFSCore` (provider protocol) → `ProviderLocal`; `ProviderSFTP`; `ProviderSMB`; `ProviderWebDAV`; `ProviderFTP` (+ `CCurlShim`); `ProviderRclone`; `ProviderNFS` (+ local package `core/Vendor/CNFS`, vendored libnfs); `ProviderArchive` (+ `CArchiveShim`); `Volumes` (permanent mappings, offline state machine, secret store); `Operations` (background job engine); `Tools` (find, multi-rename, sync planner, compare, checksums); `RPC` (JSON-RPC peer, Unix socket); `ProviderPlugin` (out-of-process providers, plugin SDK) + `dualis-plugin-memory` (sample); `PaneCore` (sorting, settings, session, pane rules); `ServiceAPI` (a front end's only door to the core, plus the JSON method table and socket); `dualisctl` (CLI).
- macOS target: `DualisApp` (AppKit) in `apps/macos/Sources/DualisApp`.

## Rules
- No file-system or network call on the main thread, ever.
- A front end talks to the core only through `ServiceAPI`; it never imports a provider. Platform code stays in its `apps/<platform>/` folder; `core/` changes must keep the Mac build and all tests green.
- Secrets only in the platform's secret store (macOS Keychain, Windows Credential Manager), never in config or code.
- Dark mode is the default; every screen must also work in light mode.
- Minimal comments: non-obvious WHY only. Document the intent of security checks.

## End of session
Update STATUS.md, add a SESSION-LOG entry, record new decisions in DECISIONS.md, commit and push.
