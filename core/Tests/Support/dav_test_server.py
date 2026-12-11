"""A small WebDAV server for the provider tests on machines without Docker (python 3, standard library only).

    python dav_test_server.py <folder> <port> <user> <password>

Plain HTTP on 127.0.0.1 with Basic sign-in. It implements what ProviderWebDAV uses: PROPFIND (depth 0 and 1),
GET with ranges, PUT, MKCOL, DELETE, MOVE and COPY with the Overwrite header. It is a test double: passing against it
says the provider speaks the protocol, not that every real server agrees.
"""
import base64
import os
import shutil
import sys
from email.utils import formatdate
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import quote, unquote, urlsplit
from xml.sax.saxutils import escape

ROOT, PORT, USER, PASSWORD = os.path.abspath(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, status, body=b"", headers=None):
        self.send_response(status)
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def local(self, raw):
        parts = [p for p in unquote(urlsplit(raw).path).split("/") if p not in ("", ".")]
        if ".." in parts:
            return None
        return os.path.join(ROOT, *parts)

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length") or 0))

    def handle_one(self):
        data = self.body() if self.command != "PUT" else None
        expected = "Basic " + base64.b64encode(f"{USER}:{PASSWORD}".encode()).decode()
        if self.headers.get("Authorization") != expected:
            if data is None:
                self.body()
            return self.reply(401, headers={"WWW-Authenticate": 'Basic realm="dualis-test"'})
        path = self.local(self.path)
        if path is None:
            return self.reply(403)
        getattr(self, "dav_" + self.command)(path)

    do_OPTIONS = do_PROPFIND = do_GET = do_HEAD = do_PUT = do_MKCOL = do_DELETE = do_MOVE = do_COPY = handle_one

    def dav_OPTIONS(self, path):
        self.reply(200, headers={"DAV": "1", "Allow": "OPTIONS, PROPFIND, GET, HEAD, PUT, MKCOL, DELETE, MOVE, COPY"})

    def entry(self, path):
        relative = os.path.relpath(path, ROOT).replace(os.sep, "/")
        href = "/" if relative == "." else "/" + quote(relative)
        if os.path.isdir(path):
            kind, length = "<D:collection/>", ""
            href = href.rstrip("/") + "/"
        else:
            kind, length = "", f"<D:getcontentlength>{os.path.getsize(path)}</D:getcontentlength>"
        modified = formatdate(os.path.getmtime(path), usegmt=True)
        return (f"<D:response><D:href>{escape(href)}</D:href><D:propstat><D:prop><D:resourcetype>{kind}</D:resourcetype>{length}"
                f"<D:getlastmodified>{modified}</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>")

    def dav_PROPFIND(self, path):
        if not os.path.exists(path):
            return self.reply(404)
        items = [path]
        if self.headers.get("Depth", "1") != "0" and os.path.isdir(path):
            items += [os.path.join(path, name) for name in sorted(os.listdir(path))]
        xml = '<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">' + "".join(self.entry(i) for i in items) + "</D:multistatus>"
        self.reply(207, xml.encode(), {"Content-Type": 'application/xml; charset="utf-8"'})

    def dav_GET(self, path):
        if not os.path.isfile(path):
            return self.reply(404)
        size = os.path.getsize(path)
        spec = self.headers.get("Range")
        if not spec:
            with open(path, "rb") as f:
                return self.reply(200, f.read())
        first, _, last = spec.split("=")[1].partition("-")
        start = int(first)
        if start >= size:
            return self.reply(416, headers={"Content-Range": f"bytes */{size}"})
        end = min(int(last) if last else size - 1, size - 1)
        with open(path, "rb") as f:
            f.seek(start)
            self.reply(206, f.read(end - start + 1), {"Content-Range": f"bytes {start}-{end}/{size}"})

    dav_HEAD = dav_GET

    def dav_PUT(self, path):
        if not os.path.isdir(os.path.dirname(path)):
            self.body()
            return self.reply(409)
        existed = os.path.exists(path)
        with open(path, "wb") as f:
            f.write(self.body())
        self.reply(204 if existed else 201)

    def dav_MKCOL(self, path):
        if os.path.exists(path):
            return self.reply(405)
        if not os.path.isdir(os.path.dirname(path)):
            return self.reply(409)
        os.mkdir(path)
        self.reply(201)

    def dav_DELETE(self, path):
        if not os.path.exists(path):
            return self.reply(404)
        shutil.rmtree(path) if os.path.isdir(path) else os.remove(path)
        self.reply(204)

    def transfer(self, path, move):
        target = self.local(self.headers.get("Destination", ""))
        if not os.path.exists(path):
            return self.reply(404)
        if target is None or not os.path.isdir(os.path.dirname(target)):
            return self.reply(409)
        existed = os.path.exists(target)
        if existed and self.headers.get("Overwrite", "T") == "F":
            return self.reply(412)
        if existed:
            shutil.rmtree(target) if os.path.isdir(target) else os.remove(target)
        if move:
            shutil.move(path, target)
        elif os.path.isdir(path):
            shutil.copytree(path, target)
        else:
            shutil.copy2(path, target)
        self.reply(204 if existed else 201)

    def dav_MOVE(self, path):
        self.transfer(path, True)

    def dav_COPY(self, path):
        self.transfer(path, False)


os.makedirs(ROOT, exist_ok=True)
print(f"WebDAV test server on http://127.0.0.1:{PORT}/ serving {ROOT}", flush=True)
ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
