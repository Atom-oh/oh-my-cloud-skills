"""measure_deck.py on a v1 deck directory: discovery and a clean measured run (browser)."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import unittest

from remarp_v4_fixture import FIXTURE, RP, V4Fixture, deck_variant

MEASURE = RP / "scripts/measure_deck.py"


def run_py(script, *args):
    return subprocess.run([sys.executable, str(script), *args], capture_output=True, text=True,
                          encoding="utf-8", env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})


class MeasureV1Tests(V4Fixture):
    def test_measure_runs_on_a_v1_directory(self):
        r = run_py(MEASURE, str(FIXTURE), "--json", "--viewports", "1280x720", "--themes", "light")
        self.assertNotEqual(r.returncode, 2, r.stderr)
        self.assertEqual([f for f in json.loads(r.stdout) if f["severity"] == "FAIL"], [])

    def test_fixture_is_the_clean_reference(self):
        r = run_py(MEASURE, str(FIXTURE), "--json", "--viewports", "1920x1080", "--themes", "light")
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = json.loads(r.stdout)
        # Remote font imports may fail offline (external FAILED_REQUEST/CONSOLE WARNs); F22 names these.
        self.assertEqual([(f["rule"], f["slide"]) for f in rows
                          if f["severity"] == "FAIL" or f["rule"] in ("STEP_MARKS", "UNDERFILL")], [])

    def test_stub_is_not_measured(self):
        d = self.deck_copy()
        (d / "01-intro.html").write_text(
            '<!DOCTYPE html><html><head><meta name="rp:stub" content="index.html?b=01-intro">'
            '<script>new SlideFramework({});</script></head><body></body></html>', encoding="utf-8")
        r = run_py(MEASURE, str(d), "--json", "--viewports", "1280x720", "--themes", "light", "--slides", "1")
        self.assertNotEqual(r.returncode, 2, r.stderr)
        self.assertEqual({f["file"] for f in json.loads(r.stdout)} - {"index.html"}, set())

    def _overflow_rows(self, d):
        r = run_py(MEASURE, str(d), "--json", "--viewports", "1280x720", "--themes", "light", "--slides", "4")
        self.assertNotEqual(r.returncode, 2, r.stderr)
        rows = json.loads(r.stdout)
        return [(f["rule"], f["slide"], f.get("step")) for f in rows if f["rule"] in ("OVERFLOW", "FIT_OVERFLOW")]

    def test_overflow_on_the_second_scripted_step_is_found(self):
        flood = ("for (let k = 0; k < 60; k++) { const q = document.createElement('p'); "
                 "q.textContent = '넘치는 문장 ' + k; slide.querySelector('.slide-body').appendChild(q); }")
        d = deck_variant(lambda t: t.replace(
            "      slide.dataset.step = String(n + 1);",
            f"      slide.dataset.step = String(n + 1);\n      if (n === 1) {{ {flood} }}", 1))
        rows = self._overflow_rows(d)
        self.assertTrue(any(rule == "OVERFLOW" and step == 2 for rule, _s, step in rows), rows)
        self.assertFalse(any(step in (None, 1) for _r, _s, step in rows), rows)
        self.assertEqual(self._overflow_rows(FIXTURE), [])

    def test_content_built_in_enter_is_measured(self):
        flood = ("for (let k = 0; k < 60; k++) { const q = document.createElement('p'); "
                 "q.textContent = '들어갈 때 만든 문장 ' + k; slide.querySelector('.slide-body').appendChild(q); }")
        d = deck_variant(lambda t: t.replace(
            "    slide.dataset.step = slide.dataset.step || '0';",
            f"    slide.dataset.step = slide.dataset.step || '0';\n    if (!slide.dataset.built) {{ slide.dataset.built = '1'; {flood} }}", 1))
        self.assertTrue(any(step is None for _r, _s, step in self._overflow_rows(d)))


if __name__ == "__main__":
    result = unittest.main(exit=False, verbosity=2).result
    if result.skipped and result.testsRun <= len(result.skipped):
        print("SKIPPED-ALL")
    sys.exit(0 if result.wasSuccessful() else 1)
