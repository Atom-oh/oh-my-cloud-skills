"""The two update channels name the same feed and tag pairs everywhere they are pinned.

UpdateChannel.swift decides which download address the app accepts. CI's loopback update test
cannot reach that table (it overrides the address), so this test ties it to the feed writer
(scripts/appcast.py), the build switch and both installers.
"""
import importlib.util
from pathlib import Path
import plistlib
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("appcast", ROOT / "scripts/appcast.py")
appcast = importlib.util.module_from_spec(spec)
spec.loader.exec_module(appcast)


def pin(path, name):
    return re.search(rf'^{name}="([^"]*)"$', (ROOT / path).read_text(), re.M).group(1)


class UpdateChannelTest(unittest.TestCase):
    def test_swift_table_matches_the_feed_writer(self):
        source = (ROOT / "app/Sources/App/UpdateChannel.swift").read_text()
        releases = re.search(r'static let releases = "([^"]+)"', source).group(1)
        self.assertEqual(releases, appcast.ROOT + "/")
        self.assertIn(f'static let archive = "{appcast.ASSET}"', source)
        table = dict(re.findall(r'releases \+ "([^"]+)": "([^"]+)"', source))
        expected = {f'{settings["feed"]}/appcast.xml': settings["prefix"] for settings in appcast.CHANNELS.values()}
        self.assertEqual(table, expected)

    def test_build_and_installers_use_the_channel_feeds(self):
        stable = f'{appcast.ROOT}/{appcast.CHANNELS["stable"]["feed"]}/appcast.xml'
        personal = f'{appcast.ROOT}/{appcast.CHANNELS["personal"]["feed"]}/appcast.xml'
        info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
        self.assertEqual(info["SUFeedURL"], stable)
        self.assertEqual(pin("scripts/install.sh", "feed_url"), stable)
        self.assertEqual(pin("scripts/install-personal.sh", "feed_url"), personal)
        self.assertIn(f"personal_feed={personal} ", (ROOT / "scripts/build.sh").read_text())
        self.assertIn("remarp-personal-v", (ROOT / "scripts/install-personal.sh").read_text())

    def test_update_check_tampers_with_text_the_feed_contains(self):
        # The macOS update check rejects a feed by editing this text; unmatched, the feed stays
        # validly signed. That check runs only on macOS, so compare the two files here.
        check = (ROOT / "scripts/update-check.py").read_text()
        target = re.search(r'tampered = original\.replace\(b"([^"]+)"', check).group(1)
        self.assertIn(target, (ROOT / "scripts/appcast.py").read_text())

    def test_version_updates_the_ad_hoc_0_3_0(self):
        info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
        self.assertTrue(appcast.newer(info["CFBundleShortVersionString"], info["CFBundleVersion"], appcast.BASELINE))
        floor = tuple(map(int, pin("scripts/install-personal.sh", "min_version").split(".")))
        self.assertGreater(floor, appcast.BASELINE[0])


if __name__ == "__main__":
    unittest.main()
