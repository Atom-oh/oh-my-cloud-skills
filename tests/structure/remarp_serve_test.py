from __future__ import annotations

import shutil
import sys
import tempfile
import unittest
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RP = ROOT / "plugins/aws-content-plugin/skills/reactive-presentation"
sys.path.insert(0, str(RP / "scripts"))
from rp_serve import DeckServer, match_fw_path  # noqa: E402

FIXTURE = ROOT / "tests/fixtures/remarp-v1/basic"

ACCEPT = [("x/_fw/4.0/remarp.js", ("4.0", "remarp.js")),
          ("/deck/_fw/4.0/line-art-scene/ink.js", ("4.0", "line-art-scene/ink.js")),
          ("/a/_fw/b/_fw/4.10/theme.css", ("4.10", "theme.css")),
          ("/d/_fw/4.0/remarp.js?v=1", ("4.0", "remarp.js"))]
REJECT = ["/_fw/4/remarp.js", "/_fw/4.0/../secret", "/_fw/4.0/./a.js", "/_fw/4.0/a//b.js",
          "/_fw/4.0/a%2fb.js", "/_fw/4.0/%2e%2e/x", "/_fw/4.0/a%5Cb", "/_fw/4.0/a\\b",
          "/_fw/4.0/%E0%A4%A", "/_fw/v4.0/a.js", "/_fw/4.0/", "/_fw/4.0/a b.js",
          "/_fw/4.0/a%20b.js",
          "/x%2e%2e/_fw/4.0/remarp.js", "/bad%ZZ/_fw/4.0/remarp.js", "/%C3%28/_fw/4.0/remarp.js",
          "/a\\b/_fw/4.0/remarp.js",
          "/_fw/4.0%0a/remarp.js", "/_fw/4.0/remarp.js%0a", "/_fw/4.0/..%0a/x",
          "/_fw/4.0/remarp.js#frag"]                                  # only "?" is stripped


def get(url, host=None):
    req = urllib.request.Request(url, headers={"Host": host} if host else {})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


class MatchTests(unittest.TestCase):
    def test_accepts(self):
        for raw, want in ACCEPT:
            self.assertEqual(match_fw_path(raw), want, raw)

    def test_rejects(self):
        for raw in REJECT:
            self.assertIsNone(match_fw_path(raw), raw)


class ServerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="rp-serve-"))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.deck = self.tmp / "deck"
        shutil.copytree(FIXTURE, self.deck)
        (self.deck / "_fw/4.0").mkdir(parents=True)
        (self.deck / "_fw/4.0/remarp.js").write_bytes(b"//DECK-COPY")
        self.fw = self.tmp / "fw"
        (self.fw / "4.0/sub").mkdir(parents=True)
        (self.fw / "4.0/remarp.js").write_bytes(b"//FW-ROOT")
        (self.fw / "4.0/sub/a.js").write_bytes(b"//SUB")
        (self.tmp / "secret.txt").write_bytes(b"SECRET")

    def test_fw_answers_from_fw_root(self):
        with DeckServer(self.deck, fw_root=self.fw) as s:
            self.assertEqual(get(s.url + "_fw/4.0/remarp.js"), (200, b"//FW-ROOT"))
            self.assertEqual(get(s.url + "sub/_fw/4.0/remarp.js"), (200, b"//FW-ROOT"))
            self.assertEqual(get(s.url + "_fw/4.0/remarp.js?v=1"), (200, b"//FW-ROOT"))
            self.assertEqual(get(s.url + "_fw/4.0/sub/a.js"), (200, b"//SUB"))

    def test_rejected_path_never_reads_fw_root(self):
        with DeckServer(self.deck, fw_root=self.fw) as s:
            for p in ("x%2e%2e/_fw/4.0/remarp.js", "_fw/4.0/a%2fb.js", "_fw/4.0/a%20b.js"):
                code, body = get(s.url + p)
                self.assertNotEqual(body, b"//FW-ROOT", p)
            # a rejected path is an ordinary deck path
            (self.deck / "a b.js").write_bytes(b"//PLAIN")
            self.assertEqual(get(s.url + "a%20b.js"), (200, b"//PLAIN"))

    def test_unknown_version_and_deck_files(self):
        with DeckServer(self.deck, fw_root=self.fw) as s:
            self.assertEqual(get(s.url + "_fw/9.9/remarp.js")[0], 404)
            self.assertEqual(get(s.url + "_fw/4.0/missing.js")[0], 404)
            self.assertEqual(get(s.url + "_fw/4.0/sub")[0], 404)
            self.assertEqual(get(s.url + "assets/pixel.svg")[0], 200)

    def test_symlink_escape_is_404(self):
        try:
            (self.fw / "4.0/leak.txt").symlink_to(self.tmp / "secret.txt")
        except (OSError, NotImplementedError):
            self.skipTest("symlinks unavailable")
        with DeckServer(self.deck, fw_root=self.fw) as s:
            code, body = get(s.url + "_fw/4.0/leak.txt")
            self.assertEqual(code, 404)
            self.assertNotEqual(body, b"SECRET")

    def test_version_dir_symlink_out_of_fw_root_is_404(self):
        outside = self.tmp / "outside"
        outside.mkdir()
        (outside / "remarp.js").write_bytes(b"OUTSIDE")
        try:
            (self.fw / "4.1").symlink_to(outside, target_is_directory=True)
        except (OSError, NotImplementedError):
            self.skipTest("symlinks unavailable")
        with DeckServer(self.deck, fw_root=self.fw) as s:
            code, body = get(s.url + "_fw/4.1/remarp.js")
            self.assertEqual(code, 404)
            self.assertNotEqual(body, b"OUTSIDE")

    def _link(self, link: Path, target: Path, is_dir=False):
        try:
            link.symlink_to(target, target_is_directory=is_dir)
        except (OSError, NotImplementedError):
            self.skipTest("symlinks unavailable")

    def test_deck_symlink_out_of_deck_root_is_404(self):
        outside = self.tmp / "outside"
        outside.mkdir()
        (outside / "index.html").write_bytes(b"OUTSIDE-INDEX")
        self._link(self.deck / "leak.txt", self.tmp / "secret.txt")
        self._link(self.deck / "outdir", outside, is_dir=True)
        (self.deck / "sub").mkdir()
        self._link(self.deck / "sub/index.html", outside / "index.html")
        self._link(self.deck / "inside.svg", self.deck / "assets/pixel.svg")
        with DeckServer(self.deck, fw_root=self.fw) as s:
            for path in ("leak.txt", "outdir/index.html", "outdir/", "outdir", "sub/", "sub/index.html"):
                code, body = get(s.url + path)
                self.assertEqual(code, 404, path)
                self.assertNotIn(body, (b"SECRET", b"OUTSIDE-INDEX"), path)
            self.assertEqual(get(s.url + "inside.svg"), (200, (self.deck / "assets/pixel.svg").read_bytes()))

    def test_served_index_is_the_checked_index(self):
        (self.tmp / "outside.html").write_bytes(b"OUTSIDE-HTM")
        for name in ("dirindex", "dangling", "escaping"):
            (self.deck / name).mkdir()
        (self.deck / "dirindex/index.html").mkdir()
        self._link(self.deck / "dangling/index.html", self.tmp / "no-such-file")
        self._link(self.deck / "escaping/index.html", self.tmp / "secret.txt")
        for name in ("dirindex", "dangling", "escaping"):
            self._link(self.deck / name / "index.htm", self.tmp / "outside.html")
        (self.deck / "good").mkdir()
        (self.deck / "good/index.html").mkdir()
        (self.deck / "good/index.htm").write_bytes(b"INSIDE-HTM")
        with DeckServer(self.deck, fw_root=self.fw) as s:
            for name in ("dirindex", "dangling", "escaping"):
                code, body = get(s.url + name + "/")
                self.assertEqual(code, 404, name)
                self.assertNotIn(body, (b"OUTSIDE-HTM", b"SECRET"), name)
            self.assertEqual(get(s.url + "good/"), (200, b"INSIDE-HTM"))
            self.assertEqual(get(s.url + "index.html/")[0], 404)

    def test_host_header_check(self):
        with DeckServer(self.deck, fw_root=self.fw) as s:
            port = s.port
            for path in ("index.html", "_fw/4.0/remarp.js"):
                self.assertEqual(get(s.url + path, host="evil.example")[0], 403, path)
                self.assertEqual(get(s.url + path, host="127.0.0.1")[0], 403, path)
                self.assertEqual(get(s.url + path, host="localhost:%d" % port)[0], 200, path)
                self.assertEqual(get(s.url + path, host="LocalHost:%d" % port)[0], 200, path)
            self.assertEqual(get(s.url + "index.html")[0], 200)

    def test_directory_listing_off_but_index_served(self):
        (self.deck / "emptydir").mkdir()
        with DeckServer(self.deck, fw_root=self.fw) as s:
            self.assertEqual(get(s.url + "emptydir/")[0], 404)
            self.assertEqual(get(s.url + "assets/")[0], 404)
            code, body = get(s.url)
            self.assertEqual(code, 200)
            self.assertEqual(body, (self.deck / "index.html").read_bytes())

    def test_binds_loopback_only(self):
        with DeckServer(self.deck, fw_root=self.fw) as s:
            self.assertTrue(s.url.startswith("http://127.0.0.1:"))
            self.assertTrue(s.url.endswith("/"))


if __name__ == "__main__":
    unittest.main()
