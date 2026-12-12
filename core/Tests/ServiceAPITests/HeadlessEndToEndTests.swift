import DualisKit
import Foundation
import ServiceAPI
import Testing
import Volumes

#if os(Windows)
private let programSuffix = ".exe"
#else
private let programSuffix = ""
#endif

private func products() -> URL {
    #if os(Windows)
    // There is no test bundle to ask on Windows; the products lie beside the program that runs the tests.
    let beside = [Bundle.main.executableURL, CommandLine.arguments.first.map { URL(fileURLWithPath: $0) }].compactMap { $0?.deletingLastPathComponent() }
    return beside.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("dualisctl.exe").path) } ?? URL(fileURLWithPath: ".")
    #else
    final class Marker {}
    var dir = Bundle(for: Marker.self).bundleURL
    while dir.pathExtension != "xctest" && dir.path != "/" { dir = dir.deletingLastPathComponent() }
    return dir.deletingLastPathComponent()
    #endif
}

private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) { lock.withLock { items.append(item) } }
    var all: [T] { lock.withLock { items } }
}

/// A service on a socket with a client connected, and a scratch folder; everything is removed afterwards.
private final class Rig {
    let root: URL
    let service: InProcessService
    let socket: ServiceSocket
    let client: RPCPeer

    init() throws {
        // Unix socket paths are limited to about 100 bytes, so the scratch folder sits directly under /tmp.
        #if os(Windows)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-h-\(UUID().uuidString.prefix(8))")
        #else
        root = URL(fileURLWithPath: "/tmp/dualis-h-\(UUID().uuidString.prefix(8))")
        #endif
        try FileManager.default.createDirectory(at: root.appendingPathComponent("support"), withIntermediateDirectories: true)
        service = InProcessService(supportDir: root.appendingPathComponent("support"), secrets: MemorySecretStore())
        socket = ServiceSocket(service: service, path: ServiceSocket.path(in: root.appendingPathComponent("support")))
        try socket.start()
        let fd = try UnixSocket.connect(ServiceSocket.path(in: root.appendingPathComponent("support")))
        client = RPCPeer(input: fd, output: fd)
        client.start()
    }

