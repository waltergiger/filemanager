"""A small NFS version 3 server for the provider tests on machines without Docker (python 3, standard library only).

    python nfs3_test_server.py <folder> <port> <export name>

One TCP port on 127.0.0.1 answers the three services a client talks to: the port mapper, the mount service and NFS
itself. No sign-in, no locking, no links, no NFS version 4. It implements what ProviderNFS uses through libnfs.
A test double: passing against it says the provider and its socket layer work, not that every real server agrees.
"""
import os
import socketserver
import stat
import struct
import sys
import threading

ROOT, PORT, EXPORT = os.path.abspath(sys.argv[1]), int(sys.argv[2]), sys.argv[3]

OK, NOENT, IO, ACCES, EXIST, NOTDIR, ISDIR, INVAL, NOTEMPTY, STALE, NOTSUPP = 0, 2, 5, 13, 17, 20, 21, 22, 66, 70, 10004
VERIFIER = b"dualis00"


class Refused(Exception):
    def __init__(self, status):
        self.status = status


class Reader:
    def __init__(self, data):
        self.data, self.at = data, 0

    def u32(self):
        value = struct.unpack_from(">I", self.data, self.at)[0]
        self.at += 4
        return value

    def u64(self):
        value = struct.unpack_from(">Q", self.data, self.at)[0]
        self.at += 8
        return value

    def fixed(self, count):
        value = self.data[self.at:self.at + count]
        self.at += count
        return value

    def opaque(self):
        count = self.u32()
        value = self.data[self.at:self.at + count]
        self.at += (count + 3) & ~3
        return value

    def text(self):
        return self.opaque().decode("utf-8")


def u32(value):
    return struct.pack(">I", value & 0xFFFFFFFF)


def u64(value):
    return struct.pack(">Q", value)


def opaque(data):
    return u32(len(data)) + data + b"\0" * (-len(data) % 4)


# File handles are numbers; the table says which path below the folder each one stands for.
lock = threading.Lock()
paths = {1: ""}
numbers = {"": 1}


def number(rel):
    if rel not in numbers:
        numbers[rel] = len(paths) + 1
        paths[numbers[rel]] = rel
    return numbers[rel]


def handle(rel):
    return opaque(u64(number(rel)))


def named(reader):
    raw = reader.opaque()
    rel = paths.get(struct.unpack(">Q", raw)[0]) if len(raw) == 8 else None
    if rel is None:
        raise Refused(STALE)
    return rel


def native(rel):
    return os.path.join(ROOT, *rel.split("/")) if rel else ROOT


def child(rel, name):
    if name in ("", ".", "..") or any(c in name for c in '/\\:'):
        raise Refused(ACCES)
    return rel + "/" + name if rel else name


def moved(old, new):
    for rel in [r for r in numbers if r == old or r.startswith(old + "/")]:
        n = numbers.pop(rel)
        fresh = new + rel[len(old):]
        gone = numbers.pop(fresh, None)
        if gone is not None:
            paths.pop(gone, None)
        numbers[fresh] = n
        paths[n] = fresh


def forgotten(rel):
    n = numbers.pop(rel, None)
    if n is not None:
        paths.pop(n, None)


