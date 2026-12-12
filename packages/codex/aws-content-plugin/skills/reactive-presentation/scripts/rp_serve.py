"""Local static server for Remarp decks: answers `_fw/<ver>/<file>` from the shared framework root.

Every tool that opens a v1 deck over http (measure_deck, remarp_deck serve, tests)
goes through DeckServer so the deck's relative `_fw/` references resolve the same way.
"""
from __future__ import annotations

import functools
import re
import threading
import urllib.parse
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Optional, Tuple

DEFAULT_FW_ROOT = Path(__file__).resolve().parent.parent / "framework"

_BAD_ESCAPE = re.compile(r"%(?![0-9A-Fa-f]{2})")
_FORBIDDEN_ESCAPE = re.compile(r"%(?:2[fF]|5[cC]|2[eE])")
_VER = re.compile(r"^[0-9]+\.[0-9]+$")
_SEGMENT = re.compile(r"^[A-Za-z0-9._-]+$")


def match_fw_path(raw_path: str) -> Optional[Tuple[str, str]]:
    """Return (ver, file) when the raw request path addresses the shared framework, else None."""
    raw = raw_path.split("?", 1)[0]                   # the query only: "#" is not special in a request path
    if "\\" in raw or _BAD_ESCAPE.search(raw) or _FORBIDDEN_ESCAPE.search(raw):
        return None
    try:
        decoded = urllib.parse.unquote(raw, errors="strict")
    except UnicodeDecodeError:
        return None
    if "\\" in decoded:
        return None
    segments = decoded.split("/")
    idx = max((i for i, s in enumerate(segments) if s == "_fw"), default=-1)
    if idx < 0:
        return None
    rest = segments[idx + 1:]
    if len(rest) < 2 or not _VER.fullmatch(rest[0]):
        return None
    files = rest[1:]
    if any(s in (".", "..") or not _SEGMENT.fullmatch(s) for s in files):
        return None
    return rest[0], "/".join(files)


def _resolve_fw_file(fw_root: Path, ver: str, rel: str) -> Optional[Path]:
    root = fw_root.resolve()
    base = (fw_root / ver).resolve()
    try:
        target = (base / rel).resolve()
        target.relative_to(base)
        target.relative_to(root)
    except (ValueError, OSError):
        return None
    return target if target.is_file() else None


def _deck_target(root: Path, local: str, is_dir_request: bool) -> Optional[str]:
    """The path to serve for a deck request, or None (404) when it would leave root.

    A directory requested with a trailing "/" is answered with its index page, chosen here
    (first of index.html, index.htm that is a regular file) and returned resolved, so the
    file the server opens is the file that was checked.
    """
    try:
        target = Path(local).resolve()
        target.relative_to(root)
        if is_dir_request and not target.is_dir():
            return None                                  # "file/" is 404, as in SimpleHTTPRequestHandler
        if is_dir_request:
            index = next((target / n for n in ("index.html", "index.htm") if (target / n).is_file()), None)
            if index is None:
                return None
            index = index.resolve()
            index.relative_to(root)
            return str(index)
    except (ValueError, OSError):
        return None
    return str(target)


def _make_handler(deck_dir: Path, fw_root: Path):
    deck_root = Path(deck_dir).resolve()
    not_found = str(fw_root / ".rp-fw-not-found" / "x")

    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def _host_ok(self) -> bool:
            host = (self.headers.get("Host") or "").lower()
            port = self.server.server_address[1]
            return host in (f"127.0.0.1:{port}", f"localhost:{port}")

        # Reject foreign Host headers first (DNS rebinding) for fw and deck paths alike.
        def do_GET(self):
            if self._host_ok():
                super().do_GET()
            else:
                self.send_error(403, "Forbidden host")

        def do_HEAD(self):
            if self._host_ok():
                super().do_HEAD()
            else:
                self.send_error(403, "Forbidden host")

        def list_directory(self, path):
            self.send_error(404, "File not found")
            return None

        def translate_path(self, path):
            m = match_fw_path(path)
            if m is None:
                # Deck paths follow symlinks only while they stay inside the deck root.
                local = super().translate_path(path)
                is_dir_request = path.split("?", 1)[0].split("#", 1)[0].endswith("/")
                return _deck_target(deck_root, local, is_dir_request) or not_found
            found = _resolve_fw_file(fw_root, m[0], m[1])
            # A well-formed fw path never falls back to the deck: miss means 404.
            return str(found) if found else not_found

    return functools.partial(Handler, directory=str(deck_dir))


class DeckServer:
    def __init__(self, deck_dir: Path, fw_root: Path = DEFAULT_FW_ROOT, port: int = 0):
        self.deck_dir = Path(deck_dir)
        self.fw_root = Path(fw_root)
        self.port = port
        self._httpd: Optional[ThreadingHTTPServer] = None
        self._thread: Optional[threading.Thread] = None

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.port}/"

    def start(self) -> "DeckServer":
        httpd = ThreadingHTTPServer(("127.0.0.1", self.port),
                                    _make_handler(self.deck_dir, self.fw_root))
        httpd.daemon_threads = True
        self.port = httpd.server_address[1]
        self._httpd = httpd
        self._thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        self._thread.start()
        return self

    def stop(self) -> None:
        if self._httpd is not None:
            self._httpd.shutdown()
            self._httpd.server_close()
            self._httpd = None
        if self._thread is not None:
            self._thread.join(timeout=5)
            self._thread = None

    def __enter__(self) -> "DeckServer":
        return self.start()

    def __exit__(self, *exc) -> None:
        self.stop()
