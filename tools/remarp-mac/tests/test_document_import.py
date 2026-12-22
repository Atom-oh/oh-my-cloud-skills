"""compile.py document: the renderer's reply is checked and turned into a v1 reply before the core
writes any of it. A stand-in renderer covers the checks; the bundled one covers a real PDF."""
import base64
import json
import sys
import unittest
from pathlib import Path
from unittest import mock

from test_compile import run

APP = Path(__file__).resolve().parents[1] / "app"
COMPILER = Path(__file__).resolve().parents[3] / "plugins/aws-content-plugin/skills/reactive-presentation"
sys.path[:0] = [str(APP), str(COMPILER / "scripts")]

import compile as tool  # noqa: E402

PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0RUAAAAASUVORK5CYII="
NOT_SVG = base64.b64encode(b"<html><script>alert(1)</script></html>").decode()
SVG = base64.b64encode(b'<svg xmlns="http://www.w3.org/2000/svg"/>').decode()
IMAGE = "images/" + "a" * 64 + ".png"


def page(*bodies):
    sections = "".join(f'<section class="slide" data-rp-id="s{i:03d}">{body}</section>'
                       for i, body in enumerate(bodies, 1))
    return ('<!DOCTYPE html><html lang="ko" data-rp-format="1" data-rp-fw="4.0"><head><meta charset="utf-8">'
            '<meta name="generator" content="remarp"><title>Doc</title>'
            '<link rel="stylesheet" href="_fw/4.0/theme.css"><script src="_fw/4.0/remarp.js"></script></head>'
            '<body><div class="slide-deck"><div class="rp-block" data-rp-block="01-document" data-rp-title="Doc">'
            f'{sections}</div></div></body></html>')


def document(request, reply):
    fake = mock.Mock()
    fake.render.return_value = reply
    with mock.patch.dict(sys.modules, {"document_html": fake}):
        return tool.document(request)


class Document(unittest.TestCase):
    def test_pdf_text_is_kept_per_image_slide_and_notes_leave_the_page(self):
        reply = document(
            {"title": "x.pdf", "pages": [{"lines": ["  First line ", "", "Second\nThird"]}, {"lines": ["Words"]}]},
            {"html": page(f'<img src="{IMAGE}" alt=""><aside class="notes">Hidden</aside>',
                          f'<img src="{IMAGE}" alt=""><p>Shown</p>'),
             "assets": {IMAGE: PNG}, "notice": " 제한 "})
        self.assertEqual(reply["document_text"], {"s001": {"text": "First line\nSecond\nThird", "image": IMAGE}})
        self.assertEqual(reply["slides"][0]["notes"], "Hidden")
        self.assertNotIn("Hidden", reply["html"])
        self.assertEqual(reply["notice"], "제한")
        self.assertEqual(reply["assets"], {IMAGE: PNG})

    def test_a_pptx_or_a_mismatched_page_count_gets_no_document_text(self):
        html = page(f'<img src="{IMAGE}" alt="">')
        for request in ({"title": "x.pptx", "pptx": "/nonexistent.pptx"},
                        {"title": "x.pdf", "pages": [{"lines": ["a"]}, {"lines": ["b"]}]}):
            reply = document(request, {"html": html, "assets": {IMAGE: PNG}, "notice": ""})
            self.assertEqual(reply["document_text"], {}, request)

    def test_a_page_over_the_text_budget_loses_only_its_own_text(self):
        html = page(*[f'<img src="{IMAGE}" alt="PDF {n}페이지">' for n in (1, 2, 3)])
        request = {"title": "x.pdf", "pages": [{"lines": ["short"]}, {"lines": ["x" * 20]}, {"lines": ["tail"]}]}
        with mock.patch.object(tool, "DOCUMENT_TEXT_LIMIT", 10):
            reply = document(request, {"html": html, "assets": {IMAGE: PNG}, "notice": ""})
        self.assertEqual({k: v["text"] for k, v in reply["document_text"].items()}, {"s001": "short", "s003": "tail"})

    def test_unsafe_or_oversized_replies_are_refused(self):
        request = {"title": "x.pdf", "pages": [{"lines": []}]}
        html = page(f'<img src="{IMAGE}" alt="">')
        for assets in ({"deck.css": "Ym9keXt9"}, {"images/../x.png": PNG}, {"images/.hidden.png": PNG},
                       {"images/x.svg": PNG}, {"images/x.svg": NOT_SVG}, {"images/x.webp": PNG}, {"index.html": PNG}, {IMAGE: "not base64!"}, {IMAGE: 7}):
            with self.assertRaises(ValueError, msg=assets):
                document(request, {"html": html, "assets": assets, "notice": ""})
        self.assertEqual(list(document(request, {"html": html, "assets": {IMAGE: PNG, "images/x.svg": SVG}, "notice": ""})["assets"]),
                         [IMAGE, "images/x.svg"])
        for reply in ({"html": "<html><body>plain</body></html>", "assets": {}, "notice": ""},
                      {"html": None, "assets": {}, "notice": ""}, {"html": html, "assets": [], "notice": ""}):
            with self.assertRaises(ValueError, msg=reply):
                document(request, reply)
        with mock.patch("rebuild.LIMIT", 10), self.assertRaises(ValueError):
            document(request, {"html": html, "assets": {IMAGE: PNG}, "notice": ""})
        with self.assertRaises(ValueError):
            document({"title": "x"}, {"html": html, "assets": {}, "notice": ""})

    def test_the_bundled_renderer_turns_a_pdf_into_a_v1_reply(self):
        request = {"title": "Report.pdf", "pages": [
            {"lines": ["Revenue <script>"], "images": [PNG], "width": 960, "height": 540}]}
        proc = run("document", stdin=json.dumps(request))
        self.assertEqual(proc.returncode, 0, proc.stdout)
        reply = json.loads(proc.stdout)
        self.assertEqual(len(reply["slides"]), 1)
        (name, data), = reply["assets"].items()
        self.assertTrue(name.startswith("images/") and base64.b64decode(data) == base64.b64decode(PNG))
        self.assertEqual(reply["document_text"][reply["slides"][0]["id"]], {"text": "Revenue <script>", "image": name})
        self.assertNotIn("Revenue", reply["html"])
        self.assertIn("_fw/4.0/remarp.js", reply["html"])

    def test_a_renderer_failure_is_an_error_reply(self):
        proc = run("document", stdin=json.dumps({"title": "x.pdf", "pages": [{"lines": ["x"], "images": []}]}))
        self.assertEqual(proc.returncode, 1)
        self.assertIn("error", json.loads(proc.stdout))


if __name__ == "__main__":
    unittest.main()
