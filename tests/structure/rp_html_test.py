"""rp_html: span scanner, slides, edit units, contract and ID generation (no browser)."""
from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[2]
RP = ROOT / "plugins/aws-content-plugin/skills/reactive-presentation"
SPANS_IN = ROOT / "tests/fixtures/remarp-v1/spans/input.html"
SPANS_OUT = ROOT / "tests/fixtures/remarp-v1/spans/expected.json"
FIXTURE_INDEX = ROOT / "tests/fixtures/remarp-v1/basic/index.html"
sys.path.insert(0, str(RP / "scripts"))
import rp_html  # noqa: E402
from rp_html import (content_span, is_edit_unit, is_stub, load_contract, new_id, scan,  # noqa: E402
                     slides)

FW_ROOT = RP / "framework"
ID_RE = re.compile(r"^[a-z][a-z0-9]{3,5}$")


def to_bytes(text, e):
    b = lambda i: None if i is None else len(text[:i].encode("utf-8"))  # noqa: E731
    return {"tag": e.tag, "id": e.id, "start": b(e.start), "insert_at": b(e.insert_at),
            "start_tag_end": b(e.start_tag_end), "end": b(e.end), "parent": e.parent,
            "excluded": e.excluded}


def read(p):
    with open(p, encoding="utf-8", newline="") as f:
        return f.read()


