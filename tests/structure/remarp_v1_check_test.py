"""check_deck.py on v1 decks, plus a byte-for-byte guard on old-format output (no browser).

Regenerate the old-format golden from a base checker:
    python3 tests/structure/remarp_v1_check_test.py --write-golden <base check_deck.py>
"""
from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[2]
RP_REL = "plugins/aws-content-plugin/skills/reactive-presentation"
RP = ROOT / RP_REL
CHECK = RP / "scripts/check_deck.py"
FIXTURE = ROOT / "tests/fixtures/remarp-v1/basic"
GOLDEN = ROOT / "tests/fixtures/remarp-v1/golden-old-check.json"
# The example deck's header comment: index.html + common/ (assets *.css/*.js and the icons it uses).
ICONS = (
    "icons/Architecture-Service-Icons_07312025/Arch_Compute/48/Arch_Amazon-EC2_48.svg",
    "icons/Architecture-Service-Icons_07312025/Arch_Storage/48/Arch_Amazon-Elastic-Block-Store_48.svg",
    "icons/Architecture-Service-Icons_07312025/Arch_Networking-Content-Delivery/48/Arch_Elastic-Load-Balancing_48.svg",
)
# origin/main at the branch point (4d48b989); pinned so the golden never compares against a moving base.
BASE_REF = "4d48b989adf9d911c4faf6e69d3e89c33b6f4d99"
FIRST_NOTE = re.compile(r'<template class="notes"[^>]*>.*?</template>', re.S)

_TMP = tempfile.TemporaryDirectory(prefix="rp-v1-check-")
TMP = Path(_TMP.name)


def _read(p: Path) -> str:
    with open(p, encoding="utf-8", newline="") as f:
        return f.read()


def _write(p: Path, text: str) -> None:
    with open(p, "w", encoding="utf-8", newline="") as f:
        f.write(text)


def extract_base(dest: Path) -> Path:
    """`git archive BASE_REF` of the skill's assets and the example deck's icons, under dest."""
    dest.mkdir(parents=True, exist_ok=True)
    paths = [f"{RP_REL}/assets"] + [f"{RP_REL}/{p}" for p in ICONS]
    archive = subprocess.run(["git", "-C", str(ROOT), "archive", "--format=tar", BASE_REF, "--", *paths],
                             capture_output=True)
    if archive.returncode != 0:
        # A missing base must not pass as a skip: the old-format comparison would silently not run.
        raise AssertionError(f"old-format golden base {BASE_REF} is unavailable (fetch it, e.g. "
                             f"`git fetch origin {BASE_REF}`): {archive.stderr.decode(errors='replace').strip()}")
    subprocess.run(["tar", "-x", "-C", str(dest)], input=archive.stdout, check=True)
    return dest / RP_REL


def assemble_example(base_rp: Path, dest: Path, short_note: bool = False) -> Path:
    """The example deck plus common/, as its header comment describes; optionally one short note."""
    dest.mkdir(parents=True)
    for f in (base_rp / "assets/example-deck").iterdir():
        shutil.copy(f, dest / f.name)
    common = dest / "common"
    (common / "aws-icons/services").mkdir(parents=True)
    for f in (base_rp / "assets").iterdir():
        if f.is_file() and f.suffix in (".js", ".css"):
            shutil.copy(f, common / f.name)
    for icon in ICONS:
        shutil.copy(base_rp / icon, common / "aws-icons/services" / Path(icon).name)
    if short_note:
        index = dest / "index.html"
        text, n = FIRST_NOTE.subn('<template class="notes" data-timing="2min">짧은 노트입니다.</template>',
                                  _read(index), count=1)
        assert n == 1, "example deck has no <template class=\"notes\">"
        _write(index, text)
    return dest


def run_check(deck: Path, *args: str, script: Path = CHECK) -> dict:
    r = subprocess.run([sys.executable, str(script), str(deck), *[str(a) for a in args]],
                       capture_output=True, text=True, encoding="utf-8")
    return {"exit": r.returncode, "stdout": r.stdout, "stderr": r.stderr}


def findings(deck: Path) -> list:
    r = run_check(deck, "--json")
    if r["exit"] not in (0, 1):
        raise AssertionError(f"checker exit {r['exit']}: {r['stderr']}")
    return json.loads(r["stdout"])


def fail_rules(deck: Path) -> list:
    return sorted({f["rule"] for f in findings(deck) if f["severity"] == "FAIL"})


