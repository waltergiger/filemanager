import Foundation
#if os(Windows)
import WinSDK
#endif

/// The few descriptor calls a conversation needs, so RPCPeer reads the same on every system.
public enum Descriptor {
    #if os(Windows)
    public static let standardInput: Int32 = 0
    public static let standardOutput: Int32 = 1

    /// The C runtime would otherwise translate line ends and stop reading at Ctrl-Z.
    public static func makeBinary(_ fd: Int32) { _ = _setmode(fd, _O_BINARY) }

    /// A descriptor for a copy of a handle Foundation owns (a Pipe's end), so each side closes only its own.
    public static func adopt(_ handle: HANDLE) -> Int32 {
        var copy: HANDLE?
        guard DuplicateHandle(GetCurrentProcess(), handle, GetCurrentProcess(), &copy, 0, false, DWORD(DUPLICATE_SAME_ACCESS)), let copy else { return -1 }
        return _open_osfhandle(Int(bitPattern: copy), _O_BINARY)
    }

    // A descriptor is either one of the C runtime (standard input and output, a plugin's pipes) or the number of
    // a named-pipe end, which has its own reading and writing.
    static func read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        if PipeChannel.owns(fd) { return PipeChannel.find(fd)?.read(buffer, count) ?? 0 }
        return Int(_read(fd, buffer, UInt32(clamping: count)))
    }

    static func write(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
        if PipeChannel.owns(fd) { return PipeChannel.find(fd)?.write(buffer, count) ?? -1 }
        return Int(_write(fd, buffer, UInt32(clamping: count)))
    }

    public static func close(_ fd: Int32) {
        if PipeChannel.owns(fd) { PipeChannel.remove(fd)?.close() } else { _ = _close(fd) }
    }

    /// Wakes a thread blocked in `read` on this descriptor.
    static func interrupt(_ fd: Int32) {
        if PipeChannel.owns(fd) { PipeChannel.find(fd)?.interrupt(); return }
        let handle = HANDLE(bitPattern: _get_osfhandle(fd))
        if let handle, handle != INVALID_HANDLE_VALUE { CancelIoEx(handle, nil) }
    }
    #else
    public static let standardInput: Int32 = STDIN_FILENO
    public static let standardOutput: Int32 = STDOUT_FILENO

    public static func makeBinary(_ fd: Int32) {}

    static func read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int { systemRead(fd, buffer, count) }
    static func write(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int { systemWrite(fd, buffer, count) }
    public static func close(_ fd: Int32) { systemClose(fd) }
    static func interrupt(_ fd: Int32) { shutdown(fd, SHUT_RDWR) }
    #endif
}

#if !os(Windows)
// Outside the type, where `read`, `write` and `close` still mean the system calls and not the methods above.
private func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int { read(fd, buffer, count) }
private func systemWrite(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int { write(fd, buffer, count) }
private func systemClose(_ fd: Int32) { _ = close(fd) }
#endif
