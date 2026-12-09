# Dualis — macOS dual-pane file manager

Working name "Dualis". A Total Commander-class file manager for macOS: very fast, summoned by a
global hotkey, permanent volume mappings (SMB, SFTP, SCP, FTP/S, WebDAV, NFS, S3, cloud), silent
pale state for unreachable volumes.

## Start of session
1. `git pull` (once a remote exists).
2. Read `docs/context/STATUS.md` and the latest entry in `docs/context/SESSION-LOG.md`.

## Where things are
- `docs/ARCHITECTURE.md` — solution architecture (proposed).
- `docs/HEADLESS.md` — CLI, JSON-RPC methods, plugin protocol.
- `docs/context/` — STATUS, DECISIONS, SESSION-LOG, ENVIRONMENT, PROJECT.
- `design/canvas/` — sources of the visual design boards (mirror of the Claude design canvas).

## Build and test
- `swift build`, `swift test`, `./scripts/make-app.sh` (creates `build/Dualis.app`), `./scripts/make-dmg.sh` (disk image for other Macs).
- Targets: `DualisKit` (types) → `VFSCore` (provider protocol) → `ProviderLocal`; `ProviderSFTP`; `ProviderSMB`; `ProviderWebDAV`; `ProviderFTP` (+ `CCurlShim`); `ProviderRclone`; `ProviderNFS` (+ local package `Vendor/CNFS`, vendored libnfs); `ProviderArchive` (+ `CArchiveShim`); `Volumes` (permanent mappings, offline state machine, Keychain); `Operations` (background job engine); `Tools` (find, multi-rename, sync planner, compare, checksums); `RPC` (JSON-RPC peer, Unix socket); `ProviderPlugin` (out-of-process providers, plugin SDK) + `dualis-plugin-memory` (sample); `PaneCore` (sorting, settings, session); `ServiceAPI` (the UI's only door to the core, plus the JSON method table and socket); `dualisctl` (CLI); `DualisApp` (AppKit).

## Rules
- No file-system or network call on the main thread, ever.
- UI talks to the core only through `ServiceAPI`; it never imports a provider.
- Secrets only in the macOS Keychain, never in config or code.
- Dark mode is the default; every screen must also work in light mode.
- Minimal comments: non-obvious WHY only. Document the intent of security checks.

## End of session
Update STATUS.md, add a SESSION-LOG entry, record new decisions in DECISIONS.md, commit and push.
