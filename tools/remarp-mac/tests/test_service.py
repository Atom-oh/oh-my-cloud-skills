import base64
import tempfile
import unittest
from pathlib import Path
from service.server import Store, Conflict, Forbidden

class Versions(unittest.TestCase):
    def test_retry_after_lost_response(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = Store(Path(tmp) / "decks.db")
            files = {"index.html": "Zmlyc3Q="}
            self.assertEqual(store.publish("demo",0,"editor",files,{},"attempt-1"),1)
            self.assertEqual(store.publish("demo",0,"editor",files,{},"attempt-1"),1)
            self.assertEqual(store.head("demo"),1)

    def test_pinned_versions_and_edit_authorization(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = Store(Path(tmp) / "decks.db")
            files = {"index.html": base64.b64encode(b"first").decode()}
            store.publish("demo", 0, "editor", files, {"source": "private"})
            files["index.html"] = base64.b64encode(b"second").decode()
            with self.assertRaises(Conflict):
                store.publish("demo", 0, "editor", files, {})
            with self.assertRaises(Forbidden):
                store.publish("demo", 1, "guest", files, {})
            store.publish("demo", 1, "editor", files, {"source": "second"})
            self.assertEqual(store.read("demo", 1)["files"]["index.html"], "Zmlyc3Q=")
            self.assertNotIn("private", store.read("demo"))
            self.assertEqual(store.read("demo", 1, "editor")["private"]["source"], "private")
