"""Versioned, Git-independent Remarp publishing service. Python standard library."""
import argparse
import base64
import hashlib
import hmac
import json
import mimetypes
import os
import re
import sqlite3
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlsplit

SLUG = r"[a-z0-9][a-z0-9-]{0,63}"
LIMIT = 96 * 1024 * 1024

class Conflict(ValueError):
    pass

class Forbidden(ValueError):
    pass

def safe_name(name):
    return isinstance(name, str) and all(
        part and not part.startswith(".") and "\\" not in part and ":" not in part
        and all(ord(c) >= 32 for c in part) for part in name.split("/")
    )

class Store:
    def __init__(self, db):
        self.db = db
        with closing(sqlite3.connect(db)) as conn, conn:
            conn.executescript("""
            CREATE TABLE IF NOT EXISTS decks (id TEXT PRIMARY KEY, keyhash BLOB, head INTEGER);
            CREATE TABLE IF NOT EXISTS versions
                (id TEXT, rev INTEGER, request_id TEXT, private TEXT, PRIMARY KEY(id,rev));
            CREATE TABLE IF NOT EXISTS files
                (id TEXT, rev INTEGER, name TEXT, hash TEXT, PRIMARY KEY(id,rev,name));
            CREATE TABLE IF NOT EXISTS blobs (hash TEXT PRIMARY KEY, data BLOB);
            """)

    def publish(self, slug, base, key, files, private, request_id=None):
        if not key:
            raise Forbidden("편집 키가 필요합니다.")
        if not re.fullmatch(SLUG, slug) or type(base) is not int or not isinstance(private, dict):
            raise ValueError("잘못된 덱 또는 버전입니다.")
        if not isinstance(files, dict) or "index.html" not in files or len(files) > 8192:
            raise ValueError("index.html을 포함하는 파일 묶음이 필요합니다.")
        binary = {}
        for path, data in files.items():
            if not safe_name(path) or not isinstance(data, str):
                raise ValueError("잘못된 파일입니다.")
            binary[path] = base64.b64decode(data, validate=True)
        hashed = hashlib.sha256(key.encode()).digest()
        with closing(sqlite3.connect(self.db)) as conn, conn:
            conn.execute("BEGIN IMMEDIATE")
            row = conn.execute("SELECT head,keyhash FROM decks WHERE id=?", (slug,)).fetchone()
            head = row[0] if row else 0
            if row and not hmac.compare_digest(row[1], hashed):
                raise Forbidden("편집 키를 확인하세요.")
            if request_id and head == base + 1:
                previous = conn.execute("SELECT request_id FROM versions WHERE id=? AND rev=?", (slug,head)).fetchone()
                if previous and previous[0] == request_id:
                    return head
            if head != base:
                raise Conflict("공유본이 변경되었습니다. 최신 버전을 새 작업본으로 열어 비교하세요.")
            conn.execute("INSERT OR REPLACE INTO decks VALUES(?,?,?)", (slug, hashed, head + 1))
            conn.execute("INSERT INTO versions VALUES(?,?,?,?)",
                         (slug, head + 1, request_id, json.dumps(private)))
            for name, blob in binary.items():
                checksum = hashlib.sha256(blob).hexdigest()
                conn.execute("INSERT OR IGNORE INTO blobs VALUES(?,?)", (checksum,blob))
                conn.execute("INSERT INTO files VALUES(?,?,?,?)", (slug, head+1, name, checksum))
            return head + 1

    def head(self, slug):
        with closing(sqlite3.connect(self.db)) as conn:
            row = conn.execute("SELECT head FROM decks WHERE id=?", (slug,)).fetchone()
            if not row:
                raise KeyError(slug)
            return row[0]

    def asset(self, slug, version, name):
        with closing(sqlite3.connect(self.db)) as conn:
            row = conn.execute("SELECT data FROM files JOIN blobs USING(hash) WHERE id=? AND rev=? AND name=?",
                               (slug,version,name)).fetchone()
            if not row:
                raise KeyError(name)
            return row[0]

    def read(self, slug, version=None, key=None):
        with closing(sqlite3.connect(self.db)) as conn:
            row = conn.execute("SELECT head,keyhash FROM decks WHERE id=?", (slug,)).fetchone()
            if not row:
                raise KeyError(slug)
            if key is not None and not hmac.compare_digest(row[1], hashlib.sha256(key.encode()).digest()):
                raise Forbidden("편집 키를 확인하세요.")
            rev = row[0] if version is None else version
            row = conn.execute("SELECT 1 FROM versions WHERE id=? AND rev=?", (slug, rev)).fetchone()
            if not row:
                raise KeyError(rev)
            files = conn.execute("SELECT name,data FROM files JOIN blobs USING(hash) WHERE id=? AND rev=?", (slug,rev))
            result = {"version":rev, "files":{name:base64.b64encode(data).decode() for name,data in files}}
            if key is not None:
                result["private"] = json.loads(conn.execute("SELECT private FROM versions WHERE id=? AND rev=?", (slug,rev)).fetchone()[0])
            return result

