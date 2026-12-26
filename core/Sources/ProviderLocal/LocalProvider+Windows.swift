#if os(Windows)
import DualisKit
import Foundation
import VFSCore
import WinSDK

/// The core knows one path shape, "/a/b". On Windows the first component is the drive ("/C:/Users/x") or a server
/// ("/\\server/share/x"), and "/" is the list of drives.
public enum WinPath {
    /// "C:\Users\x" or "\\server\share\x" → the core's shape.
    public static func vfs(fromNative path: String) -> String {
        "/" + path.replacingOccurrences(of: "\\", with: "/", options: [], range: path.hasPrefix("\\\\") ? path.index(path.startIndex, offsetBy: 2)..<path.endIndex : nil)
    }

    public static func isNative(_ text: String) -> Bool {
        let s = Array(text.unicodeScalars.prefix(3))
        if text.hasPrefix("\\\\") { return true }
        return s.count >= 2 && s[1] == ":" && s[0].isASCII && s[0].properties.isAlphabetic && (s.count == 2 || s[2] == "\\" || s[2] == "/")
    }

    /// The form Win32 takes without the 260 character limit, or nil for "/" (the drive list).
    /// A native path is accepted as well, so callers holding one (temporary folders, tests) need no conversion.
    static func native(_ path: String) throws -> String? {
        let trimmed = path.drop { $0 == "/" }.replacingOccurrences(of: "/", with: "\\")
        if trimmed.isEmpty { return nil }
        if trimmed.hasPrefix("\\\\") {
            let rest = trimmed.dropFirst(2)
            guard rest.contains("\\") else { throw VFSError.unsupported }
            return "\\\\?\\UNC\\" + rest
        }
        guard isNative(trimmed) else { throw VFSError.notFound }
        return "\\\\?\\" + (trimmed.count == 2 ? trimmed + "\\" : trimmed)
    }

    /// The server's name when the path names a server alone ("/\server"), whose content is its list of shares.
    static func server(_ path: String) -> String? {
        let trimmed = path.drop { $0 == "/" }.replacingOccurrences(of: "/", with: "\\")
        guard trimmed.hasPrefix("\\\\") else { return nil }
        let rest = trimmed.dropFirst(2).drop(while: { $0 == "\\" })
        let name = rest.prefix { $0 != "\\" }
        guard !name.isEmpty, rest.dropFirst(name.count).allSatisfy({ $0 == "\\" }) else { return nil }
        return String(name)
    }

    /// The disk shares a server offers to this user. Administrative shares (C$, IPC$) and printers are left out.
    static func shares(_ server: String) throws -> [String] {
        var buffer: LPBYTE?
        var read: DWORD = 0, total: DWORD = 0
        // Level 1: name and type. -1: let the system choose the buffer size.
        let status = ("\\\\" + server).withCString(encodedAs: UTF16.self) {
            NetShareEnum(UnsafeMutablePointer(mutating: $0), 1, &buffer, DWORD.max, &read, &total, nil)
        }
        defer { if let buffer { NetApiBufferFree(buffer) } }
        // 234: more entries than fit; what was read is still good.
        guard status == 0 || status == 234, let buffer else { throw error(status) }
        return buffer.withMemoryRebound(to: SHARE_INFO_1.self, capacity: Int(read)) { list in
            (0..<Int(read)).compactMap { index -> String? in
                // Type 0 is a plain disk share; special ones carry extra bits.
                guard list[index].shi1_type == 0, let name = list[index].shi1_netname else { return nil }
                return String(decodingCString: name, as: UTF16.self)
            }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
    }

    static func required(_ path: String) throws -> String {
        guard let native = try native(path) else { throw VFSError.unsupported }
        return native
    }

    static func drives() -> [String] {
        let mask = GetLogicalDrives()
        return (0..<26).filter { mask & (1 << DWORD($0)) != 0 }.map { String(UnicodeScalar(UInt8(65 + $0))) + ":" }
    }

    static func volumeLabel(_ drive: String) -> String {
        // Asking a network drive that is not connected can block for a long time; its letter is enough.
        guard (drive + "\\").withCString(encodedAs: UTF16.self, { GetDriveTypeW($0) }) != UINT(DRIVE_REMOTE) else { return "" }
        var name = [WCHAR](repeating: 0, count: 262)
        let ok = (drive + "\\").withCString(encodedAs: UTF16.self) { GetVolumeInformationW($0, &name, DWORD(name.count), nil, nil, nil, nil, 0) }
        return ok ? String(decodingCString: name, as: UTF16.self) : ""
    }

    static func attributes(_ path: String) -> WIN32_FILE_ATTRIBUTE_DATA? {
        guard let native = try? native(path) else { return nil }
        var data = WIN32_FILE_ATTRIBUTE_DATA()
        let ok = native.withCString(encodedAs: UTF16.self) { GetFileAttributesExW($0, GetFileExInfoStandard, &data) }
        return ok ? data : nil
    }

    static func error(_ code: DWORD = GetLastError()) -> VFSError {
        switch Int32(code) {
        case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND, ERROR_INVALID_NAME, ERROR_BAD_NETPATH, ERROR_BAD_NET_NAME, ERROR_INVALID_DRIVE: return .notFound
        case ERROR_DIRECTORY: return .notDirectory
        case ERROR_ACCESS_DENIED: return .permissionDenied
        case ERROR_FILE_EXISTS, ERROR_ALREADY_EXISTS, ERROR_DIR_NOT_EMPTY: return .exists
        // The job engine recognises this code and falls back to copy + delete.
        case ERROR_NOT_SAME_DEVICE: return .io(EXDEV)
        case ERROR_NOT_READY: return .offline
        default: return .io(Int32(code))
        }
    }

    static func seconds(_ time: FILETIME) -> Double {
        let ticks = UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)
        return Double(ticks) / 1e7 - 11_644_473_600
    }

