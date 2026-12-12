# Dualis — Solution Architecture

> Whiteboard of the module picture: https://claude.ai/artifact/ThWpApx6kJdoS9f3WMTj4i (private to the owner; this file stays the written source).
>
> Current picture as built (version 1.0.0, 2026-12-12; all private to the owner):
> - Overall document with the three diagrams: https://claude.ai/artifact/RBVNi5tCsnRRDef4DTffEu
> - Whiteboard, app overview: https://claude.ai/artifact/KKTroGCEtVcoCd6LFyGMF7
> - Whiteboard, architecture: https://claude.ai/artifact/N5BQ5RaN1nw9on4Mf2FkiD
> - Whiteboard, repository layout: https://claude.ai/artifact/3XVsA18ys8eyFpT2161Dop
>
> Where this file and those differ, they describe what is built; this file is the earlier proposal (it still shows a separate agent process that was not built).

Status: **proposed** (2026-12-08). "Dualis" is a working name. Open decisions are listed in
[context/DECISIONS.md](context/DECISIONS.md).

Visual design and the diagram board: https://claude.ai/artifact/TdBQJxJD2BqHa7GR4LrXWC
(sources mirrored in [`design/canvas/`](../design/canvas)).

## 1. Goals and budgets

| Goal | Budget / rule |
|---|---|
| Summon via global hotkey | window visible < 50 ms (process stays resident, window is hidden, not closed) |
| Directory listing, local | 100 000 entries on screen < 150 ms; 1 M entries without a main-thread stall |
| Keystroke to cursor move | < 1 frame (8–16 ms), independent of any I/O |
| Unreachable server | never blocks UI, never opens a dialog; volume turns pale within the connect timeout (3 s) |
| Volume mappings | permanent; restored on every launch without user action |
| Copy / move / download | always a background job; survives closing the window |

The single hard rule behind all of these: **no file-system or network call ever runs on the main thread.**

## 2. Key decision: userspace providers, not kernel mounts

Finder (and file managers that sit on top of `mount_smbfs` / NetFS) inherit the kernel's blocking
behaviour: a `stat()` on a dead SMB mount can hang the calling thread for 30–120 s, and mounts are
not restored after a restart. Dualis therefore talks to every remote target through an **in-process
userspace client** behind one provider protocol. Consequences:

- An offline server is just a provider in state `offline` — cancellable, with a timeout, invisible to the kernel.
- Mappings are plain records in our own registry, so "permanent" is trivial.
- Trade-off: other apps do not see these volumes. Optional later: "Expose in Finder" through a
  File Provider extension, or a one-click real NetFS mount for SMB/NFS.

## 3. Component overview

```mermaid
flowchart TB
  subgraph Clients
    APP["Dualis.app<br/>AppKit UI: panes, pinned tabs,<br/>settings, light/dark themes"]
    CLI["dualis CLI"]
    EXT["Other apps<br/>Shortcuts, scripts"]
  end

  subgraph AGENT["Dualis Agent — background process (login item)"]
    API["Service API<br/>XPC + JSON-RPC over Unix socket"]
    OPS["Operation Engine<br/>background job queue"]
    CACHE["Listing Cache and Search<br/>SQLite"]
    VFS["VFS Router<br/>provider protocol, connection pool"]
    REG["Volume Registry<br/>permanent mappings, state machine"]
    REACH["Reachability Monitor<br/>NWPathMonitor, back-off"]
  end

  subgraph Providers["Providers (userspace)"]
    LOCAL["Local<br/>APFS, getattrlistbulk, FSEvents"]
    SSH["SSH<br/>SFTP, SCP"]
    NET["Native network<br/>SMB, NFS, FTP, FTPS, WebDAV"]
    RCLONE["rclone bridge<br/>S3, cloud drives, long tail"]
  end

  SEC["Keychain + config store<br/>secrets in Keychain only"]

  APP --> API
  CLI --> API
  EXT --> API
  API --> OPS & CACHE & VFS & REG
  REACH --> REG
  VFS --> LOCAL & SSH & NET & RCLONE
  Providers --> SEC
```

### Processes

| Process | Role | Why separate |
|---|---|---|
| **Dualis.app** | UI only. Hidden instead of quit, so the hotkey shows a warm window. | Keeps the UI thread free of I/O by construction. |
| **Dualis Agent** | Owns connections, the volume registry, the job queue and the cache. Registered as a login item (`SMAppService`). | Transfers and connections survive window close and UI crashes; one owner for connection pools. |
| **dualis CLI** | Thin client of the service API. | Automation; proves the core is usable as a service. |