class Handler(BaseHTTPRequestHandler):
    def send(self, code, body=b"", mime="application/json", **headers):
        self.send_response(code)
        for name, value in headers.items():
            self.send_header(name, value)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def key(self):
        auth = self.headers.get("Authorization", "")
        return auth[7:] if auth.startswith("Bearer ") else None

    def do_GET(self):
        path = unquote(urlsplit(self.path).path)
        api = re.fullmatch(rf"/api/({SLUG})(?:/(\d+))?", path)
        page = re.fullmatch(rf"/d/({SLUG})/?", path)
        asset = re.fullmatch(rf"/v/({SLUG})/(\d+)/(.+)", path)
        try:
            if api:
                data = self.server.store.read(api[1], int(api[2]) if api[2] else None, self.key())
                self.send(200, json.dumps(data).encode())
            elif page:
                rev = self.server.store.head(page[1])
                self.send(302, Location=f"/v/{page[1]}/{rev}/index.html")
            elif asset and safe_name(asset[3]):
                data = self.server.store.asset(asset[1], int(asset[2]), asset[3])
                self.send(200, data, mimetypes.guess_type(asset[3])[0] or "application/octet-stream",
                          **{"Content-Security-Policy": "worker-src 'none'; object-src 'none'; base-uri 'none'"})
            else:
                self.send(404)
        except KeyError:
            self.send(404)
        except Forbidden:
            self.send(403)

    def do_PUT(self):
        api = re.fullmatch(rf"/api/({SLUG})", self.path)
        if not api:
            return self.send(404)
        try:
            size = int(self.headers.get("Content-Length", "-1"))
            if not 0 < size <= LIMIT:
                return self.send(413)
            data = json.loads(self.rfile.read(size))
            if not isinstance(data, dict):
                raise ValueError("JSON object required")
            if data["base"] == 0 and not hmac.compare_digest(
                    self.headers.get("X-Create-Key", "").encode(), self.server.create_key.encode()):
                raise Forbidden("새 덱을 게시하려면 서비스 생성 키가 필요합니다.")
            version = self.server.store.publish(api[1], data["base"], self.key(), data["files"], data["private"], data.get("requestId"))
            self.send(200, json.dumps({"version": version}).encode())
        except (KeyError, ValueError, TypeError) as exc:
            code = 409 if isinstance(exc, Conflict) else 403 if isinstance(exc, Forbidden) else 400
            self.send(code, json.dumps({"error": str(exc)}).encode())

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", default="decks.sqlite3")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8787)
    args = parser.parse_args()
    key = os.environ.get("REACTIVE_CREATE_KEY")
    if not key:
        parser.error("set REACTIVE_CREATE_KEY")
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    server.store = Store(args.db)
    server.create_key = key
    server.serve_forever()
