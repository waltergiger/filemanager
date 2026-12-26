import DualisKit
import Foundation
import RPC
import Tools
import Operations
import ProviderLocal
import Volumes

@_exported import enum RPC.JSONValue
@_exported import class RPC.UnixSocketServer
@_exported import enum RPC.UnixSocket
@_exported import enum RPC.UnixSocketError
@_exported import struct RPC.RPCError
@_exported import class RPC.RPCPeer
@_exported import enum RPC.Descriptor

/// The service as a table of named methods taking and returning JSON. The control socket and the command line tool
/// both go through it, so everything the UI can do is reachable headless, and nothing else is.
///
/// Security: no method returns a stored secret. Passwords only travel inwards (`volumes.add`, `volumes.test`).
public actor ServiceDispatcher {
    public static let protocolVersion = 1

    private let service: any DualisService
    private var volumes: [VolumeStatus] = []
    private var jobs: [JobSnapshot] = []
    private var watchers: [Task<Void, Never>] = []
    private var started = false

    public init(service: any DualisService) {
        self.service = service
    }

    private func start() async {
        guard !started else { return }
        started = true
        let service = service
        // The first element of each stream is the current state, so it is taken here before any request runs.
        var v = await service.volumeUpdates().makeAsyncIterator()
        volumes = await v.next() ?? []
        var j = await service.jobUpdates().makeAsyncIterator()
        jobs = await j.next() ?? []
        watchers.append(Task { [weak self] in
            for await s in await service.volumeUpdates() { await self?.set(volumes: s) }
        })
        watchers.append(Task { [weak self] in
            for await s in await service.jobUpdates() { await self?.set(jobs: s) }
        })
    }

    private func set(volumes: [VolumeStatus]) { self.volumes = volumes }
    private func set(jobs: [JobSnapshot]) { self.jobs = jobs }

    deinit { watchers.forEach { $0.cancel() } }

    // MARK: Paths

    /// "/x" and "~/x" are local, "name:/x" is a mapped volume by name or id, "archive:/a.zip!/x" the inside of an archive.
    func resolve(_ value: JSONValue) async throws -> VFSPath {
        if case .object = value, let volume = value["volume"].string, let path = value["path"].string {
            return VFSPath(volume: try volumeID(volume), path: path)
        }
        guard let text = value.string, !text.isEmpty else { throw RPCError.invalidParams("a path is missing") }
        #if os(Windows)
        // "C:\x" and "\\server\share" are local paths here, so a volume cannot be addressed by a one-letter name.
        if WinPath.isNative(text) { return VFSPath(path: WinPath.vfs(fromNative: text)) }
        let home = WinPath.vfs(fromNative: NSHomeDirectory())
        #else
        let home = NSHomeDirectory()
        #endif
        if text.hasPrefix("/") { return VFSPath(path: text) }
        if text == "~" || text.hasPrefix("~/") { return VFSPath(path: home + text.dropFirst()) }
        if text.hasPrefix("archive:") {
            let rest = text.dropFirst("archive:".count)
            let cut = rest.range(of: "!")
            let file = String(cut.map { rest[..<$0.lowerBound] } ?? rest)
            return VFSPath(volume: VFSPath.archive(file).volume, path: cut.map { String(rest[$0.upperBound...]) } ?? "/")
        }
        guard let colon = text.firstIndex(of: ":") else { throw RPCError.invalidParams("\"\(text)\" is not an absolute path or volume:/path") }
        let id = try volumeID(String(text[..<colon]))
        let path = VFSPath(volume: id, path: String(text[text.index(after: colon)...]))
        try await settle(id)
        return path
    }

    private func volumeID(_ nameOrID: String) throws -> String {
        if nameOrID == VFSPath.localVolume || nameOrID.hasPrefix("archive:") { return nameOrID }
        if let hit = volumes.first(where: { $0.record.id == nameOrID }) { return hit.record.id }
        let named = volumes.filter { $0.record.displayName.caseInsensitiveCompare(nameOrID) == .orderedSame }
        guard named.count == 1 else {
            throw RPCError.invalidParams(named.isEmpty ? "unknown volume \"\(nameOrID)\"" : "volume name \"\(nameOrID)\" is not unique, use its id")
        }
        return named[0].record.id
    }

    /// A process that has just started has not finished probing its volumes; a request for one waits for the verdict
    /// instead of failing with "offline".
    private func settle(_ id: String, within limit: Duration = .seconds(20)) async throws {
        func pending() -> Bool {
            guard let s = volumes.first(where: { $0.record.id == id })?.state else { return false }
            return s == .unknown || s == .connecting
        }
        let deadline = ContinuousClock.now + limit
        while pending(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func show(_ path: VFSPath) -> String {
        if path.volume == VFSPath.localVolume { return path.path }
        if let file = path.archiveFile { return "archive:\(file)!\(path.path)" }
        let name = volumes.first { $0.record.id == path.volume }?.record.displayName
        let unique = name.map { n in volumes.filter { $0.record.displayName == n }.count == 1 && !n.contains(":") } ?? false
        return "\(unique ? name! : path.volume):\(path.path)"
    }

    // MARK: Shapes

    private nonisolated func json(_ s: VolumeStatus) -> JSONValue {
        var state = "unknown"
        var detail: JSONValue = nil
        switch s.state {
        case .unknown: break
        case .connecting: state = "connecting"
        case .online: state = "online"
        case .offline(let why): (state, detail) = ("offline", .string(why))
        case .needsAuth(let why): (state, detail) = ("needsAuth", .string(why))
        }
        return ["id": .string(s.record.id), "name": .string(s.record.displayName), "protocol": .string(s.record.proto.rawValue),
                "url": .string(s.record.url), "state": .string(state), "detail": detail,
                "latencyMs": s.latencyMs.map { .number(Double($0)) } ?? nil]
    }

    private nonisolated func json(_ j: JobSnapshot) -> JSONValue {
        let state: String
        switch j.state {
        case .queued: state = "queued"
        case .running: state = "running"
        case .paused: state = "paused"
        case .finished: state = "finished"
        case .cancelled: state = "cancelled"
        }
        return ["id": .number(Double(j.id)), "title": .string(j.title), "state": .string(state), "filesDone": .number(Double(j.filesDone)),
                "filesTotal": .number(Double(j.filesTotal)), "bytesDone": .number(Double(j.bytesDone)), "bytesTotal": .number(Double(j.bytesTotal)),
                "current": .string(j.current), "skipped": .number(Double(j.skipped)), "errors": .array(j.errors.map { .string($0) }),
                "removed": .number(Double(j.removed)), "cancelling": .bool(j.cancelling), "bytesPerSecond": .number(j.bytesPerSecond.rounded()),
                "itemsPerSecond": .number((j.itemsPerSecond * 10).rounded() / 10)]
    }

    private func json(_ e: Entry?) throws -> JSONValue { try e.map { try JSONValue(encoding: WireEntry($0)) } ?? nil }

    private func jobID(_ params: JSONValue) throws -> UInt64 {
        guard let n = params["id"].int, n >= 0 else { throw RPCError.invalidParams("missing \"id\"") }
        return UInt64(n)
    }

    private func record(_ params: JSONValue) throws -> VolumeRecord {
        guard let url = params["url"].string, var record = VolumeRecord.parse(url) else {
            throw RPCError.invalidParams("\"url\" must look like sftp://user@host/path (sftp, smb, ftp, ftps, https, http, nfs, rclone, plugin)")
        }
        if let name = params["name"].string { record.name = name }
        if let key = params["keyPath"].string { (record.auth, record.keyPath) = (.keyFile, key) }
        else if record.proto == .sftp, params["secret"].string != nil, params["passwordAuth"].bool == true { record.auth = .password }
        record.requireEncryption = params["requireEncryption"].bool
        if let plain = params["plainHTTP"].bool { record.plainHTTP = plain }
        record.acceptUntrustedCertificate = params["acceptUntrustedCertificate"].bool
        if let v = params["nfsVersion"].int { record.nfsVersion = v == 4 ? 4 : 3 }
        return record
    }

    // MARK: Methods

    public static let methods = [
        "core.info", "fs.list", "fs.stat", "fs.mkdir", "fs.head", "places.list",
        "volumes.list", "volumes.add", "volumes.remove", "volumes.rename", "volumes.retry", "volumes.test",
        "jobs.submit", "jobs.list", "jobs.wait", "jobs.pause", "jobs.resume", "jobs.cancel", "jobs.dismiss",
        "tools.find", "tools.checksum", "tools.compare", "tools.sync.scan", "tools.sync.apply", "tools.rename.plan", "tools.rename.apply",
        "plugins.list", "events.subscribe",
    ]

    /// `notify` reaches the caller while the request is still running; it is used for search hits and subscriptions.
    public func handle(_ method: String, _ params: JSONValue, notify: @escaping @Sendable (String, JSONValue) -> Void = { _, _ in }) async throws -> JSONValue {
        await start()
        switch method {
        case "core.info":
            return ["name": "Dualis", "protocol": .number(Double(Self.protocolVersion)), "pid": .number(Double(getpid())),
                    "methods": .array(Self.methods.map { .string($0) })]

        case "fs.list":
            let path = try await resolve(params["path"])
            let contents = try await service.list(path)
            return ["path": .string(show(path)), "stale": .bool(contents.stale), "entries": try JSONValue(encoding: contents.entries.map(WireEntry.init))]
        case "fs.stat":
            return try json(try await service.stat(try await resolve(params["path"])))
        case "fs.mkdir":
            try await service.makeDirectory(try await resolve(params["path"]))
            return true
        case "fs.head":
            let limit = min(max(params["maxBytes"].int ?? 65_536, 1), 8 << 20)
            let data = try await service.readHead(try await resolve(params["path"]), maxBytes: limit)
            return ["base64": .string(data.base64EncodedString()), "text": String(data: data, encoding: .utf8).map { .string($0) } ?? nil]

        case "places.list":
            // The local side of a navigation: the user's folders and the drives, for front ends that cannot link the core.
            return .array(service.localPlaces().map {
                ["name": .string($0.name), "path": .string($0.path), "group": .string($0.group == .favorite ? "favorite" : $0.group == .cloud ? "cloud" : "volume")]
            })

        case "volumes.list":
            return .array(volumes.map(json))
        case "volumes.add":
            let record = try record(params)
            await service.addVolume(record, secret: params["secret"].string)
            try await waitForVolume(record.id)
            try await settle(record.id)
            return volumes.first { $0.record.id == record.id }.map(json) ?? nil
        case "volumes.test":
            let (state, fingerprint) = await service.testVolume(try record(params), secret: params["secret"].string)
            var out = json(VolumeStatus(record: try record(params), state: state, latencyMs: nil))
            if case .object(var o) = out {
                o["fingerprint"] = fingerprint.map { .string($0) } ?? nil
                o["id"] = nil
                out = .object(o)
            }
            return out
        case "volumes.remove":
            await service.removeVolume(try volumeID(params["volume"].string ?? ""))
            return true
        case "volumes.rename":
            let id = try volumeID(params["volume"].string ?? "")
            await service.renameVolume(id, to: params["name"].string ?? "")
            try await Task.sleep(for: .milliseconds(100))
            return volumes.first { $0.record.id == id }.map(json) ?? nil
        case "volumes.retry":
            let id = try volumeID(params["volume"].string ?? "")
            await service.retryVolume(id)
            try await Task.sleep(for: .milliseconds(100))
            try await settle(id)
            return volumes.first { $0.record.id == id }.map(json) ?? nil

        case "jobs.submit":
            var sources: [VFSPath] = []
            for s in params["sources"].array ?? [] { sources.append(try await resolve(s)) }
            guard !sources.isEmpty else { throw RPCError.invalidParams("\"sources\" is empty") }
            let kind: JobRequest.Kind
            switch params["kind"].string {
            case "copy": kind = .copy
            case "move": kind = .move
            case "trash": kind = .delete(toTrash: true)
            case "delete": kind = .delete(toTrash: false)
            default: throw RPCError.invalidParams("\"kind\" must be copy, move, trash or delete")
            }
            let conflict: ConflictPolicy
            switch params["conflict"].string ?? "skip" {
            case "skip": conflict = .skip
            case "overwrite": conflict = .overwrite
            case "keepBoth": conflict = .keepBoth
            default: throw RPCError.invalidParams("\"conflict\" must be skip, overwrite or keepBoth")
            }
            var destination: VFSPath?
            if kind == .copy || kind == .move { destination = try await resolve(params["destination"]) }
            return ["id": .number(Double(await service.submit(JobRequest(kind: kind, sources: sources, destination: destination, conflict: conflict))))]
        case "jobs.list":
            return .array(jobs.map(json))
        case "jobs.wait":
            var ids = Set((params["ids"].array ?? []).compactMap { $0.int.map(UInt64.init) })
            if let one = params["id"].int { ids.insert(UInt64(one)) }
            var done: [JobSnapshot] = []
            for await all in await service.jobUpdates() {
                let known = all.filter { ids.contains($0.id) }
                if known.count < ids.count { throw RPCError.invalidParams("unknown job id") }
                if known.allSatisfy({ !$0.isActive }) { done = known; break }
                try Task.checkCancellation()
            }
            return .array(done.map(json))
        case "jobs.pause": await service.pauseJob(try jobID(params)); return true
        case "jobs.resume": await service.resumeJob(try jobID(params)); return true
        case "jobs.cancel": await service.cancelJob(try jobID(params)); return true
        case "jobs.dismiss": await service.dismissJob(try jobID(params)); return true

        case "tools.find":
            let root = try await resolve(params["root"])
            var query = SearchQuery()
            query.name = params["name"].string ?? ""
            query.nameIsRegex = params["regex"].bool ?? false
            query.text = params["text"].string ?? ""
            query.caseSensitive = params["caseSensitive"].bool ?? false
            query.includeHidden = params["hidden"].bool ?? false
            query.maxDepth = params["depth"].int
            query.minSize = params["minSize"].int.map(Int64.init)
            query.maxSize = params["maxSize"].int.map(Int64.init)
            if let kinds = params["kinds"].string {
                guard let k = SearchQuery.Kinds(rawValue: kinds) else { throw RPCError.invalidParams("\"kinds\" must be files, folders or both") }
                query.kinds = k
            }
            let limit = max(1, params["limit"].int ?? 10_000)
            let stream = params["stream"].bool ?? false
            var hits: [JSONValue] = []
            var count = 0, folders = 0, skipped = 0
            for try await event in await service.findFiles(in: root, query: query) {
                switch event {
                case .hit(let hit):
                    let item: JSONValue = ["path": .string(show(hit.path)), "entry": try json(hit.entry)]
                    count += 1
                    if stream { notify("tools.find.hit", item) } else { hits.append(item) }
                case .progress(let n, _): folders = n
                case .skipped(let n): skipped = n
                }
                if count >= limit { break }
            }
            return ["hits": .array(hits), "count": .number(Double(count)), "folders": .number(Double(folders)),
                    "skipped": .number(Double(skipped)), "truncated": .bool(count >= limit)]
        case "tools.checksum":
            let wanted = (params["algorithm"].string ?? "sha256").lowercased().replacingOccurrences(of: "-", with: "")
            guard let algorithm = ChecksumAlgorithm.allCases.first(where: { $0.rawValue.lowercased().replacingOccurrences(of: "-", with: "") == wanted }) else {
                throw RPCError.invalidParams("\"algorithm\" must be sha256, sha1 or md5")
            }
            return ["algorithm": .string(algorithm.rawValue), "hex": .string(try await service.checksum(try await resolve(params["path"]), algorithm: algorithm))]
        case "tools.compare":
            let offset = try await service.firstDifference(try await resolve(params["a"]), try await resolve(params["b"]))
            return ["identical": .bool(offset == nil), "firstDifference": offset.map { .number(Double($0)) } ?? nil]

        case "tools.sync.scan":
            let left = try await resolve(params["left"]), right = try await resolve(params["right"])
            var options = SyncOptions()
            if let c = params["compare"].string {
                guard let compare = SyncOptions.Compare(rawValue: c) else { throw RPCError.invalidParams("\"compare\" must be sizeAndTime, sizeOnly or content") }
                options.compare = compare
            }
            options.includeHidden = params["hidden"].bool ?? false
            options.includeSubfolders = params["subfolders"].bool ?? true
            guard let mode = SyncMode(rawValue: params["mode"].string ?? "both") else { throw RPCError.invalidParams("\"mode\" must be both, updateRight or mirrorRight") }
            let items = SyncPlanner.assign(try await service.scanSync(left: left, right: right, options: options), mode: mode)
            return ["items": .array(try items.map { item in
                ["path": .string(item.relativePath), "dir": .bool(item.isDirectory), "state": .string(item.state.rawValue),
                 "action": .string(item.action.rawValue), "left": try json(item.left), "right": try json(item.right)]
            })]
        case "tools.sync.apply":
            let left = try await resolve(params["left"]), right = try await resolve(params["right"])
            let items = try (params["items"].array ?? []).map { item -> SyncItem in
                guard let path = item["path"].string, let action = SyncItem.Action(rawValue: item["action"].string ?? "") else {
                    throw RPCError.invalidParams("each item needs \"path\" and \"action\"")
                }
                // Only the path and the action matter for carrying a plan out; the state is not looked at again.
                return SyncItem(relativePath: path, isDirectory: item["dir"].bool ?? false, state: .different, action: action)
            }
            return ["jobs": .array(await service.applySync(items, left: left, right: right).map { .number(Double($0)) })]

        case "tools.rename.plan":
            let folder = try await resolve(params["folder"])
            let all = try await service.list(folder).entries
            let wanted = params["names"].array.map { Set($0.compactMap(\.string)) }
            let chosen = all.filter { wanted?.contains($0.name) ?? !$0.isHidden }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            var rule = RenameRule()
            let r = params["rule"]
            rule.nameMask = r["name"].string ?? rule.nameMask
            rule.extMask = r["ext"].string ?? rule.extMask
            rule.search = r["search"].string ?? ""
            rule.replace = r["replace"].string ?? ""
            rule.useRegex = r["regex"].bool ?? false
            rule.caseSensitive = r["caseSensitive"].bool ?? true
            if let c = r["case"].string {
                guard let casing = RenameRule.Casing(rawValue: c) else { throw RPCError.invalidParams("\"case\" must be unchanged, lower, upper or title") }
                rule.casing = casing
            }
            rule.counterStart = r["counterStart"].int ?? 1
            rule.counterStep = r["counterStep"].int ?? 1
            rule.counterDigits = r["counterDigits"].int ?? 1
            return .array(MultiRename.plan(chosen, rule: rule, siblings: Set(all.map(\.name))).map {
                ["old": .string($0.oldName), "new": .string($0.newName), "problem": $0.problem.map { .string($0) } ?? nil]
            })
        case "tools.rename.apply":
            let folder = try await resolve(params["folder"])
            let proposals = try (params["proposals"].array ?? []).map { p -> RenameProposal in
                guard let old = p["old"].string, let new = p["new"].string else { throw RPCError.invalidParams("each proposal needs \"old\" and \"new\"") }
                // A name with a slash would move the file somewhere else; renaming never leaves the folder.
                guard !new.isEmpty, !new.contains("/"), new != ".", new != ".." else { throw RPCError.invalidParams("\"\(new)\" is not a file name") }
                return RenameProposal(oldName: old, newName: new)
            }
            return ["failures": .array(await service.renameItems(in: folder, proposals).map { .string($0) })]

        case "plugins.list":
            return .array(service.installedPlugins().map { p in
                ["id": .string(p.manifest.id), "name": .string(p.manifest.name), "version": p.manifest.version.map { .string($0) } ?? nil,
                 "description": p.manifest.description.map { .string($0) } ?? nil, "problem": p.problem.map { .string($0) } ?? nil]
            })

        case "events.subscribe":
            // The tasks end when the caller cancels this request or its connection closes.
            let topics = Set((params["topics"].array ?? ["jobs", "volumes"]).compactMap(\.string))
            try await withThrowingTaskGroup(of: Void.self) { group in
                if topics.contains("jobs") {
                    group.addTask { for await all in await self.service.jobUpdates() { notify("jobs.changed", .array(all.map(self.json))) } }
                }
                if topics.contains("volumes") {
                    group.addTask { for await all in await self.service.volumeUpdates() { notify("volumes.changed", .array(all.map(self.json))) } }
                }
                try await group.waitForAll()
            }
            return true

        default:
            throw RPCError.methodNotFound(method)
        }
    }

    private func waitForVolume(_ id: String) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !volumes.contains(where: { $0.record.id == id }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// Serves the dispatcher on a Unix socket in the support folder.
public final class ServiceSocket: @unchecked Sendable {
    public static func path(in supportDir: URL) -> String { supportDir.appendingPathComponent("dualis.sock").path }

    private var server: UnixSocketServer!
    private let lock = NSLock()
    private var clients: [ObjectIdentifier: RPCPeer] = [:]
    private var stopped = false

    public init(service: any DualisService, path: String) {
        let dispatcher = ServiceDispatcher(service: service)
        server = UnixSocketServer(path: path) { [weak self] fd in
            let peer = RPCPeer(input: fd, output: fd) { method, params, peer in
                try await dispatcher.handle(method, params) { peer.notify($0, $1) }
            }
            let key = ObjectIdentifier(peer)
            peer.setCloseHandler { [weak self] in self?.lock.withLock { _ = self?.clients.removeValue(forKey: key) } }
            let refused = self?.lock.withLock { () -> Bool in
                if self?.stopped != false { return true }
                self?.clients[key] = peer
                return false
            } ?? true
            peer.start()
            if refused { peer.close() }
        }
    }

    public func start() throws { try server.start() }

    /// Stops listening and hangs up on everyone connected; their running requests are cancelled.
    public func stop() {
        server.stop()
        let open = lock.withLock { () -> [RPCPeer] in
            stopped = true
            defer { clients = [:] }
            return Array(clients.values)
        }
        open.forEach { $0.close() }
    }
}
