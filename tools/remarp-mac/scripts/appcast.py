"""Sign one Remarp release feed using that channel's dedicated Sparkle Keychain account.

stable: notarized Developer ID builds (scripts/publish-release.sh).
personal: builds signed by the pinned self-signed certificate (scripts/release-personal.sh).
"""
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
REPO = "Atom-oh/oh-my-cloud-skills"
# Tag prefix, feed release and Keychain account per channel. UpdateChannel.swift and the
# installers' feed_url pins use the same feed and tag pairs.
CHANNELS = {
    "stable": {"prefix": "remarp-v", "feed": "remarp-stable", "account": "remarp"},
    "personal": {"prefix": "remarp-personal-v", "feed": "remarp-personal", "account": "remarp-personal"},
}
# Every channel's first feed item must update the ad hoc 0.3.0 (2) copies already in use.
BASELINE = ((0, 3, 0), 2)
PERSONAL_INSTALLER = Path(__file__).resolve().parent / "install-personal.sh"


def personal_requirement(bundle):
    """The personal installer's code requirement, built from its own signer pin."""
    match = re.search(r'^signer_sha1="([0-9A-F]{40})"$', PERSONAL_INSTALLER.read_text(), re.M)
    if not match:
        raise ValueError("Pin signer_sha1 in scripts/install-personal.sh first")
    return f'identifier "{bundle}" and certificate leaf = H"{match.group(1)}"'


def check_published(tag, archive):
    release = json.loads(subprocess.check_output([
        "gh", "api", f"repos/{REPO}/releases/tags/{tag}"
    ]))
    if release["draft"] or release["prerelease"] or release["tag_name"] != tag:
        raise ValueError("Only published Remarp releases may enter the feed")
    digest = "sha256:" + hashlib.sha256(archive.read_bytes()).hexdigest()
    if not any(asset["name"] == ASSET and asset.get("digest") == digest for asset in release["assets"]):
        raise ValueError("Published ZIP differs from the finalized local archive")


def newer(version, build, than):
    return tuple(map(int, version.split("."))) > than[0] and int(build) > int(than[1])


def check_increase(version, build, channel="stable"):
    settings = CHANNELS[channel]
    found = subprocess.run(["gh", "api", "--silent", f"repos/{REPO}/releases/tags/{settings['feed']}"],
                           capture_output=True, text=True)
    if found.returncode:
        if "HTTP 404" not in found.stderr:
            raise ValueError(f"Cannot tell whether {settings['feed']} exists: {found.stderr.strip()}")
        # No feed yet: the first item only has to update the ad hoc 0.3.0 (2).
        if not newer(version, build, BASELINE):
            raise ValueError("The first feed item must be newer than 0.3.0 (2) in both versions")
        return
    with tempfile.TemporaryDirectory() as tmp:
        feed = Path(tmp) / "appcast.xml"
        try:
            subprocess.run(["gh", "release", "download", settings["feed"], "--repo",
                            REPO, "--pattern", feed.name, "--dir", tmp], check=True)
        except subprocess.CalledProcessError as error:
            raise ValueError(f"{settings['feed']} exists but its appcast.xml cannot be read.") from error
        subprocess.run([SIGN, "--account", settings["account"], "--verify", feed], check=True)
        previous = feed.read_text()
    # Read the two fields emitted by this signer without resolving external XML entities.
    builds = re.findall(r"<sparkle:version>([0-9]+)</sparkle:version>", previous)
    versions = re.findall(r"<sparkle:shortVersionString>([0-9]+\.[0-9]+\.[0-9]+)</sparkle:shortVersionString>", previous)
    if len(builds) != 1 or len(versions) != 1:
        raise ValueError("Expected one signed Remarp feed item")
    if not newer(version, build, (tuple(map(int, versions[0].split("."))), builds[0])):
        raise ValueError("Both build and marketing version must increase")


def sign(directory, tag, *, channel="stable", test_url=None, test_key=None, test_app=TEST_NAME):
    settings = CHANNELS[channel]
    archive = directory / ASSET
    with zipfile.ZipFile(archive) as z:
        name = test_app if test_key else "remarp"
        info = plistlib.loads(z.read(f"{name}.app/Contents/Info.plist"))
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    bundle = info["CFBundleIdentifier"]
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or tag != settings["prefix"] + version:
        raise ValueError(f"Expected a matching {settings['prefix']}X.Y.Z tag")
    if not re.fullmatch("[1-9][0-9]*", build) or int(build) <= 1:
        raise ValueError("Increase CFBundleVersion for each release")
    if test_key:
        if not re.fullmatch(r"http://127\.0\.0\.1:[0-9]+", test_url or "") or not re.fullmatch(
                re.escape(PRODUCT) + r"\.test\.[a-f0-9]{32}", bundle):
            raise ValueError("Test feeds require loopback and an isolated test bundle")
        signer = [SIGN, "--ed-key-file", test_key]
        base = test_url
    else:
        if bundle != PRODUCT or info.get("SUFeedURL") != f"{ROOT}/{settings['feed']}/appcast.xml":
            raise ValueError("Unexpected product or feed")
        if not info.get("SUPublicEDKey"):
            raise ValueError("Build the release with REMARP_PUBLIC_KEY")
        check_published(tag, archive)
        # A CI candidate has the public key but only an ad hoc signature.
        with tempfile.TemporaryDirectory() as temp:
            subprocess.run(["ditto", "-x", "-k", archive, temp], check=True)
            app = Path(temp) / "remarp.app"
            if channel == "personal":
                # Not notarized by design: the pinned certificate leaf is the anchor.
                subprocess.run(["codesign", "--verify", "--deep", "--strict",
                                "-R=" + personal_requirement(bundle), app], check=True)
            else:
                subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
                subprocess.run(["xcrun", "stapler", "validate", app], check=True)
                subprocess.run(["spctl", "--assess", "--type", "execute", app], check=True)
        public = subprocess.check_output([SIGN.parent / "generate_keys", "--account", settings["account"], "-p"],
                                         text=True)
        if info.get("SUPublicEDKey") != public.strip():
            raise ValueError("Sparkle key mismatch")
        check_increase(version, build, channel)
        signer = [SIGN, "--account", settings["account"]]
        base = f"{ROOT}/{tag}"
    signature = subprocess.check_output([*signer, "-p", archive], text=True).strip()
    subprocess.run([*signer, "--verify", archive, signature], check=True)
    feed = directory / "appcast.xml"
    feed.write_text(f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>Slidory for Apple Silicon</title>
<sparkle:bundleIdentifier>{bundle}</sparkle:bundleIdentifier>
<item><title>Slidory {version}</title>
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
    parser.add_argument("--channel", choices=sorted(CHANNELS), default="stable")
    parser.add_argument("--dir", type=Path, default=Path("build/release"))
    parser.add_argument("tag")
    args = parser.parse_args()
    sign(args.dir, args.tag, channel=args.channel)
