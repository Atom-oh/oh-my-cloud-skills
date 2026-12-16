"""scripts/release-personal.sh and sign-personal.sh: the personal release keeps its guarantees.

The release itself needs the operator's certificate and Sparkle key, so CI checks the script's
shape: --dry-run stops before any write, both GitHub releases stay non-latest, and nothing
notarizes, weakens signing or removes system attributes. The macOS tests run sign-personal.sh.
"""
from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
RELEASE = ROOT / "scripts/release-personal.sh"
SIGNER = ROOT / "scripts/sign-personal.sh"
WRITES = [r"gh release (create|upload|edit)", r"git tag -a", r"git push", r"scripts/build\.sh",
          r"sign-personal\.sh", r"appcast\.py --channel", r"ditto -c"]


def code(path):
    return "\n".join(line for line in path.read_text().splitlines() if not line.lstrip().startswith("#"))


class ReleasePersonalTest(unittest.TestCase):
    def test_parses(self):
        for script in [RELEASE, SIGNER]:
            result = subprocess.run(["bash", "-n", script], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_dry_run_stops_before_any_write(self):
        text = code(RELEASE)
        checks, writes = text.split('if [[ "$dry_run" == true ]]; then', 1)
        for write in WRITES:
            with self.subTest(write=write):
                self.assertIsNone(re.search(write, checks.split('step "Plan for', 1)[0]))
                self.assertRegex(writes, write)
        self.assertIn("exit 0", writes.split("fi", 1)[0])
        self.assertLess(text.index("Proceed with these writes?"), text.index("scripts/build.sh"))

    def test_releases_stay_non_latest_and_the_feed_goes_last(self):
        text = code(RELEASE)
        creates = re.findall(r"gh release create [^\n]*(?:\\\n[^\n]*)*", text)
        self.assertGreaterEqual(len(creates), 2)
        for create in creates:
            self.assertIn("--latest=false", create)
        self.assertIn("--draft=false --latest=false", text)
        self.assertLess(text.index('gh release edit "$tag" --repo "$repo" --draft=false'),
                        text.index("appcast.py --channel personal"))
        self.assertIn("sed -n '/^# >>> trust/,/^# <<< trust/p' scripts/install-personal.sh", text)

    def test_no_notarization_weakening_or_attribute_removal(self):
        for script in [RELEASE, SIGNER]:
            text = code(script)
            for banned in [r"\bxattr\b", r"\bspctl\b", r"\bstapler\b", r"notarytool", r"--options",
                           r"--sign[^\n]*--deep", r"--deep[^\n]*--sign", r"add-trusted-cert", r"-x\b.*generate_keys",
                           r"generate_keys[^\n]*-x", r"TTOBAK"]:
                with self.subTest(script=script.name, banned=banned):
                    self.assertNotRegex(text, banned)

    def test_signer_signs_nested_code_first(self):
        text = code(SIGNER)
        order = [text.index(part) for part in ["Installer.xpc", "Downloader.xpc", "Autoupdate", "Updater.app",
                                                '"${args[@]}" "$framework"', '"${args[@]}" "$app"']]
        self.assertEqual(order, sorted(order))


if __name__ == "__main__":
    unittest.main()
