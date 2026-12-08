# Decisions

| # | Date | Decision | Status | Why |
|---|---|---|---|---|
| D1 | 2026-12-08 | Remote targets via in-process userspace providers, not kernel mounts | proposed | Kernel mounts block on dead servers and are not restored after restart; this is the root cause of the Finder pain |
| D2 | 2026-12-08 | Swift 6 + AppKit (`NSTableView`) for panes; SwiftUI only for Settings and sheets | accepted 2026-12-08 | Predictable performance at 1 M rows and instant summon; trade-off is macOS-only code |
| D3 | 2026-12-08 | Core runs in a background agent (login item) behind XPC + JSON-RPC | proposed | Transfers survive window close; core is reusable as a service |
| D4 | 2026-12-08 | Hybrid protocols: native libraries for SMB/SFTP/SCP/FTP/WebDAV/NFS, rclone bridge for S3 and cloud | accepted 2026-12-08 | Native gives low latency on the daily protocols; rclone covers the long tail without writing 70 clients |
| D5 | 2026-12-08 | Not sandboxed; Developer ID + notarization | proposed | A file manager needs Full Disk Access |
| D6 | 2026-12-08 | Secrets only in Keychain | accepted | Owner's standing security rule |
| D7 | 2026-12-08 | Single SwiftPM package; app bundle built by `scripts/make-app.sh`, no Xcode project | accepted | Keeps the build scriptable and the module graph explicit |
| D8 | 2026-12-08 | UI imports only `ServiceAPI`, `PaneCore`, `DualisKit`; error and place types are re-exported through `ServiceAPI` | accepted | Enforces the service boundary at compile time ahead of the XPC split |
| D9 | 2026-12-08 | Provider I/O is positional and stateless (`read(offset,length)`, `write(offset,data)`), not a stream | accepted | Natural back-pressure, resumable at an offset, maps to SFTP and HTTP range requests |
| D10 | 2026-12-08 | Conflict policy is chosen up front per job (skip / overwrite / keep both); F8 uses the Trash, ⇧F8 deletes permanently | accepted | No dialogs in the middle of a background job; destructive path needs a deliberate modifier |
