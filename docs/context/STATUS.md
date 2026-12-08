# Status

_Last updated: 2026-12-08_

- **Phase:** M0 implemented. Next is M1 (Operation Engine: copy, move, delete, new folder, background queue, Lister).
- **Works (M0):** dual panes on the local provider, bulk listing via `getattrlistbulk`, sorting by column, marking (Space), type-ahead, tabs with permanent pinning, session restore, dark/light/system themes, font and size settings, configurable global hotkey, terminal-here (F9), sidebar with favourites and local volumes.
- **Measured:** 100 000 entries listed in 75 ms (debug build, APFS, Apple silicon); budget is 150 ms.
- **Tests:** 15 passing (`swift test`). Benchmark: `DUALIS_BENCH=1 swift test`.
- **Checked in the running app:** window renders in dark and light, Enter navigates into a folder, session restores.
- **Not yet checked in the running app:** global hotkey, Settings window, pin/unpin, tab close rules, terminal-here, Tab pane switch, sorting clicks.
- **Known gaps in M0:** pane divider is fixed at 50/50; F3-F8 and ⌘K only show a status note; no FSEvents auto-refresh (⌘R refreshes); listing is collected fully before display (streaming display comes with M2); app bundle is unsigned.
- **Open with owner:** final product name; default hotkey (currently ⌥Space).
- **Repo:** `origin` = Gitea `wgi/filemanager`, branch `main`.
