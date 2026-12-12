#if os(Windows)
import Foundation
import WinSDK

/// Who this process runs as, and who another process runs as: the Windows form of `getuid` and `getpeereid`.
public enum WindowsIdentity {
    /// The security identifier of the account a process token belongs to, copied out of the token.
    private static func user(of token: HANDLE) -> [UInt8]? {
        var needed: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &needed)
        guard needed > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(needed))
        return buffer.withUnsafeMutableBytes { raw -> [UInt8]? in
            guard GetTokenInformation(token, TokenUser, raw.baseAddress, needed, &needed),
                  let sid = raw.baseAddress?.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid else { return nil }
            return Array(UnsafeRawBufferPointer(start: sid, count: Int(GetLengthSid(sid))))
        }
    }

    private static func user(ofProcess process: HANDLE) -> [UInt8]? {
        var token: HANDLE?
        // 0x8: TOKEN_QUERY.
        guard OpenProcessToken(process, 0x8, &token), let token else { return nil }
        defer { CloseHandle(token) }
        return user(of: token)
    }

    public static func currentUser() -> [UInt8]? { user(ofProcess: GetCurrentProcess()) }

    public static func user(ofProcessID id: DWORD) -> [UInt8]? {
        // 0x1000: PROCESS_QUERY_LIMITED_INFORMATION, enough to ask for the token.
        guard let process = OpenProcess(0x1000, false, id) else { return nil }
        defer { CloseHandle(process) }
        return user(ofProcess: process)
    }

    /// The account in the text form access rules are written in ("S-1-5-21-…").
    public static func text(_ sid: [UInt8]) -> String? {
        var copy = sid
        var text: LPWSTR?
        guard copy.withUnsafeMutableBytes({ ConvertSidToStringSidW($0.baseAddress, &text) }), let text else { return nil }
        defer { LocalFree(text) }
        return String(decodingCString: text, as: UTF16.self)
    }
}

/// One end of a named pipe, used through a descriptor number like a socket. Reading and writing each have their
/// own overlapped state, so a thread blocked in `read` does not hold up a `write` from another thread.
final class PipeChannel: @unchecked Sendable {
    /// Numbers handed out for pipe ends start here, far above anything the C runtime gives out.
    private static let base: Int32 = 0x4000_0000
    private static let lock = NSLock()
    nonisolated(unsafe) private static var channels: [Int32: PipeChannel] = [:]
    nonisolated(unsafe) private static var next: Int32 = base

    let handle: HANDLE
    private let readEvent: HANDLE?
    private let writeEvent: HANDLE?

    private init(_ handle: HANDLE) {
        self.handle = handle
        readEvent = CreateEventW(nil, true, false, nil)
        writeEvent = CreateEventW(nil, true, false, nil)
    }

    static func register(_ handle: HANDLE) -> Int32 {
        lock.withLock {
            next += 1
            channels[next] = PipeChannel(handle)
            return next
        }
    }

    /// True for a number from this table, whether its pipe end is still open or already closed. Such a number
    /// must never reach the C runtime, which ends the process when handed a descriptor it does not know.
    static func owns(_ fd: Int32) -> Bool { fd > base }

    static func find(_ fd: Int32) -> PipeChannel? {
        guard fd > base else { return nil }
        return lock.withLock { channels[fd] }
    }

    static func remove(_ fd: Int32) -> PipeChannel? { lock.withLock { channels.removeValue(forKey: fd) } }

    /// Bytes read, 0 at the end (the other side hung up or the read was cancelled), -1 on an error.
    func read(_ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        var state = OVERLAPPED()
        state.hEvent = readEvent
        var done: DWORD = 0
        if !ReadFile(handle, buffer, DWORD(clamping: count), nil, &state) {
            guard GetLastError() == DWORD(ERROR_IO_PENDING) else { return 0 }
        }
        guard GetOverlappedResult(handle, &state, &done, true) else { return 0 }
        return Int(done)
    }

    func write(_ buffer: UnsafeRawPointer, _ count: Int) -> Int {
        var state = OVERLAPPED()
        state.hEvent = writeEvent
        var done: DWORD = 0
        if !WriteFile(handle, buffer, DWORD(clamping: count), nil, &state) {
            guard GetLastError() == DWORD(ERROR_IO_PENDING) else { return -1 }
        }
        guard GetOverlappedResult(handle, &state, &done, true) else { return -1 }
        return Int(done)
    }

    func interrupt() { CancelIoEx(handle, nil) }

    func close() {
        CancelIoEx(handle, nil)
        CloseHandle(handle)
    }

    // The events go only when nobody can be waiting on them any more: a thread blocked in `read` still holds this
    // object while `close` runs on another thread.
    deinit {
        if let readEvent { CloseHandle(readEvent) }
        if let writeEvent { CloseHandle(writeEvent) }
    }
}

enum NamedPipe {
    /// The pipe that stands for a socket path. Pipes live in one flat namespace for the whole machine, so the name
    /// is derived from the full path; the path lies in the user's own folder and therefore differs per user.
    static func name(for path: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.lowercased().replacingOccurrences(of: "\\", with: "/").utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return "\\\\.\\pipe\\dualis-" + String(hash, radix: 16)
    }

