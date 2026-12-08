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