def warn_rules(deck: Path) -> list:
    return sorted({f["rule"] for f in findings(deck) if f["severity"] == "WARN"})


def _copy(deck: Path) -> Path:
    dest = Path(tempfile.mkdtemp(prefix="deck-", dir=TMP))
    shutil.rmtree(dest)
    shutil.copytree(deck, dest)
    return dest


def mutate_file(deck: Path, name: str, old: str, new: str) -> Path:
    """A copy of deck whose `name` has its first `old` replaced by `new`."""
    dest = _copy(deck)
    text = _read(dest / name)
    if old not in text:
        raise AssertionError(f"{name} has no {old!r}")
    _write(dest / name, text.replace(old, new, 1))
    return dest


def mutate(deck: Path, old: str, new: str) -> Path:
    return mutate_file(deck, "index.html", old, new)


def mutate_re(deck: Path, pattern: str, new: str) -> Path:
    dest = _copy(deck)
    text, n = re.subn(pattern, lambda _m: new, _read(dest / "index.html"), count=1, flags=re.S)
    if n != 1:
        raise AssertionError(f"index.html has no match for {pattern!r}")
    _write(dest / "index.html", text)
    return dest


def golden_entry(deck: Path, assets: Path, script: Path = CHECK) -> dict:
    """JSON findings with the exit code, plus the text report (which counts RULE_IDS)."""
    r = run_check(deck, "--json", "--skill-assets", assets, script=script)
    t = run_check(deck, "--skill-assets", assets, script=script)
    return {"exit": r["exit"], "findings": json.loads(r["stdout"]),
            "text_exit": t["exit"], "text": t["stdout"]}


