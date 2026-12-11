import Foundation

/// One end of a JSON-RPC 2.0 conversation over a pair of file descriptors, one JSON document per line.
/// Both ends may call and both may answer, so the same class serves the control socket, the CLI and plugins.
public final class RPCPeer: @unchecked Sendable {
    /// The peer is passed in so a handler can send notifications while its request is still running (search hits).
    public typealias Handler = @Sendable (_ method: String, _ params: JSONValue, _ peer: RPCPeer) async throws -> JSONValue

    /// A single message may not exceed this. Without a cap a peer could make the process buffer without bound.
    public static let maxMessageBytes = 64 << 20

    private let input: Int32
    private let output: Int32
    private let closeDescriptors: Bool
    private let handler: Handler?
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    private var closed = false
    private var outputOpen = true
    private var onNotification: (@Sendable (String, JSONValue) -> Void)?
    private var onClose: (@Sendable () -> Void)?

    public init(input: Int32, output: Int32, closeDescriptors: Bool = true, handler: Handler? = nil) {
        self.input = input
        self.output = output
        self.closeDescriptors = closeDescriptors
        self.handler = handler
    }

    public func setNotificationHandler(_ f: @escaping @Sendable (String, JSONValue) -> Void) { lock.withLock { onNotification = f } }
    public func setCloseHandler(_ f: @escaping @Sendable () -> Void) { lock.withLock { onClose = f } }

    public func start() {
        let thread = Thread { [self] in readLoop() }
        thread.name = "dualis.rpc"
        thread.start()
    }

    // MARK: Sending

    public func call(_ method: String, _ params: JSONValue = .null) async throws -> JSONValue {
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let refused = lock.withLock { () -> Bool in
                    if closed { return true }
                    pending[id] = continuation
                    return false
                }
                if refused { return continuation.resume(throwing: RPCError.closed) }
                send(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params])
            }
        } onCancel: {
            // The other side stops the work; its "cancelled" answer then ends the call here.
            send(["jsonrpc": "2.0", "method": "$/cancel", "params": ["id": .number(Double(id))]])
        }
    }

    public func notify(_ method: String, _ params: JSONValue = .null) {
        send(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    private func send(_ message: JSONValue) {
        guard var data = try? JSONEncoder().encode(message) else { return }
        data.append(0x0A)
        writeLock.lock()
        defer { writeLock.unlock() }
        // A descriptor number is reused by the system after close; writing to it then would hit an unrelated file.
        guard outputOpen else { return }
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Descriptor.write(output, raw.baseAddress! + offset, raw.count - offset)
                if n > 0 { offset += n } else if errno != EINTR && errno != EAGAIN { break }
            }
        }
    }

    // MARK: Receiving

    private func readLoop() {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let n = Descriptor.read(input, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            buffer.append(chunk, count: n)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                if !line.isEmpty { receive(line) }
            }
            if buffer.count > Self.maxMessageBytes { break }
        }
        shutdown()
    }

    private static func key(_ id: JSONValue) -> String { id.text() }

    private func receive(_ line: Data) {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line), case .object = message else {
            return send(["jsonrpc": "2.0", "id": nil, "error": (try? JSONValue(encoding: RPCError.parse)) ?? nil])
        }
        let id = message["id"]
        if let method = message["method"].string {
            let params = message["params"]
            if id.isNull {
                if method == "$/cancel" {
                    lock.withLock { running[Self.key(params["id"])] }?.cancel()
                } else {
                    lock.withLock { onNotification }?(method, params)
                }
                return
            }
            let key = Self.key(id)
            let task = Task { [self] in
                var reply: JSONValue
                do {
                    guard let handler else { throw RPCError.methodNotFound(method) }
                    reply = ["jsonrpc": "2.0", "id": id, "result": try await handler(method, params, self)]
                } catch {
                    reply = ["jsonrpc": "2.0", "id": id, "error": (try? JSONValue(encoding: RPCError(error))) ?? nil]
                }
                lock.withLock { running[key] = nil }
                send(reply)
            }
            lock.withLock { if closed { task.cancel() } else { running[key] = task } }
        } else if let n = id.int, let continuation = lock.withLock({ pending.removeValue(forKey: n) }) {
            if message["error"].isNull {
                continuation.resume(returning: message["result"])
            } else {
                continuation.resume(throwing: (try? message["error"].decode(RPCError.self)) ?? RPCError(code: -32603, message: "Malformed error"))
            }
        }
    }

    /// Ends the conversation: waiting callers fail, running requests are cancelled. On a pipe pair this closes
    /// our writing end, which the other process sees as end of input.
    public func close() {
        Descriptor.interrupt(input)
        if input != output { closeOutput() }
    }

    private func closeOutput() {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard outputOpen else { return }
        outputOpen = false
        if closeDescriptors { Descriptor.close(output) }
    }

    private func shutdown() {
        let (waiting, tasks, callback) = lock.withLock { () -> ([CheckedContinuation<JSONValue, Error>], [Task<Void, Never>], (@Sendable () -> Void)?) in
            guard !closed else { return ([], [], nil) }
            closed = true
            defer { pending = [:]; running = [:] }
            return (Array(pending.values), Array(running.values), onClose)
        }
        waiting.forEach { $0.resume(throwing: RPCError.closed) }
        tasks.forEach { $0.cancel() }
        if output != input { closeOutput() } else { writeLock.withLock { outputOpen = false } }
        if closeDescriptors { Descriptor.close(input) }
        callback?()
    }
}