    static func fileTime(_ seconds: Double) -> FILETIME {
        let ticks = UInt64(max(0, (seconds + 11_644_473_600) * 1e7))
        return FILETIME(dwLowDateTime: DWORD(truncatingIfNeeded: ticks), dwHighDateTime: DWORD(truncatingIfNeeded: ticks >> 32))
    }

    static func open(_ native: String, access: DWORD, creation: DWORD, flags: DWORD = DWORD(FILE_ATTRIBUTE_NORMAL)) throws -> HANDLE {
        let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
        let handle = native.withCString(encodedAs: UTF16.self) { CreateFileW($0, access, share, nil, creation, flags, nil) }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw error() }
        return handle
    }

    /// Entry.mode has no Windows meaning yet; read-only is the one attribute that maps onto it.
    static func mode(_ attributes: DWORD) -> UInt16 {
        let directory = attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
        let readOnly = attributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0
        return directory ? (readOnly ? 0o555 : 0o755) : (readOnly ? 0o444 : 0o644)
    }

    /// What a link points to: kind and size of the target, or nil when it dangles.
    static func target(_ native: String) -> (kind: Entry.Kind, size: Int64)? {
        guard let handle = try? open(native, access: 0, creation: DWORD(OPEN_EXISTING), flags: DWORD(FILE_FLAG_BACKUP_SEMANTICS)) else { return nil }
        defer { CloseHandle(handle) }
        var info = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &info) else { return nil }
        let directory = info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
        return (directory ? .directory : .file, directory ? 0 : Int64(info.nFileSizeHigh) << 32 | Int64(info.nFileSizeLow))
    }
}

public struct LocalProvider: FileProvider {
    public init() {}

