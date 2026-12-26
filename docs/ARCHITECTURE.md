# Dualis — Solution Architecture

Status: **as built**, version 1.0.0 (2026-12-12). "Dualis" is a working name. This file replaces the
proposal of 2026-12-08; what was proposed and not built is listed in [section 11](#11-proposed-and-not-built).
Decisions (D-numbers) are in [context/DECISIONS.md](context/DECISIONS.md), the feature list and known
gaps in [context/STATUS.md](context/STATUS.md).

Pictures (private to the owner):
- Overall document with three diagrams: https://claude.ai/artifact/RBVNi5tCsnRRDef4DTffEu
- Whiteboards: [app overview](https://claude.ai/artifact/KKTroGCEtVcoCd6LFyGMF7) ·
  [architecture](https://claude.ai/artifact/N5BQ5RaN1nw9on4Mf2FkiD) ·
  [repository layout](https://claude.ai/artifact/3XVsA18ys8eyFpT2161Dop)
- Visual design board: https://claude.ai/artifact/TdBQJxJD2BqHa7GR4LrXWC (sources in [`design/canvas/`](../design/canvas))

## 1. Goals and rules

| Goal | Rule | State |
|---|---|---|
| Fast listing | 100 000 local entries on screen < 150 ms | measured 75 ms (debug build, Mac) |
| Keystroke to cursor move | independent of any I/O | holds by construction (rule below) |
| Unreachable server | never blocks the UI, never opens a dialog; the volume turns pale within 3 s | built |
| Volume mappings | permanent; restored on every launch without user action | built |
| Copy / move / delete | always a background job | built |
| Summon by global hotkey | one key shows and hides the window | built on both systems; the 50 ms budget was not measured |

The one hard rule behind these: **no file-system or network call ever runs on the main thread.**

## 2. Key decision: userspace providers, not system mounts

File managers that sit on mounted network drives inherit the system's blocking behaviour: a `stat()`
on a dead SMB mount can hang the calling thread for a minute or more, and mounts do not come back
after a restart. Dualis talks to every remote target through its own client behind one provider
protocol.

- An offline server is a provider in state `offline`: cancellable, with a deadline, invisible to the kernel.
- Mappings are plain records in our own file, so "permanent" needs nothing from the system.
- Trade-off: other apps do not see these volumes. Finder exposure was deferred (D30).
- One exception: SMB on Windows uses Windows' own SMB client (D51), reached through the local provider.

## 3. Components

```mermaid
flowchart TB
  MAC["macOS app<br/>AppKit, Swift<br/>apps/macos"]
  WIN["Windows app<br/>WinUI 3, C#<br/>apps/windows"]
  CLI["dualisctl<br/>other programs, scripts"]

  subgraph CORE["core/ — Swift package DualisCore, no UI"]
    API["ServiceAPI<br/>DualisService protocol + JSON-RPC method table"]
    VOL["Volumes<br/>mappings, state machine, secret store"]
    OPS["Operations<br/>background jobs"]
    TOOLS["Tools<br/>find, multi-rename, sync, compare, checksums"]
    RPC["RPC<br/>JSON-RPC peer, socket, named pipe"]
    PLUG["ProviderPlugin<br/>volume types as programs"]
    VFS["VFSCore<br/>FileProvider protocol"]
    PROV["Providers<br/>Local · SFTP · SMB · WebDAV · FTP/FTPS · NFS · rclone · Archive · Plugin"]
  end

  SEC["Keychain (macOS)<br/>Credential Manager (Windows)"]

  MAC -->|"in-process call"| API
  WIN -->|"JSON-RPC over stdio, child process dualisd"| API
  CLI -->|"JSON-RPC over Unix socket / named pipe"| API
  API --> VOL & OPS & TOOLS & PLUG
  API -.-> RPC
  VOL & OPS & TOOLS & PLUG --> VFS --> PROV
  VOL --> SEC
```

A front end holds user interface only. It reaches the core through `ServiceAPI` and never imports a
provider. The same methods are available as a Swift protocol (`DualisService`, implemented by
`InProcessService`) and as JSON-RPC (`ServiceDispatcher`, see [HEADLESS.md](HEADLESS.md)).

### Processes

| Process | Role |
|---|---|
| **Dualis.app** (macOS) | UI and core in one process. Calls `InProcessService` directly and serves the same core on an owner-only Unix socket for `dualisctl` and other programs. |
| **Dualis.exe** (Windows) | UI only. Starts `dualisd` as a child and speaks JSON-RPC over the child's standard input and output (D46, D47). |
| **dualisd** | The core as a headless process. Exits when its input closes. On Windows it also listens on a per-user named pipe unless started with `--no-socket`. |
| **dualisctl** | Command line. Uses a running Dualis through the socket or pipe; without one it runs the core itself. `dualisctl serve` hosts the core without the app. |
| **rclone rcd** | Started by the rclone provider on loopback with a random password per launch. |
| **Plugins** | One process per plugin volume type, JSON-RPC over its standard input and output. |

## 4. Modules

All in `core/` (`core/Package.swift`), except the two front ends.

| Target | Responsibility | Depends on |
|---|---|---|
| `DualisKit` | Shared value types: `VFSPath`, `Entry`, errors. No I/O. | — |
| `VFSCore` | `FileProvider` protocol, connect and reachability helpers, deadlines. | DualisKit |
| `ProviderLocal` | Local disks. macOS: bulk listing, clone/copy, Trash. Windows: Win32 calls, long paths, Recycle Bin, UNC. | VFSCore |
| `ProviderSFTP` | SFTP on Citadel (swift-nio-ssh); password or key file; host key pinned on first use. | VFSCore |
| `ProviderSMB` | macOS: SMB 2/3 in userspace (AMSMB2). Windows: the system's SMB client (D51). A volume is a server; shares are its top-level folders. | VFSCore |
| `ProviderWebDAV` | WebDAV on URLSession; certificate pinned on first use (macOS only). | VFSCore |
| `ProviderFTP` | FTP and FTPS on libcurl through `CCurlShim`. | VFSCore |
| `ProviderNFS` | NFS v3/v4 on vendored libnfs (`core/Vendor/CNFS`), AUTH_SYS only (D33). | VFSCore |
| `ProviderRclone` | Bridge to a private `rclone rcd` for S3, cloud drives and the rest. | VFSCore |
| `ProviderArchive` | Archives as read-only folders on libarchive through `CArchiveShim`. | VFSCore |
| `ProviderPlugin` | Out-of-process providers, plugin discovery, Swift plugin SDK; sample `dualis-plugin-memory`. | VFSCore, RPC |
| `Volumes` | Permanent mappings (`volumes.json`), state machine, retry, last known listing, secret store, server history. | VFSCore |
| `Operations` | Job engine: copy, move, delete; pause, resume, cancel; conflict policy. | VFSCore |
| `Tools` | Find files, multi-rename, sync planner, compare by content, checksums. | VFSCore |
| `RPC` | JSON-RPC 2.0 peer, Unix socket, Windows named pipe, wire types. | VFSCore |
| `PaneCore` | UI rules without UI: sorting, settings, session and tabs, drop rules, tab wrapping. | DualisKit |
| `ServiceAPI` | `DualisService`, `InProcessService`, `ServiceDispatcher`, socket and stdio hosts. | all of the above except PaneCore |
| `dualisctl`, `dualisd` | Command line client and headless host. | ServiceAPI |
| `DualisApp` (`apps/macos`) | AppKit window, panes, tabs, navigation, sheets, settings, hotkey. | ServiceAPI, PaneCore, DualisKit |
| `Dualis` (`apps/windows`) | WinUI 3 window with the same parts; `Core/` holds the JSON-RPC client. | `dualisd` at run time only |

`PaneCore` is linked by the Mac app. The Windows app is C# and keeps its own session and tab model
with the same rules.

### The provider contract

```swift
public protocol FileProvider: Sendable {
    func list(_ path: String) -> AsyncThrowingStream<[Entry], Error>   // batched
    func stat(_ path: String) async throws -> Entry
    func mkdir(_ path: String) async throws
    func remove(_ path: String) async throws        // one item; recursion is the job engine's
    func trash(_ path: String) async throws
    func rename(_ from: String, to: String) async throws
    func read(_ path: String, offset: Int64, length: Int) async throws -> Data
    func write(_ path: String, offset: Int64, data: Data) async throws
    func finishWrite(_ path: String, commit: Bool) async throws
    func setModified(_ path: String, to time: Double) async throws
    func copyNative(_ from: String, to: String, onBytes: …, isCancelled: …) async throws -> Bool
}

public protocol ConnectableProvider: FileProvider {
    func connect() async throws -> String?          // fingerprint of the accepted server identity
    func disconnect() async
}
```

Listing is a stream of batches, so the first screen paints while a large or slow folder is still
arriving. Reads and writes are positional and stateless. Recursion, progress and cancellation live
in one place, the job engine, which is why `remove` takes one item only. Tools use nothing but this
contract and therefore work on any mix of volumes.

## 5. Volume lifecycle

```mermaid
stateDiagram-v2
  [*] --> unknown: loaded from volumes.json at launch
  unknown --> connecting: probe in the background
  connecting --> online: handshake ok
  connecting --> offline: deadline (3 s) / refused / no route
  connecting --> needsAuth: sign-in or server identity rejected
  online --> offline: I/O error or network change
  offline --> connecting: retry timer or network change
  needsAuth --> connecting: user signs in
  online --> [*]: user removes the volume
```

- Mappings: `volumes.json` in the support folder (`~/Library/Application Support/Dualis`, `%APPDATA%\Dualis`). No secrets in it.
- Launch never waits for a volume. All start `unknown`, are drawn at once and are probed in parallel.
- `offline` is a visual state only: pale, italic, hollow dot. No alert, no modal.
- Retry: 5 s, 15 s, 60 s, then every 5 min, and on a network change.
- Entering an offline volume shows the last known listing read-only.
- Only `needsAuth` asks for attention.
- A volume may carry a name of its own, shown with ` *` (D44). The connect sheet remembers favourites and the five servers used last in `servers.json`, without secrets (D43).

## 6. Background operations

- Every copy, move and delete is a job in `OperationEngine`; a front end only submits and observes.
- Job states: queued, running, paused, finished, cancelled. Conflict policy is chosen up front: skip, overwrite or keep both.
- Progress is one stream of job snapshots; the transfers strip, `dualisctl jobs` and RPC subscribers read the same stream.
- Since 2026-12-26 (D62): up to 8 jobs at once, several files of a job at once where both providers allow it, one chunk of read-ahead, and a speed (bytes and items per second) in every snapshot.
- Copies between two volumes stream through the core; `copyNative` is used when both ends are on one provider that has a fast path.
- Copies keep the source's modification time where the protocol allows.
- Sync turns its plan into ordinary jobs.
- Jobs are held in memory. They are not written to disk and end with the process that runs the core.

## 7. Front ends

Both show the same window: navigation + pane on the left, pane + navigation on the right (D41), a
tab bar per pane, a clickable path, a function-key bar and a transfers strip. Dark mode is the
default; light mode and "as system" are settings.

| Topic | macOS (`apps/macos`) | Windows (`apps/windows`) |
|---|---|---|
| Toolkit | AppKit; `NSTableView` for the panes; SwiftUI for Settings, About and tool windows | WinUI 3, C# and XAML |
| Core access | in-process `InProcessService` | `Core/` JSON-RPC client to the child `dualisd` |
| Global hotkey | Carbon `RegisterEventHotKey` (no Accessibility permission) | configurable, default Alt+Shift+Space (D49) |
| Session and settings | `session.json`, `settings.json`, `sidebar*.json` in the support folder | `windows-session.json`, `windows-settings.json` in `%APPDATA%\Dualis` |
| Build | `apps/macos/scripts/make-app.sh`, `make-dmg.sh` | `apps\windows\scripts\build.ps1`, `make-dist.ps1` |
| Delivered as | `Dualis-<version>-arm64.dmg`, ad-hoc signed, not notarized (D40) | folder and zip `Dualis-<version>-win-x64`, unsigned |

Tabs: pinned tabs come back after a restart and keep their folder; a change of folder in one opens
an unpinned tab beside it (D52). A tab may carry a name of its own, shown with ` *`. Tabs that do
not fit continue on the next line.

Files on a server or in an archive are opened as a fetched, read-only copy in an owner-only cache
folder (D42).

### Where the two systems differ inside the core

| Topic | macOS | Windows |
|---|---|---|
| Secrets | Keychain | Credential Manager (`dev.dualis.volume:<id>`) |
| SMB | AMSMB2 in userspace | the system's SMB client (D51) |
| SFTP | Citadel | vendored Citadel and swift-nio-ssh with compile fixes (D50) |
| WebDAV certificates | pinned on first use | only certificates Windows trusts; nothing can be pinned |
| libcurl, libarchive | from the system | from vcpkg (`apps/windows/vcpkg`) |
| Control channel | Unix socket `dualis.sock` | named pipe |
| Local paths | `/Users/x` | one form in the core: `/C:/Users/x`, `/\\server/share/x`, `/` lists the drives (D48) |
| Network change | `NWPathMonitor` | `NotifyAddrChange` |

Windows code in the core sits behind `#if os(Windows)` or `#if canImport(...)`. The Mac code paths
are the same calls as before the port.

## 8. Security

- Passwords and key passphrases live only in the system's secret store; config files hold none.
- SSH host keys are pinned on first use; a changed key puts the volume in `needsAuth` and never reconnects silently.
- WebDAV over plain HTTP and plain FTP need an explicit choice and are marked as unencrypted. FTPS never falls back to clear text. WebDAV redirects are refused.
- The Unix socket has mode `0600` and the server checks that the peer is the same user. The Windows named pipe is per user with the same check.
- The Windows app's channel to the core is the child's standard input and output; only the parent holds those pipes.
- The rclone bridge listens on loopback only, with a random password per launch.
- Plugins run out of process: a crash or hang turns the volume pale and cannot take down the core. A plugin is only started when nobody but the user (on Windows also SYSTEM and Administrators) can change its folder and program.
- NFS has no sign-in and no encryption (AUTH_SYS, D33); the connect sheet says so.
- Not sandboxed: a file manager needs the whole disk. Neither build is signed with a developer certificate.

## 9. Tests

| Layer | How | State |
|---|---|---|
| Core logic (sorting, tab and session rules, rename masks, sync planner, conflict policy, volume state machine, job engine) | Swift Testing in `core/Tests`, against the local provider and in-memory stores | 132 tests pass on the Mac at 1.0.0 |
| Service and RPC | `ServiceAPITests`, `RPCTests`: the method table, the socket, `dualisctl`, the sample plugin | part of the 132 |
| Network providers | one integration suite per provider; skipped when no server is configured. Plain Python test servers for WebDAV, FTP and NFS v3 in `core/Tests/Support` | not part of the 132 |
| Cross-system | a `core/` change made on one system is built and tested on the other before work on the core goes on | recorded in SESSION-LOG |
| UI | by hand in the running app, on scratch folders; what was and was not checked is listed in STATUS | no automated UI tests |

Build and test: `cd core && swift build && swift test`. On Windows see
[context/WINDOWS.md](context/WINDOWS.md) for the extra flag and the tests that fail there for known reasons.

## 10. Milestones

| # | Scope | State |
|---|---|---|
| M0 | Dual panes on the local provider, tabs, themes, hotkey, settings | done |
| M1 | Job engine (copy, move, delete, new folder), viewer, terminal-here | done |
| M2 | Permanent volumes, SFTP, SMB, connect sheet, pale offline state | done |
| M3 | FTP/FTPS, WebDAV, NFS, rclone bridge, archives as folders | done |
| M4 | Find files, multi-rename, sync, compare, checksums | done |
| M5 | `dualisctl`, JSON-RPC, plugins | done; Finder exposure deferred (D30) |
| — | Repo split into `core/` and `apps/` (D45), Windows app (D46) | done; version 1.0.0 on both systems |

## 11. Proposed and not built

The proposal of 2026-12-08 contained these; they are not in the code.

| Proposed | What exists instead |
|---|---|
| A separate agent process as login item, reached over XPC | The core runs inside the Mac app; `dualisd` and `dualisctl serve` host it without the app |
| `Index` module: listing cache and search in SQLite, duplicate finder, Spotlight path | Last known listing per offline volume in `Volumes`; find files walks the provider |
| Jobs persisted in a journal and resumed after a restart | Jobs in memory only |
| Speed limit, reordering and per-volume limits for jobs; packing as a job | Pause, resume, cancel |
| SCP, SSH agent sign-in | SFTP with password or key file |
| Command palette, rebindable shortcuts | Fixed keys and menus |
| Developer ID signing and notarization | Ad-hoc signed DMG (D40) |
| Provider conformance suite against Docker containers, fault-injection provider, benchmarks as a gate, automated UI tests | Section 9 |
| "Expose in Finder" | Deferred (D30) |
