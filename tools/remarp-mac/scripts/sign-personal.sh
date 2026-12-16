#!/bin/bash
# Sign remarp.app for the personal channel with the "Remarp Personal" self-signed certificate:
# nested Sparkle code first, then the app. No hardened runtime (its library validation needs an
# Apple team) and no --deep signing. Used by scripts/release-personal.sh and the macOS tests.
#
#   bash scripts/sign-personal.sh <remarp.app> <certificate SHA-1> [keychain]
set -euo pipefail
app="${1:?Expected remarp.app, the certificate SHA-1 and optionally a keychain}"
identity="${2:-}"
keychain="${3:-}"
[[ "$identity" =~ ^[0-9A-F]{40}$ ]] || { echo "Give the certificate's upper-case SHA-1." >&2; exit 1; }
args=(--force --timestamp=none --sign "$identity")
if [[ -n "$keychain" ]]; then args+=(--keychain "$keychain"); fi
framework="$app/Contents/Frameworks/Sparkle.framework"
nested="$framework/Versions/B"
if [[ -d "$framework" ]]; then
    codesign "${args[@]}" "$nested/XPCServices/Installer.xpc"
    codesign "${args[@]}" --preserve-metadata=entitlements "$nested/XPCServices/Downloader.xpc"
    codesign "${args[@]}" "$nested/Autoupdate"
    codesign "${args[@]}" "$nested/Updater.app"
    codesign "${args[@]}" "$framework"
fi
codesign "${args[@]}" "$app"
codesign --verify --deep --strict -R="certificate leaf = H\"$identity\"" "$app"
