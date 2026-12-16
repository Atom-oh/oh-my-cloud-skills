#!/bin/bash
# Release remarp on the personal channel in one command, from a clean checkout of main on the
# release Mac. No Apple developer account: the app is signed by the "Remarp Personal" self-signed
# certificate pinned in scripts/install-personal.sh and is not notarized.
#
#   bash scripts/release-personal.sh --dry-run              # checks and the plan, no writes
#   bash scripts/release-personal.sh <release-notes.md>     # asks once, then writes
#
# Needs: Apple Silicon, an authenticated gh CLI, the certificate's identity in the login keychain
# and the personal Sparkle key in Keychain (account remarp-personal). Private keys never leave
# this Mac and nothing here reads, prints or exports them.
#
# Safe to rerun after any failure. A tag on HEAD is reused, a tag on another commit stops the
# run. A draft release has its assets replaced; a published release keeps its assets, which
# are then checked against what this run would ship. A feed that already offers the version is
# not signed again.
set -euo pipefail
cd "$(dirname "$0")/.."
dry_run=false
notes=""
case "${1:-}" in
    --dry-run) dry_run=true ;;
    "") echo "Usage: bash scripts/release-personal.sh --dry-run | <release-notes.md>" >&2; exit 2 ;;
    *) notes="$1" ;;
esac
repo=Atom-oh/oh-my-cloud-skills
zip=remarp-macos-arm64.zip
feed_release=remarp-personal
feed="https://github.com/$repo/releases/download/$feed_release/appcast.xml"
served="https://presentation.atomai.click/mac/install.sh"
out="$PWD/build/release-personal"
fail() { echo "release-personal: $1" >&2; exit 1; }
step() { printf '\n==> %s\n' "$1"; }
pin() { sed -n "s|^$1=\"\\([^\"]*\\)\"\$|\\1|p" "$2"; }

# ---- Read-only checks (also in --dry-run) ----------------------------------------------------
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || fail "Run this on an Apple Silicon Mac."
[[ "$dry_run" == true || -f "$notes" ]] || fail "Give the release notes file."
gh auth status >/dev/null 2>&1 || fail "gh is not signed in (gh auth login)."
[[ -z "$(git status --porcelain)" ]] || fail "The checkout has uncommitted changes."
git fetch --quiet origin main
head=$(git rev-parse HEAD)
[[ "$head" == "$(git rev-parse origin/main)" ]] || fail "Check out origin/main; releases come from main only."
version=$(plutil -extract CFBundleShortVersionString raw app/Info.plist)
build=$(plutil -extract CFBundleVersion raw app/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]] || fail "app/Info.plist has no release version."
tag="remarp-personal-v$version"
signer=$(pin signer_sha1 scripts/install-personal.sh)
sparkle_key=$(pin sparkle_key scripts/install-personal.sh)
bundle_id=$(pin bundle_id scripts/install-personal.sh)
[[ "$signer" =~ ^[0-9A-F]{40}$ ]] || fail "Pin signer_sha1 in scripts/install-personal.sh first."
[[ "$sparkle_key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "Pin sparkle_key in scripts/install-personal.sh first."
[[ "$sparkle_key" != "$(pin sparkle_key scripts/install.sh)" ]] || fail "The personal and stable channels need separate Sparkle keys."
# The pinned certificate must be the dedicated one, by name, with its private key in a keychain.
security find-certificate -a -c "Remarp Personal" -Z | grep -Fxq "SHA-1 hash: $signer" \
    || fail "No \"Remarp Personal\" certificate with SHA-1 $signer is in the keychain."
security find-identity -p codesigning | grep -Fq "$signer" \
    || fail "The \"Remarp Personal\" certificate has no private key here, so it cannot sign."
bash scripts/sparkle.sh
[[ "$(build/Sparkle-2.11.0/bin/generate_keys --account remarp-personal -p)" == "$sparkle_key" ]] \
    || fail "The Keychain's remarp-personal Sparkle key differs from the installer's sparkle_key pin."

work=$(mktemp -d "$PWD/build/release-personal.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# Where the release stands: the tag, the GitHub release and the feed.
local_tag=$(git rev-parse -q --verify "refs/tags/$tag^{commit}" || true)
remote_tag=$(git ls-remote origin "refs/tags/$tag^{}" "refs/tags/$tag" | awk 'NR == 1 { print $1 }')
remote_commit=$(git ls-remote origin "refs/tags/$tag^{}" | awk '{ print $1 }')
[[ -z "$local_tag" || "$local_tag" == "$head" ]] || fail "$tag already points at $local_tag, not HEAD. Bump app/Info.plist instead."
[[ -z "$remote_tag" || "${remote_commit:-$remote_tag}" == "$head" ]] || fail "origin's $tag is on another commit. Bump app/Info.plist instead."
state=$(gh release view "$tag" --repo "$repo" --json isDraft --jq 'if .isDraft then "draft" else "published" end' 2>"$work/view.err") \
    || { grep -q "release not found" "$work/view.err" || fail "Cannot read release $tag: $(cat "$work/view.err")"; state=absent; }
offered=""
if gh release view "$feed_release" --repo "$repo" >/dev/null 2>&1; then
    gh release download "$feed_release" --repo "$repo" --pattern appcast.xml --dir "$work/previous"
    build/Sparkle-2.11.0/bin/sign_update --account remarp-personal --verify "$work/previous/appcast.xml" \
        || fail "The published personal feed is not signed by the remarp-personal key."
    offered=$(sed -n 's|.*<sparkle:shortVersionString>\(.*\)</sparkle:shortVersionString>.*|\1|p' "$work/previous/appcast.xml")
fi
if [[ "$offered" != "$version" ]]; then
    # Both versions above the feed's item, or above the ad hoc 0.3.0 (2) for the first item.
    python3 -B -c 'import sys; sys.path[:0] = ["scripts"]; import appcast; appcast.check_increase(*sys.argv[1:], "personal")' \
        "$version" "$build" || fail "Bump app/Info.plist: $version ($build) is not newer than what users have."
fi

step "Plan for $tag ($version, build $build) at $head"
[[ -n "$local_tag$remote_tag" ]] && echo "  tag: exists on HEAD, reused" || echo "  tag: git tag -a $tag; git push origin refs/tags/$tag"
case "$state" in
    absent) echo "  build, sign with $signer, then: gh release create $tag --draft --latest=false ($zip, SHA256SUMS)";
            echo "  check the draft's assets, then: gh release edit $tag --draft=false --latest=false" ;;
    draft) echo "  build, sign with $signer, then: gh release upload $tag --clobber; check; publish with --latest=false" ;;
    published) echo "  release: published, assets kept and checked against this checkout's build" ;;