class CheckV1Tests(unittest.TestCase):
    def test_fixture_is_clean(self):
        self.assertEqual(findings(FIXTURE), [])

    def test_rules(self):
        cases = {
            "ID_MISSING":    ('<h2 data-rp-id="h2aa">', '<h2>'),
            "ID_DUPLICATE":  ('data-rp-id="h2bb"', 'data-rp-id="h2aa"'),
            "ID_FORMAT":     ('data-rp-id="h2aa"', 'data-rp-id="1234"'),
            "UNIT_UNCLOSED": ('</p>', ''),
            "LIST_CHILD":    ('data-rp-part="card" ', ''),
            "UNKNOWN_PART":  ('data-rp-part="card"', 'data-rp-part="hero"'),
            "NOTES_SHAPE":   ('</aside>', '</aside><aside class="notes">x</aside>'),
            "BLOCK_META":    ('data-rp-minutes="10"', 'data-rp-minutes="ten"'),
            "V1_HEAD":       ('<script src="_fw/4.0/remarp.js"></script>',
                              '<script defer src="_fw/4.0/remarp.js"></script>'),
            "V1_FW_PIN":     ('href="_fw/4.0/theme.css"', 'href="_fw/4.1/theme.css"'),
            "NUMBERED_API":  ('Remarp.onSlide(', 'deck.registerSlideAction(3, '),
            "INDEX_COMPARE": ('enter(slide) {', 'enter(slide) { if (currentSlide === 3) {} '),
            "DOC_GET_BY_ID": ('slide.querySelector(', 'document.getElementById('),
            "TOKEN_CONFLICT": ('class="text-blue"', 'class="text-blue text-red"'),
            "INLINE_STYLE":  ('class="text-blue"', "class=\"text-blue\" style='color:var(--accent)'"),
            "RAW_RGBA":      ('class="text-blue"', 'class="text-blue" style="color:rgba(0,0,0,.5)"'),
        }
        for rule, (old, new) in cases.items():
            with self.subTest(rule=rule):
                self.assertIn(rule, fail_rules(mutate(FIXTURE, old, new)), rule)

    def test_self_closed_edit_unit_is_unclosed(self):
        d = mutate(FIXTURE, '<p class="fixture-step-out" data-rp-id="p1dd">단계 0</p>',
                   '<p class="fixture-step-out" data-rp-id="p1dd"/>')
        rows = [(f["rule"], f["slide"]) for f in findings(d) if f["severity"] == "FAIL"]
        self.assertIn(("UNIT_UNCLOSED", 4), rows)

    def test_block_inside_edit_unit_p_is_unclosed(self):
        d = mutate(FIXTURE, '덱 하나는 index.html 한 장입니다</p>', '덱 하나는 <div>블록</div> 한 장입니다</p>')
        rows = [(f["rule"], f["slide"]) for f in findings(d) if f["severity"] == "FAIL"]
        self.assertIn(("UNIT_UNCLOSED", 1), rows)

    def test_self_closing_void_and_svg_are_clean(self):
        d = mutate(FIXTURE, '<img src="assets/pixel.svg" alt="">',
                   '<img src="assets/pixel.svg" alt=""/><svg viewBox="0 0 1 1"><rect width="1" height="1"/></svg>'
                   '<math><mi data-rp-part="item" data-rp-id="m0cc"/></math>')
        self.assertEqual(fail_rules(d), [])

    def test_id_format_is_a_full_match(self):
        for bad in ("h2aa\n", "h2aa ", " h2aa", "h2aaaaa"):
            with self.subTest(bad=bad):
                self.assertIn("ID_FORMAT", fail_rules(mutate(FIXTURE, 'data-rp-id="h2aa"', f'data-rp-id="{bad}"')))

    def test_ids_are_unique_in_excluded_subtrees(self):
        for old, new in (('<p>상세 패널에 표시되는 본문입니다.</p>', '<p data-rp-id="h2aa">상세 패널에 표시되는 본문입니다.</p>'),
                         ('<rect width="1" height="1"/>', '<rect data-rp-id="h2aa" width="1" height="1"/>'),
                         ('<aside class="notes">이 슬라이드', '<aside class="notes"><em data-rp-id="h2aa">x</em>이 슬라이드')):
            with self.subTest(new=new):
                base = (mutate(FIXTURE, '<img src="assets/pixel.svg" alt="">',
                               '<img src="assets/pixel.svg" alt=""><svg viewBox="0 0 1 1"><rect width="1" height="1"/></svg>')
                        if "rect" in old else FIXTURE)
                self.assertIn("ID_DUPLICATE", fail_rules(mutate(base, old, new)))

    def test_template_placeholders_are_exempt(self):
        d = mutate(FIXTURE, '<img src="assets/pixel.svg" alt="">',
                   '<img src="assets/pixel.svg" alt=""><template><p data-rp-id="@">x</p>'
                   '<p data-rp-id="@">y</p><p data-rp-id="h2aa">z</p></template>')
        self.assertEqual(fail_rules(d), [])

    def test_loop_compare_and_extra_head_elements_are_clean(self):
        d = mutate(FIXTURE, 'enter(slide) {', 'enter(slide) { for (let i = 0; i < 3; i++) { if (i === 0) {} } ')
        d = mutate(d, '<title>', '<style>.x{margin:0}</style>'
                                 '<script async src="https://example.com/a.js"></script><title>')
        self.assertEqual(fail_rules(d), [])

    def test_head_requires_live_framework_elements(self):
        R = '<script src="_fw/4.0/remarp.js"></script>'
        T = '<link rel="stylesheet" href="_fw/4.0/theme.css">'
        cases = {
            "text/plain script":   (R, '<script type="text/plain" src="_fw/4.0/remarp.js"></script>'),
            "module script":       (R, '<script type="module" src="_fw/4.0/remarp.js"></script>'),
            "async script":        (R, '<script async src="_fw/4.0/remarp.js"></script>'),
            "preload link":        (T, '<link rel="preload" as="style" href="_fw/4.0/theme.css">'),
            "alternate link":      (T, '<link rel="alternate stylesheet" href="_fw/4.0/theme.css">'),
            "disabled link":       (T, '<link rel="stylesheet" disabled href="_fw/4.0/theme.css">'),
            "unknown module":      ('data-rp-modules="detail nav pen"', 'data-rp-modules="details navigation"'),
            "missing lang":        ('<html lang="ko" ', '<html '),
            "empty lang":          ('<html lang="ko" ', '<html lang=" " '),
            "bad duration":        ('name="rp:duration" content="25"', 'name="rp:duration" content="25 minutes"'),
            "bad level":           ('name="rp:level" content="200"', 'name="rp:level" content="advanced"'),
            "bad date":            ('name="rp:date" content="2026-12-11"', 'name="rp:date" content="Dec 11"'),
            "deck.js before":      (R, '<script src="deck.js"></script>' + R),
            "deck.js deferred":    (R, R + '<script defer src="deck.js"></script>'),
            "deck.js in body":     ('</body>', '<script src="deck.js"></script></body>'),
        }
        for name, (old, new) in cases.items():
            with self.subTest(case=name):
                d = mutate(FIXTURE, old, new)
                (d / "deck.js").write_text("", encoding="utf-8")
                self.assertIn("V1_HEAD", fail_rules(d), name)

    def test_head_accepts_preload_plus_stylesheet_and_js_mime(self):
        d = mutate(FIXTURE, '<link rel="stylesheet" href="_fw/4.0/theme.css">',
                   '<link rel="preload" as="style" href="_fw/4.0/theme.css">'
                   '<link rel="Stylesheet" href="_fw/4.0/theme.css">')
        d = mutate(d, '<script src="_fw/4.0/remarp.js"></script>',
                   '<script type=" Text/JavaScript " src="_fw/4.0/remarp.js"></script>'
                   '<script src="deck.js"></script>')
        (d / "deck.js").write_text("", encoding="utf-8")
        self.assertEqual(fail_rules(d), [])

    def test_list_container_is_never_slide_body(self):
        d = mutate(FIXTURE, '<div class="slide-body">\n        <div class="columns" data-rp-list data-rp-id="l0bb">',
                   '<div class="slide-body" data-rp-list data-rp-id="l0bb">')
        d = mutate(d, '슬라이드 안에 함께 놓입니다</p></div>\n        </div>', '슬라이드 안에 함께 놓입니다</p></div>')
        rows = [f["message"] for f in findings(d) if f["rule"] == "LIST_CHILD"]
        self.assertTrue(rows and all("slide-body" in m for m in rows), rows)

    def test_colour_rules_read_declaration_values_only(self):
        clean = (".card:not(#fade) { filter: url(#abc) }", "a:hover #beef { margin: 0 }",
                 '.x { content: "#abc rgb(1,2,3)" }', ".x { /* color: #abc */ margin: 0 }",
                 '.x { background: url("#abc") }', ".x:is(#dad, #bad) > .y { margin: 0 }")
        for css in clean:
            with self.subTest(css=css):
                self.assertEqual(fail_rules(mutate_file(FIXTURE, "deck.css", "", css + "\n")), [])
        dirty = (".x { color: #abc }", "@media (min-width: 1px) { .x { color: #abc } }",
                 ".x { color: var(--a, #abc) }", ".x { border: 1px solid rgb(0, 0, 0) }")
        for css in dirty:
            with self.subTest(css=css):
                self.assertTrue({"RAW_HEX", "RAW_RGBA"} & set(fail_rules(mutate_file(FIXTURE, "deck.css", "", css + "\n"))))

    def test_encoded_deck_refs_resolve_like_the_server(self):
        d = mutate(FIXTURE, 'src="assets/pixel.svg"', 'src="assets/%70ixel.svg"')
        (d / "assets/그림 1.svg").write_bytes((d / "assets/pixel.svg").read_bytes())
        d2 = mutate(d, '<img src="assets/%70ixel.svg" alt="">',
                    '<img src="assets/%70ixel.svg" alt=""><img src="assets/%EA%B7%B8%EB%A6%BC%201.svg" alt="">')
        self.assertEqual([f for f in findings(d2) if f["rule"] == "BROKEN_REF"], [])
        bad = mutate(FIXTURE, 'src="assets/pixel.svg"', 'src="assets/%ZZpixel.svg"')
        self.assertIn("BROKEN_REF", fail_rules(bad))

    def test_raw_colour_in_deck_css_fails(self):
        self.assertIn("RAW_HEX", fail_rules(mutate_file(FIXTURE, "deck.css", "", ".x { color: #ff0000; }")))

    def test_legacy_downgrades(self):
        d = mutate(FIXTURE, '<html ', '<html data-rp-legacy-style ')
        d = mutate(d, 'class="card" data-rp-part', 'class="card" style="color:#ff0000" data-rp-part')
        d = mutate(d, 'slide.querySelector(', 'document.getElementById(')
        self.assertEqual(fail_rules(d), [])
        self.assertTrue({"INLINE_STYLE", "RAW_HEX", "DOC_GET_BY_ID"} <= set(warn_rules(d)))

    def test_legacy_script_downgrades_doc_get_by_id_only(self):
        d = mutate(FIXTURE, '<script>Remarp.onSlide(', '<script data-rp-legacy>Remarp.onSlide(')
        d = mutate(d, 'slide.querySelector(', 'document.getElementById(')
        self.assertEqual(fail_rules(d), [])
        self.assertIn("DOC_GET_BY_ID", warn_rules(d))

    def test_content_rules_see_v1_slides(self):
        d = mutate_re(FIXTURE, r'<h2 data-rp-id="h2bb">.*?</h2>', '<h2 data-rp-id="h2bb">' + "가" * 40 + '</h2>')
        row = [f for f in findings(d) if f["rule"] == "TITLE_LENGTH"]
        self.assertEqual(row[0]["slide"], 2)

    def test_notes_come_from_the_aside(self):
        d = mutate_re(FIXTURE, r'<aside class="notes">[^<]*세 장의 카드[^<]*</aside>', '<aside class="notes">짧게</aside>')
        self.assertEqual([(f["rule"], f["slide"]) for f in findings(d)], [("SHORT_NOTES", 2)])

    def test_stub_files_are_skipped(self):
        d = _copy(FIXTURE)
        _write(d / "01-intro.html", '<!DOCTYPE html><html><head><meta name="rp:stub" content="index.html?b=01-intro">'
                                    '<script>new SlideFramework({});</script></head><body></body></html>')
        self.assertEqual(findings(d), [])

    def test_inert_stub_marker_does_not_skip_a_deck(self):
        d = mutate(FIXTURE, '<meta name="generator" content="remarp">',
                   '<meta name="generator" content="remarp"><template><meta name="rp:stub"></template>')
        d = mutate(d, '<h2 data-rp-id="h2aa">', '<h2>')
        self.assertIn("ID_MISSING", fail_rules(d))

    def test_broken_fw_ref_uses_fw_root(self):
        d = mutate(FIXTURE, '<link rel="stylesheet" href="deck.css">',
                   '<link rel="stylesheet" href="deck.css"><link rel="stylesheet" href="_fw/4.0/nope.css">')
        rows = [f for f in findings(d) if f["rule"] == "BROKEN_REF"]
        self.assertEqual([f["message"] for f in rows], ["referenced path not found: _fw/4.0/nope.css"])
        empty_root = Path(tempfile.mkdtemp(prefix="fw-", dir=TMP))
        r = run_check(FIXTURE, "--json", "--fw-root", empty_root)
        self.assertEqual(r["exit"], 1)
        self.assertIn("BROKEN_REF", {f["rule"] for f in json.loads(r["stdout"])})

    def test_base_ref_is_pinned_and_a_missing_one_fails(self):
        global BASE_REF
        self.assertRegex(BASE_REF, r"^[0-9a-f]{40}$")
        kept = BASE_REF
        BASE_REF = "0" * 40
        try:
            with self.assertRaises(AssertionError) as cm:
                extract_base(TMP / "missing-base")
        finally:
            BASE_REF = kept
        self.assertIn("0" * 40, str(cm.exception))

    def test_old_format_unchanged(self):
        golden = json.loads(GOLDEN.read_text(encoding="utf-8"))
        base_rp = extract_base(TMP / "base")
        decks = (assemble_example(base_rp, TMP / "example-assembled"),
                 assemble_example(base_rp, TMP / "example-assembled-short-note", short_note=True))
        for deck in decks:
            with self.subTest(deck=deck.name):
                got = golden_entry(deck, base_rp / "assets")
                self.assertEqual(got, golden[deck.name])
        self.assertEqual([golden[d.name]["exit"] for d in decks], [0, 0])
        self.assertIn("SHORT_NOTES", {f["rule"] for f in golden["example-assembled-short-note"]["findings"]})


def write_golden(base_checker: Path) -> None:
    base_rp = extract_base(TMP / "base")
    out = {}
    for name, short in (("example-assembled", False), ("example-assembled-short-note", True)):
        deck = assemble_example(base_rp, TMP / name, short_note=short)
        out[name] = golden_entry(deck, base_rp / "assets", script=base_checker)
    GOLDEN.write_text(json.dumps(out, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({k: (v["exit"], [f["rule"] for f in v["findings"]]) for k, v in out.items()},
                     ensure_ascii=False))


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--write-golden":
        write_golden(Path(sys.argv[2]).resolve())
        sys.exit(0)
    result = unittest.main(exit=False, verbosity=2).result
    sys.exit(0 if result.wasSuccessful() else 1)
