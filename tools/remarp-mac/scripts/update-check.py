"""Build and run two isolated Remarp bundles against a loopback Sparkle feed on Apple Silicon."""
import fcntl
from functools import partial
import hashlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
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

from appcast import ASSET, PRODUCT, SIGN, TEST_EXECUTABLE, TEST_NAME, sign
from install_fixture import render, render_personal
import throwaway_identity


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def session_id():
    return PRODUCT + ".test." + uuid.uuid4().hex


def cleanup(bundle):
    subprocess.run(["defaults", "delete", bundle], stderr=subprocess.DEVNULL)
    cache = Path.home() / "Library/Caches" / bundle
    if cache.is_dir() and not cache.is_symlink():
        shutil.rmtree(cache)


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
    binaries = template / "Contents/MacOS"
    (binaries / "remarp").rename(binaries / TEST_EXECUTABLE)
    fixture = template / "Contents/Resources/UpdateFixture"
    fixture.mkdir()
    shutil.copyfile("tests/fixtures/steps.remarp.md", fixture / "steps.remarp.md")
    site = work / "site"
    site.mkdir()
    handler = partial(SimpleHTTPRequestHandler, directory=str(site))
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}"
    app = work / f"{TEST_NAME}.app"
    plist = app / "Contents/Info.plist"
    marker = work / "result"

    def prepare(build, menu_session=None):
        library = work / "TestLibrary"
        if library.exists():
            shutil.rmtree(library)
        if app.exists():
            shutil.rmtree(app)
        run("ditto", template, app)
        info = plistlib.loads(plist.read_bytes())
        info.update(CFBundleIdentifier=menu_session or bundle, CFBundleName=TEST_NAME,
                    CFBundleDisplayName=TEST_NAME, CFBundleExecutable=TEST_EXECUTABLE)
        info["SUFeedURL"] = url + "/appcast.xml"
        info.pop("CFBundleURLTypes")
        if menu_session:
            info["UpdateTestMenu"] = True
        elif not manual:
            info["UpdateTestMarker"] = str(marker)
        info.update(CFBundleVersion="2", CFBundleShortVersionString="0.3.0")
        if build == 1:
            info.update(CFBundleVersion="1", CFBundleShortVersionString="0.2.0")
        plist.write_bytes(plistlib.dumps(info))
        run("codesign", "--force", "--sign", "-", app)

    prepare(2)
    archive = site / ASSET
    original_archive = work / ASSET
    run("ditto", "-c", "-k", "--keepParent", app, original_archive)
    shutil.copyfile(original_archive, archive)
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
    feed.write_bytes(original)
    if manual:
        key.unlink()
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
            tampered = original.replace(b"Slidory for", b"Slidory For")
            # An unmatched replacement would leave a validly signed feed and install the update.
            assert tampered != original, "the feed title to tamper with is missing"
            feed.write_bytes(tampered)
        else:
            feed.write_bytes(original)
        if case == "bad archive":
            with archive.open("ab") as stream:
                stream.write(b"x")
        if case == "upgrade":
            shutil.copyfile(original_archive, archive)
        env = os.environ.copy()
        env.pop("REMARP_LIBRARY", None)
        if case == "bad feed":
            env["REMARP_LIBRARY"] = str(work / "forbidden")
        with subprocess.Popen([app / "Contents/MacOS" / TEST_EXECUTABLE], env=env) as process:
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
    # Simulate an interrupted previous run: its enabled preference and cache are still present.
    old_cache = Path.home() / "Library/Caches" / bundle
    old_cache.mkdir(parents=True, exist_ok=True)
    sentinel = old_cache / "control"
    sentinel.touch()
    fresh = session_id()
    prepare(1, menu_session=fresh)
    output = subprocess.check_output([app / "Contents/MacOS" / TEST_EXECUTABLE], text=True, timeout=60)
    print(output, flush=True)
    assert "PASS UpdateMenuCheck" in output
    cleanup(fresh)
    assert sentinel.exists()
    assert subprocess.check_output(["defaults", "read", bundle, "SUAutomaticallyUpdate"], text=True).strip() == "1"
    print("PASS independent settings and caches", flush=True)
    install_then_update(work, template, url, site, key, bundle, marker)
    personal = session_id()
    try:
        personal_install_then_update(work, template, url, site, key, personal, marker)
    finally:
        cleanup(personal)
    key.unlink()
    server.shutdown()


