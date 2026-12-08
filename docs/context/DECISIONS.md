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
| D11 | 2026-12-08 | XPC agent split deferred; the core keeps running in-process behind `ServiceAPI` | accepted for now | A login-item agent with a Mach service needs a signed bundle (Developer ID); the module boundary is already enforced at compile time, so the split is mechanical later |
| D12 | 2026-12-08 | SSH/SFTP via the Citadel package (swift-nio-ssh), not libssh2 | accepted | Pure Swift, async, no C build; trade-off: no ssh-agent support and fewer legacy ciphers |
| D13 | 2026-12-08 | Host keys are pinned on first use; a changed key puts the volume in needs-sign-in and is never retried automatically | accepted | Silent reconnect to a server with a new identity would defeat host verification |
| D14 | 2026-12-08 | A volume that is not online fails requests immediately with `.offline`; only the background probe ever waits on the network | accepted | Guarantees no pane or job can block on a dead server |
| D15 | 2026-12-08 | SMB via the AMSMB2 package (libsmb2), linked dynamically and shipped inside the app bundle | accepted | Userspace SMB 2/3 with no kernel mount; dynamic linking keeps the LGPL terms of libsmb2 satisfiable; trade-off: NTLM only, no Kerberos, no server-side copy yet |
| D16 | 2026-12-08 | SMB encryption is an explicit per-volume switch, off by default; there is no silent fallback when it is on | accepted for now | Older NAS firmware lacks SMB 3; a fallback would be a downgrade path. Known limit: NTLM cannot authenticate the server, so on an untrusted network an impostor can collect the challenge response — use SMB only on trusted networks or over a VPN/Tailscale |
| D17 | 2026-12-08 | An SMB volume is a server, not a share: the first path component selects the share | accepted | One permanent mapping covers a whole NAS; shares appear as folders |