For milestone M0–M1 the agent modules run **in-process** inside the app behind the same Swift
protocol; the XPC split is switched on in M2. The module boundary is identical in both modes.

## 4. Modules (Swift packages)

| Package | Responsibility | Depends on |
|---|---|---|
| `DualisKit` | Shared value types: `VFSPath`, `Entry`, `VolumeID`, `JobID`, errors. No I/O. | — |
| `VFSCore` | `FileProvider` protocol, router, connection pool, cancellation and timeouts. | DualisKit |
| `ProviderLocal` | `getattrlistbulk` listing, FSEvents watching, clonefile/copyfile, Trash. | VFSCore |
| `ProviderSSH` | SFTP + SCP (libssh2 or swift-nio-ssh), host-key pinning, agent and key auth. | VFSCore |
| `ProviderSMB` | SMB 2/3 via AMSMB2 (libsmb2); a volume is a server, shares are its top-level folders. | VFSCore |
| `ProviderWebDAV` | WebDAV over URLSession; certificate pinning on first use. | VFSCore |
| `ProviderFTP` | FTP and FTPS on the system libcurl (via `CCurlShim`). | VFSCore |
| `ProviderNFS` | NFS v3/v4 on vendored libnfs (`core/Vendor/CNFS`), AUTH_SYS only. | VFSCore |
| `ProviderRclone` | Bridge to `rclone rcd` for S3, cloud drives and everything else. | VFSCore |
| `ProviderArchive` | Archives as read-only folders via the system libarchive (zip, 7z, tar.*, rar, iso). | VFSCore |
| `Volumes` | Volume registry, persistence, state machine, reachability monitor. | VFSCore |
| `Operations` | Job queue: copy, move, delete, pack, sync; pause, resume, speed limit, conflict policy. | VFSCore |
| `Index` | Listing cache (SQLite/GRDB), find-files, duplicate finder, optional Spotlight fast path. | VFSCore |
| `Tools` | Multi-rename engine, directory sync planner, compare-by-content, checksums. | VFSCore |
| `RPC` | JSON-RPC 2.0 peer, owner-only Unix socket, wire types. | VFSCore |
| `ProviderPlugin` | Out-of-process providers over stdin/stdout, plugin registry, Swift plugin SDK. | VFSCore, RPC |
| `ServiceAPI` | Service protocol, JSON method table, socket server (see [HEADLESS.md](HEADLESS.md)). | all of the above |
| `dualisctl` | Command line client and headless host. | ServiceAPI |
| `DualisUI` | AppKit window, panes, tabs, Lister (F3), settings, themes, hotkey, command palette. | ServiceAPI client only |

`DualisUI` never imports a provider. Everything it needs goes through `ServiceAPI`, which is what
makes the core reusable by other applications.

### The provider contract

```swift
protocol FileProvider: Sendable {
    var capabilities: Capabilities { get }            // random access, server-side copy, permissions, …
    func connect(deadline: Duration) async throws
    func list(_ path: VFSPath) -> AsyncThrowingStream<[Entry], Error>   // batched, cancellable
    func stat(_ path: VFSPath) async throws -> Entry
    func read(_ path: VFSPath, range: Range<UInt64>?) -> AsyncThrowingStream<Data, Error>
    func write(_ path: VFSPath, resumeAt: UInt64?) async throws -> WriteHandle
    func mkdir(_ path: VFSPath) async throws
    func move(_ from: VFSPath, to: VFSPath) async throws
    func remove(_ path: VFSPath, recursive: Bool) async throws
}
```

Listing is a stream of batches so the first screen paints while a large or slow directory is still
arriving. Every call takes part in structured cancellation: leaving a folder cancels its listing.

## 5. Volume lifecycle (permanent mappings, pale offline state)

```mermaid
stateDiagram-v2
  [*] --> Unknown: loaded from registry at launch
  Unknown --> Connecting: lazy probe (background)
  Connecting --> Online: handshake ok
  Connecting --> Offline: timeout / refused / no route
  Connecting --> NeedsAuth: credentials rejected
  Online --> Offline: I/O error or path change
  Offline --> Connecting: back-off timer or network change
  NeedsAuth --> Connecting: user signs in
  Online --> [*]: user removes volume
```

- Registry file: `~/Library/Application Support/Dualis/volumes.json` (no secrets; a Keychain item reference only).
- Launch never waits for a volume. All volumes start `Unknown`, are drawn immediately, and are probed in parallel.
- `Offline` is a **visual state only**: pale, italic, hollow dot. No alert, no modal, no log spam in the UI.
- Re-probe triggers: exponential back-off (5 s → 5 min cap) and `NWPathMonitor` events (Wi-Fi change, VPN up/down).
- Entering an offline volume shows the last cached listing read-only; queued jobs targeting it pause and resume on their own.
- Only `NeedsAuth` ever asks for attention, and only as a badge on the volume.

