"""Framework v4 build output: committed, current, and shipped in both packages (no browser)."""
from __future__ import annotations

import re
import subprocess
import sys
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[2]
RP = ROOT / "plugins/aws-content-plugin/skills/reactive-presentation"
BUILD = RP / "scripts/build_framework.py"
OUT = RP / "framework/4.0"

JS_ORDER = ["remarp-api.js", "animation-utils.js", "deck-overlay.js", "deck-detail.js", "deck-nav.js",
            "deck-pen.js", "slide-framework.js", "quiz-component.js", "presenter-view.js", "remarp-start.js"]


def run_py(*args):
    return subprocess.run([sys.executable, *map(str, args)], capture_output=True, text=True, cwd=ROOT)


def read(path: Path) -> str:
    with open(path, encoding="utf-8", newline="") as f:
        return f.read()


class BuildTests(unittest.TestCase):
    def test_build_is_current(self):
        r = run_py(BUILD, "--check")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_artifacts_in_both_packages(self):
        for host in ("claude", "codex"):
            base = ROOT / f"packages/{host}/aws-content-plugin/skills/reactive-presentation/framework/4.0"
            for f in ("remarp.js", "theme.css", "contract.json", "parts.html"):
                self.assertTrue((base / f).is_file(), base / f)

    def test_remarp_js_chunk_order(self):
        js = read(OUT / "remarp.js")
        marks = [js.find(f"/* --- {name} --- */") for name in JS_ORDER]
        self.assertNotIn(-1, marks, dict(zip(JS_ORDER, marks)))
        self.assertEqual(marks, sorted(marks))

    def test_theme_css_imports_first_then_tokens(self):
        css = read(OUT / "theme.css")
        imports = [m for m in re.finditer(r"^@import url\('([^']+)'\);$", css, re.M)]
        self.assertEqual(len(imports), 3, "only the remote font imports remain")
        self.assertTrue(all(m.group(1).startswith("https://") for m in imports))
        order = [css.find(f"/* --- {n} --- */") for n in
                 ("design-tokens.css", "theme.css", "deck-overlay.css", "deck-detail.css",
                  "deck-nav.css", "deck-pen.css", "v4.css")]
        self.assertNotIn(-1, order)
        self.assertEqual(order, sorted(order))
        self.assertLess(imports[-1].end(), order[0])
        self.assertIn(".rp-block { display: contents; }", css[order[-1]:])

    def test_plain_copies(self):
        for name in ("export-utils.js", "slide-renderer.js"):
            self.assertEqual((OUT / name).read_bytes(), (RP / "framework/src" / name).read_bytes(), name)
        for name in ("contract.json", "parts.html"):
            self.assertEqual((OUT / name).read_bytes(), (RP / "framework/src" / name).read_bytes(), name)


if __name__ == "__main__":
    unittest.main(verbosity=2)
