import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class InfoPlistTest(unittest.TestCase):
    def test_declares_the_sign_in_callback_scheme(self):
        # The fake authenticator in AuthCheck cannot see the bundle, so pin it here.
        source = (ROOT / "app/Sources/Core/PlatformAuth.swift").read_text()
        schemes_used = set(re.findall(r'"([a-z][a-z0-9+.-]*)://auth/', source))
        self.assertEqual(schemes_used, {"remarp"})
        with (ROOT / "app/Info.plist").open("rb") as f:
            info = plistlib.load(f)
        declared = {s for t in info.get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])}
        self.assertLessEqual(schemes_used, declared)


if __name__ == "__main__":
    unittest.main()
