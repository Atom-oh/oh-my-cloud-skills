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
TEST_NAME = "Remarp Update Test"
TEST_EXECUTABLE = "RemarpUpdateTest"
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


def check_increase(version, build):
    # The first updater-enabled distribution follows the ad hoc 0.2.0 (1) ZIP.
    if (version, build) == ("0.3.0", "2"):
        tags = subprocess.check_output(["gh", "api", "--paginate",
                                        "repos/Atom-oh/oh-my-cloud-skills/releases?per_page=100",
                                        "--jq", ".[].tag_name"], text=True)
        if "remarp-stable" not in tags.splitlines():
            return
    with tempfile.TemporaryDirectory() as tmp:
        feed = Path(tmp) / "appcast.xml"
        try:
            subprocess.run(["gh", "release", "download", "remarp-stable", "--repo",
                            "Atom-oh/oh-my-cloud-skills", "--pattern", feed.name, "--dir", tmp], check=True)
        except subprocess.CalledProcessError as error:
            raise ValueError("Cannot read the previous appcast.xml. For the first release, "
                             "generate the signed feed before creating remarp-stable.") from error
        subprocess.run([SIGN, "--account", "remarp", "--verify", feed], check=True)
        previous = feed.read_text()
    # Read the two fields emitted by this signer without resolving external XML entities.
    builds = re.findall(r"<sparkle:version>([0-9]+)</sparkle:version>", previous)
    versions = re.findall(r"<sparkle:shortVersionString>([0-9]+\.[0-9]+\.[0-9]+)</sparkle:shortVersionString>", previous)
    if len(builds) != 1 or len(versions) != 1:
        raise ValueError("Expected one signed Remarp feed item")
    if int(build) <= int(builds[0]) or tuple(map(int, version.split("."))) <= tuple(map(int, versions[0].split("."))):
        raise ValueError("Both build and marketing version must increase")


def sign(directory, tag, *, test_url=None, test_key=None, test_app=TEST_NAME):
    archive = directory / ASSET
    with zipfile.ZipFile(archive) as z:
        name = test_app if test_key else "remarp"
        info = plistlib.loads(z.read(f"{name}.app/Contents/Info.plist"))
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    bundle = info["CFBundleIdentifier"]
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or tag != "remarp-v" + version:
        raise ValueError("Expected a matching stable remarp-vX.Y.Z tag")
    if not re.fullmatch("[1-9][0-9]*", build) or int(build) <= 1:
        raise ValueError("Increase CFBundleVersion for each release")
    if test_key:
        if not re.fullmatch(r"http://127\.0\.0\.1:[0-9]+", test_url or "") or not re.fullmatch(
                re.escape(PRODUCT) + r"\.test\.[a-f0-9]{32}", bundle):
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
        check_increase(version, build)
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
