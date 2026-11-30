#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
    echo "macOS 13+ 및 Xcode Command Line Tools가 필요합니다." >&2
    exit 1
fi
dest="$PWD/build/remarp.app"
mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources/app"
arch="$(uname -m)"
xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0" app/SessionClock.swift tests/ClockCheck.swift -o build/clock-check
build/clock-check
xcrun swiftc -swift-version 5 -Osize -whole-module-optimization -target "${arch}-apple-macosx13.0" \
    -framework AppKit -framework WebKit -framework CoreGraphics \
    app/*.swift -o "$dest/Contents/MacOS/remarp"
strip -x "$dest/Contents/MacOS/remarp"
cp app/Info.plist "$dest/Contents/"
cp app/*.py "$dest/Contents/Resources/app/"
vendor="$dest/Contents/Resources/vendor"
compiler="../../plugins/aws-content-plugin/skills/reactive-presentation"
mkdir -p "$vendor/yaml"
# Bundle pure Python modules only, keeping native wheels and library source out of Git.
archive="$PWD/build/pyyaml-6.0.3.tar.gz"
digest=d76623373421df22fb4cf8817020cbb7ef15c725b9d5e45f17e189bfc384190f
if ! printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 -c --status 2>/dev/null; then
    curl -fLsS --retry 3 -o "$archive" https://files.pythonhosted.org/packages/05/8e/961c0007c59b8dd7729d542c61a4d537767a59645b82a0b521206e1e25c2/pyyaml-6.0.3.tar.gz
fi
printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 -c
tar -xzf "$archive" -C "$vendor" --strip-components 2 pyyaml-6.0.3/lib/yaml
tar -xOf "$archive" pyyaml-6.0.3/LICENSE > "$vendor/yaml/LICENSE"
mkdir -p "$vendor/remarp/scripts" "$vendor/remarp/assets"
cp "$compiler"/scripts/{remarp_to_slides,remarp_studio,archify_icons}.py "$vendor/remarp/scripts/"
cp "$compiler"/assets/*.js "$compiler"/assets/*.css "$vendor/remarp/assets/"
cp ../../LICENSE "$vendor/remarp/LICENSE"
codesign --force --sign - "$dest"
codesign --verify --strict "$dest"
echo "Mac executable (bytes)"
wc -c < "$dest/Contents/MacOS/remarp"
echo "Application bundle (KiB on disk)"
du -sk "$dest"
if [[ "${1:-}" == --run ]]; then open "$dest"; fi
