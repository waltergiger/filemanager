import Foundation
import ServiceAPI
#if os(Windows)
import WinSDK
#endif

let usage = """
dualisctl — Dualis from the command line

  Paths: /absolute or ~/x (this Mac) · name:/x (a mapped volume, by name or id) · archive:/a.zip!/x

  ls <path> [-a]                     list a folder
  stat <path>                        details of one item
  head <path> [--bytes n]            first bytes of a file
  mkdir <path>
  cp <source>… <folder>              copy   [--overwrite | --keep-both] [--no-wait]
  mv <source>… <folder>              move   [--overwrite | --keep-both] [--no-wait]
  rm <path>…                         to the Trash; --permanent deletes
  find <folder> [--name p] [--text t] [--regex] [--case] [--hidden] [--depth n] [--kinds files|folders|both] [--limit n]
  sum <file> [--algo sha256|sha1|md5]
  cmp <file> <file>
  sync <left> <right> [--mode both|updateRight|mirrorRight] [--compare sizeAndTime|sizeOnly|content] [--hidden] [--apply]
  rename <folder> [--name mask] [--ext mask] [--search s --replace r] [--regex] [--case lower|upper|title] [--only a,b] [--apply]

  volumes                            mapped volumes and their state
  volume add <url> [--name n] [--key file] [--password-stdin] [--require-encryption] [--plain-http] [--accept-untrusted] [--nfs-version 3|4]
  volume test <url> [same options]
  volume rm <name>  ·  volume retry <name>
  jobs  ·  job pause|resume|cancel|dismiss <id>
  plugins  ·  plugin install <folder>
  watch                              print job and volume changes as they happen
  rpc <method> [json]                call any method directly
  serve                              run the core without the app and answer on the socket
  serve --stdio                      the same over standard input and output, for a front end that starts it

  Global: --json (machine-readable) · --standalone (do not use a running Dualis) · --home <dir>
  A password is read from the terminal, from standard input with --password-stdin, or from DUALIS_PASSWORD.
  It is never accepted as an argument, where other programs could see it.
"""

struct Fail: Error { var message: String; var code: Int32 = 1 }

// MARK: Arguments

let valued: Set<String> = ["--bytes", "--name", "--text", "--depth", "--kinds", "--limit", "--algo", "--mode", "--compare", "--ext", "--search",
                           "--replace", "--case", "--only", "--key", "--home", "--nfs-version"]
var positional: [String] = []
var options: [String: String] = [:]
var raw = Array(CommandLine.arguments.dropFirst())
while !raw.isEmpty {
    let a = raw.removeFirst()
    if a == "--" { positional += raw; break }
    if a.hasPrefix("--") || a == "-a" || a == "-h" {
        // "--case" names a value for rename and is a switch for find.
        let takesValue = valued.contains(a) && !(a == "--case" && positional.first == "find")
        if takesValue {
            guard !raw.isEmpty else { FileHandle.standardError.write(Data("\(a) needs a value\n".utf8)); exit(2) }
            options[a] = raw.removeFirst()
        } else {
            options[a] = ""
        }
    } else {
        positional.append(a)
    }
}
func flag(_ name: String) -> Bool { options[name] != nil }
func opt(_ name: String) -> JSONValue { options[name].map { .string($0) } ?? nil }
func number(_ name: String) throws -> JSONValue {
    guard let text = options[name] else { return nil }
    guard let n = Int(text) else { throw Fail(message: "\(name) needs a number", code: 2) }
    return .number(Double(n))
}

let asJSON = flag("--json")
#if os(Windows)
let defaultSupportDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["APPDATA"] ?? NSHomeDirectory()).appendingPathComponent("Dualis")
#else
let defaultSupportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Dualis")
#endif
let supportDir = (options["--home"] ?? ProcessInfo.processInfo.environment["DUALIS_HOME"]).map { URL(fileURLWithPath: $0) } ?? defaultSupportDir

// MARK: Backend

/// Either a running Dualis reached over its socket, or the same core started inside this process.
final class Backend: @unchecked Sendable {
    private var peer: RPCPeer?
    private var local: (InProcessService, ServiceDispatcher)?
    private let lock = NSLock()
    private var listener: (@Sendable (String, JSONValue) -> Void)?
    private(set) var isRemote = false

