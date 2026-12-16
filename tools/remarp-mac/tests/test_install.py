"""scripts/install.sh: piped into sh, it installs only a verified stable Remarp release.

The tests run a loopback copy rendered by scripts/install_fixture.py: same script, test pins,
and an ad hoc trust block in place of the Developer ID and notarization checks CI cannot meet.
"""
import hashlib
import http.server
import importlib.util
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import tempfile
import threading
import unittest
import uuid

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "install.sh"
ZIP = "remarp-macos-arm64.zip"
KEY = "A" * 43 + "="
spec = importlib.util.spec_from_file_location("install_fixture", ROOT / "scripts/install_fixture.py")
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)


class ShippedPins(unittest.TestCase):
    """The file served from raw main keeps the production source and policy."""

    def test_production_values(self):
        text = SCRIPT.read_text()
        self.assertTrue(text.startswith("#!/bin/sh\n"))
        for line in [
            'releases_api="https://api.github.com/repos/Atom-oh/oh-my-cloud-skills/releases?per_page=100"',
            'download_base="https://github.com/Atom-oh/oh-my-cloud-skills/releases/download"',
            'feed_url="https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-stable/appcast.xml"',
            'bundle_id="studio.reactive.presenter"',
            'min_version="0.3.0"',
            'legacy_app="/Applications/remarp.app"',
            'curl_protocols="=https"',
        ]:
            self.assertIn("\n" + line + "\n", text)
        self.assertRegex(text, r'\nteam_id="([A-Z0-9]{10})?"\n')
        self.assertRegex(text, r'\nsparkle_key="([A-Za-z0-9+/]{43}=)?"\n')
        info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
        self.assertIn(f'feed_url="{info["SUFeedURL"]}"', text)
        trust = re.search(r"^# >>> trust.*?^# <<< trust$", text, re.M | re.S).group(0)
        for need in ["anchor apple generic", "certificate leaf[subject.OU]", "spctl --assess",
                     "source=Notarized Developer ID"]:
            self.assertIn(need, trust)
        self.assertTrue(text.rstrip().endswith('main "$@" </dev/null'))
        for relaxed in ["REMARP_VERSION", "REMARP_DEST", "REMARP_API", "xattr", "quarantine"]:
            self.assertNotIn(relaxed, text)


def append_byte(app):
    with (app / "Contents/MacOS/remarp").open("ab") as stream:
        stream.write(b"x")


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        status = getattr(self.server, "api_status", 200)
        if self.path == "/releases.json" and status != 200:
            self.send_error(status)
            return
        super().do_GET()


@unittest.skipUnless(platform.system() == "Darwin" and platform.machine() == "arm64",
                     "install.sh only supports Apple Silicon macOS")