    /// The scratch folder as the core's methods name it: on Windows a drive path gets a leading slash.
    var at: String {
        #if os(Windows)
        "/" + root.path.replacingOccurrences(of: "\\", with: "/").drop { $0 == "/" }
        #else
        root.path
        #endif
    }

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func installMemoryPlugin() throws {
        let home = root.appendingPathComponent("support/Plugins/memory")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.copyItem(at: products().appendingPathComponent("dualis-plugin-memory" + programSuffix), to: home.appendingPathComponent("dualis-plugin-memory" + programSuffix))
        try Data(#"{"id":"memory","name":"Memory","executable":"dualis-plugin-memory\#(programSuffix)"}"#.utf8).write(to: home.appendingPathComponent("plugin.json"))
    }

    deinit {
        client.close()
        socket.stop()
        service.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
}

struct HeadlessOverTheSocket {
    @Test func filesJobsAndToolsWorkWithoutTheApp() async throws {
        let rig = try Rig()
        try rig.write("a/one.txt", "hello")
        try rig.write("a/sub/two.txt", "needle in here")
        try FileManager.default.createDirectory(at: rig.root.appendingPathComponent("b"), withIntermediateDirectories: true)
        let a = rig.root.appendingPathComponent("a").path, b = rig.root.appendingPathComponent("b").path

        let listing = try await rig.client.call("fs.list", ["path": .string(a)])
        #expect(Set((listing["entries"].array ?? []).compactMap { $0["name"].string }) == ["one.txt", "sub"])

        let job = try await rig.client.call("jobs.submit", ["kind": "copy", "sources": [.string(a + "/one.txt"), .string(a + "/sub")], "destination": .string(b)])
        let done = try await rig.client.call("jobs.wait", ["id": job["id"]])
        #expect(done.array?.first?["state"] == "finished")
        #expect(FileManager.default.contents(atPath: b + "/sub/two.txt") == Data("needle in here".utf8))

        let hits = Box<String>()
        rig.client.setNotificationHandler { method, params in if method == "tools.find.hit" { hits.add(params["path"].string ?? "") } }
        let found = try await rig.client.call("tools.find", ["root": .string(rig.at), "text": "needle", "stream": true])
        #expect(found["count"] == 2)
        #expect(hits.all.sorted() == [rig.at + "/a/sub/two.txt", rig.at + "/b/sub/two.txt"])

        #expect(try await rig.client.call("tools.compare", ["a": .string(a + "/one.txt"), "b": .string(b + "/one.txt")])["identical"] == true)
        let scan = try await rig.client.call("tools.sync.scan", ["left": .string(a), "right": .string(b)])
        #expect((scan["items"].array ?? []).allSatisfy { $0["state"] == "equal" })

        let plan = try await rig.client.call("tools.rename.plan", ["folder": .string(b), "names": ["one.txt"], "rule": ["name": "[N]-[C]", "counterDigits": 2]])
        #expect(plan.array?.first?["new"] == "one-01.txt")
        _ = try await rig.client.call("tools.rename.apply", ["folder": .string(b), "proposals": plan])
        #expect(FileManager.default.fileExists(atPath: b + "/one-01.txt"))
    }

    @Test func mistakesComeBackAsErrorsNotCrashes() async throws {
        let rig = try Rig()
        do {
            _ = try await rig.client.call("fs.list", ["path": .string(rig.at + "/missing")])
            Issue.record("expected an error")
        } catch let error as RPCError {
            #expect(error.vfs == .notFound)
        }
        for (method, params) in [("fs.list", JSONValue.null), ("fs.list", ["path": "relative/path"]), ("fs.list", ["path": "nosuch:/x"]),
                                 ("jobs.submit", ["kind": "explode", "sources": ["/tmp"]]), ("volumes.add", ["url": "gopher://x"]), ("no.such.method", nil),
                                 ("tools.rename.apply", ["folder": .string(rig.at), "proposals": [["old": "a", "new": "../escape"]]])] as [(String, JSONValue)] {
            await #expect(throws: RPCError.self, "\(method) \(params.text())") { try await rig.client.call(method, params) }
        }
    }

    @Test func switchingTheSocketOffDropsClientsAndRefusesNewOnes() async throws {
        let rig = try Rig()
        #expect(try await rig.client.call("core.info")["name"] == "Dualis")
        let client = rig.client
        let waiting = Task { try await client.call("events.subscribe") }
        try await Task.sleep(for: .milliseconds(100))
        rig.socket.stop()
        await #expect(throws: RPCError.self) { try await waiting.value }
        await #expect(throws: RPCError.self) { try await rig.client.call("core.info") }
        let path = ServiceSocket.path(in: rig.root.appendingPathComponent("support"))
        #expect(throws: UnixSocketError.self) { try UnixSocket.connect(path) }
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func aPluginVolumeIsMappedAndUsedThroughTheSocket() async throws {
        let rig = try Rig()
        try rig.installMemoryPlugin()
        try rig.write("a/note.txt", "kept in memory")
        #expect(try await rig.client.call("plugins.list").array?.first?["problem"] == .null)

        let added = try await rig.client.call("volumes.add", ["url": "plugin://memory/", "name": "mem", "secret": "s3cret-for-the-plugin"])
        #expect(added["state"] == "online")
        // Nothing the socket hands out may carry a stored secret.
        #expect(!(try await rig.client.call("volumes.list")).text().contains("s3cret"))

        let job = try await rig.client.call("jobs.submit", ["kind": "copy", "sources": [.string(rig.at + "/a/note.txt")], "destination": "mem:/samples"])
        #expect(try await rig.client.call("jobs.wait", ["id": job["id"]]).array?.first?["errors"] == [])
        let head = try await rig.client.call("fs.head", ["path": "mem:/samples/note.txt"])
        #expect(head["text"] == "kept in memory")
        #expect(try await rig.client.call("tools.compare", ["a": .string(rig.at + "/a/note.txt"), "b": "mem:/samples/note.txt"])["identical"] == true)

        _ = try await rig.client.call("volumes.remove", ["volume": "mem"])
        await #expect(throws: RPCError.self) { try await rig.client.call("fs.list", ["path": "mem:/"]) }
    }

    @Test func theCommandLineToolWorksOnItsOwnAndThroughARunningService() async throws {
        let rig = try Rig()
        try rig.write("a/one.txt", "hello")
        let tool = products().appendingPathComponent("dualisctl" + programSuffix)

        func run(_ arguments: [String]) throws -> (status: Int32, out: String) {
            let p = Process()
            p.executableURL = tool
            p.arguments = arguments
            // The support folder is injected so the tool never touches the user's real configuration.
            #if os(Windows)
            // The tool finds the Swift runtime through the search path, so the environment is kept and only the home is set.
            p.environment = ProcessInfo.processInfo.environment.merging(["DUALIS_HOME": rig.root.appendingPathComponent("support").path]) { $1 }
            #else
            p.environment = ["DUALIS_HOME": rig.root.appendingPathComponent("support").path, "HOME": NSHomeDirectory()]
            #endif
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self))
        }

        for mode in [[], ["--standalone"]] {
            let listed = try run(mode + ["--json", "ls", rig.at + "/a"])
            #expect(listed.status == 0)
            #expect(try JSONDecoder().decode(JSONValue.self, from: Data(listed.out.utf8))["entries"].array?.first?["name"] == "one.txt")
            #expect(try run(mode + ["ls", rig.at + "/missing"]).status == 1)
            #expect(try run(mode + ["sum", rig.at + "/a/one.txt"]).out.hasPrefix("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"))
        }
        #expect(try run(["frobnicate"]).status == 2)
        #expect(try run(["volume", "add"]).status == 2)
    }
}
