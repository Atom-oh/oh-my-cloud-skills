#!/bin/sh
# Install or update remarp for Apple Silicon from the personal channel (no Apple developer
# account). The platform is to serve this file unchanged, from a pinned commit, at
# https://presentation.atomai.click/mac/install.sh, which answers 404 until a commit is pinned.
# Until the first personal release is published the script stops before downloading anything.
#
# Plain POSIX sh with tools every Mac has (curl, osascript, codesign, ditto, plutil, shasum);
# no gh, jq, Python or developer tools, and no GitHub sign-in. The ZIP comes only from a
# remarp-personal-vX.Y.Z GitHub release of Atom-oh/oh-my-cloud-skills. Afterwards the app
# updates itself from the personal Sparkle feed, which is separate from the notarized channel
# (scripts/install.sh).
#
# The trust anchor is in this file, not in the release: the app must be signed by the pinned
# "Remarp Personal" self-signed certificate and carry the pinned personal Sparkle key and feed.
# A release whose assets were replaced cannot satisfy it. The ZIP must also match GitHub's
# digest and the release's SHA256SUMS. Nothing removes quarantine or other system attributes,
# and the app is not notarized, so this channel does not ask Gatekeeper.
#
# The constants below are the pins. tests/test_install_personal.py checks the shipped values.
set -u
releases_api="https://api.github.com/repos/Atom-oh/oh-my-cloud-skills/releases?per_page=100"
download_base="https://github.com/Atom-oh/oh-my-cloud-skills/releases/download"
feed_url="https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-personal/appcast.xml"
bundle_id="studio.reactive.presenter"
# The "Remarp Personal" certificate's SHA-1 and the remarp-personal Sparkle public key.
signer_sha1="B9E8B208DED5EB7B3257368E3BD49E140580B12B"
sparkle_key="qKQiBmFM8mu+nrqFLNRvh7dUXEemKAoKU/mzI/evaL0="
min_version="0.3.1"
shared_dir="/Applications"
curl_protocols="=https"
asset="remarp-macos-arm64.zip"

say() { printf '%s\n' "$*"; }
fail() { printf 'remarp install: %s\n' "$*" >&2; exit 1; }

# True when version $1 >= version $2 (dot-separated integers).
version_ge() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    n = split(a, x, "."); m = split(b, y, "."); k = n > m ? n : m
    for (i = 1; i <= k; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 }
    exit 0 }'
}

plist_value() { plutil -extract "$1" raw -o - "$2" 2>/dev/null; }

fetch() {
  curl --proto "$curl_protocols" --proto-redir "$curl_protocols" -fsSL --retry 3 "$1" -o "$2"
}

# >>> trust: the personal signature policy, checked again by scripts/release-personal.sh.
# verify_pins runs before any download, so an unpinned installer fetches nothing.
verify_pins() {
  printf '%s' "$signer_sha1" | grep -Eq '^[0-9A-F]{40}$' || fail "Missing Remarp Personal certificate pin."
}

verify_trust() {
  printf '%s' "$signer_sha1" | grep -Eq '^[0-9A-F]{40}$' || fail "Missing Remarp Personal certificate pin."
  codesign --verify --deep --strict -R="identifier \"$bundle_id\" and certificate leaf = H\"$signer_sha1\"" "$1" \
    || fail "remarp is not signed with the pinned Remarp Personal certificate; nothing was installed."
}
# <<< trust

# A process running from inside the given bundle (the app, or Sparkle's helpers).
running_from() {
  real="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
  ps -axww -o comm= | grep -Fq -e "$1/Contents/" -e "$real/Contents/"
}

cleanup() {
  status=$?
  trap - EXIT HUP INT TERM
  # An interrupted swap leaves the previous app aside: put it back. Only the lock holder swaps.
  if [ "${locked:-}" = 1 ] && [ -d "$previous" ] && [ ! -e "$app_path" ]; then
    mv "$previous" "$app_path" && printf 'remarp install: the previous remarp was put back.\n' >&2
  fi
  [ -n "${stage:-}" ] && rm -rf "$stage"
  [ "${locked:-}" = 1 ] && rm -rf "$lock"
  exit "$status"
}

take_lock() {
  if ! mkdir "$lock" 2>/dev/null; then
    owner="$(cat "$lock/pid" 2>/dev/null || true)"
    # A live owner holds the lock; one older than an hour is a crashed run whose PID was reused.
    # A lock without a PID yet belongs to a run that is just starting, unless it is a minute old.
    case "$owner" in
      ''|*[!0-9]*) [ -n "$(find "$lock" -maxdepth 0 -mmin +1)" ] || fail "another remarp install is starting." ;;
      *) if ps -p "$owner" >/dev/null 2>&1 && [ -z "$(find "$lock" -maxdepth 0 -mmin +60)" ]; then
           fail "another remarp install (process $owner) is running."
         fi ;;
    esac
    rm -rf "$lock"
    mkdir "$lock" || fail "could not lock $dest."
  fi
  locked=1
  echo $$ > "$lock/pid"
}

