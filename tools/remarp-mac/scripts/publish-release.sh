#!/bin/bash
# On the release Mac, after finalize-release.sh: publish the draft, then the signed feed, then
# check what users get. Each GitHub write asks first. Needs an authenticated gh CLI and the
# Sparkle key in Keychain (appcast.py). Private keys never leave this Mac.
#
#   bash scripts/publish-release.sh remarp-vX.Y.Z <release-notes.md>
#
# A rerun after a failure continues: a published release is checked, not published again, and
# a feed that already offers this version is not signed again.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?Expected remarp-vX.Y.Z and a release notes file}"
notes="${2:-}"
version="${tag#remarp-v}"
repo=Atom-oh/oh-my-cloud-skills
zip=remarp-macos-arm64.zip
feed="https://github.com/$repo/releases/download/remarp-stable/appcast.xml"
installer="https://raw.githubusercontent.com/$repo/main/tools/remarp-mac/scripts/install.sh"
fail() { echo "$1" >&2; exit 1; }
confirm() {
    local answer
    read -r -p "$1 [y/N] " answer </dev/tty
    [[ "$answer" == [yY] ]] || fail "Stopped. Nothing further was changed."
}

team_id=$(sed -n 's/^team_id="\([A-Z0-9]*\)"$/\1/p' scripts/install.sh)
[[ "$team_id" =~ ^[A-Z0-9]{10}$ ]] || fail "Pin the Developer ID team in scripts/install.sh first."
[[ "$(git rev-parse -q --verify "refs/tags/$tag^{commit}" || true)" == "$(git rev-parse HEAD)" ]] \
    || fail "Check out $tag first."
git fetch --quiet origin main
git diff --quiet "$tag" origin/main -- scripts/install.sh \
    || fail "scripts/install.sh at $tag differs from main, which is what users run."
(cd build/release && shasum -a 256 -c SHA256SUMS)
work=$(mktemp -d "$PWD/build/publish.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# The local ZIP must be the notarized app from finalize-release.sh, not the CI candidate.
ditto -x -k "build/release/$zip" "$work/app"
codesign --verify --deep --strict \
    -R="anchor apple generic and certificate leaf[subject.OU] = \"$team_id\"" "$work/app/remarp.app" \
    || fail "build/release/$zip is not signed by team $team_id. Run finalize-release.sh first."
spctl --assess --type execute -vv "$work/app/remarp.app" 2>&1 | grep -Fq "source=Notarized Developer ID" \
    || fail "build/release/$zip is not notarized. Run finalize-release.sh first."
# Before any write, the installer's own trust block must accept the app users will download.
{
    grep -E '^(bundle_id|team_id)=' scripts/install.sh
    echo 'fail() { printf "%s\n" "$*" >&2; exit 1; }'
    sed -n '/^# >>> trust/,/^# <<< trust/p' scripts/install.sh
    echo 'verify_trust "$1"'
} > "$work/trust.sh"
sh "$work/trust.sh" "$work/app/remarp.app" || fail "The installer would refuse build/release/$zip."

draft=$(gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft) \
    || fail "Cannot read release $tag. Check the tag and gh auth status."
if [[ "$draft" == true ]]; then
    [[ -f "$notes" ]] || fail "Give the release notes file that replaces the draft's instructions."
    confirm "Upload the notarized $zip and SHA256SUMS to the $tag draft?"
    gh release upload "$tag" --repo "$repo" --clobber "build/release/$zip" build/release/SHA256SUMS
    published=false
else
    echo "$tag is already published; checking its assets and continuing with the feed."
    published=true
fi
# Every asset on the release, the CI VSIX included, must be a file SHA256SUMS lists, with its bytes.
gh release download "$tag" --repo "$repo" --dir "$work/release"
cmp build/release/SHA256SUMS "$work/release/SHA256SUMS"
(cd "$work/release" && shasum -a 256 -c SHA256SUMS)
[[ "$(cd "$work/release" && ls | sort)" == "$( (awk '{ print $2 }' build/release/SHA256SUMS; echo SHA256SUMS) | sort)" ]] \
    || fail "$tag has assets that SHA256SUMS does not list."
if [[ "$published" == false ]]; then
    confirm "Replace the draft notes with $notes and publish $tag as a stable release?"
    # GitHub marks it Latest, replacing the ad hoc 0.2.0; the installer itself reads tags, not Latest.
    gh release edit "$tag" --repo "$repo" --notes-file "$notes" --draft=false
fi

offered=""
if gh release view remarp-stable --repo "$repo" >/dev/null 2>&1; then
    gh release download remarp-stable --repo "$repo" --pattern appcast.xml --dir "$work/previous"
    offered=$(sed -n 's|.*<sparkle:shortVersionString>\(.*\)</sparkle:shortVersionString>.*|\1|p' "$work/previous/appcast.xml")
fi
if [[ "$offered" == "$version" ]]; then
    echo "remarp-stable already offers $version."
    cp "$work/previous/appcast.xml" build/release/appcast.xml
else
    python3 -B scripts/appcast.py "$tag"
    if [[ -f "$work/previous/appcast.xml" ]]; then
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
fi

# GitHub's download CDN can lag; poll for about two and a half minutes.
for attempt in 1 2 3 4 5 6 7 8 9 10; do
    if curl -fsSL "$feed" -o "$work/served.xml" && cmp -s "$work/served.xml" build/release/appcast.xml; then
        break
    fi
    [[ "$attempt" == 10 ]] && fail "$feed does not serve the new appcast.xml yet. Rerun this script later."
    sleep 15
done
echo "The feed serves the signed appcast for $tag."

# What a user runs, into a throwaway home: checks the published release end to end.
mkdir "$work/home"
for attempt in 1 2 3 4 5 6 7 8 9 10; do
    curl -fsSL "$installer" -o "$work/install.sh" && cmp -s "$work/install.sh" scripts/install.sh && break
    [[ "$attempt" == 10 ]] && fail "$installer does not serve main's installer yet. Rerun this script later."
    sleep 15
done
HOME="$work/home" sh < "$work/install.sh"
[[ "$(plutil -extract CFBundleShortVersionString raw "$work/home/Applications/remarp.app/Contents/Info.plist")" == "$version" ]] \
    || fail "The public installer did not install $version."
echo "Published $tag. Confirm a Sparkle upgrade from the previous release on a second Mac."