    public func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    try BulkLister.list(path) { batch in
                        continuation.yield(batch)
                        return !Task.isCancelled
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func stat(_ path: String) async throws -> Entry {
        if let server = WinPath.server(path) { return Entry(name: server, kind: .directory) }
        guard let native = try WinPath.native(path) else { return Entry(name: "/", kind: .directory) }
        guard let data = WinPath.attributes(path) else { throw WinPath.error() }
        let name = String(native.split(separator: "\\").last ?? "")
        return BulkLister.entry(name: name, attributes: data.dwFileAttributes, sizeHigh: data.nFileSizeHigh, sizeLow: data.nFileSizeLow,
                                written: data.ftLastWriteTime, native: native)
    }

    public func mkdir(_ path: String) async throws {
        let native = try WinPath.required(path)
        guard native.withCString(encodedAs: UTF16.self, { CreateDirectoryW($0, nil) }) else { throw WinPath.error() }
    }

    public func remove(_ path: String) async throws {
        let native = try WinPath.required(path)
        guard let data = WinPath.attributes(path) else { throw WinPath.error() }
        // A link to a folder is a directory entry itself and is removed as one; its target stays.
        let directory = data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
        guard native.withCString(encodedAs: UTF16.self, { directory ? RemoveDirectoryW($0) : DeleteFileW($0) }) else { throw WinPath.error() }
    }

    public func trash(_ path: String) async throws {
        guard WinPath.attributes(path) != nil else { throw WinPath.error() }
        // The shell does not take the long-path form, and wants the list of names closed by a second zero.
        let plain = String(try WinPath.required(path).dropFirst(4))
        guard !plain.hasPrefix("UNC\\"), plain.utf16.count < Int(MAX_PATH) else { throw VFSError.unsupported }
        var from = Array(plain.utf16) + [0, 0]
        let result = from.withUnsafeMutableBufferPointer { from -> Int32 in
            var operation = SHFILEOPSTRUCTW()
            operation.wFunc = UINT(FO_DELETE)
            operation.pFrom = UnsafePointer(from.baseAddress)
            operation.fFlags = FILEOP_FLAGS(FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI)
            return SHFileOperationW(&operation)
        }
        guard result == 0 else { throw WinPath.error(DWORD(result)) }
    }

    public func rename(_ from: String, to: String) async throws {
        let source = try WinPath.required(from), target = try WinPath.required(to)
        // Replaces an existing file like rename(2) does; across drives it fails so the engine can copy instead.
        let moved = source.withCString(encodedAs: UTF16.self) { s in
            target.withCString(encodedAs: UTF16.self) { MoveFileExW(s, $0, DWORD(MOVEFILE_REPLACE_EXISTING)) }
        }
        guard moved else { throw WinPath.error() }
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        let handle = try WinPath.open(try WinPath.required(path), access: DWORD(GENERIC_READ), creation: DWORD(OPEN_EXISTING))
        defer { CloseHandle(handle) }
        guard SetFilePointerEx(handle, LARGE_INTEGER(QuadPart: offset), nil, DWORD(FILE_BEGIN)) else { throw WinPath.error() }
        var data = Data(count: length)
        var total = 0
        // ReadFile may return fewer bytes than asked for before the end; a short result must mean end of file.
        while total < length {
            var n: DWORD = 0
            let ok = data.withUnsafeMutableBytes { ReadFile(handle, $0.baseAddress! + total, DWORD(clamping: length - total), &n, nil) }
            guard ok else { throw WinPath.error() }
            if n == 0 { break }
            total += Int(n)
        }
        data.count = total
        return data
    }

    public func write(_ path: String, offset: Int64, data: Data) async throws {
        // Offset 0 starts a fresh file; later offsets append to the one being transferred.
        let handle = try WinPath.open(try WinPath.required(path), access: DWORD(GENERIC_WRITE), creation: DWORD(offset == 0 ? CREATE_ALWAYS : OPEN_ALWAYS))
        defer { CloseHandle(handle) }
        guard SetFilePointerEx(handle, LARGE_INTEGER(QuadPart: offset), nil, DWORD(FILE_BEGIN)) else { throw WinPath.error() }
        var written = 0
        while written < data.count {
            var n: DWORD = 0
            let ok = data.withUnsafeBytes { WriteFile(handle, $0.baseAddress! + written, DWORD(clamping: data.count - written), &n, nil) }
            guard ok else { throw WinPath.error() }
            written += Int(n)
        }
    }

    /// CopyFileEx keeps attributes, dates and alternate streams, and clones blocks on ReFS when it can.
    public nonisolated var parallelTransfers: Int { 4 }

    public func copyNative(_ from: String, to: String, onBytes: @escaping @Sendable (Int64) -> Void, isCancelled: @escaping @Sendable () -> Bool) async throws -> Bool {
        let source = try WinPath.required(from), target = try WinPath.required(to)
        return try await Task.detached(priority: .userInitiated) {
            let context = Unmanaged.passRetained(CopyContext(onBytes: onBytes, isCancelled: isCancelled))
            defer { context.release() }
            let progress: LPPROGRESS_ROUTINE = { _, transferred, _, _, _, _, _, _, raw in
                guard let raw else { return DWORD(PROGRESS_CONTINUE) }
                let ctx = Unmanaged<CopyContext>.fromOpaque(raw).takeUnretainedValue()
                ctx.onBytes(transferred.QuadPart)
                return DWORD(ctx.isCancelled() ? PROGRESS_CANCEL : PROGRESS_CONTINUE)
            }
            let copied = source.withCString(encodedAs: UTF16.self) { s in
                target.withCString(encodedAs: UTF16.self) { CopyFileExW(s, $0, progress, context.toOpaque(), nil, DWORD(COPY_FILE_COPY_SYMLINK)) }
            }
            if !copied {
                let code = GetLastError()
                if isCancelled() || code == DWORD(ERROR_REQUEST_ABORTED) { throw CancellationError() }
                throw WinPath.error(code)
            }
            return true
        }.value
    }

    public func setModified(_ path: String, to time: Double) async throws {
        let handle = try WinPath.open(try WinPath.required(path), access: DWORD(FILE_WRITE_ATTRIBUTES), creation: DWORD(OPEN_EXISTING),
                                      flags: DWORD(FILE_FLAG_BACKUP_SEMANTICS))
        defer { CloseHandle(handle) }
        var written = WinPath.fileTime(time)
        guard SetFileTime(handle, nil, nil, &written) else { throw WinPath.error() }
    }
}

private final class CopyContext {
    let onBytes: @Sendable (Int64) -> Void
    let isCancelled: @Sendable () -> Bool

