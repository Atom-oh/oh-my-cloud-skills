"""Production eligibility is checked before the release Mac accesses its signing key."""
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

spec = importlib.util.spec_from_file_location("appcast", Path(__file__).parents[1] / "scripts/appcast.py")
appcast = importlib.util.module_from_spec(spec)
spec.loader.exec_module(appcast)


class AppcastTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        self.archive = self.directory / appcast.ASSET
        self.info = plistlib.loads((Path(__file__).parents[1] / "app/Info.plist").read_bytes())
        self.tag = "remarp-v" + self.info["CFBundleShortVersionString"]

    def test_rejects_wrong_product_version_and_feed_before_key_access(self):
        for changes in [
            {},  # unkeyed developer bundle
            {"CFBundleIdentifier": "studio.other"},
            {"CFBundleVersion": "1"},
            {"CFBundleShortVersionString": "0.3.0-beta"},
            {"SUFeedURL": "https://example.com/appcast.xml"},
        ]:
            with self.subTest(changes=changes), patch.object(appcast.subprocess, "check_output") as command:
                with zipfile.ZipFile(self.archive, "w") as z:
                    z.writestr("remarp.app/Contents/Info.plist", plistlib.dumps(self.info | changes))
                with self.assertRaises(ValueError):
                    appcast.sign(self.directory, self.tag)
                command.assert_not_called()

    def test_requires_both_versions_to_increase(self):
        for channel in appcast.CHANNELS:
            seen = []

            def command(args, **kwargs):
                seen.append(args)
                if args[:2] == ["gh", "release"]:
                    (Path(args[-1]) / "appcast.xml").write_text(
                        "<sparkle:version>3</sparkle:version>"
                        "<sparkle:shortVersionString>0.4.0</sparkle:shortVersionString>")
                return subprocess.CompletedProcess(args, 0, "", "")

            with self.subTest(channel=channel), patch.object(appcast.subprocess, "run", side_effect=command):
                appcast.check_increase("0.10.0", "4", channel)
                feed = appcast.CHANNELS[channel]["feed"]
                self.assertIn(f"repos/{appcast.REPO}/releases/tags/{feed}", seen[0])
                self.assertIn(feed, seen[1])
                self.assertIn(appcast.CHANNELS[channel]["account"], seen[2])
                for version, build in [("0.4.0", "4"), ("0.3.1", "5"), ("0.5.0", "3")]:
                    with self.subTest(version=version, build=build), self.assertRaises(ValueError):
                        appcast.check_increase(version, build, channel)

    def test_first_feed_item_must_update_the_ad_hoc_0_3_0(self):
        missing = subprocess.CompletedProcess([], 1, "", "gh: Not Found (HTTP 404)")
        for channel in appcast.CHANNELS:
            with self.subTest(channel=channel), patch.object(appcast.subprocess, "run", return_value=missing):
                appcast.check_increase("0.3.1", "3", channel)
                for version, build in [("0.3.0", "2"), ("0.3.0", "3"), ("0.3.1", "2"), ("0.2.0", "1")]:
                    with self.subTest(version=version, build=build), self.assertRaises(ValueError):
                        appcast.check_increase(version, build, channel)
        failed = subprocess.CompletedProcess([], 1, "", "error connecting to api.github.com")
        with patch.object(appcast.subprocess, "run", return_value=failed), self.assertRaises(ValueError):
            appcast.check_increase("0.3.1", "3", "personal")

    def test_rejects_the_other_channels_tag_and_feed(self):
        personal = self.info | {"SUFeedURL": f"{appcast.ROOT}/remarp-personal/appcast.xml", "SUPublicEDKey": "k"}
        stable = self.info | {"SUPublicEDKey": "k"}
        version = self.info["CFBundleShortVersionString"]
        for info, tag, channel in [(stable, "remarp-personal-v" + version, "personal"),
                                   (personal, "remarp-v" + version, "stable"),
                                   (stable, "remarp-v" + version, "personal"),
                                   (personal, "remarp-personal-v" + version, "stable")]:
            with self.subTest(tag=tag, channel=channel), patch.object(appcast.subprocess, "check_output") as command:
                with zipfile.ZipFile(self.archive, "w") as z:
                    z.writestr("remarp.app/Contents/Info.plist", plistlib.dumps(info))
                with self.assertRaises(ValueError):
                    appcast.sign(self.directory, tag, channel=channel)
                command.assert_not_called()

    def test_only_accepts_matching_published_stable_zip(self):
        self.archive.write_bytes(b"release")
        digest = "sha256:" + hashlib.sha256(b"release").hexdigest()
        release = {"draft": False, "prerelease": False, "tag_name": self.tag,
                   "assets": [{"name": appcast.ASSET, "digest": digest}]}
        with patch.object(appcast.subprocess, "check_output") as command:
            command.return_value = json.dumps(release)
            appcast.check_published(self.tag, self.archive)
            for changes in [{"draft": True}, {"prerelease": True}, {"tag_name": "v9.0.0"},
                            {"assets": [{"name": appcast.ASSET, "digest": "wrong"}]}]:
                command.return_value = json.dumps(release | changes)
                with self.subTest(changes=changes), self.assertRaises(ValueError):
                    appcast.check_published(self.tag, self.archive)