    init(standalone: Bool, supportDir: URL) {
        if !standalone, let fd = try? UnixSocket.connect(ServiceSocket.path(in: supportDir)) {
            let peer = RPCPeer(input: fd, output: fd)
            peer.setNotificationHandler { [weak self] method, params in self?.lock.withLock { self?.listener }?(method, params) }
            peer.setCloseHandler {
                FileHandle.standardError.write(Data("dualisctl: Dualis closed the connection\n".utf8))
                exit(1)
            }
            peer.start()
            self.peer = peer
            isRemote = true
        } else {
            let service = InProcessService(supportDir: supportDir)
            local = (service, ServiceDispatcher(service: service))
        }
    }

    func onNotification(_ f: @escaping @Sendable (String, JSONValue) -> Void) { lock.withLock { listener = f } }

    func call(_ method: String, _ params: JSONValue = .null) async throws -> JSONValue {
        if let peer { return try await peer.call(method, params) }
        let listener = lock.withLock { self.listener }
        return try await local!.1.handle(method, params) { listener?($0, $1) }
    }

    var service: InProcessService? { local?.0 }
    func shutdown() { local?.0.shutdown() }
}

// MARK: Output

func out(_ text: String) { print(text) }

func size(_ n: Double?) -> String { ByteCountFormatter.string(fromByteCount: Int64(n ?? 0), countStyle: .file) }

let stamp: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f
}()

func line(_ e: JSONValue) -> String {
    let dir = e["kind"].string == "dir"
    let when = (e["modified"].double ?? 0) > 0 ? stamp.string(from: Date(timeIntervalSince1970: e["modified"].double!)) : "                "
    let sizeText = dir ? "<DIR>" : size(e["size"].double)
    return "\(sizeText.padding(toLength: 10, withPad: " ", startingAt: 0))  \(when)  \(e["name"].string ?? "")\(dir ? "/" : "")"
}

func show(_ value: JSONValue, _ human: (JSONValue) -> Void) {
    if asJSON { out(value.text(pretty: true)) } else { human(value) }
}

func readPassword(for url: String) throws -> JSONValue {
    if flag("--password-stdin") {
        guard let text = readLine(strippingNewline: true) else { throw Fail(message: "no password on standard input") }
        return .string(text)
    }
    if let env = ProcessInfo.processInfo.environment["DUALIS_PASSWORD"] { return .string(env) }
    let scheme = url.split(separator: ":").first.map(String.init) ?? ""
    // Key files, anonymous FTP, rclone remotes and plugins may need no password; only ask when someone can answer.
    #if os(Windows)
    let console = GetStdHandle(STD_INPUT_HANDLE)
    var mode: DWORD = 0
    guard GetConsoleMode(console, &mode), !flag("--key"), !["rclone", "plugin", "nfs"].contains(scheme) else { return nil }
    FileHandle.standardError.write(Data("Password (empty for none): ".utf8))
    // Typed without echo, as getpass does elsewhere.
    SetConsoleMode(console, mode & ~DWORD(ENABLE_ECHO_INPUT))
    defer {
        SetConsoleMode(console, mode)
        FileHandle.standardError.write(Data("\n".utf8))
    }
    guard let typed = readLine(strippingNewline: true), !typed.isEmpty else { return nil }
    return .string(typed)
    #else
    guard isatty(STDIN_FILENO) == 1, !flag("--key"), !["rclone", "plugin", "nfs"].contains(scheme) else { return nil }
    guard let typed = getpass("Password (empty for none): "), typed.pointee != 0 else { return nil }
    return .string(String(cString: typed))
    #endif
}

func volumeParams(_ url: String) throws -> JSONValue {
    var p: [String: JSONValue] = ["url": .string(url), "name": opt("--name"), "keyPath": opt("--key"), "secret": try readPassword(for: url)]
    if flag("--require-encryption") { p["requireEncryption"] = true }
    if flag("--plain-http") { p["plainHTTP"] = true }
    if flag("--accept-untrusted") { p["acceptUntrustedCertificate"] = true }
    p["nfsVersion"] = try number("--nfs-version")
    if !flag("--key"), p["secret"]?.isNull == false { p["passwordAuth"] = true }
    return .object(p)
}

