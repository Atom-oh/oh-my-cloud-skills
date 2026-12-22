#!/bin/bash
# On the release Mac, finalize the CI artifact locally. No GitHub writes.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?Expected remarp-vX.Y.Z}"
: "${REMARP_IDENTITY:?Set the Developer ID Application identity}"
fail() { echo "$1" >&2; exit 1; }
[[ "$REMARP_IDENTITY" == "Developer ID Application: "* ]] || fail "Expected a Developer ID Application identity."
team_id=$(sed -n 's/^team_id="\([A-Z0-9]*\)"$/\1/p' scripts/install.sh)
[[ "$team_id" =~ ^[A-Z0-9]{10}$ ]] || fail "Pin the Developer ID team in scripts/install.sh first."
sparkle_key=$(sed -n 's|^sparkle_key="\([A-Za-z0-9+/=]*\)"$|\1|p' scripts/install.sh)
[[ "$sparkle_key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "Pin the Sparkle public key in scripts/install.sh first."
bash scripts/sparkle.sh
work=$(mktemp -d "$PWD/build/sign.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
zip=remarp-macos-arm64.zip
(cd build/release && shasum -a 256 -c SHA256SUMS)
ditto -x -k "build/release/$zip" "$work"
app="$work/remarp.app"
plist="$app/Contents/Info.plist"
[[ "$tag" == "remarp-v$(plutil -extract CFBundleShortVersionString raw "$plist")" ]] || fail "Tag and bundle version differ."
[[ "$(plutil -extract SUPublicEDKey raw "$plist")" == "$(build/Sparkle-2.11.0/bin/generate_keys --account remarp -p)" ]] || fail "Sparkle Keychain and bundle public keys differ."
[[ "$(plutil -extract SUPublicEDKey raw "$plist")" == "$sparkle_key" ]] || fail "The bundle key differs from the installer's Sparkle pin."
codesign --verify --deep --strict "$app"
# Hardened runtime library validation requires our own team on the loaded framework.
framework="$app/Contents/Frameworks/Sparkle.framework"
nested="$framework/Versions/B"
sign() {
    local target="$1"
    shift
    codesign --force --options runtime --timestamp --sign "$REMARP_IDENTITY" "$@" "$target"
    codesign -dv --verbose=4 "$target" 2>&1 | grep -Fx "TeamIdentifier=$team_id" \
        || fail "Unexpected signing team on $target."
}
sign "$nested/XPCServices/Installer.xpc"
sign "$nested/XPCServices/Downloader.xpc" --preserve-metadata=entitlements
sign "$nested/Autoupdate"
sign "$nested/Updater.app"
sign "$framework"
# With the hardened runtime, macOS gives no microphone sound without this entitlement.
sign "$app" --entitlements app/remarp.entitlements
codesign --verify --deep --strict "$app"
codesign --verify -R="certificate leaf[subject.OU] = \"$team_id\"" "$app" \
    || fail "The signing identity does not match the installer team pin."
ditto -c -k --keepParent "$app" "$work/submit.zip"
xcrun notarytool submit "$work/submit.zip" --keychain-profile remarp --wait --output-format json > "$work/notary.json"
if [[ "$(plutil -extract status raw "$work/notary.json")" != Accepted ]]; then
    submission=$(plutil -extract id raw "$work/notary.json")
    xcrun notarytool log "$submission" --keychain-profile remarp >&2
    fail "Notarization was rejected."
fi
xcrun stapler staple "$app"
spctl --assess --type execute "$app"
ditto -c -k --keepParent "$app" "$work/$zip"
mv "$work/$zip" "build/release/$zip"
(cd build/release && shasum -a 256 -- *.zip *.vsix > SHA256SUMS)
echo "Next: bash scripts/publish-release.sh $tag <release-notes.md> (uploads these assets to the draft, publishes it and the signed feed)."
