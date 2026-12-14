#!/bin/bash
# Install or update the remarp Mac app from the newest published GitHub release.
#
#   curl -fsSL https://raw.githubusercontent.com/Atom-oh/oh-my-cloud-skills/main/tools/remarp-mac/scripts/install.sh | bash
#
# Options (environment):
#   REMARP_VERSION=0.2.0   install that release (tag remarp-v0.2.0) instead of the newest
#   REMARP_DEST=<folder>   install into this folder (default /Applications, or ~/Applications
#                          when /Applications is not writable)
# The download is checked against the release's SHA256SUMS before anything is replaced.
set -euo pipefail

api="${REMARP_API:-https://api.github.com/repos/Atom-oh/oh-my-cloud-skills/releases?per_page=100}"
asset="remarp-macos-arm64.zip"
# Pin the public Developer ID team here before the first notarized release.
team_id=""

fail() { printf 'remarp install: %s\n' "$1" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail "remarp is a macOS app."
[ "$(uname -m)" = arm64 ] || fail "this build is for Apple Silicon (arm64) Macs only."

if [ -n "${REMARP_DEST:-}" ]; then
  dest="$REMARP_DEST"
elif [ -w /Applications ]; then
  dest=/Applications
else
  dest="$HOME/Applications"
fi
mkdir -p "$dest"

work="$(mktemp -d "${TMPDIR:-/tmp}/remarp-install.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

curl -fsSL -H 'Accept: application/vnd.github+json' "$api" -o "$work/releases.json" \
  || fail "could not read the release list ($api)."

# Pick the release with JavaScript for Automation, which every Mac has (no jq or Python needed).
# Prints: tag, then the ZIP URL, then the SHA256SUMS URL (empty when missing).
picked="$(osascript -l JavaScript - "$work/releases.json" "${REMARP_VERSION:-}" "$asset" <<'JXA'
function run(argv) {
  const text = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null).js;
  const wanted = argv[1] ? "remarp-v" + argv[1] : null;
  const release = JSON.parse(text).find(r => !r.draft && !r.prerelease &&
    /^remarp-v[0-9]+\.[0-9]+\.[0-9]+$/.test(r.tag_name) && (!wanted || r.tag_name === wanted));
  if (!release) return "";
  const url = name => (release.assets.find(a => a.name === name) || {}).browser_download_url || "";
  return [release.tag_name, url(argv[2]), url("SHA256SUMS")].join("\n");
}
JXA
)" || fail "could not read the release list."

[ -n "$picked" ] || fail "No published remarp release${REMARP_VERSION:+ named remarp-v$REMARP_VERSION} was found."
tag="$(sed -n 1p <<<"$picked")"
zip_url="$(sed -n 2p <<<"$picked")"
sums_url="$(sed -n 3p <<<"$picked")"
[ -n "$zip_url" ] || fail "release $tag has no $asset."
[ -n "$sums_url" ] || fail "release $tag has no SHA256SUMS, so the download cannot be checked."

printf 'Downloading remarp %s…\n' "${tag#remarp-v}"
curl -fsSL "$zip_url" -o "$work/$asset" || fail "could not download $asset."
curl -fsSL "$sums_url" -o "$work/SHA256SUMS" || fail "could not download SHA256SUMS."
expected="$(awk -v f="$asset" '$2 == f { print $1 }' "$work/SHA256SUMS")"
actual="$(shasum -a 256 "$work/$asset" | awk '{ print $1 }')"
[ -n "$expected" ] && [ "$expected" = "$actual" ] \
  || fail "SHA-256 of $asset does not match SHA256SUMS; nothing was installed."

mkdir "$work/unpacked"
ditto -x -k "$work/$asset" "$work/unpacked"
[ -d "$work/unpacked/remarp.app/Contents" ] || fail "$asset does not contain remarp.app."

# Older releases were ad hoc signed. Require the notarized distribution from 0.3.0 onward.
case "$tag" in
  remarp-v0.[012].*) ;;
  *)
    app="$work/unpacked/remarp.app"
    codesign --verify --deep --strict -R='identifier "studio.reactive.presenter" and anchor apple generic' "$app" \
      || fail "Invalid Remarp signature."
    [[ "$team_id" =~ ^[A-Z0-9]{10}$ ]] || fail "Missing Remarp Developer ID team pin."
    codesign --verify -R="certificate leaf[subject.OU] = \"$team_id\"" "$app" \
      || fail "Unexpected Remarp signing team."
    spctl --assess --type execute "$app" || fail "Gatekeeper rejected Remarp."
    [ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "${tag#remarp-v}" ] \
      || fail "Version mismatch."
    ;;
esac

if pgrep -xq remarp 2>/dev/null && [ -z "${REMARP_DEST:-}" ]; then
  fail "remarp is running. Quit it and run the installer again."
fi

# Replace the app; put the old one back if the move fails.
if [ -e "$dest/remarp.app" ]; then
  mv "$dest/remarp.app" "$work/previous.app"
fi
if ! mv "$work/unpacked/remarp.app" "$dest/remarp.app"; then
  [ -e "$work/previous.app" ] && mv "$work/previous.app" "$dest/remarp.app"
  fail "could not write $dest/remarp.app."
fi
case "$tag" in
  remarp-v0.[012].*) xattr -dr com.apple.quarantine "$dest/remarp.app" 2>/dev/null || true ;;
esac

printf 'Installed remarp %s in %s\n' "${tag#remarp-v}" "$dest/remarp.app"
if ! xcode-select -p >/dev/null 2>&1 && ! [ -x /opt/homebrew/bin/python3 ]; then
  printf 'Note: opening Markdown decks needs python3 (xcode-select --install, or brew install python).\n'
  printf '      Built HTML decks and URLs open without it.\n'
fi
printf 'Open it with: open "%s"\n' "$dest/remarp.app"