def install_then_update(work, template, url, site, key, bundle, marker):
    """scripts/install.sh from loopback GitHub-shaped releases, then Sparkle 0.3.0 (2) -> 0.4.0 (3)."""
    print("installer", flush=True)
    home = work / "installer-home"
    home.mkdir()
    installed = home / "Applications/remarp.app"
    stage = work / "installer-stage"
    public = plistlib.loads((template / "Contents/Info.plist").read_bytes())["SUPublicEDKey"]

    def package(version, build, folder):
        if stage.exists():
            shutil.rmtree(stage)
        app = stage / "remarp.app"
        run("ditto", template, app)
        plist = app / "Contents/Info.plist"
        info = plistlib.loads(plist.read_bytes())
        info.update(CFBundleIdentifier=bundle, CFBundleName=TEST_NAME, CFBundleDisplayName=TEST_NAME,
                    CFBundleExecutable=TEST_EXECUTABLE, SUFeedURL=url + "/appcast.xml",
                    UpdateTestMarker=str(marker), UpdateTestFinalBuild="3",
                    CFBundleShortVersionString=version, CFBundleVersion=build)
        info.pop("CFBundleURLTypes")
        plist.write_bytes(plistlib.dumps(info))
        run("codesign", "--force", "--sign", "-", app)
        folder.mkdir(parents=True, exist_ok=True)
        run("ditto", "-c", "-k", "--keepParent", app, folder / ASSET)
        return hashlib.sha256((folder / ASSET).read_bytes()).hexdigest()

    def release(tag, version, build, **flags):
        digest = package(version, build, site / "download" / tag)
        (site / "download" / tag / "SHA256SUMS").write_text(f"{digest}  {ASSET}\n")
        return {"tag_name": tag, "draft": False, "prerelease": False, **flags,
                "assets": [{"name": ASSET, "digest": "sha256:" + digest}, {"name": "SHA256SUMS"}]}

    def install(expected):
        script = render(url, bundle, public, legacy=work / "no-legacy.app")
        result = subprocess.run(["/bin/sh"], input=script, env=dict(os.environ, HOME=str(home)),
                                capture_output=True, text=True, timeout=300)
        print(result.stdout + result.stderr, flush=True)
        assert result.returncode == 0 and expected in result.stdout

    def build_number():
        return plistlib.loads((installed / "Contents/Info.plist").read_bytes())["CFBundleVersion"]

    # 0.2.0 is published but below the floor; drafts, prereleases and other products are ignored.
    releases = [release("remarp-v0.2.0", "0.2.0", "1"),
                release("remarp-v0.5.0", "0.5.0", "5", draft=True),
                release("remarp-v0.6.0", "0.6.0", "6", prerelease=True),
                release("v1.17.0", "9.9.9", "9"),
                release("remarp-v0.3.0", "0.3.0", "2")]
    (site / "releases.json").write_text(json.dumps(releases))
    run("defaults", "write", bundle, "InstallerSentinel", "-string", "kept")
    install("Installed remarp 0.3.0")
    assert build_number() == "2"
    inode = installed.stat().st_ino
    install("up to date")
    assert installed.stat().st_ino == inode
    package("0.4.0", "3", site)
    sign(site, "remarp-v0.4.0", test_url=url, test_key=key, test_app="remarp")
    marker.unlink(missing_ok=True)
    env = os.environ.copy()
    env.pop("REMARP_LIBRARY", None)
    with subprocess.Popen([installed / "Contents/MacOS" / TEST_EXECUTABLE], env=env) as process:
        try:
            for _ in range(120):
                if marker.exists():
                    break
                time.sleep(0.5)
            result = marker.read_text() if marker.exists() else "timeout"
            print(result, flush=True)
            assert result == "restarted"
            process.wait(timeout=10)
        finally:
            if process.poll() is None:
                process.kill()
    assert build_number() == "3"
    run("codesign", "--verify", "--deep", "--strict", installed)
    # The Sparkle-updated copy is newer than the newest release: the installer leaves it.
    install("newer than the latest stable release 0.3.0")
    assert build_number() == "3"
    assert subprocess.check_output(["defaults", "read", bundle, "InstallerSentinel"], text=True).strip() == "kept"
    assert (installed.parent / "TestLibrary/launch-2").exists()
    assert (installed.parent / "TestLibrary/launch-3").exists()
    print("PASS installer then Sparkle update", flush=True)