    static func connect(_ path: String) throws -> Int32 {
        let name = Self.name(for: path)
        for _ in 0..<3 {
            let handle = name.withCString(encodedAs: UTF16.self) {
                // 0x80000000 | 0x40000000: read and write. 3: OPEN_EXISTING.
                CreateFileW($0, 0x8000_0000 | 0x4000_0000, 0, nil, 3, DWORD(FILE_FLAG_OVERLAPPED), nil)
            }
            if let handle, handle != INVALID_HANDLE_VALUE { return PipeChannel.register(handle) }
            let code = GetLastError()
            // Every instance is busy with another client: wait for the server to offer the next one.
            guard code == DWORD(ERROR_PIPE_BUSY) else { throw UnixSocketError.system(Int32(bitPattern: code)) }
            _ = name.withCString(encodedAs: UTF16.self) { WaitNamedPipeW($0, 2000) }
        }
        throw UnixSocketError.system(Int32(ERROR_PIPE_BUSY))
    }

    /// A new instance of the pipe that waits for a client. `first` fails when another process already serves it.
    static func instance(_ name: String, first: Bool) throws -> HANDLE {
        // Access control, first layer: the pipe may be opened by the user this process runs as and by nobody
        // else. Without this rule a pipe is readable by every account on the machine.
        guard let me = WindowsIdentity.currentUser().flatMap(WindowsIdentity.text) else { throw UnixSocketError.system(Int32(ERROR_ACCESS_DENIED)) }
        var descriptor: PSECURITY_DESCRIPTOR?
        guard "D:P(A;;GA;;;\(me))".withCString(encodedAs: UTF16.self, { ConvertStringSecurityDescriptorToSecurityDescriptorW($0, 1, &descriptor, nil) }) else {
            throw UnixSocketError.system(Int32(bitPattern: GetLastError()))
        }
        defer { LocalFree(descriptor) }
        var attributes = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: descriptor, bInheritHandle: false)
        // 3: PIPE_ACCESS_DUPLEX. 0x80000: FILE_FLAG_FIRST_PIPE_INSTANCE. 8: PIPE_REJECT_REMOTE_CLIENTS, so the
        // pipe cannot be reached over the network even by the same account.
        let open: DWORD = 3 | DWORD(FILE_FLAG_OVERLAPPED) | (first ? 0x8_0000 : 0)
        let handle = name.withCString(encodedAs: UTF16.self) { CreateNamedPipeW($0, open, 8, 255, 65536, 65536, 0, &attributes) }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            throw code == DWORD(ERROR_ACCESS_DENIED) || code == DWORD(ERROR_PIPE_BUSY) ? UnixSocketError.inUse : UnixSocketError.system(Int32(bitPattern: code))
        }
        return handle
    }
}

public enum UnixSocket {
    /// Connects to a listening core and returns a descriptor for `RPCPeer`.
    public static func connect(_ path: String) throws -> Int32 { try NamedPipe.connect(path) }
}

/// The Windows stand-in for the Unix socket: a named pipe that only the owning user can reach.
public final class UnixSocketServer: @unchecked Sendable {
    public let path: String
    private let accept: @Sendable (Int32) -> Void
    private let lock = NSLock()
    private var waiting: HANDLE?
    private var stopEvent: HANDLE?

    /// `accept` receives each connected descriptor and owns it from then on.
    public init(path: String, accept: @escaping @Sendable (Int32) -> Void) {
        self.path = path
        self.accept = accept
    }

    public func start() throws {
        let name = NamedPipe.name(for: path)
        let first = try NamedPipe.instance(name, first: true)
        let stop = CreateEventW(nil, true, false, nil)
        lock.withLock { waiting = first; stopEvent = stop }
        let thread = Thread { [self] in acceptLoop(name) }
        thread.name = "dualis.rpc.accept"
        thread.start()
    }

    private func acceptLoop(_ name: String) {
        let (first, stop) = lock.withLock { (waiting, stopEvent) }
        guard var instance = first else { return }
        let connected = CreateEventW(nil, true, false, nil)
        defer { if let connected { CloseHandle(connected) } }
        while true {
            var state = OVERLAPPED()
            state.hEvent = connected
            ResetEvent(connected)
            var isConnected = ConnectNamedPipe(instance, &state)
            if !isConnected {
                switch GetLastError() {
                case DWORD(ERROR_PIPE_CONNECTED): isConnected = true
                case DWORD(ERROR_IO_PENDING):
                    var events = [connected, stop]
                    // Index 0: a client arrived. Anything else: the server is being stopped.
                    if WaitForMultipleObjects(2, &events, false, INFINITE) == 0 {
                        var ignored: DWORD = 0
                        isConnected = GetOverlappedResult(instance, &state, &ignored, false)
                    } else {
                        CancelIoEx(instance, nil)
                        CloseHandle(instance)
                        lock.withLock { waiting = nil }
                        return
                    }
                default: break
                }
            }
            let client = instance
            // The next instance exists before this client is served, so the pipe never disappears in between.
            guard let next = try? NamedPipe.instance(name, first: false) else {
                CloseHandle(client)
                lock.withLock { waiting = nil }
                return
            }
            instance = next
            let stopped = lock.withLock { () -> Bool in
                if waiting == nil { return true }
                waiting = next
                return false
            }
            if stopped {
                CloseHandle(client)
                CloseHandle(next)
                return
            }
            // Access control, second layer: the system tells us which process connected. Anyone but the user this
            // process runs as is turned away, whatever the pipe's access rule says.
            var processID: DWORD = 0
            guard isConnected, GetNamedPipeClientProcessId(client, &processID),
                  let peer = WindowsIdentity.user(ofProcessID: processID), let me = WindowsIdentity.currentUser(), peer == me else {
                CloseHandle(client)
                continue
            }
            accept(PipeChannel.register(client))
        }
    }

    public func stop() {
        let stop = lock.withLock { () -> HANDLE? in
            waiting = nil
            defer { stopEvent = nil }
            return stopEvent
        }
        if let stop { SetEvent(stop) }
    }
}
#endif
