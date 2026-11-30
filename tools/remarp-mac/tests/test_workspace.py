import base64
import concurrent.futures
import contextlib
import io
import json
import sys
import tempfile
import threading
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import urlopen

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
import workspace as ws
from service.server import Handler, Store

EXAMPLE = Path(__file__).with_name("example.remarp.md")

class SilentHandler(Handler):
    def log_message(self, *args):
        pass

class Workflow(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        previous = ws.ROOT
        ws.ROOT = self.root / "library"
        self.addCleanup(setattr, ws, "ROOT", previous)
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), SilentHandler)
        self.server.store = Store(self.root / "db.sqlite3")
        self.server.create_key = "create"
        self.url = "http://127.0.0.1:%d/d/workshop/" % self.server.server_port
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def invoke(self, op, doc=None, **kwargs):
        with contextlib.redirect_stderr(io.StringIO()):
            return ws.run(dict(op=op, id=(doc or {}).get("id"), generation=(doc or {}).get("generation"), **kwargs))

    def save(self, doc, **values):
        data = {key:doc["slides"][1][key] for key in ("body","notes")}
        data.update(values)
        return self.invoke("save", doc, index=1, **data)

    def publish(self, doc):
        return self.invoke("publish", doc, url=self.url, key="edit", create="create")

    def test_local_edit_to_public_url_and_offline_copy(self):
        self.assertRaises(ValueError, self.invoke, "download", url=self.url)
        doc = self.invoke("import", path=str(EXAMPLE))
        published = self.publish(doc)
        v1 = urlopen(self.url)
        url1 = v1.geturl()
        first_html = v1.read().decode()
        self.assertNotIn("발표자 전용", first_html)
        public = self.invoke("download", url=self.url, fresh=True)
        self.assertFalse(public["editable"])
        self.assertEqual(public["slides"], [])
        with self.assertRaises(ValueError):
            self.invoke("download", url=self.url, key="wrong", fresh=True)
        self.assertFalse(published["dirty"])
        with self.assertRaisesRegex(ValueError, "구분자"):
            self.save(published, notes="비공개\n:::\n노트의 나머지")
        notes = self.save(published, notes="발표자만 보는 원고")
        self.assertFalse(notes["dirty"])
        changed = self.save(notes, body="## 수정된 제목\n\n- 현장에서 변경", size=30)
        self.assertTrue(changed["dirty"])
        self.assertNotIn("수정된 제목", urlopen(self.url).read().decode())
        latest = self.publish(changed)
        self.assertEqual(latest["version"], 2)
        self.assertIn("수정된 제목", urlopen(self.url).read().decode())
        self.assertNotIn("수정된 제목", urlopen(url1).read().decode())
        self.assertNotIn("발표자만 보는 원고", urlopen(self.url).read().decode())
        editor = self.invoke("download", url=self.url, key="edit", fresh=True)
        self.assertEqual(editor["slides"][1]["notes"], "발표자만 보는 원고")
        self.server.shutdown()
        cached = self.invoke("download", url=self.url)
        self.assertTrue(Path(cached["entry"]).is_file())
        self.assertEqual(editor["id"], cached["id"])
        with self.assertRaises(ValueError):
            self.save(notes, body="## old")

    def test_stale_publish_and_invalid_source_keep_previous_version(self):
        first = self.publish(self.invoke("import", path=str(EXAMPLE)))
        other = self.invoke("download", url=self.url, key="edit", fresh=True)
        self.publish(self.save(first, body="## 첫 편집"))
        with self.assertRaisesRegex(ValueError, "다른 버전"):
            self.publish(self.save(other, body="## 두 번째 편집"))
        head = self.invoke("open",other)
        with self.assertRaisesRegex(ValueError, "리소스"):
            self.save(head, body="## 누락\n\n![img](missing.png)")
        self.assertEqual(self.invoke("open",other)["generation"], head["generation"])

    def test_relative_assets_unicode_crlf_and_scope(self):
        img = self.root / "image.png"
        img.write_bytes(b"image fixture")
        original = EXAMPLE.read_text().replace("## 공유와 편집", "## 그림 🫐\n\n![로컬](image.png)")
        local = self.root / "slides.remarp.md"
        local.write_bytes(original.replace("\n","\r\n").encode())
        doc = self.invoke("import", path=str(local))
        self.assertEqual((Path(doc["entry"]).parent / "image.png").read_bytes(), img.read_bytes())
        changed = self.save(doc, body=doc["slides"][1]["body"] + "\n\n문장 추가", all=True, size=27)
        self.assertEqual(changed["sizes"], {"all":27})
        latest = self.publish(changed)
        self.assertEqual(local.read_bytes(), original.replace("\n","\r\n").encode())
        downloaded = self.invoke("download",url=self.url,key="edit",fresh=True)
        new = self.save(downloaded, notes="비공개")
        self.assertFalse(new["dirty"])
        self.assertEqual(Path(new["entry"]).with_name("image.png").read_bytes(), img.read_bytes())
        self.assertEqual(latest["version"],1)

    def test_concurrent_publish(self):
        self.publish(self.invoke("import",path=str(EXAMPLE)))
        payload = ws.request(self.url,"edit")
        def put(_):
            try:
                return ws.request(self.url,"edit",dict(base=1,files=payload["files"],private=payload["private"]))["version"]
            except ValueError:
                return "conflict"
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            result = list(pool.map(put,range(2)))
        self.assertCountEqual(result,[2,"conflict"])
