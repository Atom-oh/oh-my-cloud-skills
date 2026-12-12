from __future__ import annotations

import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RP = ROOT / "plugins/aws-content-plugin/skills/reactive-presentation"
sys.path.insert(0, str(RP / "scripts"))
import rp_html  # noqa: E402
import rp_serve  # noqa: E402
from rp_ids import AmbiguousDuplicate, fill_ids  # noqa: E402

FIXTURE = ROOT / "tests/fixtures/remarp-v1/basic"
FIXTURE_TEXT = open(FIXTURE / "index.html", encoding="utf-8", newline="").read()
C = rp_html.load_contract(rp_serve.DEFAULT_FW_ROOT, "4.0")
CLI = RP / "scripts/remarp_deck.py"
ID_ATTR = re.compile(r' data-rp-id="[^"]*"')

DOC = ('<!DOCTYPE html>\n<html lang="ko" data-rp-format="1" data-rp-fw="4.0"><head></head><body>\n'
       '<div class="slide-deck"><div class="rp-block" data-rp-block="01-a" data-rp-title="t" data-rp-minutes="1">\n'
       '<section class="slide" data-rp-id="s0aa"><div class="slide-body">{}</div></section>\n'
       '</div></div></body></html>\n')


def rd(p):
    with open(p, encoding="utf-8", newline="") as f:
        return f.read()


def wr(p, s):
    with open(p, "w", encoding="utf-8", newline="") as f:
        f.write(s)


def wrap(inner):
    return DOC.format(inner)


def strip_ids(text):
    return ID_ATTR.sub("", text)


def run_cli(*args):
    return subprocess.run([sys.executable, str(CLI), *map(str, args)], capture_output=True)


def copy_deck(tmp):
    d = Path(tmp) / "deck"
    shutil.copytree(FIXTURE, d)
    return d


def first_card_id():
    m = re.search(r'class="card" data-rp-part="card" data-rp-id="([a-z0-9]+)"', FIXTURE_TEXT)
    return m.group(1)


FIRST_CARD_ID = first_card_id()
CARD_RE = re.compile(r'<div class="card" data-rp-part="card" data-rp-id="[a-z0-9]+">.*?</div>')


def duplicate_first_card_with_same_id(text):
    m = CARD_RE.search(text)
    copy = m.group(0).replace("모든 편집 단위에 붙습니다", "복사한 카드입니다")
    return text[:m.end()] + copy + text[m.end():]


def first_card(text):
    return CARD_RE.search(text).group(0)


