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

    def test_shows_slidory_and_keeps_the_identity_updates_rely_on(self):
        with (ROOT / "app/Info.plist").open("rb") as f:
            info = plistlib.load(f)
        # macOS applies a localized name only while these match the file name, remarp.app.
        for key in ("CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"):
            self.assertEqual(info[key], "remarp", key)
        self.assertEqual(info["CFBundleIdentifier"], "studio.reactive.presenter")
        self.assertIs(info["LSHasLocalizedDisplayName"], True)
        build = (ROOT / "scripts/build.sh").read_text()
        for language in ("en", "ko"):
            text = (ROOT / f"app/Resources/{language}.lproj/InfoPlist.strings").read_text(encoding="utf-8")
            for key in ("CFBundleName", "CFBundleDisplayName"):
                self.assertIn(f'"{key}" = "Slidory";', text)
            self.assertIn(f"app/Resources/{language}.lproj", build)

    def test_live_translation_can_ask_for_sound(self):
        # Without these texts macOS ends the app, or gives silence, instead of asking.
        with (ROOT / "app/Info.plist").open("rb") as f:
            info = plistlib.load(f)
        for key in ("NSMicrophoneUsageDescription", "NSAudioCaptureUsageDescription"):
            self.assertTrue(info.get(key), key)
        with (ROOT / "app/remarp.entitlements").open("rb") as f:
            self.assertIs(plistlib.load(f)["com.apple.security.device.audio-input"], True)
        self.assertIn('sign "$app" --entitlements app/remarp.entitlements',
                      (ROOT / "scripts/finalize-release.sh").read_text())


if __name__ == "__main__":
    unittest.main()