func volumeLine(_ v: JSONValue) -> String {
    let state = v["state"].string ?? "?"
    let mark = state == "online" ? "●" : state == "needsAuth" ? "!" : "○"
    let extra = v["detail"].string.map { " — \($0)" } ?? v["latencyMs"].int.map { " · \($0) ms" } ?? ""
    return "\(mark) \((v["name"].string ?? "").padding(toLength: 20, withPad: " ", startingAt: 0)) \(state.padding(toLength: 10, withPad: " ", startingAt: 0)) \(v["url"].string ?? "")\(extra)"
}

func jobLine(_ j: JSONValue) -> String {
    let total = j["bytesTotal"].double ?? 0
    let percent = total > 0 ? " \(Int(100 * (j["bytesDone"].double ?? 0) / total))%" : ""
    return "#\(j["id"].int ?? 0)  \((j["state"].string ?? "").padding(toLength: 9, withPad: " ", startingAt: 0))\(percent)  \(j["title"].string ?? "")"
}

/// Waits for jobs and turns their outcome into the exit status.
func finish(_ backend: Backend, jobs ids: [JSONValue]) async throws {
    guard !ids.isEmpty else { return }
    if flag("--no-wait") && backend.isRemote {
        return show(["jobs": .array(ids)]) { _ in out("Started job \(ids.compactMap(\.int).map(String.init).joined(separator: ", "))") }
    }
    let done = try await backend.call("jobs.wait", ["ids": .array(ids)])
    var failed = false
    for job in done.array ?? [] {
        let errors = job["errors"].array ?? []
        if !errors.isEmpty || job["state"].string != "finished" { failed = true }
        if !asJSON {
            out("\(job["title"].string ?? "Job"): \(job["state"].string ?? "") · \(job["filesDone"].int ?? 0) item\(job["filesDone"].int == 1 ? "" : "s"), \(size(job["bytesDone"].double))"
                + ((job["skipped"].int ?? 0) > 0 ? " · \(job["skipped"].int!) skipped (already there)" : ""))
            errors.compactMap(\.string).forEach { FileHandle.standardError.write(Data("  \($0)\n".utf8)) }
        }
        if backend.isRemote { _ = try? await backend.call("jobs.dismiss", ["id": job["id"]]) }
    }
    if asJSON { out(done.text(pretty: true)) }
    if failed { throw Fail(message: "not everything could be done") }
}

// MARK: Commands

