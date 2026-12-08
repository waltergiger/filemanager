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
