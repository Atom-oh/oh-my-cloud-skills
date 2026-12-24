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

    def test_a_hidden_slide_of_a_presentation_stays_hidden_in_the_draft(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "hidden.pptx"
            rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
            with ZipFile(file, "w") as z:
                z.writestr("ppt/presentation.xml", f'<presentation xmlns:r="{rel}"><sldIdLst>'
                           + "".join(f'<sldId r:id="r{i}"/>' for i in range(3)) + '</sldIdLst></presentation>')
                z.writestr("ppt/_rels/presentation.xml.rels",
                           "<rels>" + "".join(f'<r Id="r{i}" Target="slides/s{i}.xml"/>' for i in range(3)) + "</rels>")
                for i, show in enumerate(("", ' show="0"', ' show="1"')):
                    z.writestr(f"ppt/slides/s{i}.xml", f"<slide{show}><p><t>Page {i}</t></p><p><t>@hidden: true</t></p></slide>")
            proc = run("rebuild", stdin=json.dumps({"pptx": str(file)}))
        self.assertEqual(proc.returncode, 0, proc.stdout)
        slides = json.loads(proc.stdout)["sources"]["draft.remarp.md"].split("\n---\n")[1:]
        self.assertEqual(["\n@hidden: true\n" in "\n" + slide.lstrip() for slide in slides], [False, True, False])

    def test_punctuation_and_note_delimiters(self):
        title = "AWS re:Invent 2024-12 (Seoul)!"
        proc = run("rebuild", stdin=json.dumps({"pages": [{"lines": [title, "---", ":::notes"],
                                                           "notes": "Start\n:::\n---\nEnd"}]}))
        self.assertEqual(proc.returncode, 0, proc.stdout)
        source = json.loads(proc.stdout)["sources"]["draft.remarp.md"]
        self.assertIn("## " + title, source)
        reply = run("split-notes", stdin=json.dumps({"source": source}))
        self.assertEqual(json.loads(reply.stdout)["notes"], "Start\n\\:::\n\\---\nEnd")

    def test_imported_fences_cannot_expose_later_notes(self):
        pages = [{"lines": ["First", "~~~code", "text\n---\n\x60\x60\x60"], "notes": "A\n~~~\nB"},
                 {"lines": ["Second", "Body"], "notes": "PRIVATE_LATER_NOTE\n\x60\x60\x60"}]
        proc = run("rebuild", stdin=json.dumps({"pages": pages}))
        self.assertEqual(proc.returncode, 0, proc.stdout)
        draft = json.loads(proc.stdout)
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / draft["entry"]).write_text(draft["sources"][draft["entry"]])
            result = run("build", str(folder), str(folder / "build"), draft["entry"])
            self.assertEqual(result.returncode, 0, result.stdout)
            built = json.loads(result.stdout)
            self.assertEqual([row["title"] for row in built["slides"]], ["First", "Second"])
            self.assertIn("PRIVATE_LATER_NOTE", built["slides"][1]["notes"])
            audience = (folder / "build" / built["html"]).read_text()
            self.assertNotIn("PRIVATE_LATER_NOTE", audience)

    def test_malformed_presentation_has_a_readable_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "broken.pptx"
            with ZipFile(file, "w") as z:
                z.writestr("ppt/_rels/presentation.xml.rels", '<rels><r Id="a"/></rels>')
            proc = run("rebuild", stdin=json.dumps({"pptx": str(file)}))
            self.assertEqual(proc.returncode, 1)
            self.assertIn("PPTX 파일", json.loads(proc.stdout)["error"])

    def test_refuses_xml_declarations(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "unsafe.pptx"
            with ZipFile(file, "w") as z:
                z.writestr("ppt/presentation.xml", '<!DOCTYPE x [<!ENTITY a "foo">]><x>&a;</x>')
            proc = run("rebuild", stdin=json.dumps({"pptx": str(file)}))
            self.assertEqual(proc.returncode, 1)
            self.assertIn("XML", json.loads(proc.stdout)["error"])
