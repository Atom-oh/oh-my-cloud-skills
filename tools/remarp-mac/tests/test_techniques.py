"""app/techniques.py: animation technique contracts taken from the plugin's own references."""
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "app"
SCRIPT = APP / "techniques.py"
IDS = ["auto", "fragments", "canvas", "line-art", "sketch", "smil"]
MARKERS = {"fragments": ["{.click}"], "canvas": [":::canvas"], "line-art": ["flowscene.js"],
           "sketch": ["sk-wrap"], "smil": ["<animate"]}
MARKERS["auto"] = [m for marks in MARKERS.values() for m in marks]
LIMIT = 65536


def run(*args, script=SCRIPT):
    return subprocess.run([sys.executable, "-B", str(script), *args], capture_output=True, text=True, timeout=60)


def reply(proc):
    return json.loads(proc.stdout.strip().splitlines()[-1])


def contract(technique, script=SCRIPT):
    proc = run("contract", technique, script=script)
    if proc.returncode != 0:
        raise AssertionError(proc.stdout + proc.stderr[-800:])
    return reply(proc)["contract"]


class Contracts(unittest.TestCase):
    def test_every_contract_has_its_markers_and_fits(self):
        for technique in IDS:
            text = contract(technique)
            self.assertTrue(text.strip(), technique)
            for marker in MARKERS[technique] + ["↓"]:
                self.assertIn(marker, text, f"{technique}: {marker}")
            self.assertLessEqual(len(text.encode("utf-8")), LIMIT, technique)

    def test_fragments_section_runs_past_fenced_headings(self):
        text = contract("fragments")
        self.assertIn("Fragment Best Practices", text)
        self.assertNotIn("## Canvas DSL", text)

    def test_canvas_section_stops_at_speaker_notes(self):
        text = contract("canvas")
        self.assertIn("Step-Based Reveal", text)
        self.assertNotIn("## Speaker Notes", text)

    def test_unknown_id_fails(self):
        proc = run("contract", "nope")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("error", reply(proc))


class Check(unittest.TestCase):
    def test_check_passes_on_checkout(self):
        proc = run("check")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr[-800:])
        result = reply(proc)
        self.assertTrue(result["ok"])
        self.assertEqual(sorted(result["sizes"]), sorted(IDS))

    def bundled(self, tmp):
        """A copy of the script in <tmp>/app with its catalog bundled into <tmp>/vendor."""
        (tmp / "app").mkdir()
        script = tmp / "app" / "techniques.py"
        shutil.copy(SCRIPT, script)
        proc = run("bundle", str(tmp / "vendor"))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr[-800:])
        return script, reply(proc)["files"]

    def test_check_fails_on_a_missing_heading(self):
        with tempfile.TemporaryDirectory() as name:
            tmp = Path(name)
            script, _ = self.bundled(tmp)
            guide = tmp / "vendor/remarp/references/remarp-format-guide.md"
            guide.write_text(guide.read_text(encoding="utf-8").replace(
                "## Element Animations (Fragments)", "## Element Reveals"), encoding="utf-8")
            proc = run("check", script=script)
            self.assertEqual(proc.returncode, 1)
            self.assertIn("fragments", reply(proc)["error"])

    def test_bundle_then_contract_from_vendor(self):
        with tempfile.TemporaryDirectory() as name:
            tmp = Path(name)
            script, files = self.bundled(tmp)
            self.assertIn("remarp/references/remarp-format-guide.md", files)
            self.assertIn("sketch-diagram/templates/sketch-opener.html", files)
            self.assertEqual(contract("line-art", script=script), contract("line-art"))


if __name__ == "__main__":
    unittest.main()
