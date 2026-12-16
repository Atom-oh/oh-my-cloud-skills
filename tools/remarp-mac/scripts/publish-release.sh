#!/bin/bash
# On the release Mac, after finalize-release.sh: publish the draft, then the signed feed, then
# check what users get. Each GitHub write asks first. Needs an authenticated gh CLI and the
# Sparkle key in Keychain (appcast.py). Private keys never leave this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?Expected remarp-vX.Y.Z}"
repo=Atom-oh/oh-my-cloud-skills
zip=remarp-macos-arm64.zip
feed="https://github.com/$repo/releases/download/remarp-stable/appcast.xml"
installer="https://raw.githubusercontent.com/$repo/main/tools/remarp-mac/scripts/install.sh"
fail() { echo "$1" >&2; exit 1; }
confirm() {
    local answer
    read -r -p "$1 [y/N] " answer </dev/tty
    [[ "$answer" == y ]] || fail "Stopped. Nothing further was changed."
}

team_id=$(sed -n 's/^team_id="\([A-Z0-9]*\)"$/\1/p' scripts/install.sh)
[[ "$team_id" =~ ^[A-Z0-9]{10}$ ]] || fail "Pin the Developer ID team in scripts/install.sh first."
[[ "$(git describe --exact-match --tags HEAD 2>/dev/null)" == "$tag" ]] || fail "Check out $tag first."
git fetch --quiet origin main
git diff --quiet origin/main -- scripts/install.sh \
    || fail "scripts/install.sh at $tag differs from main, which is what users run."
(cd build/release && shasum -a 256 -c SHA256SUMS)
work=$(mktemp -d "$PWD/build/publish.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# The local ZIP must be the notarized app from finalize-release.sh, not the CI candidate.
ditto -x -k "build/release/$zip" "$work/app"
codesign --verify --deep --strict \
    -R="anchor apple generic and certificate leaf[subject.OU] = \"$team_id\"" "$work/app/remarp.app"
spctl --assess --type execute -vv "$work/app/remarp.app" 2>&1 | grep -Fq "source=Notarized Developer ID" \
    || fail "build/release/$zip is not notarized. Run finalize-release.sh first."

[[ "$(gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft)" == true ]] \
    || fail "$tag is not a draft release."
confirm "Upload the notarized $zip and SHA256SUMS to the $tag draft?"
gh release upload "$tag" --repo "$repo" --clobber "build/release/$zip" build/release/SHA256SUMS
# Every asset on the draft, the CI VSIX included, must be the bytes listed in SHA256SUMS.
gh release download "$tag" --repo "$repo" --dir "$work/draft"
cmp build/release/SHA256SUMS "$work/draft/SHA256SUMS"
(cd "$work/draft" && shasum -a 256 -c SHA256SUMS)

confirm "Publish $tag as a stable release?"
gh release edit "$tag" --repo "$repo" --draft=false
python3 -B scripts/appcast.py "$tag"
if gh release view remarp-stable --repo "$repo" >/dev/null 2>&1; then
    gh release download remarp-stable --repo "$repo" --pattern appcast.xml --dir "$work/previous"
    cp "$work/previous/appcast.xml" "build/release/appcast-before-$tag.xml"
    echo "The previous feed is kept as build/release/appcast-before-$tag.xml for recovery."
    confirm "Replace appcast.xml on remarp-stable?"
    gh release upload remarp-stable --repo "$repo" --clobber build/release/appcast.xml
else
    confirm "Create the remarp-stable feed release (non-latest) at this commit?"
    gh release create remarp-stable --repo "$repo" --target "$(git rev-parse HEAD)" --latest=false \
        --title "remarp stable update feed" \
        --notes "Signed Sparkle feed read by remarp for Apple Silicon. Not an app release." \
        build/release/appcast.xml
fi

for attempt in 1 2 3 4 5 6 7 8 9 10; do
    if curl -fsSL "$feed" -o "$work/served.xml" && cmp -s "$work/served.xml" build/release/appcast.xml; then
        break
    fi
    [[ "$attempt" == 10 ]] && fail "$feed does not serve the new appcast.xml yet."
    sleep 15
done
echo "The feed serves the signed appcast for $tag."

# What a user runs, into a throwaway home: checks the published release end to end.
curl -fsSL "$installer" | HOME="$work/home" sh
[[ "$(plutil -extract CFBundleShortVersionString raw "$work/home/Applications/remarp.app/Contents/Info.plist")" == "${tag#remarp-v}" ]] \
    || fail "The public installer did not install ${tag#remarp-v}."
echo "Published $tag. Confirm a Sparkle upgrade from the previous release on a second Mac."