class ScanTests(unittest.TestCase):
    def test_matches_expected_spans(self):
        raw = SPANS_IN.read_bytes(); text = raw.decode("utf-8")
        self.assertIn(b"\r\n", raw)
        got = [to_bytes(text, e) for e in scan(text) if e.id]
        self.assertEqual(got, json.loads(SPANS_OUT.read_text(encoding="utf-8")))
        self.assertNotIn(b"\n", raw.replace(b"\r\n", b""))                 # CRLF only
        self.assertTrue(raw.rstrip().endswith(b"</textarea"))               # raw text open at EOF

    def test_attributes(self):
        text = read(SPANS_IN)
        by_id = {e.id: e for e in scan(text) if e.id}
        self.assertEqual(by_id["p0aa"].attrs, {"data-rp-id": "p0aa", "title": "a>b"})
        self.assertEqual(by_id["p0ac"].attrs["title"], "1 > 0 /> 2")
        self.assertEqual(by_id["h2aa"].attrs, {"data-rp-id": "h2aa", "hidden": None})
        self.assertIsNone(by_id["l0aa"].attrs["data-rp-list"])
        self.assertEqual(by_id["s0aa"].tag, "section")

    def test_tree_and_exclusion(self):
        els = scan(read(SPANS_IN))
        by_id = {e.id: e for e in els if e.id}
        self.assertEqual(els[by_id["p0ad"].parent].id, "c0aa")
        self.assertEqual(els[by_id["h2aa"].parent].id, "s0aa")
        self.assertTrue(by_id["r0aa"].excluded)
        self.assertFalse(by_id["h2aa"].excluded)
        em = [e for e in els if e.tag == "em"]
        self.assertEqual(len(em), 1)
        self.assertTrue(em[0].excluded)
        self.assertEqual([e.id for e in slides(els)], ["s0aa"])
        self.assertFalse(any(e.tag == "b" for e in els))          # <title> and <style> are raw text

    def test_implied_close_and_strays(self):
        text = "<div><p>a<p>b</div></span><br><img/>"
        els = scan(text)
        self.assertEqual([(e.tag, e.end) for e in els],
                         [("div", 19), ("p", None), ("p", None), ("br", 30), ("img", 36)])
        self.assertEqual(els[2].parent, 0)                        # the second <p> closed the first

    def test_block_start_tag_implicitly_closes_p(self):
        text = '<section><p id="u">a <div class="card">b</div> c</p><p id="k">d</p></section>'
        els = scan(text)
        by = {e.attrs.get("id") or e.tag: (i, e) for i, e in enumerate(els)}
        self.assertIsNone(by["u"][1].end)                         # never claims the later </p>
        self.assertEqual(by["div"][1].parent, by["section"][0])   # the div is the p's sibling
        self.assertEqual(by["k"][1].end, text.index("</section>"))
        self.assertEqual(by["section"][1].end, len(text))
        for closer in ("address", "article", "aside", "blockquote", "details", "dl", "fieldset",
                       "figcaption", "figure", "footer", "form", "h1", "h6", "header", "hgroup",
                       "hr", "main", "menu", "nav", "ol", "p", "pre", "section", "table", "ul"):
            with self.subTest(closer=closer):
                p = scan(f"<p>a<{closer}>b</p>")[0]
                self.assertIsNone(p.end)
        for inline in ("span", "em", "a", "img", "br", "code"):
            with self.subTest(inline=inline):
                self.assertIsNotNone(scan(f"<p>a<{inline}>b</p>")[0].end)

    def test_implied_close_stops_at_button_scope(self):
        for boundary in ("button", "td", "th", "caption", "template", "object", "marquee", "applet"):
            with self.subTest(boundary=boundary):
                text = f"<p>a<{boundary}><div>x</div></{boundary}>b</p>"
                self.assertEqual(scan(text)[0].end, len(text))
        text = "<p>a<svg><rect/></svg>b</p>"
        self.assertEqual(scan(text)[0].end, len(text))

    def test_comment_edge_cases(self):
        for comment in ("<!-->", "<!--->", "<!-- x --!>", "<!---->", "<!-- a -- b -->"):
            with self.subTest(comment=comment):
                els = scan(comment + '<p data-rp-id="p0aa">x</p>')
                self.assertEqual([e.id for e in els], ["p0aa"])
        self.assertEqual(scan("<!-- x --!<p>y</p>"), [])          # "--!" without ">" does not close
        self.assertEqual(scan("<!-- open to EOF <p>y</p>"), [])

    def test_unterminated_raw_text_at_eof_has_no_end(self):
        for text in ("<script>x", "<script>x</script", "<style>x</style ", "<textarea>x</textarea",
                     "<title>x</title/"):
            with self.subTest(text=text):
                self.assertIsNone(scan(text)[0].end)
        self.assertEqual(scan("<script>x</script >")[0].end, 19)

    def test_excluded_containers_match_the_contract(self):
        c = load_contract(FW_ROOT, "4.0")
        self.assertEqual(list(rp_html.EXCLUDED_CONTAINERS), c["excludedContainers"])
        for sel in c["excludedContainers"]:
            tag, _, cls = sel.partition(".")
            tag = tag or "div"
            attr = f' class="{cls}"' if cls else ""
            with self.subTest(sel=sel):
                self.assertTrue(rp_html._excluding(tag, cls.split()))
                if tag not in rp_html.RAW_TEXT:                      # raw text has no child elements
                    self.assertTrue(scan(f"<{tag}{attr}><p>x</p></{tag}>")[1].excluded)
        self.assertFalse(scan('<aside class="side"><p>x</p></aside>')[1].excluded)

    def test_stub_only_in_live_head(self):
        self.assertTrue(is_stub(scan('<html><head><meta name="rp:stub" content="x"></head><body></body></html>')))
        self.assertTrue(is_stub(scan('<!DOCTYPE html><meta name="RP:STUB" content="x"><title>t</title>')))
        for text in ('<html><head><template><meta name="rp:stub"></template></head></html>',
                     '<html><head><!-- <meta name="rp:stub"> --></head></html>',
                     '<html><head></head><body><meta name="rp:stub"></body></html>',
                     '<html><head><script>"<meta name=\'rp:stub\'>"</script></head></html>'):
            with self.subTest(text=text):
                self.assertFalse(is_stub(scan(text)))

    def test_content_span(self):
        text = "<p>ab</p><script>x</script><br>"
        p, script, br = scan(text)
        self.assertEqual(text[slice(*content_span(text, p))], "ab")
        self.assertEqual(text[slice(*content_span(text, script))], "x")
        self.assertEqual(content_span(text, br), (31, 31))

    def test_fixture_slides_and_units(self):
        els = scan(read(FIXTURE_INDEX))
        self.assertEqual([e.id for e in slides(els)], ["s0aa", "s0bb", "s0cc", "s1dd", "s1ee"])
        c = load_contract(FW_ROOT, "4.0")
        units = [e for e in els if is_edit_unit(e, c)]
        self.assertTrue(units and all(e.id for e in units))
        store_p = [e for e in els if e.tag == "p" and e.excluded]
        self.assertEqual(len(store_p), 1)                         # the .rp-detail-store body


class IdTests(unittest.TestCase):
    def test_new_id_shape_and_freshness(self):
        taken = set()
        for _ in range(200):
            i = new_id(taken)
            self.assertIsNotNone(ID_RE.fullmatch(i), i)
            self.assertNotIn(i, taken)
            taken.add(i)

    def test_new_id_grows_when_crowded(self):
        class Full(set):
            def __contains__(self, item):
                return len(item) == 4
        self.assertEqual(len(new_id(Full())), 5)

    def test_contract_loads(self):
        c = load_contract(FW_ROOT, "4.0")
        self.assertEqual(c["idPattern"], ID_RE.pattern)


if __name__ == "__main__":
    unittest.main()
