"""Remarp deck format v1: contract.json, parts.html and the basic fixture deck (no browser)."""
from __future__ import annotations

import importlib.util
import json
import re
import sys
import unittest
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RP = ROOT / "plugins/aws-content-plugin/skills/reactive-presentation"
FW_SRC = RP / "framework/src"
ASSETS = RP / "assets"
FIXTURE = ROOT / "tests/fixtures/remarp-v1/basic"
sys.dont_write_bytecode = True

_spec = importlib.util.spec_from_file_location("check_deck_v1_contract", RP / "scripts/check_deck.py")
check_deck = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = check_deck
_spec.loader.exec_module(check_deck)

VOID = {"br", "img", "meta", "link", "hr", "input", "col"}
UNIT_TAGS = {"h1", "h2", "h3", "h4", "h5", "h6", "p", "li", "td", "th", "figcaption", "blockquote", "dt", "dd"}


def load(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


class Scan(HTMLParser):
    """Collects slides, ids, notes and edit-unit violations."""

    def __init__(self, contract):
        super().__init__(convert_charrefs=True)
        self.c = contract
        self.stack = []  # (tag, excluded)
        self.ids = []
        self.missing = []
        self.notes = []
        self.h2 = []
        self.slides = []
        self.excluded_with_id = []
        self._cur = None  # ("note"|"h2", buf)

    def _excluded_now(self):
        return any(ex for _, ex in self.stack)

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        cls = (a.get("class") or "").split()
        is_excl = (tag in ("script", "style", "svg", "canvas", "template")
                   or (tag == "aside" and "notes" in cls) or "rp-detail-store" in cls)
        inside = self._excluded_now()
        if "data-rp-id" in a:
            self.ids.append(a["data-rp-id"])
            if inside or is_excl:
                self.excluded_with_id.append(tag)
        if not inside:
            is_slide = "slide" in cls
            unit = (tag in UNIT_TAGS or "card" in cls or "data-rp-part" in a or "data-rp-list" in a or is_slide)
            if unit and "data-rp-id" not in a:
                self.missing.append((tag, a))
            if is_slide:
                self.slides.append(a)
        if tag == "aside" and "notes" in cls:
            self._cur = ["note", ""]
        if tag == "h2" and not inside:
            self._cur = ["h2", ""]
        if tag not in VOID:
            self.stack.append((tag, is_excl))

    def handle_endtag(self, tag):
        if tag in VOID:
            return
        while self.stack:
            t, _ = self.stack.pop()
            if t == tag:
                break
        if self._cur and ((tag == "aside" and self._cur[0] == "note") or (tag == "h2" and self._cur[0] == "h2")):
            (self.notes if self._cur[0] == "note" else self.h2).append(self._cur[1].strip())
            self._cur = None

    def handle_data(self, data):
        if self._cur:
            self._cur[1] += data


class ContractTests(unittest.TestCase):
    def test_contract_keys_and_values(self):
        c = load(FW_SRC / "contract.json")
        self.assertEqual(sorted(c), sorted([
            "format", "idPattern", "idLengths", "editUnitTags", "editUnitClasses", "editUnitAttrs",
            "excludedContainers", "parts", "tokens", "modules", "noteTags"]))
        self.assertEqual(c["format"], 1)
        self.assertEqual(c["idPattern"], "^[a-z][a-z0-9]{3,5}$")
        self.assertEqual(c["idLengths"], [4, 5, 6])
        self.assertEqual(c["parts"], ["card", "item", "row", "slide"])
        self.assertEqual(c["tokens"]["size"], ["rp-size-sm", "rp-size-lg", "rp-size-xl"])
        self.assertEqual(c["tokens"]["emphasis"], ["rp-em"])
        self.assertEqual(c["editUnitClasses"], ["card"])
        self.assertEqual(c["editUnitAttrs"], ["data-rp-part", "data-rp-list"])
        self.assertEqual(c["excludedContainers"],
                         ["aside.notes", "script", "style", "svg", "canvas", "template", ".rp-detail-store"])
        self.assertEqual(c["modules"], ["detail", "nav", "pen"])
        self.assertEqual(c["editUnitTags"], sorted(UNIT_TAGS))
        self.assertEqual(c["noteTags"], ["p", "br", "em", "strong", "ul", "ol", "li"])

    def test_every_colour_token_exists_in_theme(self):
        css = (ASSETS / "theme.css").read_text(encoding="utf-8")
        for cls in load(FW_SRC / "contract.json")["tokens"]["colour"]:
            self.assertRegex(css, r"\." + re.escape(cls) + r"\b")

    def test_parts_file_has_one_template_per_part(self):
        names = re.findall(r'<template data-rp-part="([a-z]+)">',
                           (FW_SRC / "parts.html").read_text(encoding="utf-8"))
        self.assertEqual(sorted(names), ["card", "item", "row", "slide"])

    def test_slide_template_is_a_plain_slide(self):
        parts = (FW_SRC / "parts.html").read_text(encoding="utf-8")
        slide = re.search(r'<template data-rp-part="slide">(.*?)</template>', parts, re.S).group(1)
        self.assertTrue(slide.startswith('<section class="slide" data-rp-id="@">'), slide[:80])
        self.assertNotIn('data-rp-part="slide"', slide)             # a block is implicitly a list of slides

    def test_reference_doc_exists(self):
        t = (RP / "references/deck-format-v1.md").read_text(encoding="utf-8")
        for needle in ("data-rp-format=\"1\"", "data-rp-id", "data-rp-list", "aside class=\"notes\"", "_fw/4.0/remarp.js",
                       "remarp_deck.py ids", "remarp_deck.py serve", "check_deck.py", "measure_deck.py",
                       "--base", "--check", "python3 -m http.server", "no `var()` fallback exemption",
                       "first registration that provides `steps` wins", "resolves the ID deck-wide"):
            self.assertIn(needle, t)


class FixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = (FIXTURE / "index.html").read_text(encoding="utf-8")
        cls.contract = load(FW_SRC / "contract.json")
        cls.scan = Scan(cls.contract)
        cls.scan.feed(cls.text)

    def test_fixture_slide_table(self):
        t = self.text
        self.assertEqual(re.findall(r'data-rp-block="([^"]+)"', t), ["01-intro", "02-detail"])
        self.assertIn('data-rp-minutes="10"', t)
        self.assertIn('data-rp-minutes="15"', t)
        self.assertIn('class="card" data-rp-part="card" data-rp-id=', t)
        self.assertNotIn("—", t)
        self.assertNotIn("·", t)
        self.assertEqual(len(self.scan.slides), 5)

    def test_head_and_anchor_strings(self):
        t = self.text
        self.assertIn('<html lang="ko" data-rp-format="1" data-rp-fw="4.0" data-rp-modules="detail nav pen">', t)
        self.assertIn('<meta name="rp:footer" content="Fixture footer">', t)
        self.assertLess(t.index('href="_fw/4.0/theme.css"'), t.index('href="deck.css"'))
        self.assertIn('<script src="_fw/4.0/remarp.js"></script>', t)
        self.assertEqual(t.count('data-rp-id="h2bb"'), 1)
        self.assertIn('<h2 data-rp-id="h2aa">', t)
        self.assertIn('<h2 data-rp-id="h2bb">', t)
        first_p = t.index("<p ")
        self.assertEqual(t.count("<p ", 0, t.index("</p>")), 1)
        self.assertTrue(t.startswith('<p class="text-blue" data-rp-id=', first_p))
        self.assertLess(t.index('class="text-blue"'), t.index("</p>"))
        self.assertEqual(t.count('data-rp-part="card" '), 3)
        self.assertEqual(t.index("Remarp.onSlide("), t.index("<script>Remarp.onSlide(") + len("<script>"))
        self.assertLess(t.index("enter(slide) {"), t.index("slide.querySelector("))
        self.assertEqual(t.count("Remarp.onSlide("), 1)

    def test_ids_valid_unique_and_complete(self):
        pat = re.compile(self.contract["idPattern"])
        for i in self.scan.ids:
            self.assertRegex(i, pat)
        self.assertEqual(len(self.scan.ids), len(set(self.scan.ids)))
        self.assertEqual(self.scan.missing, [])
        self.assertEqual(self.scan.excluded_with_id, [])

    def test_notes_and_headings(self):
        self.assertEqual(len(self.scan.notes), 5)
        for n in self.scan.notes:
            self.assertGreaterEqual(len(n), 150)
            self.assertEqual(check_deck.lint_note_text(n), [])
        self.assertEqual([n.count("↓") for n in self.scan.notes], [0, 0, 2, 2, 0])  # the Down presses each slide takes
        self.assertIn("notesonlyword", self.scan.notes[4])
        self.assertEqual(self.text.count("notesonlyword"), 1)
        for h in self.scan.h2:
            self.assertLessEqual(len(h), 28)

    def test_no_inline_style_or_raw_colour_or_getelementbyid(self):
        css = (FIXTURE / "deck.css").read_text(encoding="utf-8")
        for src in (self.text, css):
            self.assertNotRegex(src, r"(?<![\w&/])#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3})\b")
            self.assertNotRegex(src, r"\b(rgba?|hsla?)\(")
        self.assertNotRegex(self.text, r"\sstyle\s*=")
        self.assertNotIn("document.getElementById", self.text)
        self.assertTrue((FIXTURE / "assets/pixel.svg").is_file())


if __name__ == "__main__":
    unittest.main()
