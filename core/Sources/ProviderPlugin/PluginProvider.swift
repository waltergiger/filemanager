import DualisKit
import Foundation
import RPC
import VFSCore

public struct PluginConfig: Sendable {
    public var plugin: InstalledPlugin
    public var user: String
    public var path: String
    public var secret: String?
    public var startTimeout: Duration
    public var requestTimeout: Duration

    public init(plugin: InstalledPlugin, user: String = "", path: String = "/", secret: String? = nil,
                startTimeout: Duration = .seconds(3), requestTimeout: Duration = .seconds(30)) {
        self.plugin = plugin
        self.user = user
        self.path = path
        self.secret = secret
        self.startTimeout = startTimeout
        self.requestTimeout = requestTimeout
    }
}

/// A volume served by a separate program that speaks the provider protocol as JSON-RPC over its standard input and
/// output. Running it as its own process means a plugin that crashes or hangs costs one volume, which then turns
/// pale like any unreachable server, and never the app.
public actor PluginProvider: ConnectableProvider {
    public static let protocolVersion = 1

    private let config: PluginConfig
    private var process: Process?
    private var peer: RPCPeer?
    private var pipes: [Pipe] = []

    public init(config: PluginConfig) {
        self.config = config
    }

    public func connect() async throws -> String? {
        await disconnect()
        if config.plugin.problem != nil { throw VFSError.permissionDenied }
        // Writing to a plugin that has died must come back as an error, not as a signal that ends this process.
        #if !os(Windows)
        signal(SIGPIPE, SIG_IGN)
        #endif

        let toPlugin = Pipe(), fromPlugin = Pipe()
        let process = Process()
        process.executableURL = config.plugin.executable
        process.currentDirectoryURL = config.plugin.directory
        // The plugin gets a minimal environment: whatever tokens or keys the user's shell or the app carry stay here.
        let inherited = ProcessInfo.processInfo.environment
        #if os(Windows)
        let system = inherited["SystemRoot"] ?? "C:\\Windows"
        // A plugin written in Swift needs the Swift runtime. It gets the folder this process loaded its own
        // runtime from, which is trusted already, and nothing else of the user's search path.
        let search = ([WindowsAccess.runtimeFolder()].compactMap { $0 } + [system + "\\System32"]).joined(separator: ";")
        process.environment = ["SystemRoot": system, "PATH": search, "USERPROFILE": NSHomeDirectory(), "TEMP": NSTemporaryDirectory(),
                               "TMP": NSTemporaryDirectory(), "DUALIS_PLUGIN_PROTOCOL": String(Self.protocolVersion)]
        #else
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(),
                               "LANG": inherited["LANG"] ?? "en_US.UTF-8", "DUALIS_PLUGIN_PROTOCOL": String(Self.protocolVersion)]
        #endif
        process.standardInput = toPlugin
        process.standardOutput = fromPlugin
        process.standardError = Self.log(for: config.plugin)
        do { try process.run() } catch { throw VFSError.offline }

        #if os(Windows)
        let peer = RPCPeer(input: Descriptor.adopt(fromPlugin.fileHandleForReading._handle), output: Descriptor.adopt(toPlugin.fileHandleForWriting._handle))
        #else
        let peer = RPCPeer(input: fromPlugin.fileHandleForReading.fileDescriptor, output: toPlugin.fileHandleForWriting.fileDescriptor,
                           closeDescriptors: false)
        #endif
        peer.start()
        self.process = process
        self.peer = peer
        pipes = [toPlugin, fromPlugin]
        do {
            // The secret goes down the private pipe, never into arguments or environment, where other processes could read it.
            let hello: JSONValue = ["protocol": .number(Double(Self.protocolVersion)), "user": .string(config.user), "path": .string(config.path),
                                    "secret": config.secret.map { .string($0) } ?? nil]
            _ = try await Deadline.run(config.startTimeout) { try await peer.call("initialize", hello) }
        } catch {
            await disconnect()
            throw Self.map(error)
        }
        return nil
    }

    public func disconnect() async {
        guard let process else { return }
        try? pipes.first?.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        self.process = nil
        peer = nil
        pipes = []
    }

    private static func log(for plugin: InstalledPlugin) -> Any {
        let url = plugin.directory.appendingPathComponent("plugin.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return FileHandle.nullDevice }
        // The log starts over once it is large; a chatty plugin must not fill the disk.
        if (try? handle.seekToEnd()) ?? 0 > 1 << 20 { try? handle.truncate(atOffset: 0) }
        return handle
    }

    static func map(_ error: Error) -> VFSError {
        if let e = error as? VFSError { return e }
        if let e = error as? RPCError { return e == .closed ? .offline : e.kind == nil && e.code == -32601 ? .unsupported : e.vfs }
        return .io(EIO)
    }

    private func call(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        guard let peer, process?.isRunning == true else { throw VFSError.offline }
        do {
            return try await Deadline.run(config.requestTimeout) { try await peer.call(method, params) }
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: Provider

    public nonisolated func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let reply = try await self.call("list", ["path": .string(path)])
                    continuation.yield(try Self.decode([WireEntry].self, reply["entries"]).map(\.entry))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ value: JSONValue) throws -> T {
        do { return try value.decode(T.self) } catch { throw VFSError.io(EPROTO) }
    }

    public func stat(_ path: String) async throws -> Entry {
        try Self.decode(WireEntry.self, try await call("stat", ["path": .string(path)])).entry
    }

    public func mkdir(_ path: String) async throws { _ = try await call("mkdir", ["path": .string(path)]) }
    public func remove(_ path: String) async throws { _ = try await call("remove", ["path": .string(path)]) }
    public func rename(_ from: String, to: String) async throws { _ = try await call("rename", ["from": .string(from), "to": .string(to)]) }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        let reply = try await call("read", ["path": .string(path), "offset": .number(Double(offset)), "length": .number(Double(length))])
        guard let text = reply["base64"].string, let data = Data(base64Encoded: text) else { throw VFSError.io(EPROTO) }
        // A plugin may answer with less than asked for, never with more.
        guard data.count <= length else { throw VFSError.io(EPROTO) }
        return data
    }

    public func write(_ path: String, offset: Int64, data: Data) async throws {
        _ = try await call("write", ["path": .string(path), "offset": .number(Double(offset)), "base64": .string(data.base64EncodedString())])
    }

    public func finishWrite(_ path: String, commit: Bool) async throws {
        do {
            _ = try await call("finishWrite", ["path": .string(path), "commit": .bool(commit)])
        } catch VFSError.unsupported {
            // Optional for plugins that write in place.
        }
    }

    public func setModified(_ path: String, to time: Double) async throws {
        _ = try await call("setModified", ["path": .string(path), "time": .number(time)])
    }
}
