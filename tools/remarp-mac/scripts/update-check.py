"""Build and run two isolated Remarp bundles against a loopback Sparkle feed on Apple Silicon."""
import fcntl
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid

from appcast import ASSET, PRODUCT, SIGN, sign


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def exercise(work, manual, bundle):
    key = work / "key"
    key_code = """
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
print(key.publicKey.rawRepresentation.base64EncodedString())
"""
    public = subprocess.check_output(["swift", "-", key], input=key_code, text=True).strip()
    template = work / "template.app"
    # Only the build uses shared outputs. Running sessions keep independent app copies.
    with Path("build/update-test.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        run("scripts/build.sh", "--update-test", env=dict(os.environ, REMARP_PUBLIC_KEY=public))
        Path("build/update-test.app").rename(template)
    fixture = template / "Contents/Resources/UpdateFixture"
    fixture.mkdir()
    shutil.copyfile("tests/fixtures/steps.remarp.md", fixture / "steps.remarp.md")
    site = work / "site"
    site.mkdir()
    handler = partial(SimpleHTTPRequestHandler, directory=str(site))
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}"
    app = work / "remarp.app"
    plist = app / "Contents/Info.plist"
    marker = work / "result"

    def prepare(build):
        library = work / "TestLibrary"
        if library.exists():
            shutil.rmtree(library)
        if app.exists():
            shutil.rmtree(app)
        run("ditto", template, app)
        info = plistlib.loads(plist.read_bytes())
        info["CFBundleIdentifier"] = bundle
        info["SUFeedURL"] = url + "/appcast.xml"
        info.pop("CFBundleURLTypes")
        if not manual:
            info["UpdateTestMarker"] = str(marker)
        info.update(CFBundleVersion="2", CFBundleShortVersionString="0.3.0")
        if build == 1:
            info.update(CFBundleVersion="1", CFBundleShortVersionString="0.2.0")
        plist.write_bytes(plistlib.dumps(info))
        run("codesign", "--force", "--sign", "-", app)

    prepare(2)
    archive = site / ASSET
    run("ditto", "-c", "-k", "--keepParent", app, archive)
    sign(site, "remarp-v0.3.0", test_url=url, test_key=key)
    feed = site / "appcast.xml"
    original = feed.read_bytes()
    invalid = {}
    for label, old, new in [
        ("wrong product", bundle.encode(), b"studio.reactive.other"),
        ("prerelease", b"0.3.0", b"0.3.0-beta"),
        ("older version", b"0.3.0", b"0.1.0"),
        ("other asset", ASSET.encode(), b"other.zip"),
    ]:
        feed.write_bytes(original.replace(old, new))
        run(SIGN, "--ed-key-file", key, feed)
        run(SIGN, "--ed-key-file", key, "--verify", feed)
        invalid[label] = feed.read_bytes()
    key.unlink()
    feed.write_bytes(original)
    if manual:
        prepare(1)
        run("open", "-n", app)
        input(f"Testing {app} against {url}. Quit the updated app and press Return to clean up.")
        return

    expected = {
        **dict.fromkeys(invalid, "aborted:"),
        "missing feed": "Code=2001",
        "bad feed": "Code=3002",
        "bad archive": "Code=4005",
        "upgrade": "restarted",
    }
    for case, message in expected.items():
        print(case, flush=True)
        prepare(1)
        marker.unlink(missing_ok=True)
        if case in invalid:
            feed.write_bytes(invalid[case])
        elif case == "missing feed":
            feed.unlink()
        elif case == "bad feed":
            feed.write_bytes(original.replace(b"Remarp for", b"Remarp For"))
        else:
            feed.write_bytes(original)
        if case == "bad archive":
            with archive.open("ab") as stream:
                stream.write(b"x")
        if case == "upgrade":
            os.truncate(archive, archive.stat().st_size - 1)
        env = os.environ.copy()
        env.pop("REMARP_LIBRARY", None)
        if case == "bad feed":
            env["REMARP_LIBRARY"] = str(work / "forbidden")
        with subprocess.Popen([app / "Contents/MacOS/remarp"], env=env) as process:
            try:
                for _ in range(120):
                    if marker.exists():
                        break
                    time.sleep(0.5)
                result = marker.read_text() if marker.exists() else "timeout"
                print(result, flush=True)
                success = case == "upgrade"
                assert message in result
                assert not (work / "forbidden").exists()
                assert (work / "TestLibrary/launch-1").exists()
                assert (work / "TestLibrary/launch-2").exists() == success
                process.wait(timeout=10)
                assert plistlib.loads(plist.read_bytes())["CFBundleVersion"] == ("2" if success else "1")
                run("codesign", "--verify", "--deep", "--strict", app)
            finally:
                if process.poll() is None:
                    process.kill()
    server.shutdown()


def main():
    Path("build").mkdir(exist_ok=True)
    # Both versions share an identity. Fresh runs never reuse even an interrupted run's domain.
    bundle = PRODUCT + ".test." + uuid.uuid4().hex
    print(f"Update test bundle: {bundle}", flush=True)
    with tempfile.TemporaryDirectory(dir=Path("build").resolve()) as tmp:
        exercise(Path(tmp), "--manual" in sys.argv, bundle)
    subprocess.run(["defaults", "delete", bundle], stderr=subprocess.DEVNULL)
    cache = Path.home() / "Library/Caches" / bundle
    if cache.is_dir() and not cache.is_symlink():
        shutil.rmtree(cache)


if __name__ == "__main__":
    main()
