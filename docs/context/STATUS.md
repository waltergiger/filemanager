# Status

_Last updated: 2026-12-08_

- **Phase:** M0, M1 and the first half of M2 implemented. Next: SMB provider, then FTP/FTPS/WebDAV and the rclone bridge (M3); the XPC agent split is deferred (see D11).
- **Works (M0):** dual panes, bulk local listing, sorting, marking, type-ahead, tabs with permanent pinning, session restore, dark/light/system themes, font and size settings, configurable global hotkey, terminal-here (F9).
- **Works (M1):** background Operation Engine: copy (F5), move (F6), Trash (F8), permanent delete (⇧F8), new folder (F7), conflict policies, pause/resume/cancel, transfers strip, Lister (F3), edit (F4).
- **Works (M2 so far):** permanent volumes in `volumes.json`, restored and probed in the background at launch; state machine unknown → connecting → online / offline / needs sign-in; 3 s connect deadline; quiet retry with back-off (5 s, 15 s, 60 s, 5 min) and on network change; offline volumes shown pale and italic, never a dialog; last known listing shown read-only while offline; SFTP provider (key file or password, host key pinned on first use); secrets in the Keychain only; ⌘K connect sheet with URL paste and connection test; panes, tabs and sessions work on remote volumes; copy/move/delete between local and SFTP go through the same engine.
- **Measured:** 100 000 local entries listed in 75 ms (debug build).
- **Tests:** 35 passing. SFTP integration tests need a server: `DUALIS_SFTP_TEST=host:port:user:keyPath:remoteDir swift test` (they are skipped without it). They were run against a temporary key-only `sshd` on 127.0.0.1.
- **Checked in the running app (M2):** live volume shows a green dot and lists over SFTP; unreachable volume shows pale without any dialog; stopping the server turns volume and pane pale; restarting it brings both back without user action; remote tab is restored after an app restart; ⌘K sheet renders.
- **Not yet checked in the running app:** adding a volume through the ⌘K sheet end to end, password sign-in and the Keychain round trip, copy between local and remote from the UI, reconnect/remove from the sidebar menu, needs-sign-in state, plus the open items from M0/M1 (global hotkey, Settings window, F4/F6/F7/F8, pause/cancel buttons).
- **Known gaps:** SMB, FTP, FTPS and WebDAV are selectable in the sheet but have no provider yet; no SCP-only mode (SSH volumes use the SFTP subsystem); no ssh-agent sign-in; jobs touching a volume that goes offline fail with an error instead of pausing; jobs are not persisted; remote files cannot be opened or edited in place; no Trash on remote volumes (delete is permanent and says so); terminal on a remote volume opens an SSH session but does not change into the folder; listing is shown when complete, not streamed.
- **Open with owner:** final product name; default hotkey (currently ⌥Space).
- **Repo:** `origin` = Gitea `wgi/filemanager`, branch `main`.
