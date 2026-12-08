# Status

_Last updated: 2026-12-08_

- **Phase:** M0 and M1 implemented. Next is M2 (agent split over XPC, Volume Registry, SFTP/SCP and SMB providers, ⌘K sheet, pale offline state).
- **Works (M0):** dual panes on the local provider, bulk listing via `getattrlistbulk`, column sorting, marking (Space), type-ahead, tabs with permanent pinning, session restore, dark/light/system themes, font and size settings, configurable global hotkey, terminal-here (F9), sidebar with favourites and local volumes.
- **Works (M1):** Operation Engine with a background job queue (two jobs in parallel): copy (F5), move (F6), delete to Trash (F8) or permanently (⇧F8), new folder (F7); conflict policy skip / overwrite / keep both; pause, resume, cancel; transfers strip with progress; panes refresh when a job ends; Lister (F3, text and hex); edit in the default text editor (F4).
- **Measured:** 100 000 entries listed in 75 ms (debug build); budget is 150 ms.
- **Tests:** 24 passing (`swift test`), 9 of them for the engine, including the chunked cross-volume path through a stream-only test provider.
- **Checked in the running app:** dark and light rendering, Enter navigation, session restore, pinned-tab mark, F5 copy of a folder with confirmation sheet and pane refresh, transfers strip result, Lister window.
- **Not yet checked in the running app:** global hotkey, Settings window, pin/unpin and tab-close rules, terminal-here, F4, F6, F7, F8, pause/cancel buttons, header-click sorting.
- **Known gaps:** jobs are not persisted across restarts (the journal comes with the agent in M2); pause takes effect between files for same-volume copies (mid-file only on the chunked path); folder dates and attributes are not carried over (files are); overwrite never replaces a whole folder; no in-place rename (⇧F6) yet; pane divider fixed at 50/50; no FSEvents auto-refresh; app bundle unsigned.
- **Open with owner:** final product name; default hotkey (currently ⌥Space).
- **Repo:** `origin` = Gitea `wgi/filemanager`, branch `main`.
