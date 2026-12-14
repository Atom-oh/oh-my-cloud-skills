"""Sign one stable Remarp release using the dedicated Sparkle Keychain account."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import zipfile

SIGN = Path("build/Sparkle-2.11.0/bin/sign_update")
ASSET = "remarp-macos-arm64.zip"
PRODUCT = "studio.reactive.presenter"
ROOT = "https://github.com/Atom-oh/oh-my-cloud-skills/releases/download"


def check_published(tag, archive):
    release = json.loads(subprocess.check_output([
        "gh", "api", f"repos/Atom-oh/oh-my-cloud-skills/releases/tags/{tag}"
    ]))
    if release["draft"] or release["prerelease"] or release["tag_name"] != tag:
        raise ValueError("Only published stable Remarp releases may enter the feed")
    digest = "sha256:" + hashlib.sha256(archive.read_bytes()).hexdigest()
    if not any(asset["name"] == ASSET and asset.get("digest") == digest for asset in release["assets"]):
        raise ValueError("Published ZIP differs from the finalized local archive")


def sign(directory, tag, *, test_url=None, test_key=None):
    archive = directory / ASSET
    with zipfile.ZipFile(archive) as z:
        info = plistlib.loads(z.read("remarp.app/Contents/Info.plist"))
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    bundle = info["CFBundleIdentifier"]
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or tag != "remarp-v" + version:
        raise ValueError("Expected a matching stable remarp-vX.Y.Z tag")
    if not re.fullmatch("[1-9][0-9]*", build) or int(build) <= 1:
        raise ValueError("Increase CFBundleVersion for each release")
    if test_key:
        if not re.fullmatch(r"http://127\.0\.0\.1:[0-9]+", test_url) or bundle != PRODUCT + ".test":
            raise ValueError("Test feeds require loopback and an isolated test bundle")
        signer = [SIGN, "--ed-key-file", test_key]
        base = test_url
    else:
        if bundle != PRODUCT or info.get("SUFeedURL") != ROOT + "/remarp-stable/appcast.xml":
            raise ValueError("Unexpected product or feed")
        if not info.get("SUPublicEDKey"):
            raise ValueError("Build the release with REMARP_PUBLIC_KEY")
        check_published(tag, archive)
        # A CI candidate has the public key but only an ad hoc signature.
        with tempfile.TemporaryDirectory() as temp:
            subprocess.run(["ditto", "-x", "-k", archive, temp], check=True)
            app = Path(temp) / "remarp.app"
            subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
            subprocess.run(["xcrun", "stapler", "validate", app], check=True)
            subprocess.run(["spctl", "--assess", "--type", "execute", app], check=True)
        public = subprocess.check_output([SIGN.parent / "generate_keys", "--account", "remarp", "-p"], text=True)
        if info.get("SUPublicEDKey") != public.strip():
            raise ValueError("Sparkle key mismatch")
        signer = [SIGN, "--account", "remarp"]
        base = f"{ROOT}/{tag}"
    signature = subprocess.check_output([*signer, "-p", archive], text=True).strip()
    subprocess.run([*signer, "--verify", archive, signature], check=True)
    feed = directory / "appcast.xml"
    feed.write_text(f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>Remarp for Apple Silicon</title>
<sparkle:bundleIdentifier>{bundle}</sparkle:bundleIdentifier>
<item><title>Remarp {version}</title>
<sparkle:version>{build}</sparkle:version>
<sparkle:shortVersionString>{version}</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
<enclosure url="{base}/{ASSET}" length="{archive.stat().st_size}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
</item></channel></rss>
''')
    subprocess.run([*signer, feed], check=True)
    subprocess.run([*signer, "--verify", feed], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("tag")
    args = parser.parse_args()
    sign(Path("build/release"), args.tag)
