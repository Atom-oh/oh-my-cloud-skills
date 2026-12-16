"""scripts/install-personal.sh: the personal channel, signed by a pinned self-signed certificate.

The macOS tests create two throwaway self-signed code-signing certificates in a temporary
keychain, sign the stand-in apps with them, and delete the keychain before any installer runs.
So the installer's pinned-leaf requirement is checked with no keychain and no trust setting,
as on a user's Mac. The downgrade guard runs both installers with the ad hoc 0.3.0 (2) present.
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
PERSONAL = ROOT / "scripts" / "install-personal.sh"
OFFICIAL = ROOT / "scripts" / "install.sh"
ZIP = "remarp-macos-arm64.zip"
KEY = "B" * 43 + "="


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / f"scripts/{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


fixture = load("install_fixture")
identity = load("throwaway_identity")
run = identity.run
MAC = platform.system() == "Darwin" and platform.machine() == "arm64"


def function(text, name):
    match = re.search(rf"^{name}\(\) {{(?: [^\n]*}}\n|\n.*?^}}\n)", text, re.M | re.S)
    return match.group(0) if match else None


def code_lines(text):
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))


class ShippedPersonalPins(unittest.TestCase):
    """The file the platform serves keeps the production source, anchor and policy."""

    def setUp(self):
        self.text = PERSONAL.read_text()

    def test_production_values(self):
        self.assertTrue(self.text.startswith("#!/bin/sh\n"))
        for line in [
            'releases_api="https://api.github.com/repos/Atom-oh/oh-my-cloud-skills/releases?per_page=100"',
            'download_base="https://github.com/Atom-oh/oh-my-cloud-skills/releases/download"',
            'feed_url="https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-personal/appcast.xml"',
            'bundle_id="studio.reactive.presenter"',
            'min_version="0.3.1"',
            'shared_dir="/Applications"',
            'curl_protocols="=https"',
            'asset="remarp-macos-arm64.zip"',
        ]:
            self.assertIn("\n" + line + "\n", self.text)
        # An empty pin makes the script refuse before any download (verify_pins).
        self.assertRegex(self.text, r'\nsigner_sha1="([0-9A-F]{40})?"\n')
        self.assertRegex(self.text, r'\nsparkle_key="([A-Za-z0-9+/]{43}=)?"\n')
        official_key = re.search(r'\nsparkle_key="([^"]*)"\n', OFFICIAL.read_text()).group(1)
        personal_key = re.search(r'\nsparkle_key="([^"]*)"\n', self.text).group(1)
        if official_key and personal_key:
            self.assertNotEqual(official_key, personal_key, "the channels need separate update keys")
        trust = re.search(r"^# >>> trust.*?^# <<< trust$", self.text, re.M | re.S).group(0)
        self.assertIn('certificate leaf = H\\"$signer_sha1\\"', trust)
        self.assertIn('identifier \\"$bundle_id\\"', trust)
        self.assertTrue(self.text.rstrip().endswith('main "$@" </dev/null'))

    def test_never_weakens_system_security_or_quits_the_app(self):
        code = code_lines(self.text)
        for banned in [r"\bxattr\b", r"\bspctl\b", r"\bstapler\b", r"\bsudo\b", r"\bpkill\b", r"\bkillall\b",
                       r"\bkill (?!-0 )", r"quit app", r"--options", r"REMARP_[A-Z]+", r"\btccutil\b",
                       r"add-trusted-cert", r"Library/Preferences", r"\bdefaults\b"]:
            self.assertNotRegex(code, banned)

    def test_parses_as_posix_sh(self):
        for shell in ["/bin/sh", "/bin/dash", "/usr/bin/dash", "/bin/bash"]:
            if Path(shell).exists():
                with self.subTest(shell=shell):
                    result = subprocess.run([shell, "-n", PERSONAL], capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)

    def test_shares_the_safe_swap_with_the_official_installer(self):
        official = OFFICIAL.read_text()
        for name in ["version_ge", "plist_value", "fetch", "running_from", "cleanup", "take_lock", "recover"]:
            with self.subTest(function=name):
                self.assertIsNotNone(function(self.text, name))
                self.assertEqual(function(self.text, name), function(official, name))
        # The two renames, the check of the installed copy and the rollback in main().
        swap = re.compile(r'^  running_from "\$app_path" && fail.*?^  rm -rf "\$previous"[^\n]*\n', re.M | re.S)
        self.assertIsNotNone(swap.search(self.text))
        self.assertEqual(swap.search(self.text).group(0), swap.search(official).group(0))

    def test_does_not_present_the_unreleased_address_as_a_command(self):
        self.assertNotRegex(self.text, r"curl [^\n]*presentation\.atomai\.click[^\n]*\| *sh")


class RecordingHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.requests.append(self.path)
        super().do_GET()


def serve(directory):
    server = http.server.ThreadingHTTPServer(
        ("127.0.0.1", 0), lambda *a, **k: RecordingHandler(*a, directory=str(directory), **k))
    server.requests = []
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, f"http://127.0.0.1:{server.server_address[1]}"


def build_stub(folder):
    stub = Path(folder) / "remarp"
    subprocess.run(["xcrun", "clang", "-arch", "arm64", "-x", "c", "-", "-o", stub],
                   input=b"#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n", check=True)
    return stub


def write_app(parent, stub, sparkle, bundle, version, build, feed, key=KEY):
    app = parent / "remarp.app"
    if app.exists():
        shutil.rmtree(app)
    (app / "Contents/MacOS").mkdir(parents=True)
    shutil.copy(stub, app / "Contents/MacOS/remarp")
    if sparkle:
        (app / "Contents/Frameworks").mkdir()
        subprocess.run(["ditto", sparkle, app / "Contents/Frameworks/Sparkle.framework"], check=True)
    info = dict(CFBundleIdentifier=bundle, CFBundleExecutable="remarp", CFBundleName="remarp",
                CFBundlePackageType="APPL", CFBundleShortVersionString=version, CFBundleVersion=build,
                SUFeedURL=feed, SUPublicEDKey=key, LSMinimumSystemVersion="13.0")
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    return app


def tree_digest(path):
    digest = hashlib.sha256()
    for item in sorted(Path(path).rglob("*")):
        digest.update(str(item.relative_to(path)).encode())
        if item.is_file() and not item.is_symlink():
            digest.update(item.read_bytes())
    return digest.hexdigest()


@unittest.skipUnless(MAC, "the installers only support Apple Silicon macOS")
class DowngradeGuard(unittest.TestCase):
    """0.3.0 (2) installed and running, nothing newer published: both installers stop early."""

    @classmethod
    def setUpClass(cls):
        if subprocess.run(["xcrun", "--find", "clang"], capture_output=True).returncode != 0:
            raise unittest.SkipTest("needs the Command Line Tools to build a stand-in app")
        cls.tools = tempfile.TemporaryDirectory()
        cls.stub = build_stub(cls.tools.name)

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
        self.home.mkdir()
        self.shared = self.root / "Applications"
        self.shared.mkdir()
        self.bundle = "studio.reactive.presenter.test." + uuid.uuid4().hex
        self.server, self.base = serve(self.site)
        self.addCleanup(self.server.shutdown)

    def publish_only_0_2_0(self):
        folder = self.site / "download/remarp-v0.2.0"
        folder.mkdir(parents=True)
        app = write_app(folder, self.stub, None, self.bundle, "0.2.0", "1", f"{self.base}/appcast.xml")
        subprocess.run(["codesign", "--force", "--sign", "-", app], check=True, capture_output=True)
        subprocess.run(["ditto", "-c", "-k", "--keepParent", app, folder / ZIP], check=True)
        shutil.rmtree(app)
        digest = hashlib.sha256((folder / ZIP).read_bytes()).hexdigest()
        (folder / "SHA256SUMS").write_text(f"{digest}  {ZIP}\n")
        return [{"tag_name": "remarp-v0.2.0", "draft": False, "prerelease": False,
                 "assets": [{"name": ZIP, "digest": "sha256:" + digest}, {"name": "SHA256SUMS"}]}]

    def check(self, script, where, releases, message):
        installed = write_app(where, self.stub, None, self.bundle, "0.3.0", "2",
                              "https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-stable/appcast.xml")
        subprocess.run(["codesign", "--force", "--sign", "-", installed], check=True, capture_output=True)
        before = tree_digest(installed)
        (self.site / "releases.json").write_text(json.dumps(releases))
        self.server.requests.clear()
        with subprocess.Popen([installed / "Contents/MacOS/remarp"]) as running:
            try:
                result = subprocess.run(["/bin/sh"], input=script, env=dict(os.environ, HOME=str(self.home)),
                                        capture_output=True, text=True, timeout=120)
                self.assertIsNone(running.poll(), "the installer must not quit the running app")
            finally:
                running.kill()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(message, result.stderr)
        self.assertEqual(self.server.requests, ["/releases.json"], "nothing may be downloaded")
        self.assertEqual(tree_digest(installed), before)
        self.assertEqual(sorted(p.name for p in where.iterdir()), ["remarp.app"])
        shutil.rmtree(installed)

    def test_official_installer(self):
        script = fixture.render(self.base, self.bundle, KEY, legacy=self.shared / "remarp.app")
        for releases in [self.publish_only_0_2_0(), []]:
            for where in [self.shared, self.home / "Applications"]:
                where.mkdir(exist_ok=True)
                with self.subTest(releases=len(releases), where=where.name):
                    self.check(script, where, releases, "No installable remarp release yet")

    def test_stable_installer_leaves_a_personal_copy_alone(self):
        apps = self.home / "Applications"
        apps.mkdir()
        personal = write_app(apps, self.stub, None, self.bundle, "0.3.1", "3",
                             "https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-personal/appcast.xml")
        subprocess.run(["codesign", "--force", "--sign", "-", personal], check=True, capture_output=True)
        before = tree_digest(personal)
        (self.site / "releases.json").write_text(json.dumps([
            {"tag_name": "remarp-v0.4.0", "draft": False, "prerelease": False,
             "assets": [{"name": ZIP, "digest": "sha256:" + "0" * 64}, {"name": "SHA256SUMS"}]}]))
        script = fixture.render(self.base, self.bundle, KEY, legacy=self.shared / "remarp.app")
        result = subprocess.run(["/bin/sh"], input=script, env=dict(os.environ, HOME=str(self.home)),
                                capture_output=True, text=True, timeout=120)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("updates from another feed", result.stderr)
        self.assertEqual(self.server.requests, ["/releases.json"])
        self.assertEqual(tree_digest(personal), before)

    def test_personal_installer(self):
        script = fixture.render_personal(self.base, self.bundle, KEY, "A" * 40, shared=self.shared)
        for releases in [self.publish_only_0_2_0(), []]:
            for where in [self.shared, self.home / "Applications"]:
                where.mkdir(exist_ok=True)
                with self.subTest(releases=len(releases), where=where.name):
                    self.check(script, where, releases, "Nothing was downloaded or changed")


def sign(app, identity, keychain, *, inside_out=True):
    """inside_out: the release's own signer. Otherwise only the app, leaving Sparkle's upstream signature."""
    if inside_out:
        run("bash", ROOT / "scripts/sign-personal.sh", app, identity, keychain, text=True)
    else:
        run("codesign", "--force", "--timestamp=none", "--sign", identity, "--keychain", keychain, app, text=True)


@unittest.skipUnless(MAC, "the installers only support Apple Silicon macOS")
class PersonalInstall(unittest.TestCase):
    """Signed apps are made with a throwaway identity whose keychain is gone before any install."""

    @classmethod
    def setUpClass(cls):
        if subprocess.run(["xcrun", "--find", "clang"], capture_output=True).returncode != 0:
            raise unittest.SkipTest("needs the Command Line Tools to build a stand-in app")
        subprocess.run(["bash", "scripts/sparkle.sh"], cwd=ROOT, check=True)
        cls.sparkle = ROOT / "build/Sparkle-2.11.0/Sparkle.framework"
        cls.work = tempfile.TemporaryDirectory()
        work = Path(cls.work.name)
        cls.stub = build_stub(work)
        cls.site = work / "site"
        cls.site.mkdir()
        cls.server, cls.base = serve(cls.site)
        cls.bundle = "studio.reactive.presenter.test." + uuid.uuid4().hex
        cls.feed = f"{cls.base}/appcast.xml"
        with identity.keychain(work / "identities", "Remarp Personal Test", "Remarp Personal Other") as (keychain, pins):
            cls.signer, cls.other_signer = pins["Remarp Personal Test"], pins["Remarp Personal Other"]
            cls.templates = work / "templates"
            cls.templates.mkdir()
            for name, version, build, signer, inside_out in [
                ("pinned-0.3.1", "0.3.1", "3", cls.signer, True),
                ("outer-only-0.3.1", "0.3.1", "3", cls.signer, False),
                ("other-0.3.1", "0.3.1", "3", cls.other_signer, True),
                ("pinned-0.3.2", "0.3.2", "4", cls.signer, True),
                ("pinned-0.4.0", "0.4.0", "5", cls.signer, True),
            ]:
                folder = cls.templates / name
                folder.mkdir()
                app = write_app(folder, cls.stub, cls.sparkle, cls.bundle, version, build, cls.feed)
                sign(app, signer, keychain, inside_out=inside_out)
        adhoc = cls.templates / "adhoc-0.3.1"
        adhoc.mkdir()
        app = write_app(adhoc, cls.stub, cls.sparkle, cls.bundle, "0.3.1", "3", cls.feed)
        subprocess.run(["codesign", "--force", "--deep", "--sign", "-", app], check=True, capture_output=True)

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.work.cleanup()

    def setUp(self):
        for item in self.site.iterdir():
            shutil.rmtree(item) if item.is_dir() else item.unlink()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.apps = self.home / "Applications"
        self.app = self.apps / "remarp.app"
        self.shared = self.root / "Applications"
        self.shared.mkdir()

    def release(self, tag, template, *, draft=False, tamper=None):
        folder = self.site / "download" / tag
        folder.mkdir(parents=True)
        subprocess.run(["ditto", self.templates / template / "remarp.app", folder / "remarp.app"], check=True)
        if tamper:
            tamper(folder / "remarp.app")
        subprocess.run(["ditto", "-c", "-k", "--keepParent", folder / "remarp.app", folder / ZIP], check=True)
        shutil.rmtree(folder / "remarp.app")
        digest = hashlib.sha256((folder / ZIP).read_bytes()).hexdigest()
        (folder / "SHA256SUMS").write_text(f"{digest}  {ZIP}\n")
        return {"tag_name": tag, "draft": draft, "prerelease": False,
                "assets": [{"name": ZIP, "digest": "sha256:" + digest}, {"name": "SHA256SUMS"}]}

    def publish(self, *releases):
        (self.site / "releases.json").write_text(json.dumps(list(releases)))

    def run_install(self, signer=None):
        script = fixture.render_personal(self.base, self.bundle, KEY, signer or self.signer, shared=self.shared)
        return subprocess.run(["/bin/sh"], input=script, env=dict(os.environ, HOME=str(self.home)),
                              capture_output=True, text=True, timeout=180)

    def installed(self, app=None):
        plist = (app or self.app) / "Contents/Info.plist"
        if not plist.exists():
            return None
        info = plistlib.loads(plist.read_bytes())
        return info["CFBundleShortVersionString"], info["CFBundleVersion"]

    def ad_hoc_0_3_0(self, parent):
        parent.mkdir(exist_ok=True)
        app = write_app(parent, self.stub, self.sparkle, self.bundle, "0.3.0", "2",
                        "https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-stable/appcast.xml")
        subprocess.run(["codesign", "--force", "--deep", "--sign", "-", app], check=True, capture_output=True)
        return app

    def test_pinned_leaf_verifies_without_the_signing_keychain(self):
        requirement = f'identifier "{self.bundle}" and certificate leaf = H"{self.signer}"'
        for template in ["pinned-0.3.1", "outer-only-0.3.1"]:
            with self.subTest(template=template):
                result = subprocess.run(["codesign", "--verify", "--deep", "--strict", "-R=" + requirement,
                                         self.templates / template / "remarp.app"], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_upgrades_the_ad_hoc_0_3_0_and_reruns_as_a_no_op(self):
        self.ad_hoc_0_3_0(self.apps)
        self.publish(self.release("remarp-v0.9.0", "pinned-0.4.0"),
                     self.release("remarp-personal-v0.4.0", "pinned-0.4.0", draft=True),
                     self.release("remarp-personal-v0.3.1", "pinned-0.3.1"))
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.installed(), ("0.3.1", "3"))
        self.assertIn("Installed remarp 0.3.1", result.stdout)
        self.assertEqual(sorted(p.name for p in self.apps.iterdir()), ["remarp.app"])
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("is installed and up to date", result.stdout)

    def test_updates_a_writable_shared_copy_in_place(self):
        self.ad_hoc_0_3_0(self.shared)
        self.publish(self.release("remarp-personal-v0.3.1", "pinned-0.3.1"))
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.installed(self.shared / "remarp.app"), ("0.3.1", "3"))
        self.assertFalse(self.app.exists())

    def test_keeps_the_upstream_sparkle_signature_when_only_the_app_is_signed(self):
        self.publish(self.release("remarp-personal-v0.3.1", "outer-only-0.3.1"))
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.installed(), ("0.3.1", "3"))

    def test_refuses_releases_the_pin_does_not_sign(self):
        def append_byte(app):
            with (app / "Contents/MacOS/remarp").open("ab") as stream:
                stream.write(b"x")

        def swap_plist(app):
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            info["CFBundleName"] = "tampered"
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))

        cases = {
            "ad hoc": ("adhoc-0.3.1", None, "not signed with the pinned Remarp Personal certificate"),
            "another certificate": ("other-0.3.1", None, "not signed with the pinned Remarp Personal certificate"),
            "changed executable": ("pinned-0.3.1", append_byte, "not signed with the pinned Remarp Personal certificate"),
            "changed Info.plist": ("pinned-0.3.1", swap_plist, "not signed with the pinned Remarp Personal certificate"),
        }
        old = self.ad_hoc_0_3_0(self.apps)
        before = tree_digest(old)
        for name, (template, tamper, message) in cases.items():
            with self.subTest(case=name):
                shutil.rmtree(self.site / "download", ignore_errors=True)
                self.publish(self.release("remarp-personal-v0.3.1", template, tamper=tamper))
                result = self.run_install()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertEqual(tree_digest(old), before)
                self.assertEqual(sorted(p.name for p in self.apps.iterdir()), ["remarp.app"])

    def test_missing_pin_refuses_before_any_download(self):
        self.publish(self.release("remarp-personal-v0.3.1", "pinned-0.3.1"))
        self.server.requests.clear()
        script = fixture.render_personal(self.base, self.bundle, KEY, self.signer, shared=self.shared)
        script = script.replace(f'signer_sha1="{self.signer}"', 'signer_sha1=""')
        result = subprocess.run(["/bin/sh"], input=script, env=dict(os.environ, HOME=str(self.home)),
                                capture_output=True, text=True, timeout=180)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Missing Remarp Personal certificate pin", result.stderr)
        self.assertEqual(self.server.requests, [])
        self.assertIsNone(self.installed())

    def test_a_newer_installed_copy_is_never_downgraded(self):
        self.publish(self.release("remarp-personal-v0.3.1", "pinned-0.3.1"))
        self.apps.mkdir()
        subprocess.run(["ditto", self.templates / "pinned-0.3.2/remarp.app", self.app], check=True)
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("newer than the latest personal release 0.3.1", result.stdout)
        self.assertEqual(self.installed(), ("0.3.2", "4"))


if __name__ == "__main__":
    unittest.main()
