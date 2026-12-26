#if canImport(Darwin)
import Darwin
import DualisKit
import Foundation
import VFSCore

private final class CopyContext {
    let onBytes: @Sendable (Int64) -> Void
    let isCancelled: @Sendable () -> Bool

    init(onBytes: @escaping @Sendable (Int64) -> Void, isCancelled: @escaping @Sendable () -> Bool) {
        self.onBytes = onBytes
        self.isCancelled = isCancelled
    }
}

extension LocalProvider {
    public func mkdir(_ path: String) async throws {
        guard Darwin.mkdir(path, 0o777) == 0 else { throw BulkLister.map(errno) }
    }

    public func remove(_ path: String) async throws {
        var st = Darwin.stat()
        guard lstat(path, &st) == 0 else { throw BulkLister.map(errno) }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        guard (isDir ? rmdir(path) : unlink(path)) == 0 else { throw BulkLister.map(errno) }
    }

    public func trash(_ path: String) async throws {
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            throw VFSError.notFound
        } catch {
            throw VFSError.io(Int32((error as NSError).code))
        }
    }

    public func rename(_ from: String, to: String) async throws {
        guard Darwin.rename(from, to) == 0 else { throw BulkLister.map(errno) }
    }

    public func read(_ path: String, offset: Int64, length: Int) async throws -> Data {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw BulkLister.map(errno) }
        defer { close(fd) }
        var data = Data(count: length)
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, length, offset) }
        guard n >= 0 else { throw BulkLister.map(errno) }
        data.count = n
        return data
    }

    public func write(_ path: String, offset: Int64, data: Data) async throws {
        // Offset 0 starts a fresh file; later offsets append to the one being transferred.
        let fd = open(path, O_WRONLY | O_CREAT | O_CLOEXEC | (offset == 0 ? O_TRUNC : 0), 0o644)
        guard fd >= 0 else { throw BulkLister.map(errno) }
        defer { close(fd) }
        var written = 0
        while written < data.count {
            let n = data.withUnsafeBytes { pwrite(fd, $0.baseAddress! + written, data.count - written, offset + Int64(written)) }
            if n < 0 {
                if errno == EINTR { continue }
                throw BulkLister.map(errno)
            }
            written += n
        }
    }

    /// Local disks take several files at once; four keeps an SSD busy without starving the rest of the system.
    public nonisolated var parallelTransfers: Int { 4 }

    /// copyfile keeps permissions, dates, ACLs and extended attributes, and clones instantly on APFS when it can.
    public func copyNative(_ from: String, to: String, onBytes: @escaping @Sendable (Int64) -> Void, isCancelled: @escaping @Sendable () -> Bool) async throws -> Bool {
        // Not .utility: that class is throttled on disk access and kept on the efficiency cores, which made a copy
        // the user is waiting for the slowest thing on the machine.
        try await Task.detached(priority: .userInitiated) {
            let state = copyfile_state_alloc()
            defer { copyfile_state_free(state) }
            let context = Unmanaged.passRetained(CopyContext(onBytes: onBytes, isCancelled: isCancelled))
            defer { context.release() }

            let callback: copyfile_callback_t = { what, stage, state, _, _, raw in
                guard let raw else { return COPYFILE_CONTINUE }
                let ctx = Unmanaged<CopyContext>.fromOpaque(raw).takeUnretainedValue()
                if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                    var copied: off_t = 0
                    copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                    ctx.onBytes(Int64(copied))
                }
                return ctx.isCancelled() ? COPYFILE_QUIT : COPYFILE_CONTINUE
            }
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context.toOpaque())

            let flags = copyfile_flags_t(COPYFILE_ALL) | copyfile_flags_t(COPYFILE_CLONE) | copyfile_flags_t(COPYFILE_NOFOLLOW)
            if copyfile(from, to, state, flags) != 0 {
                let code = errno
                if isCancelled() { throw CancellationError() }
                throw BulkLister.map(code)
            }
            return true
        }.value
    }
}

extension LocalProvider {
    public func setModified(_ path: String, to time: Double) async throws {
        do {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: path)
        } catch {
            throw VFSError.io(EIO)
        }
    }
}
#endif
