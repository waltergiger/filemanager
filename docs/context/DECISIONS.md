# Decisions

| # | Date | Decision | Status | Why |
|---|---|---|---|---|
| D1 | 2026-12-08 | Remote targets via in-process userspace providers, not kernel mounts | proposed | Kernel mounts block on dead servers and are not restored after restart; this is the root cause of the Finder pain |
| D2 | 2026-12-08 | Swift 6 + AppKit (`NSTableView`) for panes; SwiftUI only for Settings and sheets | proposed, needs owner confirmation | Predictable performance at 1 M rows and instant summon; trade-off is macOS-only code |
| D3 | 2026-12-08 | Core runs in a background agent (login item) behind XPC + JSON-RPC | proposed | Transfers survive window close; core is reusable as a service |
| D4 | 2026-12-08 | Hybrid protocols: native libraries for SMB/SFTP/SCP/FTP/WebDAV/NFS, rclone bridge for S3 and cloud | proposed, needs owner confirmation | Native gives low latency on the daily protocols; rclone covers the long tail without writing 70 clients |
| D5 | 2026-12-08 | Not sandboxed; Developer ID + notarization | proposed | A file manager needs Full Disk Access |
| D6 | 2026-12-08 | Secrets only in Keychain | accepted | Owner's standing security rule |
