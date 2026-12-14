"""scripts/install.sh: installs the newest published remarp release from GitHub, checked by SHA-256."""
import hashlib
import http.server
import json
import os
import platform
import subprocess
import tempfile
import threading
import unittest
import zipfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "install.sh"
ZIP = "remarp-macos-arm64.zip"


def app_zip(path: Path, version: str) -> bytes:
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("remarp.app/Contents/Info.plist",
                   f"<plist><dict><key>CFBundleShortVersionString</key><string>{version}</string></dict></plist>")
        z.writestr("remarp.app/Contents/MacOS/remarp", "#!/bin/sh\n")
    return path.read_bytes()


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


@unittest.skipUnless(platform.system() == "Darwin" and platform.machine() == "arm64",
                     "install.sh only supports Apple Silicon macOS")
class Install(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.site = self.root / "site"
        self.site.mkdir()
        self.dest = self.root / "Applications"
        self.dest.mkdir()
        handler = lambda *a, **k: QuietHandler(*a, directory=str(self.site), **k)
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.shutdown)
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"

    def release(self, tag, version, draft=False, prerelease=False, sums=True, tamper=False):
        folder = self.site / tag
        folder.mkdir()
        data = app_zip(folder / ZIP, version)
        assets = [{"name": ZIP, "browser_download_url": f"{self.base}/{tag}/{ZIP}"}]
        if sums:
            digest = hashlib.sha256(b"x" if tamper else data).hexdigest()
            (folder / "SHA256SUMS").write_text(f"{digest}  {ZIP}\nabc  remarp-vscode-0.3.1.vsix\n")
            assets.append({"name": "SHA256SUMS", "browser_download_url": f"{self.base}/{tag}/SHA256SUMS"})
        return {"tag_name": tag, "draft": draft, "prerelease": prerelease, "assets": assets}

    def publish(self, *releases):
        (self.site / "releases.json").write_text(json.dumps(list(releases)))

    def run_install(self, **env):
        full = dict(os.environ, REMARP_API=f"{self.base}/releases.json", REMARP_DEST=str(self.dest), **env)
        return subprocess.run(["bash", str(SCRIPT)], env=full, capture_output=True, text=True, timeout=60)

    def installed_version(self):
        plist = self.dest / "remarp.app" / "Contents" / "Info.plist"
        return plist.read_text().split("<string>")[1].split("<")[0] if plist.exists() else None

    def test_installs_newest_published_release(self):
        self.publish(self.release("remarp-v0.3.0", "0.3.0", draft=True),
                     self.release("remarp-v0.2.1", "0.2.1", prerelease=True),
                     self.release("remarp-v9.9.9-beta", "9.9.9"),
                     self.release("v1.17.0", "9.9.9"),
                     self.release("remarp-v0.2.0", "0.2.0"))
        r = self.run_install()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.installed_version(), "0.2.0")
        self.assertIn("remarp 0.2.0", r.stdout)

    def test_replaces_an_existing_app(self):
        (self.dest / "remarp.app" / "Contents").mkdir(parents=True)
        (self.dest / "remarp.app" / "Contents" / "old").write_text("old")
        self.publish(self.release("remarp-v0.2.0", "0.2.0"))
        r = self.run_install()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.installed_version(), "0.2.0")
        self.assertFalse((self.dest / "remarp.app" / "Contents" / "old").exists())

    def test_checksum_mismatch_keeps_the_existing_app(self):
        (self.dest / "remarp.app" / "Contents").mkdir(parents=True)
        (self.dest / "remarp.app" / "Contents" / "old").write_text("old")
        self.publish(self.release("remarp-v0.2.0", "0.2.0", tamper=True))
        r = self.run_install()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("SHA-256", r.stderr)
        self.assertTrue((self.dest / "remarp.app" / "Contents" / "old").exists())

    def test_unsigned_modern_app_is_refused(self):
        self.publish(self.release("remarp-v0.3.0", "0.3.0"))
        result = self.run_install()
        self.assertNotEqual(result.returncode, 0)
        expected = ("Missing Remarp Developer ID team pin" if 'team_id=""' in SCRIPT.read_text()
                    else "Invalid Remarp signature")
        self.assertIn(expected, result.stderr)
        self.assertIsNone(self.installed_version())

    def test_release_without_checksums_is_refused(self):
        self.publish(self.release("remarp-v0.2.0", "0.2.0", sums=False))
        r = self.run_install()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("SHA256SUMS", r.stderr)
        self.assertIsNone(self.installed_version())

    def test_no_published_release(self):
        self.publish(self.release("v1.17.0", "9.9.9"), self.release("remarp-v0.3.0", "0.3.0", draft=True))
        r = self.run_install()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("No published remarp release", r.stderr)

    def test_a_chosen_version(self):
        self.publish(self.release("remarp-v0.3.0", "0.3.0"), self.release("remarp-v0.2.0", "0.2.0"))
        r = self.run_install(REMARP_VERSION="0.2.0")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.installed_version(), "0.2.0")


if __name__ == "__main__":
    unittest.main()