def personal_install_then_update(work, template, url, site, key, bundle, marker):
    """install-personal.sh over the ad hoc 0.3.0 (2), then Sparkle 0.3.1 (3) -> 0.3.2 (4).

    Both builds are signed by a throwaway "Remarp Personal" certificate whose keychain is deleted
    before anything runs, so the pinned leaf is checked with no keychain and no trust setting.
    """
    print("personal installer", flush=True)
    # Runs after the stable phase, so the loopback site's files are replaced, not shared.
    work = work / "personal"
    work.mkdir()
    feed_url = url + "/appcast.xml"
    home = work / "home"
    installed = home / "Applications/remarp.app"
    public = plistlib.loads((template / "Contents/Info.plist").read_bytes())["SUPublicEDKey"]
    marker.unlink(missing_ok=True)

    def prepare(app, version, build):
        run("ditto", template, app)
        plist = app / "Contents/Info.plist"
        info = plistlib.loads(plist.read_bytes())
        info.update(CFBundleIdentifier=bundle, CFBundleName=TEST_NAME, CFBundleDisplayName=TEST_NAME,
                    CFBundleExecutable=TEST_EXECUTABLE, SUFeedURL=feed_url,
                    UpdateTestMarker=str(marker), UpdateTestFinalBuild="4",
                    CFBundleShortVersionString=version, CFBundleVersion=build)
        info.pop("CFBundleURLTypes")
        plist.write_bytes(plistlib.dumps(info))
        return app

    # What is installed today: an ad hoc 0.3.0 (2) on the stable feed.
    old = prepare(installed, "0.3.0", "2")
    info = plistlib.loads((old / "Contents/Info.plist").read_bytes())
    info["SUFeedURL"] = "https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-stable/appcast.xml"
    (old / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    run("codesign", "--force", "--deep", "--sign", "-", old)
    signed = work / "signed"
    with throwaway_identity.keychain(work / "identity", "Remarp Personal Test") as (keychain, pins):
        signer = pins["Remarp Personal Test"]
        for version, build in [("0.3.1", "3"), ("0.3.2", "4")]:
            app = prepare(signed / version / "remarp.app", version, build)
            run("bash", "scripts/sign-personal.sh", app, signer, keychain)
    tag = "remarp-personal-v0.3.1"
    (site / "download" / tag).mkdir(parents=True)
    run("ditto", "-c", "-k", "--keepParent", signed / "0.3.1/remarp.app", site / "download" / tag / ASSET)
    digest = hashlib.sha256((site / "download" / tag / ASSET).read_bytes()).hexdigest()
    (site / "download" / tag / "SHA256SUMS").write_text(f"{digest}  {ASSET}\n")
    (site / "releases.json").write_text(json.dumps([
        {"tag_name": tag, "draft": False, "prerelease": False,
         "assets": [{"name": ASSET, "digest": "sha256:" + digest}, {"name": "SHA256SUMS"}]}]))
    requirement = f'identifier "{bundle}" and certificate leaf = H"{signer}"'

    def install(expected):
        script = render_personal(url, bundle, public, signer, shared=work / "no-shared")
        result = subprocess.run(["/bin/sh"], input=script, env=dict(os.environ, HOME=str(home)),
                                capture_output=True, text=True, timeout=300)
        print(result.stdout + result.stderr, flush=True)
        assert result.returncode == 0 and expected in result.stdout, expected

    def build_number():
        return plistlib.loads((installed / "Contents/Info.plist").read_bytes())["CFBundleVersion"]

    install("Installed remarp 0.3.1")
    assert build_number() == "3"
    run("codesign", "--verify", "--deep", "--strict", "-R=" + requirement, installed)
    install("up to date")
    archive = site / ASSET
    run("ditto", "-c", "-k", "--keepParent", signed / "0.3.2/remarp.app", archive)
    sign(site, "remarp-personal-v0.3.2", channel="personal", test_url=url, test_key=key, test_app="remarp")
    good = archive.read_bytes()
    env = os.environ.copy()
    env.pop("REMARP_LIBRARY", None)
    for case, expected, build in [("tampered archive", "Code=4005", "3"), ("signed update", "restarted", "4")]:
        print(case, flush=True)
        # Same length, one bit flipped: only the EdDSA signature can catch it.
        middle = len(good) // 2
        archive.write_bytes(good[:middle] + bytes([good[middle] ^ 1]) + good[middle + 1:]
                            if case == "tampered archive" else good)
        marker.unlink(missing_ok=True)
        with subprocess.Popen([installed / "Contents/MacOS" / TEST_EXECUTABLE], env=env) as process:
            try:
                for _ in range(120):
                    if marker.exists():
                        break
                    time.sleep(0.5)
                result = marker.read_text() if marker.exists() else "timeout"
                print(result, flush=True)
                assert expected in result, result
                process.wait(timeout=10)
            finally:
                if process.poll() is None:
                    process.kill()
        assert build_number() == build
        # Sparkle keeps the personal signature: the installer's anchor still holds.
        run("codesign", "--verify", "--deep", "--strict", "-R=" + requirement, installed)
    install("newer than the latest personal release 0.3.1")
    assert build_number() == "4"
    print("PASS personal installer then Sparkle update", flush=True)


def main():
    Path("build").mkdir(exist_ok=True)
    # Both versions share an identity. Fresh runs never reuse even an interrupted run's domain.
    bundle = session_id()
    print(f"Update test bundle: {bundle}", flush=True)
    with tempfile.TemporaryDirectory(dir=Path("build").resolve()) as tmp:
        exercise(Path(tmp), "--manual" in sys.argv, bundle)
    cleanup(bundle)


if __name__ == "__main__":
    main()
