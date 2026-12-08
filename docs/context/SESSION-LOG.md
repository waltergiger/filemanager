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