class IdsTests(unittest.TestCase):
    def test_inserts_before_the_closing_bracket_only(self):
        for tag, want in [("<p class='a b'>", "<p class='a b' data-rp-id=\"{}\">"),
                          ("<p class=a>", "<p class=a data-rp-id=\"{}\">"),
                          ('<p title="x>y">', '<p title="x>y" data-rp-id="{}">'),
                          ("<P>", '<P data-rp-id="{}">'),
                          ("<p\r\n  class=\"a\">", '<p\r\n  class="a" data-rp-id="{}">')]:
            src = wrap(tag + "한국어 😀</p>")
            out, ch = fill_ids(src, C)
            new = ch[0].split()[-1]
            self.assertEqual(len(ch), 1, tag)
            self.assertEqual(out, src.replace(tag, want.format(new), 1), tag)

    def test_only_attribute_insertions(self):
        src = FIXTURE_TEXT.replace(' data-rp-id="h2aa"', '', 1)
        out, ch = fill_ids(src, C)
        self.assertEqual(len(ch), 1)
        self.assertEqual(strip_ids(out), strip_ids(src))

    def test_clean_deck_is_unchanged(self):
        self.assertEqual(fill_ids(FIXTURE_TEXT, C), (FIXTURE_TEXT, []))

    def test_result_has_valid_unique_ids(self):
        src = wrap("<p>a</p><p>b</p><h3>c</h3>")
        out, ch = fill_ids(src, C)
        ids = [e.id for e in rp_html.scan(out) if e.id]
        self.assertEqual(len(ids), len(set(ids)))
        self.assertTrue(all(re.fullmatch(C["idPattern"], i) for i in ids))
        self.assertEqual(len(ch), 3)

    def test_template_and_excluded_containers_untouched(self):
        src = wrap('<template><p data-rp-id="@">x</p></template><aside class="notes"><p>n</p></aside>')
        self.assertEqual(fill_ids(src, C), (src, []))

    def test_invalid_id_is_renumbered(self):
        src = wrap('<p data-rp-id="1234">x</p>')
        out, ch = fill_ids(src, C)
        new = ch[0].split()[-1]
        self.assertEqual(ch, [f"renumbered 1234 -> {new}"])
        self.assertEqual(out, src.replace("1234", new))

    def test_line_endings_survive_the_cli(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = copy_deck(tmp)
            p = d / "index.html"
            text = rd(p).replace(' data-rp-id="h2aa"', '', 1)
            p.write_bytes(text.replace("\n", "\r\n").encode("utf-8"))
            self.assertEqual(run_cli("ids", d).returncode, 0)
            out = p.read_bytes()
            self.assertIn(b"\r\n", out)
            self.assertNotIn(b"\n", out.replace(b"\r\n", b""))
            self.assertEqual(run_cli("ids", d, "--check").returncode, 0)

    def test_duplicate_keeps_occurrence_matching_base(self):
        copied = duplicate_first_card_with_same_id(FIXTURE_TEXT)
        out, ch = fill_ids(copied, C, base=FIXTURE_TEXT)
        self.assertIn(f'data-rp-id="{FIRST_CARD_ID}"', first_card(out))
        self.assertTrue(ch[0].startswith(f"renumbered {FIRST_CARD_ID} -> "))
        ids = [e.id for e in rp_html.scan(out) if e.id]
        self.assertEqual(len(ids), len(set(ids)))

    def test_duplicate_keeps_the_later_occurrence_when_it_matches_base(self):
        copied = duplicate_first_card_with_same_id(FIXTURE_TEXT)
        edited = CARD_RE.findall(copied)[1]
        original = CARD_RE.findall(copied)[0]
        reordered = copied.replace(original + edited, edited + original, 1)
        out, ch = fill_ids(reordered, C, base=FIXTURE_TEXT)
        self.assertEqual(len(ch), 3)  # the copied card and its h3 and p
        self.assertIn(f'data-rp-id="{FIRST_CARD_ID}"', CARD_RE.findall(out)[1])
        self.assertNotIn(f'data-rp-id="{FIRST_CARD_ID}"', CARD_RE.findall(out)[0])

    def test_duplicate_without_base_is_ambiguous(self):
        with self.assertRaises(AmbiguousDuplicate) as cm:
            fill_ids(duplicate_first_card_with_same_id(FIXTURE_TEXT), C)
        self.assertEqual(cm.exception.id, FIRST_CARD_ID)
        self.assertEqual(len(cm.exception.candidates), 2)

    def test_identical_copies_with_base_are_ambiguous(self):
        m = CARD_RE.search(FIXTURE_TEXT)
        twin = FIXTURE_TEXT[:m.end()] + m.group(0) + FIXTURE_TEXT[m.end():]
        with self.assertRaises(AmbiguousDuplicate):
            fill_ids(twin, C, base=FIXTURE_TEXT)

    def test_displayed_id_text_is_not_blanked(self):
        orig = '<p data-rp-id="p0aa">예: data-rp-id="x1yy"</p>'
        copy = '<p data-rp-id="p0aa">예: data-rp-id="z9qq"</p>'
        base = wrap(orig)
        out, ch = fill_ids(wrap(orig + copy), C, base=base)
        self.assertIn(orig, out)
        self.assertNotIn(copy, out)
        self.assertEqual(len(ch), 1)

    def test_cli_input_errors_exit_2(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = copy_deck(tmp)
            r = run_cli("ids", d, "--base", Path(tmp) / "missing.html")
            self.assertEqual(r.returncode, 2, r.stderr)
            self.assertIn(b"missing.html", r.stderr)
            self.assertNotIn(b"Traceback", r.stderr)
            bad = Path(tmp) / "bad.html"
            bad.write_bytes(b"\xff\xfe<html>")
            r = run_cli("ids", d, "--base", bad)
            self.assertEqual((r.returncode, b"Traceback" in r.stderr), (2, False), r.stderr)
            (d / "index.html").write_bytes(b"\xff" + (d / "index.html").read_bytes())
            r = run_cli("ids", d)
            self.assertEqual((r.returncode, b"Traceback" in r.stderr), (2, False), r.stderr)

    def test_cli_rejects_a_bad_framework_version(self):
        for ver in ("../4.0", "4.0/..", "4", "v4.0", "4.0\n"):
            with self.subTest(ver=ver), tempfile.TemporaryDirectory() as tmp:
                d = copy_deck(tmp)
                wr(d / "index.html", rd(d / "index.html").replace('data-rp-fw="4.0"', f'data-rp-fw="{ver}"', 1))
                r = run_cli("ids", d)
                self.assertEqual(r.returncode, 2, r.stderr)
                self.assertIn(b"data-rp-fw", r.stderr)

    def test_cli_writes_atomically_and_keeps_mode(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = copy_deck(tmp)
            p = d / "index.html"
            wr(p, rd(p).replace(' data-rp-id="h2aa"', '', 1))
            os.chmod(p, 0o640)
            before = os.stat(p).st_ino
            self.assertEqual(run_cli("ids", d).returncode, 0)
            st = os.stat(p)
            self.assertNotEqual(st.st_ino, before)                    # replaced, not rewritten in place
            self.assertEqual(stat.S_IMODE(st.st_mode), 0o640)
            self.assertEqual(sorted(x.name for x in d.iterdir()), sorted(x.name for x in FIXTURE.iterdir()))

    def test_cli_ambiguous_hints(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = copy_deck(tmp)
            m = CARD_RE.search(FIXTURE_TEXT)
            wr(d / "index.html", FIXTURE_TEXT[:m.end()] + m.group(0) + FIXTURE_TEXT[m.end():])
            plain = run_cli("ids", d)
            self.assertEqual(plain.returncode, 3)
            out = (plain.stdout + plain.stderr).decode()
            self.assertIn("--base", out)
            self.assertIn("delete", out)
            based = run_cli("ids", d, "--base", FIXTURE / "index.html")
            self.assertEqual(based.returncode, 3)
            out = (based.stdout + based.stderr).decode()
            self.assertIn("supplied --base was inconclusive", out)
            self.assertIn("delete", out)

    def test_cli_check(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = copy_deck(tmp)
            p = d / "index.html"
            before = rd(p).replace(' data-rp-id="h2aa"', '', 1)
            wr(p, before)
            self.assertEqual(run_cli("ids", d, "--check").returncode, 1)
            self.assertEqual(rd(p), before)
        self.assertEqual(run_cli("ids", FIXTURE, "--check").returncode, 0)

    def test_cli_ambiguous_exits_3_and_base_resolves(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = copy_deck(tmp)
            p = d / "index.html"
            wr(p, duplicate_first_card_with_same_id(FIXTURE_TEXT))
            r = run_cli("ids", d)
            self.assertEqual(r.returncode, 3)
            self.assertIn(FIRST_CARD_ID, r.stdout.decode() + r.stderr.decode())
            self.assertEqual(run_cli("ids", d, "--base", FIXTURE / "index.html").returncode, 0)
            self.assertEqual(run_cli("ids", d, "--check").returncode, 0)


if __name__ == "__main__":
    unittest.main()