## 6. Background operations

- Every copy, move, delete, pack or download is a `Job` in the Operation Engine; the UI only submits and observes.
- Jobs are persisted (SQLite journal), so they resume after a crash or reboot where the protocol allows (offset resume on SFTP/FTP/HTTP).
- Per-volume concurrency limits; configurable parallel transfers; pause, resume, reorder, speed limit.
- Conflict policy is decided up front or deferred: conflicts are collected and asked once at the end, not per file mid-run.
- Remote-to-remote copies stream through the agent; server-side copy/FXP is used when both sides support it.
- Progress is an event stream on the service API: the toolbar indicator, the transfers panel, the menu-bar item and the CLI all read the same stream.

## 7. UI architecture

- **AppKit**, not SwiftUI, for the panes: view-based `NSTableView` with fixed row height, cell reuse and
  a flat in-memory row model gives predictable scrolling at 1 M rows. SwiftUI is used for Settings and sheets.
- **Row model**: struct-of-arrays snapshot per directory (names in one contiguous buffer); sort and quick-filter run off-main and swap in atomically.
- **Global hotkey**: Carbon `RegisterEventHotKey` (no Accessibility permission needed), user-recordable in Settings; same key toggles hide.
- **Themes**: semantic colour tokens with Dark, Light and Match-system; UI font and file-list font/size are settings, plus live ⌘+ / ⌘− zoom.
- **Tabs**: per-pane tab model persisted in `session.json`; pinned tabs are restored permanently, are not closable with ⌘W, and can be locked to their folder.
- **Terminal here (F9)**: opens the configured terminal (Terminal, iTerm2, Ghostty, Warp or a custom command) in the folder under the cursor, else the pane's folder. On SSH volumes it opens `ssh -t user@host 'cd <path>; exec $SHELL -l'`.
- **Keyboard first**: every action is a named command with a rebindable shortcut and appears in the command palette; Total Commander defaults (F3–F8, Space/Insert marking, type-ahead) ship as the default keymap.

## 8. Security

- Secrets (passwords, key passphrases, OAuth tokens) live **only in the macOS Keychain**; config files hold a reference.
- SSH host keys are pinned on first use and verified afterwards; a changed key puts the volume in `NeedsAuth`, never silently reconnects.
- FTP (plain) is supported but flagged as unencrypted in the connect sheet and the sidebar.
- The JSON-RPC socket lives in the user's Application Support directory with mode `0600` and checks the peer UID; XPC connections are restricted by code-signing requirement.
- Distribution: Developer ID + notarization, hardened runtime, **not sandboxed** (a file manager needs Full Disk Access; the sandbox would block the core use case).
- Third-party plugins (later) run out of process with the provider protocol over XPC, so a plugin crash or hang cannot take down the agent.

## 9. Test strategy

| Layer | How |
|---|---|
| Core logic (rename rules, sync planner, conflict policy, state machine) | Swift Testing unit tests against an in-memory `FileProvider` |
| Provider contract | One shared conformance suite run against every provider; remote ones against Docker containers (Samba, OpenSSH, vsftpd, nginx-dav, MinIO) |
| Offline behaviour | Fault-injection provider (drop, stall, slow) asserts: no main-thread wait, state reaches `Offline` within the timeout, jobs pause and resume |
| Performance | Benchmarks with generated trees (10 k / 100 k / 1 M entries) gated against the budgets in section 1 |
| UI | Keyboard-driven XCUITest smoke flows for the F-key operations; snapshot tests for both themes |

## 10. Milestones

| # | Scope | Exit criterion |
|---|---|---|
| M0 | Package skeleton, dual panes on the local provider, tabs, themes, hotkey, settings | Summon and listing budgets met |
| M1 | Operation Engine (copy/move/delete/new folder), background queue, Lister, terminal-here | A 10 GB copy runs while the panes stay responsive |
| M2 | Agent split (XPC), Volume Registry, SFTP/SCP + SMB, ⌘K sheet, pale offline state | Unplug the network: no dialog, volumes go pale and recover |
| M3 | FTP/FTPS, WebDAV, NFS, rclone bridge, archives as folders | Provider conformance suite green for all |
| M4 | Find files, multi-rename, directory sync, compare, checksums | Feature-scope board covered |
| M5 | CLI and JSON-RPC, plugin host, Finder exposure (optional) | Core usable headless by another app |