esac
if [[ "$offered" == "$version" ]]; then
    echo "  feed: $feed_release already offers $version"
elif [[ -n "$offered" ]]; then
    echo "  feed: sign $version with remarp-personal, keep the $offered feed as a backup, replace appcast.xml on $feed_release"
else
    echo "  feed: sign $version with remarp-personal, then gh release create $feed_release --latest=false"
fi
echo "  then: wait for $feed, and run $served in a throwaway home when the platform serves this commit's installer"
if [[ "$dry_run" == true ]]; then
    echo; echo "Dry run: nothing was built, signed, tagged or uploaded."
    exit 0
fi
read -r -p "Proceed with these writes? [y/N] " answer </dev/tty
[[ "$answer" == y || "$answer" == Y ]] || fail "Stopped. Nothing was changed."

# ---- Build and sign (local) ------------------------------------------------------------------
step "Build and sign"
mkdir -p "$out"
REMARP_PUBLIC_KEY="$sparkle_key" REMARP_CHANNEL=personal scripts/build.sh
rm -rf "$work/app" && mkdir "$work/app"
ditto build/remarp.app "$work/app/remarp.app"
bash scripts/sign-personal.sh "$work/app/remarp.app" "$signer"
# Before any write, the installer's own trust block must accept the app users will download.
{
    grep -E '^(bundle_id|signer_sha1)=' scripts/install-personal.sh
    echo 'fail() { printf "%s\n" "$*" >&2; exit 1; }'
    sed -n '/^# >>> trust/,/^# <<< trust/p' scripts/install-personal.sh
    echo 'verify_trust "$1"'
} > "$work/trust.sh"
sh "$work/trust.sh" "$work/app/remarp.app" || fail "The personal installer would refuse this build."
info="$work/app/remarp.app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$info")" == "$bundle_id" ]] || fail "Unexpected bundle identifier."
[[ "$(plutil -extract SUFeedURL raw "$info")" == "$(pin feed_url scripts/install-personal.sh)" ]] || fail "The build does not use the personal feed."
[[ "$(plutil -extract SUPublicEDKey raw "$info")" == "$sparkle_key" ]] || fail "The build carries another update key."
rm -f "$out/$zip" "$out/SHA256SUMS" "$out/appcast.xml"
ditto -c -k --keepParent "$work/app/remarp.app" "$out/$zip"
(cd "$out" && shasum -a 256 -- "$zip" > SHA256SUMS)

# ---- Tag -------------------------------------------------------------------------------------
step "Tag"
if [[ -z "$local_tag" ]]; then
    if [[ -n "$remote_tag" ]]; then
        git fetch --quiet origin "refs/tags/$tag:refs/tags/$tag"
    else
        git tag -a "$tag" -m "remarp $version (build $build), personal channel"
    fi
