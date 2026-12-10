import Foundation
import RPC
import Testing
import VFSCore

private func socketPath() -> String { "/tmp/dualis-t-\(UUID().uuidString.prefix(8)).sock" }

private let echo: RPCPeer.Handler = { method, params, peer in
    switch method {
    case "echo": return params
    case "missing": throw VFSError.notFound
    case "stream":
        for i in 0..<3 { peer.notify("tick", .number(Double(i))) }
        return "done"
    case "slow":
        try await Task.sleep(for: .seconds(30))
        return "late"
    default: throw RPCError.methodNotFound(method)
    }
}

private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) { lock.withLock { items.append(item) } }
    var all: [T] { lock.withLock { items } }
}

struct RPCOverUnixSocket {
    private func pair() throws -> (UnixSocketServer, RPCPeer) {
        let path = socketPath()
        let server = UnixSocketServer(path: path) { fd in RPCPeer(input: fd, output: fd, handler: echo).start() }
        try server.start()
        let fd = try UnixSocket.connect(path)
        let client = RPCPeer(input: fd, output: fd)
        client.start()
        return (server, client)
    }

    @Test func callsRoundTripAndErrorsKeepTheirMeaning() async throws {
        let (server, client) = try pair()
        defer { client.close(); server.stop() }
        let sent: JSONValue = ["text": "häuser/日本", "n": 42, "big": 5_000_000_000, "list": [true, nil, 1.5]]
        #expect(try await client.call("echo", sent) == sent)
        await #expect(throws: RPCError.self) { try await client.call("nope") }
        do {
            _ = try await client.call("missing")
            Issue.record("expected an error")
        } catch let error as RPCError {
            #expect(error.vfs == .notFound)
        }
    }

    @Test func notificationsArriveBeforeTheAnswer() async throws {
        let (server, client) = try pair()
        defer { client.close(); server.stop() }
        let ticks = Box<JSONValue>()
        client.setNotificationHandler { method, params in if method == "tick" { ticks.add(params) } }
        #expect(try await client.call("stream") == "done")
        #expect(ticks.all == [0, 1, 2])
    }

    @Test func cancellingACallStopsTheWorkOnTheOtherSide() async throws {
        let (server, client) = try pair()
        defer { client.close(); server.stop() }
        let started = ContinuousClock.now
        let task = Task { try await client.call("slow") }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: RPCError.self) { try await task.value }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func aClosedConnectionFailsWaitingCalls() async throws {
        let (server, client) = try pair()
        defer { server.stop() }
        let task = Task { try await client.call("slow") }
        try await Task.sleep(for: .milliseconds(100))
        client.close()
        await #expect(throws: RPCError.self) { try await task.value }
        await #expect(throws: RPCError.self) { try await client.call("echo") }
    }

    @Test func socketIsOwnerOnlyAndASecondServerIsRefused() throws {
        let (server, client) = try pair()
        defer { client.close(); server.stop() }
        let mode = (try FileManager.default.attributesOfItem(atPath: server.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
        #expect(throws: UnixSocketError.inUse) { try UnixSocketServer(path: server.path) { close($0) }.start() }
    }

    @Test func errorsMapBothWays() {
        for e in [VFSError.notFound, .offline, .authFailed, .io(28), .unknownVolume("x"), .untrusted] {
            #expect(RPCError(e).vfs == e)
        }
    }
}
