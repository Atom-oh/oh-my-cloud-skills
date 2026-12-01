#!/bin/bash
# Build both assets from the same checkout. Nothing is published by this script.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build.sh
release_dir="$PWD/build/release"
mkdir -p "$release_dir"
stage="$(mktemp -d "$PWD/build/package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

ditto -c -k --keepParent build/remarp.app "$stage/remarp-macos-$(uname -m).zip"
cd ../remarp-vscode
version="$(node -p "require('./package.json').version")"
npm ci
npm test
npx --yes @vscode/vsce@3.6.2 package --no-dependencies --out "$stage/remarp-vscode-$version.vsix"
# scripts/install.sh refuses a release without this file.
(cd "$stage" && shasum -a 256 -- *.zip *.vsix > SHA256SUMS)
mv "$stage"/* "$release_dir/"
printf 'Release assets:\n%s\n%s\n%s\n' "$release_dir/remarp-macos-$(uname -m).zip" "$release_dir/remarp-vscode-$version.vsix" "$release_dir/SHA256SUMS"