# A previous run that stopped between its two renames: keep whichever copy is whole.
recover() {
  [ -d "$previous" ] || return 0
  if [ ! -e "$app_path" ]; then
    mv "$previous" "$app_path" || fail "could not restore $previous."
    say "Restored the remarp that an interrupted install had set aside."
  elif codesign --verify --deep --strict "$app_path" 2>/dev/null; then
    rm -rf "$previous"
  else
    mv "$app_path" "$stage/incomplete.app" || fail "could not move the incomplete $app_path aside."
    if ! mv "$previous" "$app_path"; then
      mv "$stage/incomplete.app" "$app_path"
      fail "could not restore $previous."
    fi
    say "Restored the remarp that an interrupted install had set aside."
  fi
}

main() {
  [ "$(uname -s)" = Darwin ] || fail "remarp is a macOS app."
  # hw.optional.arm64 is 1 on Apple Silicon, also in a shell running under Rosetta.
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ] \
    || fail "this build is for Apple Silicon (arm64) Macs only."
  os="$(sw_vers -productVersion)"
  version_ge "$os" 13.0 || fail "remarp needs macOS 13 or later (this Mac runs $os)."
  [ -n "${HOME:-}" ] && [ -d "$HOME" ] || fail "HOME is not set."
  verify_pins
  printf '%s' "$sparkle_key" | grep -Eq '^[A-Za-z0-9+/]{43}=$' || fail "Missing Remarp Sparkle public key pin."

  # Update a copy where it is: ~/Applications first, else a writable /Applications copy.
  dest="$HOME/Applications"
  if [ ! -e "$dest/remarp.app" ] && [ -d "$shared_dir/remarp.app" ] && [ -w "$shared_dir" ]; then
    dest="$shared_dir"
  fi
  app_path="$dest/remarp.app"
  previous="$dest/.remarp-previous.app"
  lock="$dest/.remarp-install.lock"
  mkdir -p "$dest" || fail "could not create $dest."
  [ ! -L "$app_path" ] || fail "$app_path is a symbolic link; remove it and run the installer again."

  trap cleanup EXIT
  trap 'exit 130' HUP INT TERM
  take_lock
  for leftover in "$dest"/.remarp-staging.*; do
    [ -d "$leftover" ] && rm -rf "$leftover"
  done
  # Staging lives beside the app so both renames stay on one volume.
  stage="$(mktemp -d "$dest/.remarp-staging.XXXXXXXX")" || fail "could not create a staging folder in $dest."
  recover

  if [ -d "$app_path" ]; then
    installed_id="$(plist_value CFBundleIdentifier "$app_path/Contents/Info.plist" || true)"
    [ "$installed_id" = "$bundle_id" ] \
      || fail "$app_path is not remarp ($installed_id); move it away and run the installer again."
    # An Apple-signed copy (the notarized channel) updates itself; do not move it to this channel.
    if codesign --verify -R="anchor apple generic" "$app_path" 2>/dev/null; then
      fail "$app_path is signed by an Apple-issued certificate, like the notarized remarp, which updates itself. Nothing was changed."
    fi
  fi

  code="$(curl --proto "$curl_protocols" --proto-redir "$curl_protocols" -sSL --retry 3 -H 'Accept: application/vnd.github+json' \
    -o "$stage/releases.json" -w '%{http_code}' "$releases_api")" \
    || fail "could not reach GitHub ($releases_api)."
  case "$code" in
    200) ;;
    403|429) fail "GitHub's API rate limit for this network is used up (HTTP $code). Try again in an hour." ;;
    *) fail "GitHub answered HTTP $code for the release list." ;;
  esac

  # JavaScript for Automation ships with every Mac. Prints: tag, ZIP digest, "sums" when present.
  picked="$(osascript -l JavaScript - "$stage/releases.json" "$min_version" "$asset" <<'JXA'
