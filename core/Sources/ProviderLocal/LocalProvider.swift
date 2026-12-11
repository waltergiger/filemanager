#if canImport(Darwin)
import Darwin
import DualisKit
import Foundation
import VFSCore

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
        guard let st = sysStat(path) else { throw BulkLister.map(errno) }
        var lst = Darwin.stat()
        let isLink = lstat(path, &lst) == 0 && (lst.st_mode & S_IFMT) == S_IFLNK
        let fmt = st.st_mode & S_IFMT
        return Entry(
            name: VFSPath(path: path).lastComponent,
            kind: fmt == S_IFDIR ? .directory : fmt == S_IFREG ? .file : .other,
            isLink: isLink,
            size: fmt == S_IFDIR ? 0 : Int64(st.st_size),
            modified: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9,
            mode: UInt16(st.st_mode & 0o7777)
        )
    }
}

private func sysStat(_ path: String) -> Darwin.stat? {
    var st = Darwin.stat()
    return stat(path, &st) == 0 ? st : nil
}

enum BulkLister {
    static func map(_ code: Int32) -> VFSError {
        switch code {
        case ENOENT: return .notFound
        case ENOTDIR: return .notDirectory
        case EACCES, EPERM: return .permissionDenied
        case EEXIST, ENOTEMPTY: return .exists
        default: return .io(code)
        }
    }

    /// getattrlistbulk returns name, type, mtime, mode and size for many entries per syscall,
    /// avoiding the readdir + lstat-per-file pattern that dominates listing time on large folders.
    static func list(_ path: String, onBatch: ([Entry]) -> Bool) throws {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw map(errno) }
        defer { close(fd) }

        var attrs = attrlist()
        attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_ACCESSMASK)
        attrs.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        let bufSize = 256 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        defer { buf.deallocate() }

        while true {
            let count = getattrlistbulk(fd, &attrs, buf, bufSize, 0)
            if count == 0 { return }
            if count < 0 {
                if errno == EINTR { continue }
                throw map(errno)
            }
            var batch: [Entry] = []
            batch.reserveCapacity(Int(count))
            var p = UnsafeRawPointer(buf)
            for _ in 0..<count {
                let length = Int(p.loadUnaligned(as: UInt32.self))
                batch.append(parse(p, dir: path))
                p += length
            }
            if !onBatch(batch) { return }
        }
    }

    private static func parse(_ start: UnsafeRawPointer, dir: String) -> Entry {
        var q = start + 4
        let returned = q.loadUnaligned(as: attribute_set_t.self)
        q += MemoryLayout<attribute_set_t>.size

        var name = ""
        var objType: UInt32 = 0
        var modified = 0.0
        var mode: UInt16 = 0
        var size: Int64 = 0

        if returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
            let ref = q.loadUnaligned(as: attrreference_t.self)
            name = String(cString: (q + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
            q += MemoryLayout<attrreference_t>.size
        }
        if returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
            objType = q.loadUnaligned(as: UInt32.self)
            q += 4
        }
        if returned.commonattr & attrgroup_t(ATTR_CMN_MODTIME) != 0 {
            let ts = q.loadUnaligned(as: timespec.self)
            modified = Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
            q += MemoryLayout<timespec>.size
        }
        if returned.commonattr & attrgroup_t(ATTR_CMN_ACCESSMASK) != 0 {
            mode = UInt16(truncatingIfNeeded: q.loadUnaligned(as: UInt32.self)) & 0o7777
            q += 4
        }
        if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 {
            size = q.loadUnaligned(as: Int64.self)
        }

        var kind: Entry.Kind = objType == VDIR.rawValue ? .directory : objType == VREG.rawValue ? .file : .other
        let isLink = objType == VLNK.rawValue
        if isLink {
            // Follow the link once so Enter on a linked folder navigates instead of "opening" it.
            if let st = sysStat(dir + "/" + name) {
                let fmt = st.st_mode & S_IFMT
                kind = fmt == S_IFDIR ? .directory : fmt == S_IFREG ? .file : .other
                if kind == .file { size = Int64(st.st_size) }
            }
        }
        return Entry(name: name, kind: kind, isLink: isLink, size: size, modified: modified, mode: mode)
    }
}
#endif