    init(onBytes: @escaping @Sendable (Int64) -> Void, isCancelled: @escaping @Sendable () -> Bool) {
        self.onBytes = onBytes
        self.isCancelled = isCancelled
    }
}

enum BulkLister {
    static func entry(name: String, attributes: DWORD, sizeHigh: DWORD, sizeLow: DWORD, written: FILETIME, native: @autoclosure () -> String) -> Entry {
        var kind: Entry.Kind = attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 ? .directory : .file
        var size = kind == .directory ? 0 : Int64(sizeHigh) << 32 | Int64(sizeLow)
        let isLink = attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
        if isLink, kind == .file, let target = WinPath.target(native()) {
            // Follow the link once so Enter on a linked folder navigates and a linked file shows its real size.
            (kind, size) = target
        }
        var flags: Entry.Flags = []
        if attributes & DWORD(FILE_ATTRIBUTE_HIDDEN) != 0 { flags.insert(.hidden) }
        if attributes & DWORD(FILE_ATTRIBUTE_SYSTEM) != 0 { flags.insert(.system) }
        if attributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0 { flags.insert(.readOnly) }
        return Entry(name: name, kind: kind, isLink: isLink, size: size, modified: WinPath.seconds(written), mode: WinPath.mode(attributes), flags: flags)
    }

    /// FindFirstFileEx with the basic info level and large fetch returns name, attributes, size and time for many
    /// entries per system call and skips the 8.3 short names.
    static func list(_ path: String, onBatch: ([Entry]) -> Bool) throws {
        if let server = WinPath.server(path) {
            _ = onBatch(try WinPath.shares(server).map { Entry(name: $0, kind: .directory) })
            return
        }
        guard let native = try WinPath.native(path) else {
            _ = onBatch(WinPath.drives().map { Entry(name: $0, kind: .directory) })
            return
        }
        let folder = native.hasSuffix("\\") ? native : native + "\\"
        var data = WIN32_FIND_DATAW()
        let handle = (folder + "*").withCString(encodedAs: UTF16.self) {
            FindFirstFileExW($0, FindExInfoBasic, &data, FindExSearchNameMatch, nil, DWORD(FIND_FIRST_EX_LARGE_FETCH))
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            // The root of an empty drive has not even "." to report.
            if code == DWORD(ERROR_FILE_NOT_FOUND) { return }
            // Searching below a file reports "path not found"; the caller needs to know it is not a folder.
            if let data = WinPath.attributes(path), data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0 { throw VFSError.notDirectory }
            throw WinPath.error(code)
        }
        defer { FindClose(handle) }

        var batch: [Entry] = []
        batch.reserveCapacity(4096)
        repeat {
            let name = withUnsafePointer(to: &data.cFileName) {
                $0.withMemoryRebound(to: WCHAR.self, capacity: Int(MAX_PATH)) { String(decodingCString: $0, as: UTF16.self) }
            }
            if name == "." || name == ".." { continue }
            batch.append(entry(name: name, attributes: data.dwFileAttributes, sizeHigh: data.nFileSizeHigh, sizeLow: data.nFileSizeLow,
                               written: data.ftLastWriteTime, native: folder + name))
            if batch.count == 4096 {
                if !onBatch(batch) { return }
                batch.removeAll(keepingCapacity: true)
            }
        } while FindNextFileW(handle, &data)
        let code = GetLastError()
        guard code == DWORD(ERROR_NO_MORE_FILES) else { throw WinPath.error(code) }
        if !batch.isEmpty { _ = onBatch(batch) }
    }
}
#endif
