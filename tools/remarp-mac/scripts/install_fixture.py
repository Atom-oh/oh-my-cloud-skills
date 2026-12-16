"""Loopback test copies of the installers for the install tests and scripts/update-check.py.

The shipped installer has no switch that weakens where it downloads from or what it trusts.
Tests render a copy instead: the pinned constants point at a loopback release server and a
disposable test identity, and only with adhoc=True is the marked production signature block
(Developer ID team and notarization, which CI cannot produce) replaced by an ad hoc check.
"""
from pathlib import Path
import re

SCRIPT = Path(__file__).resolve().parent / "install.sh"
PERSONAL = Path(__file__).resolve().parent / "install-personal.sh"
TEST_BUNDLE = re.compile(r"studio\.reactive\.presenter\.test\.[a-f0-9]{32}")
ADHOC_TRUST = '''verify_pins() { :; }

verify_trust() {
  codesign --verify --deep --strict -R="identifier \\"$bundle_id\\"" "$1" \\
    || fail "Invalid ad hoc test signature."
}'''


def check_isolated(base, bundle):
    if not re.fullmatch(r"http://127\.0\.0\.1:[0-9]+", base) or not TEST_BUNDLE.fullmatch(bundle):
        raise ValueError("Test installers need a loopback server and an isolated test bundle")


def pin(text, values, name="install.sh"):
    for key, value in values.items():
        text, count = re.subn(rf'^{key}="[^"\n]*"$', lambda _: f'{key}="{value}"', text, flags=re.M)
        if count != 1:
            raise ValueError(f"{name} has no single {key} pin")
    return text


def render_personal(base, bundle, key, signer, *, shared):
    """The personal installer keeps its own trust block: tests sign with a throwaway certificate."""
    check_isolated(base, bundle)
    if not re.fullmatch(r"[0-9A-F]{40}", signer):
        raise ValueError("The personal test pin is an upper-case SHA-1")
    return pin(PERSONAL.read_text(), {
        "releases_api": f"{base}/releases.json",
        "download_base": f"{base}/download",
        "feed_url": f"{base}/appcast.xml",
        "bundle_id": bundle,
        "signer_sha1": signer,
        "sparkle_key": key,
        "shared_dir": str(shared),
        "curl_protocols": "=http",
    }, PERSONAL.name)


def render(base, bundle, key, *, legacy, adhoc=True, team=None):
    check_isolated(base, bundle)
    text = SCRIPT.read_text()
    values = {
        "releases_api": f"{base}/releases.json",
        "download_base": f"{base}/download",
        "feed_url": f"{base}/appcast.xml",
        "bundle_id": bundle,
        "sparkle_key": key,
        "legacy_app": str(legacy),
        "curl_protocols": "=http",
    }
    if team is not None:
        values["team_id"] = team
    text = pin(text, values)
    if adhoc:
        text, count = re.subn(r"^# >>> trust.*?^# <<< trust$", lambda _: ADHOC_TRUST, text,
                              flags=re.M | re.S)
        if count != 1:
            raise ValueError("install.sh has no single trust block")
    return text