class Install(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if subprocess.run(["xcrun", "--find", "clang"], capture_output=True).returncode != 0:
            raise unittest.SkipTest("needs the Command Line Tools to build a stand-in app")
        subprocess.run(["bash", "scripts/sparkle.sh"], cwd=ROOT, check=True)
        cls.sparkle = ROOT / "build/Sparkle-2.11.0/Sparkle.framework"
        # An arm64 stand-in for the app executable that can run (system binaries are arm64e).
        cls.tools = tempfile.TemporaryDirectory()
        cls.stub = Path(cls.tools.name) / "remarp"
        subprocess.run(["xcrun", "clang", "-arch", "arm64", "-x", "c", "-", "-o", cls.stub],
                       input=b"#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n", check=True)

    @classmethod
    def tearDownClass(cls):
        cls.tools.cleanup()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.site = self.root / "site"
        self.site.mkdir()
        self.home = self.root / "home"
        self.apps = self.home / "Applications"
        self.app = self.apps / "remarp.app"
        self.home.mkdir()
        self.bundle = "studio.reactive.presenter.test." + uuid.uuid4().hex
        self.server = http.server.ThreadingHTTPServer(
            ("127.0.0.1", 0), lambda *a, **k: QuietHandler(*a, directory=str(self.site), **k))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.shutdown)
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"
        self.legacy = self.root / "legacy" / "remarp.app"

    def make_app(self, parent, version, build="2", **changes):
        app = parent / "remarp.app"
        if app.exists():
            shutil.rmtree(app)
        (app / "Contents/MacOS").mkdir(parents=True)
        shutil.copy(self.stub, app / "Contents/MacOS/remarp")
        (app / "Contents/Frameworks").mkdir()
        subprocess.run(["ditto", self.sparkle, app / "Contents/Frameworks/Sparkle.framework"], check=True)
        info = dict(CFBundleIdentifier=self.bundle, CFBundleExecutable="remarp", CFBundleName="remarp",
                    CFBundlePackageType="APPL", CFBundleShortVersionString=version, CFBundleVersion=build,
                    SUFeedURL=f"{self.base}/appcast.xml", SUPublicEDKey=KEY, LSMinimumSystemVersion="13.0")
        info.update(changes)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(["codesign", "--force", "--deep", "--sign", "-", app], check=True,
                       capture_output=True)
        return app

    def release(self, tag, version=None, *, draft=False, prerelease=False, sums=True, digest=None,
                listed=None, tamper=None, **changes):
        folder = self.site / "download" / tag
        folder.mkdir(parents=True)
        app = self.make_app(folder, version or tag.removeprefix("remarp-v"), **changes)
        if tamper:
            tamper(app)
        subprocess.run(["ditto", "-c", "-k", "--keepParent", app, folder / ZIP], check=True)
        shutil.rmtree(app)
        data = (folder / ZIP).read_bytes()
        real = hashlib.sha256(data).hexdigest()
        assets = [{"name": ZIP, "digest": "sha256:" + (digest or real),
                   # The installer builds its own URL; a planted one must be ignored.
                   "browser_download_url": "https://example.com/evil.zip"}]
        if sums:
            (folder / "SHA256SUMS").write_text(f"{listed or real}  {ZIP}\nabc  remarp-vscode-0.3.1.vsix\n")
            assets.append({"name": "SHA256SUMS"})
        return {"tag_name": tag, "draft": draft, "prerelease": prerelease, "assets": assets}

    def publish(self, *releases):
        (self.site / "releases.json").write_text(json.dumps(list(releases)))

    def run_install(self, shell="/bin/sh", **render):
        script = fixture.render(self.base, self.bundle, KEY, legacy=self.legacy, **render)
        env = dict(os.environ, HOME=str(self.home))
        return subprocess.run([shell], input=script, env=env, capture_output=True, text=True, timeout=180)

    def installed(self):
        plist = self.app / "Contents/Info.plist"
        return plistlib.loads(plist.read_bytes())["CFBundleShortVersionString"] if plist.exists() else None

    def leftovers(self):
        return sorted(p.name for p in self.apps.iterdir() if p.name != "remarp.app") if self.apps.exists() else []

    def test_piped_into_each_shell_picks_the_highest_stable_release(self):
        releases = [self.release("remarp-v0.2.0", build="1"),
                    self.release("remarp-v0.9.0", build="3"),
                    self.release("remarp-v0.10.0", build="4"),
                    self.release("remarp-v0.11.0", build="5", draft=True),
                    self.release("remarp-v0.12.0", build="6", prerelease=True),
                    self.release("remarp-v1.0.0-beta", "1.0.0"),
                    self.release("v1.17.0", "9.9.9"),
                    self.release("remarp-stable", "9.9.8")]
        self.publish(*releases)
        for shell in ["/bin/sh", "/bin/dash", "/bin/bash"]:
            if not Path(shell).exists():
                continue
            with self.subTest(shell=shell):
                if self.app.exists():
                    shutil.rmtree(self.app)
                result = self.run_install(shell)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.installed(), "0.10.0")
                self.assertIn("Installed remarp 0.10.0", result.stdout)
                self.assertEqual(self.leftovers(), [])

    def test_ad_hoc_0_2_0_is_never_installed(self):
        self.publish(self.release("remarp-v0.2.0", build="1"), self.release("remarp-v0.3.0", draft=True))
        result = self.run_install()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No installable remarp release", result.stderr)
        self.assertIsNone(self.installed())

    def test_downloads_that_do_not_match_keep_the_installed_app(self):
        old = self.make_app(self.apps, "0.3.0")
        marker = old / "Contents/Resources/kept"
        marker.parent.mkdir()
        marker.write_text("old")
        subprocess.run(["codesign", "--force", "--deep", "--sign", "-", old], check=True, capture_output=True)
        cases = {
            "GitHub's digest": dict(digest="0" * 64),
            "SHA256SUMS": dict(listed="0" * 64),
            "no SHA256SUMS": dict(sums=False),
            "unexpected bundle identifier": dict(CFBundleIdentifier="studio.reactive.other"),
            "is not version 0.4.0": dict(version="0.4.1"),
            "update feed": dict(SUFeedURL="https://example.com/appcast.xml"),
            "unexpected update key": dict(SUPublicEDKey="B" * 43 + "="),
            "needs macOS 99.0": dict(LSMinimumSystemVersion="99.0"),
            "Invalid ad hoc test signature": dict(tamper=append_byte),
        }
        for expected, options in cases.items():
            with self.subTest(expected):
                shutil.rmtree(self.site / "download", ignore_errors=True)
                self.publish(self.release("remarp-v0.4.0", build="3", **options))
                result = self.run_install()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected.replace("no ", ""), result.stderr)
                self.assertEqual(self.installed(), "0.3.0")
                self.assertEqual(marker.read_text(), "old")
                self.assertEqual(self.leftovers(), [])

    def test_production_trust_refuses_an_ad_hoc_app(self):
        self.publish(self.release("remarp-v0.3.0"))
        result = self.run_install(adhoc=False, team="")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Missing Remarp Developer ID team pin", result.stderr)
        result = self.run_install(adhoc=False, team="ABCDE12345")
        self.assertNotEqual(result.returncode, 0)
        # A valid requirement that the ad hoc signature fails, not a requirement syntax error.
        self.assertIn("failed to satisfy", result.stderr)
        self.assertIn("pinned Developer ID team ABCDE12345", result.stderr)
        self.assertIsNone(self.installed())

    def test_same_or_newer_installed_copy_is_left_alone(self):
        self.publish(self.release("remarp-v0.3.0"))
        self.make_app(self.apps, "0.3.0")
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("up to date", result.stdout)
        self.make_app(self.apps, "0.4.0", build="3")
        before = self.app.stat().st_ino
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("newer than the latest stable release 0.3.0", result.stdout)
        self.assertEqual(self.installed(), "0.4.0")
        self.assertEqual(self.app.stat().st_ino, before)

    def test_updates_an_older_copy_and_keeps_settings(self):
        self.make_app(self.apps, "0.2.0", build="1")
        prefs = self.home / "Library/Preferences" / f"{self.bundle}.plist"
        library = self.home / "Library/Application Support/remarp/deck"
        prefs.parent.mkdir(parents=True)
        prefs.write_bytes(plistlib.dumps({"SUAutomaticallyUpdate": True}))
        library.mkdir(parents=True)
        (library / "remarp.md").write_text("# deck")
        self.legacy.mkdir(parents=True)
        self.publish(self.release("remarp-v0.3.0"))
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.installed(), "0.3.0")
        self.assertEqual(plistlib.loads(prefs.read_bytes()), {"SUAutomaticallyUpdate": True})
        self.assertEqual((library / "remarp.md").read_text(), "# deck")
        self.assertIn(f"An older copy remains at {self.legacy}", result.stdout)
        self.assertTrue(self.legacy.exists())

    def test_other_app_at_the_destination_is_refused(self):
        self.make_app(self.apps, "1.0.0", CFBundleIdentifier="com.example.other")
        self.publish(self.release("remarp-v0.3.0"))
        result = self.run_install()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("is not remarp", result.stderr)
        self.assertEqual(self.installed(), "1.0.0")

    def test_running_app_is_not_replaced(self):
        self.make_app(self.apps, "0.2.0", build="1")
        self.publish(self.release("remarp-v0.3.0"))
        with subprocess.Popen([self.app / "Contents/MacOS/remarp"]) as running:
            try:
                result = self.run_install()
            finally:
                running.kill()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Quit it and run the installer again", result.stderr)
        self.assertEqual(self.installed(), "0.2.0")
        self.assertEqual(self.leftovers(), [])

    def test_rerun_recovers_an_interrupted_swap(self):
        self.publish(self.release("remarp-v0.3.0"))
        # Stopped between its renames: the old app is aside and nothing is in place.
        aside = self.apps / ".remarp-previous.app"
        self.make_app(self.apps, "0.4.0", build="3").rename(aside)
        (self.apps / ".remarp-staging.ABCDEFGH").mkdir()
        (self.apps / ".remarp-install.lock").mkdir()
        (self.apps / ".remarp-install.lock/pid").write_text("999999")
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Restored the remarp", result.stdout)
        self.assertEqual(self.installed(), "0.4.0")
        self.assertEqual(self.leftovers(), [])
        # Stopped after both renames: the new copy is whole, so the aside copy goes.
        spare = self.root / "spare"
        spare.mkdir()
        self.make_app(spare, "0.2.0", build="1").rename(aside)
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.installed(), "0.4.0")
        self.assertEqual(self.leftovers(), [])

    def test_interrupt_puts_the_previous_app_back(self):
        self.make_app(self.apps, "0.2.0", build="1")
        self.publish(self.release("remarp-v0.3.0"))
        # Stop the run while the old copy is aside, before the new one is moved in.
        rendered = fixture.render(self.base, self.bundle, KEY, legacy=self.legacy)
        self.assertIn('  if [ -e "$app_path" ] || ! mv', rendered)
        script = rendered.replace(
            '  if [ -e "$app_path" ] || ! mv', '  kill -TERM $$\n  if [ -e "$app_path" ] || ! mv', 1)
        result = subprocess.run(["/bin/sh"], input=script, env=dict(os.environ, HOME=str(self.home)),
                                capture_output=True, text=True, timeout=180)
        self.assertEqual(result.returncode, 130, result.stderr)
        self.assertIn("previous remarp was put back", result.stderr)
        self.assertEqual(self.installed(), "0.2.0")
        self.assertEqual(self.leftovers(), [])

    def test_a_starting_run_keeps_its_lock(self):
        self.publish(self.release("remarp-v0.3.0"))
        (self.apps / ".remarp-install.lock").mkdir(parents=True)
        result = self.run_install()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("another remarp install is starting", result.stderr)
        self.assertTrue((self.apps / ".remarp-install.lock").is_dir())
        self.assertIsNone(self.installed())

    def test_rate_limit_is_reported(self):
        self.server.api_status = 403
        result = self.run_install()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rate limit", result.stderr)


if __name__ == "__main__":
    unittest.main()
