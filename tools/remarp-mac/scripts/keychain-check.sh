#!/bin/bash
# Checks KeychainStore's silent paths against the real Security framework: a temporary keychain,
# synthetic tokens, and two ad hoc builds of one probe (the item's creator and another build that
# its access list does not name). CI only, because it replaces the runner user's keychain search
# list and default keychain for the run (restored on exit). Exits non-zero when a check fails.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${CI:-}" != true || "${REMARP_KEYCHAIN_CI:-}" != 1 ]]; then
    echo "KeychainCheck SKIP: CI only (CI=true and REMARP_KEYCHAIN_CI=1 on a disposable runner)"
    exit 0
fi
arch="$(uname -m)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if ! xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0" -framework Security \
        app/Sources/Core/Keychain.swift tests/swift/KeychainCheck/main.swift -o "$work/writer" >"$work/build.log" 2>&1; then
    cat "$work/build.log"
    echo "KeychainCheck FAIL compile"
    exit 1
fi
cp "$work/writer" "$work/reader"
codesign --force --sign - --identifier studio.reactive.keychain-check.writer "$work/writer"
codesign --force --sign - --identifier studio.reactive.keychain-check.reader "$work/reader"

keychain="$work/check.keychain-db"
unlock_word="$(uuidgen)"  # random, for this temporary keychain only
unquote() { sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'; }
saved_list=()
while IFS= read -r line; do saved_list+=("$line"); done < <(security list-keychains -d user | unquote)
saved_default="$(security default-keychain -d user 2>/dev/null | unquote || true)"
restore() {
    if [[ "${#saved_list[@]}" -gt 0 ]]; then security list-keychains -d user -s "${saved_list[@]}" || true; fi
    if [[ -n "$saved_default" ]]; then security default-keychain -d user -s "$saved_default" || true; fi
    security delete-keychain "$keychain" 2>/dev/null || true
    rm -rf "$work"
}
trap restore EXIT
security create-keychain -p "$unlock_word" "$keychain"
security set-keychain-settings "$keychain"
security unlock-keychain -p "$unlock_word" "$keychain"
security list-keychains -d user -s "$keychain"
security default-keychain -d user -s "$keychain"

# A dialog nobody answers would block; the alarm turns that into a failure (exit 142).
bounded() { local seconds="$1"; shift; perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$seconds" "$@"; }
failed=0
expect() { # description expected-prefix probe args...
    local what="$1" want="$2" out rc=0
    shift 2
    out="$(bounded 20 "$@" 2>&1)" || rc=$?
    if [[ "$rc" == 142 ]]; then
        echo "FAIL $what: no answer in 20 s (a dialog was waiting)"
        failed=1
    elif [[ "$rc" == 0 && "$out" == "$want"* && "$out" == *" interaction:restored" ]]; then
        echo "PASS $what ($out)"
    else
        echo "FAIL $what: $out (exit $rc)"
        failed=1
    fi
}
note() { # description probe args...: printed for the log, asserted only not to block
    local what="$1" out rc=0
    shift
    out="$(bounded 10 "$@" 2>&1)" || rc=$?
    if [[ "$rc" == 142 ]]; then echo "NOTE $what: waited for a dialog (stopped after 10 s)"; else echo "NOTE $what: $out (exit $rc)"; fi
}

host="keychain-check.invalid"
expect "the creating build stores a synthetic token" "saved" "$work/writer" save "$host" synthetic-1
expect "the creating build reads it silently" "found:synthetic-1" "$work/writer" load "$host"
expect "another build gets no dialog and a refusal, not a missing item" "unavailable:" "$work/reader" load "$host"
expect "a missing item reads as missing" "missing" "$work/reader" load other.invalid
expect "a silent read leaves interaction off when it was off" "found:synthetic-1" "$work/writer" load "$host" --start-disallowed
security lock-keychain "$keychain"
expect "a locked keychain fails a silent read without an unlock dialog" "unavailable:" "$work/writer" load "$host"
expect "a locked keychain refuses a silent write without a dialog" "refused:" "$work/writer" save "$host" synthetic-2
security unlock-keychain -p "$unlock_word" "$keychain"
expect "the refused accesses kept the stored token" "found:synthetic-1" "$work/writer" load "$host"
note "another build writing silently" "$work/reader" save "$host" synthetic-3
note "another build deleting silently" "$work/reader" delete "$host"
expect "the creating build deletes silently" "deleted" "$work/writer" delete "$host"
# Last, so a dialog it leaves on screen cannot affect another step: without the silent flag the
# other build would need the user.
expect "the creating build stores a synthetic token again" "saved" "$work/writer" save "$host" synthetic-4
note "another build reading with dialogs allowed (control)" "$work/reader" load "$host" --interactive
if [[ "$failed" == 0 ]]; then echo "KeychainCheck PASS"; else echo "KeychainCheck FAIL"; exit 1; fi
