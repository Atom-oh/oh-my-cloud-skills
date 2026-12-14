#!/bin/bash
# Run from tools/remarp-mac. Keep the framework and signing tools on the same release.
set -euo pipefail
dest=build/Sparkle-2.11.0
archive="$dest.tar.xz"
mkdir -p build
if [[ ! -f "$archive" ]]; then
    curl -fsSL --retry 3 https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-2.11.0.tar.xz -o "$archive.tmp"
    mv "$archive.tmp" "$archive"
fi
echo "34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e  $archive" | shasum -a 256 -c -
mkdir -p "$dest"
tar -xf "$archive" -C "$dest" ./Sparkle.framework ./bin ./LICENSE