def stamp(ns):
    return u32(ns // 1_000_000_000) + u32(ns % 1_000_000_000)


def attributes(rel):
    s = os.lstat(native(rel))
    folder = stat.S_ISDIR(s.st_mode)
    kind = 2 if folder else 5 if stat.S_ISLNK(s.st_mode) else 1
    return (u32(kind) + u32(0o755 if folder else 0o644) + u32(1) + u32(0) + u32(0) + u64(s.st_size) + u64(s.st_size) + u32(0) + u32(0)
            + u64(1) + u64(number(rel)) + stamp(s.st_atime_ns) + stamp(s.st_mtime_ns) + stamp(s.st_ctime_ns))


def after(rel):
    try:
        return u32(1) + attributes(rel)
    except OSError:
        return u32(0)


def change(rel):
    return u32(0) + after(rel)


def wanted(reader):
    d = {}
    if reader.u32():
        d["mode"] = reader.u32()
    for _ in range(2):
        if reader.u32():
            reader.u32()
    if reader.u32():
        d["size"] = reader.u64()
    for key in ("atime", "mtime"):
        how = reader.u32()
        if how == 2:
            d[key] = reader.u32() * 1_000_000_000 + reader.u32()
    return d


def apply(rel, d):
    target = native(rel)
    if "size" in d:
        os.truncate(target, d["size"])
    if "atime" in d or "mtime" in d:
        s = os.stat(target)
        os.utime(target, ns=(d.get("atime", s.st_atime_ns), d.get("mtime", s.st_mtime_ns)))


def getattr3(r):
    return u32(OK) + attributes(named(r))


def setattr3(r):
    rel = named(r)
    apply(rel, wanted(r))
    return u32(OK) + change(rel)


def lookup(r):
    folder = named(r)
    name = r.text()
    rel = folder if name == "." else child(folder, name)
    if not stat.S_ISDIR(os.lstat(native(folder)).st_mode):
        raise Refused(NOTDIR)
    os.lstat(native(rel))
    return u32(OK) + handle(rel) + after(rel) + after(folder)


def access(r):
    rel = named(r)
    mask = r.u32()
    return u32(OK) + u32(1) + attributes(rel) + u32(mask)


def read(r):
    rel = named(r)
    offset, count = r.u64(), min(r.u32(), 1 << 20)
    if os.path.isdir(native(rel)):
        raise Refused(ISDIR)
    with open(native(rel), "rb") as f:
        f.seek(offset)
        data = f.read(count)
    end = offset + len(data) >= os.path.getsize(native(rel))
    return u32(OK) + after(rel) + u32(len(data)) + u32(1 if end else 0) + opaque(data)


def write(r):
    rel = named(r)
    offset = r.u64()
    r.u32()
    r.u32()
    data = r.opaque()
    with open(native(rel), "r+b") as f:
        f.seek(offset)
        f.write(data)
    return u32(OK) + change(rel) + u32(len(data)) + u32(2) + VERIFIER


def create(r):
    folder = named(r)
    rel = child(folder, r.text())
    how = r.u32()
    d = wanted(r) if how in (0, 1) else (r.fixed(8), {})[1]
    there = os.path.lexists(native(rel))
    if there and how == 1:
        raise Refused(EXIST)
    if not there:
        open(native(rel), "xb").close()
    apply(rel, d)
    return u32(OK) + u32(1) + handle(rel) + after(rel) + change(folder)


def mkdir(r):
    folder = named(r)
    rel = child(folder, r.text())
    wanted(r)
    os.mkdir(native(rel))
    return u32(OK) + u32(1) + handle(rel) + after(rel) + change(folder)


def remove(r):
    folder = named(r)
    rel = child(folder, r.text())
    if os.path.isdir(native(rel)):
        raise Refused(ISDIR)
    os.remove(native(rel))
    forgotten(rel)
    return u32(OK) + change(folder)


def rmdir(r):
    folder = named(r)
    rel = child(folder, r.text())
    if not os.path.isdir(native(rel)):
        os.lstat(native(rel))
        raise Refused(NOTDIR)
    if os.listdir(native(rel)):
        raise Refused(NOTEMPTY)
    os.rmdir(native(rel))
    forgotten(rel)
    return u32(OK) + change(folder)


def rename(r):
    from_folder = named(r)
    old = child(from_folder, r.text())
    to_folder = named(r)
    new = child(to_folder, r.text())
    os.replace(native(old), native(new))
    moved(old, new)
    return u32(OK) + change(from_folder) + change(to_folder)


def listing(r, plus):
    rel = named(r)
    cookie = r.u64()
    r.fixed(8)
    if plus:
        r.u32()
    room = max(r.u32(), 1024) - 512
    names = sorted(os.listdir(native(rel)))
    out, index = b"", cookie
    while index < len(names):
        name = names[index]
        entry = u32(1) + u64(number(child(rel, name))) + opaque(name.encode("utf-8")) + u64(index + 1)
        if plus:
            entry += after(child(rel, name)) + u32(1) + handle(child(rel, name))
        if len(out) + len(entry) > room:
            break
        out += entry
        index += 1
    return u32(OK) + after(rel) + VERIFIER + out + u32(0) + u32(1 if index >= len(names) else 0)


def fsstat(r):
    rel = named(r)
    return u32(OK) + after(rel) + u64(1 << 40) * 3 + u64(1 << 20) * 3 + u32(0)


def fsinfo(r):
    rel = named(r)
    return (u32(OK) + after(rel) + u32(1 << 20) + u32(1 << 20) + u32(4096) + u32(1 << 20) + u32(1 << 20) + u32(4096) + u32(8192)
            + u64(1 << 62) + u32(0) + u32(1) + u32(0x1B))


def pathconf(r):
    rel = named(r)
    return u32(OK) + after(rel) + u32(1) + u32(255) + u32(1) + u32(0) + u32(1) + u32(1)


def commit(r):
    rel = named(r)
    return u32(OK) + change(rel) + VERIFIER


def unsupported(r):
    raise Refused(NOTSUPP)


NONE, ATTR, WCC = b"", u32(0), u32(0) * 2
# procedure number → (handler, what a refusal carries after its status)
NFS = {
    1: (getattr3, NONE), 2: (setattr3, WCC), 3: (lookup, ATTR), 4: (access, ATTR), 5: (unsupported, ATTR), 6: (read, ATTR), 7: (write, WCC),
    8: (create, WCC), 9: (mkdir, WCC), 10: (unsupported, WCC), 11: (unsupported, WCC), 12: (remove, WCC), 13: (rmdir, WCC),
    14: (rename, WCC * 2), 15: (unsupported, ATTR + WCC), 16: (lambda r: listing(r, False), ATTR), 17: (lambda r: listing(r, True), ATTR),
    18: (fsstat, ATTR), 19: (fsinfo, ATTR), 20: (pathconf, ATTR), 21: (commit, WCC),
}


def status_of(error):
    if isinstance(error, Refused):
        return error.status
    if isinstance(error, FileNotFoundError):
        return NOENT
    if isinstance(error, FileExistsError):
        return EXIST
    if isinstance(error, NotADirectoryError):
        return NOTDIR
    if isinstance(error, IsADirectoryError):
        return ISDIR
    if isinstance(error, PermissionError):
        return ACCES
    return IO


def nfs(procedure, r):
    if procedure == 0:
        return b""
    if procedure not in NFS:
        return None
    work, refusal = NFS[procedure]
    with lock:
        try:
            return work(r)
        except (Refused, OSError, struct.error, UnicodeDecodeError) as error:
            return u32(status_of(error)) + refusal


def mount(procedure, r):
    if procedure == 1:
        asked = r.text().rstrip("/") or "/"
        if asked != (EXPORT.rstrip("/") or "/"):
            return u32(NOENT)
        with lock:
            return u32(OK) + handle("") + u32(1) + u32(1)
    if procedure == 5:
        return u32(1) + opaque(EXPORT.encode()) + u32(0) + u32(0)
    return b"" if procedure in (0, 3, 4) else None


def portmap(version, procedure, r):
    if procedure == 0:
        return b""
    if procedure != 3:
        return None
    return u32(PORT) if version == 2 else opaque(f"127.0.0.1.{PORT >> 8}.{PORT & 255}".encode())


def answer(call):
    r = Reader(call)
    xid, kind, rpc = r.u32(), r.u32(), r.u32()
    program, version, procedure = r.u32(), r.u32(), r.u32()
    for _ in range(2):
        r.u32()
        r.opaque()
    accepted = u32(xid) + u32(1) + u32(0) + u32(0) + u32(0)
    if kind != 0 or rpc != 2:
        return None
    if program == 100003:
        if version != 3:
            return accepted + u32(2) + u32(3) + u32(3)
        body = nfs(procedure, r)
    elif program == 100005:
        body = mount(procedure, r)
    elif program == 100000:
        body = portmap(version, procedure, r)
    else:
        return accepted + u32(1)
    return accepted + (u32(3) if body is None else u32(0) + body)


class Connection(socketserver.BaseRequestHandler):
    def exactly(self, count):
        data = b""
        while len(data) < count:
            part = self.request.recv(count - len(data))
            if not part:
                raise ConnectionError
            data += part
        return data

    def handle(self):
        try:
            while True:
                call, last = b"", False
                while not last:
                    mark = struct.unpack(">I", self.exactly(4))[0]
                    last = bool(mark & 0x80000000)
                    call += self.exactly(mark & 0x7FFFFFFF)
                reply = answer(call)
                if reply is not None:
                    self.request.sendall(struct.pack(">I", 0x80000000 | len(reply)) + reply)
        except (ConnectionError, OSError, struct.error):
            pass


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


Server(("127.0.0.1", PORT), Connection).serve_forever()