function run(argv) {
  const text = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null).js;
  const releases = JSON.parse(text);
  if (!Array.isArray(releases)) return "error";
  const floor = argv[1].split(".").map(Number);
  const compare = (a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
  let best = null;
  for (const release of releases) {
    const match = /^remarp-personal-v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/.exec(release.tag_name || "");
    if (!match || release.draft !== false || release.prerelease !== false) continue;
    const version = match.slice(1).map(Number);
    if (compare(version, floor) >= 0 && (!best || compare(version, best.version) > 0)) best = { version, release };
  }
  if (!best) return "";
  const find = name => (best.release.assets || []).find(a => a.name === name);
  const zip = find(argv[2]);
  return [best.release.tag_name, (zip && zip.digest) || "", find("SHA256SUMS") ? "sums" : ""].join("\n");
}
JXA
)" || fail "could not read the release list."
  [ "$picked" != error ] || fail "the release list from GitHub is not in the expected form."
  [ -n "$picked" ] || fail "No personal remarp release has been published yet (remarp-personal-v$min_version or later). Nothing was downloaded or changed; keep using the remarp you have."
  tag="$(printf '%s\n' "$picked" | sed -n 1p)"
  digest="$(printf '%s\n' "$picked" | sed -n 2p)"
  sums="$(printf '%s\n' "$picked" | sed -n 3p)"
  version="${tag#remarp-personal-v}"
  case "$digest" in
    sha256:*) digest="${digest#sha256:}" ;;
    *) fail "release $tag has no $asset with a GitHub digest." ;;
  esac
  [ "$sums" = sums ] || fail "release $tag has no SHA256SUMS, so the download cannot be checked."

  if [ -d "$app_path" ]; then
    installed="$(plist_value CFBundleShortVersionString "$app_path/Contents/Info.plist" || true)"
    if [ -n "$installed" ] && version_ge "$installed" "$version"; then
      if [ "$installed" = "$version" ]; then
        say "remarp $installed is installed and up to date in $app_path."
      else
        say "remarp $installed in $app_path is newer than the latest personal release $version; nothing was changed."
      fi
      exit 0
    fi
  fi

  say "Downloading remarp $version from $download_base/$tag/…"
  fetch "$download_base/$tag/$asset" "$stage/$asset" || fail "could not download $asset."
  fetch "$download_base/$tag/SHA256SUMS" "$stage/SHA256SUMS" || fail "could not download SHA256SUMS."
  actual="$(shasum -a 256 "$stage/$asset" | awk '{ print $1 }')"
  listed="$(awk -v f="$asset" '$2 == f || $2 == "*" f { print $1; exit }' "$stage/SHA256SUMS")"
  [ "$actual" = "$digest" ] || fail "$asset does not match GitHub's digest; nothing was installed."
  [ "$actual" = "$listed" ] || fail "SHA-256 of $asset does not match SHA256SUMS; nothing was installed."

  mkdir "$stage/unpacked"
  ditto -x -k "$stage/$asset" "$stage/unpacked" || fail "could not unpack $asset."
  [ "$(ls -A "$stage/unpacked")" = remarp.app ] || fail "$asset does not hold only remarp.app."
  new="$stage/unpacked/remarp.app"
  info="$new/Contents/Info.plist"
  [ "$(plist_value CFBundleIdentifier "$info")" = "$bundle_id" ] || fail "unexpected bundle identifier in $asset."
  [ "$(plist_value CFBundleShortVersionString "$info")" = "$version" ] || fail "$asset is not version $version."
  plist_value CFBundleVersion "$info" | grep -Eq '^[1-9][0-9]*$' || fail "$asset has no build number."
  [ "$(plist_value SUFeedURL "$info")" = "$feed_url" ] || fail "$asset does not use the personal update feed."
  printf '%s' "$sparkle_key" | grep -Eq '^[A-Za-z0-9+/]{43}=$' || fail "Missing Remarp Sparkle public key pin."
  [ "$(plist_value SUPublicEDKey "$info")" = "$sparkle_key" ] || fail "$asset carries an unexpected update key."
  [ -d "$new/Contents/Frameworks/Sparkle.framework" ] || fail "$asset has no updater."
  needs="$(plist_value LSMinimumSystemVersion "$info" || echo 13.0)"
  version_ge "$os" "$needs" || fail "remarp $version needs macOS $needs (this Mac runs $os)."
  executable="$(plist_value CFBundleExecutable "$info")"
  file -b "$new/Contents/MacOS/$executable" | grep -q arm64 || fail "$asset is not built for Apple Silicon."
  verify_trust "$new"

  running_from "$app_path" && fail "remarp is running from $app_path. Quit it and run the installer again."
  if [ -e "$app_path" ]; then
    mv "$app_path" "$previous" || fail "could not move the installed remarp aside."
  fi
  if [ -e "$app_path" ] || ! mv "$new" "$app_path"; then
    fail "could not write $app_path."
  fi
  if ! (verify_trust "$app_path"); then
    mv "$app_path" "$stage/rejected.app"
    fail "the installed copy did not verify."
  fi
  rm -rf "$previous" || say "Could not remove $previous; move it to the Trash."

  say "Installed remarp $version in $app_path"
  say "Settings and working copies in ~/Library and the sign-in in Keychain were not touched."
  if [ "$dest" != "$shared_dir" ] && [ -d "$shared_dir/remarp.app" ]; then
    say "Another copy remains at $shared_dir/remarp.app. Keep one: quit the copy you do not use and move it to the Trash."
  fi
  if ! xcode-select -p >/dev/null 2>&1 && ! [ -x /opt/homebrew/bin/python3 ]; then
    say "Note: opening Markdown decks needs python3 (xcode-select --install, or brew install python)."
    say "      Built HTML decks and URLs open without it."
  fi
  say "Open it with: open \"$app_path\""
}

# Nothing runs until the whole script has arrived, and no command reads the piped script.
main "$@" </dev/null