fi
[[ -n "$remote_tag" ]] || git push origin "refs/tags/$tag"

# ---- GitHub release --------------------------------------------------------------------------
step "Release"
check_assets() {
    rm -rf "$work/release" && mkdir "$work/release"
    gh release download "$tag" --repo "$repo" --dir "$work/release"
    [[ "$(cd "$work/release" && ls | sort)" == "$(printf '%s\n%s\n' SHA256SUMS "$zip" | sort)" ]] \
        || fail "$tag holds assets other than $zip and SHA256SUMS."
    (cd "$work/release" && shasum -a 256 -c SHA256SUMS) || fail "$tag's assets do not match its SHA256SUMS."
}
case "$state" in
    absent)
        gh release create "$tag" --repo "$repo" --verify-tag --draft --latest=false \
            --title "remarp $version (personal)" --notes-file "$notes" "$out/$zip" "$out/SHA256SUMS" ;;
    draft)
        gh release upload "$tag" --repo "$repo" --clobber "$out/$zip" "$out/SHA256SUMS"
        gh release edit "$tag" --repo "$repo" --notes-file "$notes" ;;
esac
check_assets
if [[ "$state" == published ]]; then
    # Signatures are not byte-reproducible: check the published app itself, then use its bytes.
    rm -rf "$work/published" && mkdir "$work/published"
    ditto -x -k "$work/release/$zip" "$work/published"
    sh "$work/trust.sh" "$work/published/remarp.app" || fail "The published $tag is not signed by the pinned certificate."
    [[ "$(plutil -extract CFBundleVersion raw "$work/published/remarp.app/Contents/Info.plist")" == "$build" ]] \
        || fail "The published $tag has another build number."
    cp "$work/release/$zip" "$work/release/SHA256SUMS" "$out/"
else
    cmp "$work/release/$zip" "$out/$zip" || fail "The draft's $zip differs from this build."
    gh release edit "$tag" --repo "$repo" --draft=false --latest=false
fi

# ---- Signed feed (last, so no app is offered before its release is public) ------------------
step "Feed"
if [[ "$offered" == "$version" ]]; then
    echo "$feed_release already offers $version."
    cp "$work/previous/appcast.xml" "$out/appcast.xml"
else
    python3 -B scripts/appcast.py --channel personal --dir "$out" "$tag"
    if [[ -f "$work/previous/appcast.xml" ]]; then
        cp "$work/previous/appcast.xml" "$out/appcast-before-$tag.xml"
        echo "The previous feed is kept as $out/appcast-before-$tag.xml for recovery."
        gh release upload "$feed_release" --repo "$repo" --clobber "$out/appcast.xml"
    else
        gh release create "$feed_release" --repo "$repo" --target "$head" --latest=false \
            --title "remarp personal update feed" \
            --notes "Signed Sparkle feed read by personal-channel remarp builds. Not an app release." \
            "$out/appcast.xml"
    fi
fi

# ---- What users get --------------------------------------------------------------------------
step "Check"
for attempt in $(seq 1 20); do
    if curl -fsSL "$feed" -o "$work/served.xml" && cmp -s "$work/served.xml" "$out/appcast.xml"; then break; fi
    [[ "$attempt" == 20 ]] && fail "$feed does not serve the new appcast.xml yet. Rerun this script later."
    sleep 15
done
echo "The feed serves the signed appcast for $tag."
# curl prints 000 itself when it cannot connect; only its exit status needs to be ignored here.
code=$(curl --proto =https -sSL -o "$work/install.sh" -w '%{http_code}' "$served" || true)
if [[ "$code" == 404 ]]; then
    echo "$served answers 404: the platform has not pinned an installer commit yet."
    echo "Released $tag. Once the platform serves this commit's installer, rerun this script while"
    echo "origin/main is still $head, or check it by hand (README, Personal release procedure)."
    exit 0
fi
[[ "$code" == 200 ]] || fail "$served answered HTTP $code. Rerun this script later."
cmp -s "$work/install.sh" scripts/install-personal.sh \
    || fail "$served is not this commit's scripts/install-personal.sh. Ask the platform to pin $head."
# The served bytes, except that a copy in /Applications on this Mac is left alone.
mkdir "$work/home"
sed "s|^shared_dir=\"/Applications\"\$|shared_dir=\"$work/no-shared\"|" "$work/install.sh" > "$work/check.sh"
HOME="$work/home" sh < "$work/check.sh"
[[ "$(plutil -extract CFBundleShortVersionString raw "$work/home/Applications/remarp.app/Contents/Info.plist")" == "$version" ]] \
    || fail "The served installer did not install $version."
echo "Released $tag. Confirm a Sparkle update from the previous personal build on a second Mac."
