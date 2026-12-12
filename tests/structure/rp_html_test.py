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
from rp_html import (content_span, is_edit_unit, load_contract, new_id, scan,  # noqa: E402
                     slides)

FW_ROOT = RP / "framework"
ID_RE = re.compile(r"^[a-z][a-z0-9]{3,5}$")


def to_bytes(text, e):
    b = lambda i: None if i is None else len(text[:i].encode("utf-8"))  # noqa: E731
    return {"tag": e.tag, "id": e.id, "start": b(e.start), "insert_at": b(e.insert_at),
            "start_tag_end": b(e.start_tag_end), "end": b(e.end)}


def read(p):
    with open(p, encoding="utf-8", newline="") as f:
        return f.read()


class ScanTests(unittest.TestCase):
    def test_matches_expected_spans(self):
        raw = SPANS_IN.read_bytes(); text = raw.decode("utf-8")
        self.assertIn(b"\r\n", raw)
        got = [to_bytes(text, e) for e in scan(text) if e.id]
        self.assertEqual(got, json.loads(SPANS_OUT.read_text(encoding="utf-8")))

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
        self.assertEqual(els[2].parent, 1)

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
