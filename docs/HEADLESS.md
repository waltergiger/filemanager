# Dualis without the window: CLI, JSON-RPC, plugins

```mermaid
flowchart LR
  CLI["dualisctl"] -->|Unix socket| SOCK
  EXT["Scripts, other apps"] -->|JSON-RPC 2.0, one JSON per line| SOCK
  subgraph HOST["Dualis.app — or `dualisctl serve`"]
    SOCK["ServiceSocket"] --> DISP["ServiceDispatcher"] --> SVC["DualisService"]
    SVC --> PP["PluginProvider"]
  end
  CLI -.->|nothing running: same dispatcher in-process| DISP
  PP -->|JSON-RPC over stdin/stdout| PLUG["Plugin process"]
```

## Command line

`build/Dualis.app/Contents/SharedSupport/bin/dualisctl` (link it into your PATH, e.g. as `dualis`). `dualisctl help` lists everything.

- With Dualis (or `dualisctl serve`) running it talks to that process, so volumes are already connected and jobs show in the app.
- With nothing running it starts the core inside itself for the one command (`--standalone` forces this). The first use of a
  stored password may then bring up a Keychain prompt, because the tool is a different program than the app.
- Paths: `/abs` and `~/x` are local, `name:/x` is a mapped volume (name or id), `archive:/file.zip!/inside` an archive.
- `--json` prints the raw result. Exit status: 0 done, 1 failed (also `cmp` on different files), 2 wrong usage.
- Passwords come from the terminal prompt, `--password-stdin` or `DUALIS_PASSWORD`; never from an argument.
- `DUALIS_HOME` or `--home` points the tool at another support folder (tests, a second profile).

## JSON-RPC

A front end that starts the core itself uses `dualisd [--home <dir>]` (or `dualisctl serve --stdio`): the same protocol on the
child's standard input and output. The core exits when its input closes. This is how the Windows app talks to it.
`dualisd` also listens on the socket below unless started with `--no-socket` (if another Dualis of the user already listens, it goes without).
On Windows the socket is a named pipe, `\\.\pipe\dualis-<hash of the socket path>`: only the current user may open it, remote clients are rejected, and the server checks the connecting process's user.

Socket: `~/Library/Application Support/Dualis/dualis.sock`. JSON-RPC 2.0, UTF-8, one message per line, both directions.
Access: file mode 0600 and the server checks that the connecting process runs as the same user. No method returns a stored secret.
Cancel a running request with the notification `$/cancel {"id": <request id>}`; closing the connection cancels everything it started.

| Method | Parameters | Result |
|---|---|---|
| `core.info` | — | name, protocol version, pid, method list |
| `fs.list` | `path` | `entries[]` (`name`, `kind` file/dir/other, `size`, `modified`, `mode`, `link`; `hidden`, `system`, `readOnly` only when true), `stale` |
| `places.list` | — | `name`, `path`, `group` favorite/volume/cloud: the user's folders, the local drives and the folders cloud services keep on this computer |
| `fs.stat` · `fs.mkdir` · `fs.head` | `path` (`maxBytes`) | entry · true · `base64`, `text` |
| `volumes.list` | — | `id`, `name`, `protocol`, `url`, `state`, `detail`, `latencyMs` |
| `volumes.add` · `volumes.test` | `url`, `name`, `secret`, `keyPath`, `passwordAuth`, `requireEncryption`, `nfsVersion` (3 or 4), `plainHTTP`, `acceptUntrustedCertificate` | volume status (`fingerprint` for test) |
| `volumes.remove` · `volumes.retry` | `volume` | true · status |
| `volumes.rename` | `volume`, `name` (empty = back to the host name) | status |
| `jobs.submit` | `kind` copy/move/trash/delete, `sources[]`, `destination`, `conflict` skip/overwrite/keepBoth | `id` |
| `jobs.list` · `jobs.wait` | — · `id` or `ids[]` | job snapshots (wait returns when all have ended) |
| `jobs.pause` · `.resume` · `.cancel` · `.dismiss` | `id` | true |
| `tools.find` | `root`, `name`, `regex`, `text`, `caseSensitive`, `hidden`, `depth`, `kinds`, `minSize`, `maxSize`, `limit`, `stream` | `hits[]`, counts; with `stream` each hit arrives as notification `tools.find.hit` |
| `tools.checksum` · `tools.compare` | `path`, `algorithm` · `a`, `b` | `hex` · `identical`, `firstDifference` |
| `tools.sync.scan` | `left`, `right`, `mode`, `compare`, `hidden`, `subfolders` | `items[]` with `state` and proposed `action` |
| `tools.sync.apply` | `left`, `right`, `items[]` (`path`, `action`, `dir`) | `jobs[]` |
| `tools.rename.plan` · `tools.rename.apply` | `folder`, `names[]`, `rule` · `folder`, `proposals[]` (`old`, `new`) | proposals · `failures[]` |
| `plugins.list` | — | installed plugins and why one is refused |
| `events.subscribe` | `topics` (jobs, volumes) | runs until cancelled; notifications `jobs.changed`, `volumes.changed` |

File-system errors use code -32000 with `kind` naming the cause (`notFound`, `offline`, `authFailed`, `io:<errno>`, …).

```sh
dualisctl rpc fs.list '{"path": "~/Documents"}'
```

## Plugins

A plugin adds a volume type. It is a program in `~/Library/Application Support/Dualis/Plugins/<id>/` next to a `plugin.json`:

```json
{"id": "memory", "name": "Memory volume (sample)", "executable": "dualis-plugin-memory", "version": "1.0"}
```

Install with `dualisctl plugin install <folder>`, map with `dualisctl volume add plugin://<id>/ --name <name>` or the ⌘K sheet (Plugin).
The sample lives in the app bundle under `Contents/SharedSupport/Plugins/memory`; its source is `core/Sources/MemoryPlugin`.

The host starts one process per volume and speaks JSON-RPC on its standard input and output (same framing as above). Standard error goes to `plugin.log` in the plugin's folder.

| Method | Parameters | Result |
|---|---|---|
| `initialize` | `protocol` (1), `user`, `path`, `secret` | anything; an error refuses the connection (`kind: "authFailed"` asks for sign-in) |
| `list` | `path` | `entries[]` as in `fs.list` |
| `stat` | `path` | one entry |
| `read` | `path`, `offset`, `length` | `base64` (may be shorter than asked, empty at the end) |
| `write` | `path`, `offset`, `base64` | offset 0 starts the file over; later chunks follow in order |
| `finishWrite` | `path`, `commit` | optional; called once after the last chunk |
| `mkdir` · `remove` · `rename` · `setModified` | `path` · `path` (one file or empty folder) · `from`, `to` · `path`, `time` | true |

Unknown methods may answer "method not found"; the volume then simply does not support that operation. Exit on end of input.
Swift plugins can hand any `FileProvider` to `PluginServer.run` (module `ProviderPlugin`); any other language only needs the table above.

Trust: a plugin is not sandboxed and runs with the user's rights. The host starts it only if program and folder belong to the user and are
not writable by others, gives it a minimal environment, passes the secret only over the pipe, puts a deadline on every call, and treats a
dead or silent plugin as an offline volume.