func run() async throws {
    guard let command = positional.first, !flag("-h"), !flag("--help") else { return out(usage) }
    let args = Array(positional.dropFirst())
    func need(_ n: Int, _ what: String) throws {
        guard args.count >= n else { throw Fail(message: "usage: dualisctl \(command) \(what)", code: 2) }
    }
    if command == "help" { return out(usage) }

    if command == "serve", flag("--stdio") {
        // The conversation runs over this process's own input and output: only the program that started it can talk to it.
        let service = InProcessService(supportDir: supportDir)
        let dispatcher = ServiceDispatcher(service: service)
        Descriptor.makeBinary(Descriptor.standardInput)
        Descriptor.makeBinary(Descriptor.standardOutput)
        let peer = RPCPeer(input: Descriptor.standardInput, output: Descriptor.standardOutput, closeDescriptors: false) { method, params, peer in
            try await dispatcher.handle(method, params) { peer.notify($0, $1) }
        }
        // End of input means the front end is gone; the core must not outlive it.
        peer.setCloseHandler {
            service.shutdown()
            exit(0)
        }
        peer.start()
        while true { try await Task.sleep(for: .seconds(3600)) }
    }

    if command == "serve" {
        let service = InProcessService(supportDir: supportDir)
        let socket = ServiceSocket(service: service, path: ServiceSocket.path(in: supportDir))
        do { try socket.start() } catch UnixSocketError.inUse { throw Fail(message: "Dualis is already running and answering on the socket") }
        out("Serving on \(ServiceSocket.path(in: supportDir))")
        #if os(Windows)
        while true { try await Task.sleep(for: .seconds(3600)) }
        #else
        // Signals arrive as events on a queue, so leaving cleans up the socket file and helper processes.
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let sources = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
            let s = DispatchSource.makeSignalSource(signal: number, queue: .main)
            s.setEventHandler {
                socket.stop()
                service.shutdown()
                exit(0)
            }
            s.resume()
            return s
        }
        while true {
            try await Task.sleep(for: .seconds(3600))
            _ = sources.count
        }
        #endif
    }

    if command == "plugin", args.first == "install" {
        guard args.count == 2 else { throw Fail(message: "usage: dualisctl plugin install <folder>", code: 2) }
        let source = URL(fileURLWithPath: args[1]).standardizedFileURL
        guard let data = try? Data(contentsOf: source.appendingPathComponent("plugin.json")),
              let id = (try? JSONDecoder().decode(JSONValue.self, from: data))?["id"].string,
              !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw Fail(message: "\(source.path) has no usable plugin.json")
        }
        let home = supportDir.appendingPathComponent("Plugins")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = home.appendingPathComponent(id)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: source, to: target)
        // Installed plugins must not be writable by other accounts, or the host refuses to start them.
        let paths = [target.path] + (FileManager.default.enumerator(atPath: target.path)?.compactMap { ($0 as? String).map { target.path + "/" + $0 } } ?? [])
        for path in paths {
            let mode = ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
            try? FileManager.default.setAttributes([.posixPermissions: mode & ~0o022], ofItemAtPath: path)
        }
        return out("Installed plugin \"\(id)\". Map it with: dualisctl volume add plugin://\(id)/ --name <name>")
    }

    let backend = Backend(standalone: flag("--standalone"), supportDir: supportDir)
    defer { backend.shutdown() }

    switch command {
    case "ls":
        try need(1, "<path>")
        let reply = try await backend.call("fs.list", ["path": .string(args[0])])
        show(reply) { r in
            let entries = (r["entries"].array ?? []).filter { flag("-a") || $0["name"].string?.hasPrefix(".") == false }
            let sorted = entries.sorted {
                ($0["kind"].string == "dir" ? 0 : 1, ($0["name"].string ?? "").lowercased()) < ($1["kind"].string == "dir" ? 0 : 1, ($1["name"].string ?? "").lowercased())
            }
            sorted.forEach { out(line($0)) }
            if r["stale"].bool == true { FileHandle.standardError.write(Data("(volume is offline: this is the last listing seen)\n".utf8)) }
        }
    case "stat":
        try need(1, "<path>")
        show(try await backend.call("fs.stat", ["path": .string(args[0])])) { out(line($0)) }
    case "head":
        try need(1, "<path>")
        let reply = try await backend.call("fs.head", ["path": .string(args[0]), "maxBytes": try number("--bytes")])
        if asJSON { out(reply.text(pretty: true)) } else if let data = reply["base64"].string.flatMap({ Data(base64Encoded: $0) }) { FileHandle.standardOutput.write(data) }
    case "mkdir":
        try need(1, "<path>")
        _ = try await backend.call("fs.mkdir", ["path": .string(args[0])])
    case "cp", "mv":
        try need(2, "<source>… <folder>")
        let conflict: JSONValue = flag("--overwrite") ? "overwrite" : flag("--keep-both") ? "keepBoth" : "skip"
        let reply = try await backend.call("jobs.submit", ["kind": command == "cp" ? "copy" : "move", "sources": .array(args.dropLast().map { .string($0) }),
                                                          "destination": .string(args.last!), "conflict": conflict])
        try await finish(backend, jobs: [reply["id"]])
    case "rm":
        try need(1, "<path>…")
        let reply = try await backend.call("jobs.submit", ["kind": flag("--permanent") ? "delete" : "trash", "sources": .array(args.map { .string($0) })])
        try await finish(backend, jobs: [reply["id"]])
    case "find":
        try need(1, "<folder>")
        if !asJSON { backend.onNotification { method, hit in if method == "tools.find.hit" { out(hit["path"].string ?? "") } } }
        let reply = try await backend.call("tools.find", [
            "root": .string(args[0]), "name": opt("--name"), "text": opt("--text"), "regex": .bool(flag("--regex")), "caseSensitive": .bool(flag("--case")),
            "hidden": .bool(flag("--hidden")), "depth": try number("--depth"), "kinds": opt("--kinds"), "limit": try number("--limit"), "stream": .bool(!asJSON),
        ])
        show(reply) { r in
            var note = "\(r["count"].int ?? 0) found in \(r["folders"].int ?? 0) folders"
            if (r["skipped"].int ?? 0) > 0 { note += ", \(r["skipped"].int!) folders could not be read" }
            if r["truncated"].bool == true { note += " (stopped at the limit)" }
            FileHandle.standardError.write(Data((note + "\n").utf8))
        }
    case "sum":
        try need(1, "<file>")
        show(try await backend.call("tools.checksum", ["path": .string(args[0]), "algorithm": opt("--algo")])) { out("\($0["hex"].string ?? "")  \(args[0])") }
    case "cmp":
        try need(2, "<file> <file>")
        let reply = try await backend.call("tools.compare", ["a": .string(args[0]), "b": .string(args[1])])
        show(reply) { r in out(r["identical"].bool == true ? "identical" : "differ at byte \(r["firstDifference"].int ?? 0)") }
        if reply["identical"].bool != true { throw Fail(message: "") }
    case "sync":
        try need(2, "<left> <right>")
        let roots: [String: JSONValue] = ["left": .string(args[0]), "right": .string(args[1])]
        let scan = try await backend.call("tools.sync.scan", .object(roots.merging(["mode": opt("--mode"), "compare": opt("--compare"), "hidden": .bool(flag("--hidden"))]) { $1 }))
        let todo = (scan["items"].array ?? []).filter { $0["action"].string != "none" }
        let arrows = ["copyRight": "→ ", "copyLeft": " ←", "deleteRight": "✕→", "deleteLeft": "←✕"]
        if !flag("--apply") || !asJSON {
            show(scan) { r in
                for item in r["items"].array ?? [] where item["state"].string != "equal" {
                    out("\(arrows[item["action"].string ?? ""] ?? " ·")  \((item["state"].string ?? "").padding(toLength: 11, withPad: " ", startingAt: 0)) \(item["path"].string ?? "")\(item["dir"].bool == true ? "/" : "")")
                }
                let equal = (r["items"].array ?? []).filter { $0["state"].string == "equal" }.count
                FileHandle.standardError.write(Data("\(todo.count) to do, \(equal) equal\(flag("--apply") || todo.isEmpty ? "" : " — nothing changed yet, add --apply")\n".utf8))
            }
        }
        if flag("--apply"), !todo.isEmpty {
            let applied = try await backend.call("tools.sync.apply", .object(roots.merging(["items": .array(todo)]) { $1 }))
            try await finish(backend, jobs: applied["jobs"].array ?? [])
        }
    case "rename":
        try need(1, "<folder>")
        let rule: JSONValue = ["name": opt("--name"), "ext": opt("--ext"), "search": opt("--search"), "replace": opt("--replace"),
                               "regex": .bool(flag("--regex")), "case": opt("--case")]
        let names: JSONValue = options["--only"].map { .array($0.split(separator: ",").map { .string(String($0)) }) } ?? nil
        let plan = try await backend.call("tools.rename.plan", ["folder": .string(args[0]), "rule": rule, "names": names])
        let changing = (plan.array ?? []).filter { $0["old"] != $0["new"] }
        let problems = changing.filter { !$0["problem"].isNull }
        if !flag("--apply") || !asJSON {
            show(plan) { _ in
                changing.forEach { out("\($0["old"].string ?? "")  →  \($0["new"].string ?? "")\($0["problem"].string.map { "   ! \($0)" } ?? "")") }
                if changing.isEmpty { out("Nothing changes.") }
            }
        }
        guard problems.isEmpty else { throw Fail(message: "\(problems.count) name(s) cannot be used; nothing was renamed") }
        if flag("--apply"), !changing.isEmpty {
            let reply = try await backend.call("tools.rename.apply", ["folder": .string(args[0]), "proposals": .array(changing)])
            let failures = reply["failures"].array?.compactMap(\.string) ?? []
            if asJSON { out(reply.text(pretty: true)) }
            guard failures.isEmpty else { throw Fail(message: failures.joined(separator: "\n")) }
        } else if !changing.isEmpty, !asJSON {
            FileHandle.standardError.write(Data("Nothing renamed yet, add --apply\n".utf8))
        }

    case "volumes":
        show(try await backend.call("volumes.list")) { ($0.array ?? []).forEach { out(volumeLine($0)) } }
    case "volume":
        try need(2, "add|test|rm|retry <url or name>")
        switch args[0] {
        case "add", "test":
            let reply = try await backend.call(args[0] == "add" ? "volumes.add" : "volumes.test", try volumeParams(args[1]))
            show(reply) { out(volumeLine($0) + ($0["fingerprint"].string.map { "\n  server identity: \($0)" } ?? "")) }
            if reply["state"].string != "online" { throw Fail(message: "") }
        case "rm": _ = try await backend.call("volumes.remove", ["volume": .string(args[1])])
        case "retry": show(try await backend.call("volumes.retry", ["volume": .string(args[1])])) { out(volumeLine($0)) }
        default: throw Fail(message: "usage: dualisctl volume add|test|rm|retry <url or name>", code: 2)
        }
    case "jobs":
        show(try await backend.call("jobs.list")) { ($0.array ?? []).forEach { out(jobLine($0)) } }
    case "job":
        try need(2, "pause|resume|cancel|dismiss <id>")
        guard ["pause", "resume", "cancel", "dismiss"].contains(args[0]), let id = Int(args[1]) else { throw Fail(message: "usage: dualisctl job pause|resume|cancel|dismiss <id>", code: 2) }
        _ = try await backend.call("jobs.\(args[0])", ["id": .number(Double(id))])
    case "plugins":
        show(try await backend.call("plugins.list")) { r in
            for p in r.array ?? [] {
                out("\(p["problem"].isNull ? "●" : "!") \((p["id"].string ?? "").padding(toLength: 16, withPad: " ", startingAt: 0)) \(p["name"].string ?? "") \(p["version"].string ?? "")\(p["problem"].string.map { " — \($0)" } ?? "")")
            }
            if r.array?.isEmpty != false { out("No plugins installed.") }
        }
    case "watch":
        backend.onNotification { method, params in
            if asJSON { return out(JSONValue.object(["event": .string(method), "data": params]).text()) }
            (params.array ?? []).forEach { out(method == "jobs.changed" ? jobLine($0) : volumeLine($0)) }
        }
        _ = try await backend.call("events.subscribe")
    case "rpc":
        try need(1, "<method> [json]")
        var params: JSONValue = nil
        if args.count > 1 {
            guard let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(args[1].utf8)) else { throw Fail(message: "the parameters are not valid JSON", code: 2) }
            params = parsed
        }
        backend.onNotification { method, p in out(JSONValue.object(["event": .string(method), "data": p]).text()) }
        out(try await backend.call(args[0], params).text(pretty: true))
    default:
        throw Fail(message: "unknown command \"\(command)\" — try: dualisctl help", code: 2)
    }
}

// A closed pipe on the reading side (`dualisctl find … | head`) ends the program quietly instead of with a crash report.
#if os(Windows)
// The C runtime has no line buffering; the console is switched to UTF-8 so names and marks print as they are.
setvbuf(stdout, nil, _IONBF, 0)
SetConsoleOutputCP(UINT(CP_UTF8))
#else
signal(SIGPIPE, SIG_DFL)
setvbuf(stdout, nil, _IOLBF, 0)
#endif

Task {
    do {
        try await run()
        exit(0)
    } catch let fail as Fail {
        if !fail.message.isEmpty { FileHandle.standardError.write(Data("dualisctl: \(fail.message)\n".utf8)) }
        exit(fail.code)
    } catch let error as RPCError {
        FileHandle.standardError.write(Data("dualisctl: \(error.message)\n".utf8))
        exit(1)
    } catch {
        FileHandle.standardError.write(Data("dualisctl: \((error as? VFSError)?.message ?? error.localizedDescription)\n".utf8))
        exit(1)
    }
}
dispatchMain()
