"""measure_deck.py on a v1 deck directory: discovery and a clean measured run (browser)."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import unittest

from remarp_v4_fixture import FIXTURE, RP, V4Fixture

MEASURE = RP / "scripts/measure_deck.py"


def run_py(script, *args):
    return subprocess.run([sys.executable, str(script), *args], capture_output=True, text=True,
                          encoding="utf-8", env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})


class MeasureV1Tests(V4Fixture):
    def test_measure_runs_on_a_v1_directory(self):
        r = run_py(MEASURE, str(FIXTURE), "--json", "--viewports", "1280x720", "--themes", "light")
        self.assertNotEqual(r.returncode, 2, r.stderr)
        self.assertEqual([f for f in json.loads(r.stdout) if f["severity"] == "FAIL"], [])

    def test_stub_is_not_measured(self):
        d = self.deck_copy()
        (d / "01-intro.html").write_text(
            '<!DOCTYPE html><html><head><meta name="rp:stub" content="index.html?b=01-intro">'
            '<script>new SlideFramework({});</script></head><body></body></html>', encoding="utf-8")
        r = run_py(MEASURE, str(d), "--json", "--viewports", "1280x720", "--themes", "light", "--slides", "1")
        self.assertNotEqual(r.returncode, 2, r.stderr)
        self.assertEqual({f["file"] for f in json.loads(r.stdout)} - {"index.html"}, set())


if __name__ == "__main__":
    result = unittest.main(exit=False, verbosity=2).result
    if result.skipped and result.testsRun <= len(result.skipped):
        print("SKIPPED-ALL")
    sys.exit(0 if result.wasSuccessful() else 1)
