"""Synthetic OOXML tests through the same helper invoked by the Mac library."""
import base64
import json
import tempfile
import unittest
from pathlib import Path
from zipfile import ZipFile

from test_compile import run


class Rebuild(unittest.TestCase):
    def test_slide_order_picture_notes_and_literal_text(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "example.pptx"
            rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
            logo = b"\x89PNG\r\n\x1a\nexample"
            with ZipFile(file, "w") as z:
                z.writestr("ppt/presentation.xml",
                           f'<presentation xmlns:r="{rel}"><sldIdLst><sldId r:id="b"/><sldId r:id="a"/>'
                           '</sldIdLst></presentation>')
                z.writestr("ppt/_rels/presentation.xml.rels",
                           '<rels><r Id="a" Target="slides/slide1.xml"/><r Id="b" Target="slides/slide2.xml"/></rels>')
                z.writestr("ppt/slides/slide1.xml", "<slide><p><t>Last</t></p></slide>")
                z.writestr("ppt/slides/slide2.xml",
                           f'<slide xmlns:r="{rel}"><p><t>Example</t></p><p><t>&lt;script&gt;</t></p>'
                           '<blip r:embed="pic"/></slide>')
                z.writestr("ppt/slides/_rels/slide2.xml.rels",
                           '<rels><r Id="pic" Target="../media/logo.png"/>'
                           '<r Id="n" Target="../notesSlides/n.xml"/></rels>')
                z.writestr("ppt/notesSlides/n.xml", '<notes><sp><ph type="body"/><p><t>Private</t></p></sp></notes>')
                z.writestr("ppt/media/logo.png", logo)
            proc = run("rebuild", stdin=json.dumps({"pptx": str(file)}))
            self.assertEqual(proc.returncode, 0, proc.stdout)
            result = json.loads(proc.stdout)
            text = result["sources"][result["entry"]]
            self.assertLess(text.index("Example"), text.index("Last"))
            self.assertIn(":::notes\nPrivate\n:::", text)
            self.assertNotIn("<script>", text)
            self.assertEqual(list(result["assets"].values()), [base64.b64encode(logo).decode()])

    def test_punctuation_and_note_delimiters(self):
        title = "AWS re:Invent 2024-12 (Seoul)!"
        proc = run("rebuild", stdin=json.dumps({"pages": [{"lines": [title, "---", ":::notes"],
                                                           "notes": "Start\n:::\n---\nEnd"}]}))
        self.assertEqual(proc.returncode, 0, proc.stdout)
        source = json.loads(proc.stdout)["sources"]["draft.remarp.md"]
        self.assertIn("## " + title, source)
        reply = run("split-notes", stdin=json.dumps({"source": source}))
        self.assertEqual(json.loads(reply.stdout)["notes"], "Start\n\\:::\n\\---\nEnd")

    def test_refuses_xml_declarations(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "unsafe.pptx"
            with ZipFile(file, "w") as z:
                z.writestr("ppt/presentation.xml", '<!DOCTYPE x [<!ENTITY a "foo">]><x>&a;</x>')
            proc = run("rebuild", stdin=json.dumps({"pptx": str(file)}))
            self.assertEqual(proc.returncode, 1)
            self.assertIn("XML", json.loads(proc.stdout)["error"])
