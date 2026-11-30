import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
import workspace as ws

class DocumentCommands(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        scope = patch.object(ws, "ROOT", self.root / "library")
        scope.start()
        self.addCleanup(scope.stop)

    def test_html_opens_without_compilation_and_private_notes_stay_local(self):
        file = self.root / "block.html"
        md = self.root / "block.md"
        md.write_text("source")
        file.write_text('<meta name="generator" content="remarp"><meta name="remarp-source" content="block.md">'
                        '<template class="notes">private</template><code>url("https://example.org")</code>'
                        '<script>drawIcon(ctx, "./icon.svg", 10, 20, 30)</script>')
        (self.root / "icon.svg").write_text("<svg/>")
        with patch.object(ws, "build", side_effect=AssertionError("Unexpected rebuild")):
            doc = ws.run({"op":"import","path":str(file)})
        page = Path(doc["entry"])
        self.assertEqual(page.read_text(),file.read_text())
        self.assertEqual((page.parent / "icon.svg").read_text(),"<svg/>")
        self.assertTrue(Path(doc["sourcePath"]).samefile(md))
        self.assertFalse(doc["editable"])
        self.assertTrue(doc["localHTML"])
        with self.assertRaises(ValueError):
            ws.run(dict(op="publish", id=doc["id"], generation=doc["generation"]))
        md.unlink()
        doc = ws.run({"op":"import","path":str(file)})
        self.assertEqual(doc["sourcePath"],"")
        self.assertTrue(Path(doc["entry"]).exists())

    def test_html_with_unrelated_markup_is_rejected(self):
        file = self.root / "web.html"
        file.write_text("<h1>home</h1>")
        with self.assertRaisesRegex(ValueError,"Remarp"):
            ws.run({"op":"import","path":str(file)})

    def test_new_deck_and_slide_insertion_preserve_source_and_slide_sizes(self):
        doc = ws.run({"op":"new","title":"분기 회의"})
        def action(op, **kw):
            return ws.run(dict(op=op,id=doc["id"],generation=doc["generation"],**kw))
        doc = action("insert",index=0)
        doc = action("save",index=1,body="## 결론",notes="두 번째 원고",size="32")
        doc = action("insert",index=0)
        self.assertEqual([s["title"] for s in doc["slides"]],["분기 회의","새 슬라이드","결론"])
        self.assertEqual(doc["sizes"],{"2":32})
        self.assertEqual(doc["slides"][2]["notes"],"두 번째 원고")
