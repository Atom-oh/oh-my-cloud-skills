#!/bin/bash
# Local checks that need the core library, a compiled deck or WebKit. Not part of the
# release gate (scripts/build.sh runs the AppKit-only checks). Each check prints PASS,
# FAIL or SKIP <reason>; the script exits 1 if any check failed. A Swift harness (swift_check)
# that ends on a signal stops the script at once with FAIL, so a crash is never repeated.
set -uo pipefail
cd "$(dirname "$0")/.."
arch="$(uname -m)"
work="$(mktemp -d)"
failed=0
guards=false
[[ "${1:-}" == --update-guards ]] && guards=true
# Checks the update guards must run: a skip there is a failure, never a pass.
required=(RemoteCheck URLImportCheck RelayCheck PhoneRemoteCheck TranslationCheck HomeCheck HomeCheckFolders HomeCheckCovers)
result() { # name status [reason]
    local status="$2" reason="${3:-}"
    if [[ "$status" == SKIP && "$guards" == true && " ${required[*]} " == *" $1 "* ]]; then
        status=FAIL reason="skipped, but the update guards require it${reason:+: $reason}"
    fi
    printf '%-16s %s\n' "$1" "$status${reason:+ $reason}"
    [[ "$status" == FAIL ]] && failed=1
    return 0
}

# The sibling macOS build job runs cargo test (including viewer leases and block
# imports). This job links the release core into the AppKit and WebKit checks.
if ! MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --release --quiet --manifest-path core/Cargo.toml; then
    result core FAIL "cargo build"
    exit 1
fi
core=(-import-objc-header core/include/remarp_core.h core/target/release/libremarp_core.a)
export REMARP_LIBRARY="$work/library" REMARP_COMPILE_PY="$PWD/app/compile.py"

swift_check() { # name output sources... -- args...
    local name="$1" out="$work/$2"; shift 2
    local optimization=-Onone
    # Exercise the weak WebKit navigation delegate and customer snapshot at release optimization.
    if [[ "$name" == RemoteCheck ]]; then optimization=-O; fi
    local sources=() args=()
    while [[ $# -gt 0 && "$1" != -- ]]; do sources+=("$1"); shift; done
    [[ $# -gt 0 ]] && shift
    args=("$@")
    if ! xcrun swiftc "$optimization" -swift-version 5 -target "${arch}-apple-macosx13.0" -framework AppKit -framework WebKit \
            -framework AuthenticationServices -framework Security "${core[@]}" "${sources[@]}" -o "$out" >"$work/$name.build.log" 2>&1; then
        result "$name" FAIL "compile (see $work/$name.build.log)"
        grep -E "error|warning: unre" "$work/$name.build.log" | head -20
        return
    fi
    # Exit 3 means the check decided not to run here; its last line says why.
    local rc=0
    "$out" "${args[@]}" >"$work/$name.log" 2>&1 || rc=$?
    if [[ "$name" == HomeCheck && "$rc" == 0 ]]; then
        result HomeCheck PASS
        name=HomeCheckFolders
        local suite
        suite="$(uuidgen)"
        "$out" --write-folders "$suite" >"$work/$name.log" 2>&1 || rc=$?
        if [[ "$rc" == 0 ]]; then
            "$out" --read-folders "$suite" >>"$work/$name.log" 2>&1 || rc=$?
        fi
    fi
    if [[ "$rc" -gt 128 ]]; then
        # Killed by a signal (a crash): report it and run no further app checks, so one crash
        # does not repeat across the remaining windows and crash reports.
        result "$name" FAIL "terminated by signal $((rc - 128))"
        cat "$work/$name.log"
        echo "stopping: $name crashed; no further checks run (logs: $work)"
        # The fixture server of the remote checks, if it is running, goes with this run.
        [[ -n "${server:-}" ]] && { kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; }
        exit 1
    fi
    if [[ -n "${REMARP_EVIDENCE:-}" && "$name" == RemoteCheck ]]; then
        mkdir -p "$REMARP_EVIDENCE"
        cp "$work/$name.log" "$REMARP_EVIDENCE/RemoteCheck.log"
    fi
    if [[ "$name" == RehearsalCheck && "$rc" == 0 ]]; then
        grep -E '^(ok  |RehearsalCheck SKIP)' "$work/$name.log" || true
    fi
    # Diagnostic lines a check prints for the CI log (where rendered text was found, ...).
    grep -hE '^     (rendered box|slide switch)' "$work/$name.log" 2>/dev/null || true
    case "$rc" in
        0) result "$name" PASS ;;
        3) result "$name" SKIP "$(tail -1 "$work/$name.log")" ;;
        *)
            result "$name" FAIL
            cat "$work/$name.log"
            ;;
    esac
}

# The home's disk caches across a relaunch, independent of the HomeCheck result: two processes of
# the HomeCheck binary share one cache folder. Its "home metric" lines are fixture timings.
home_covers_check() {
    local out="$work/HomeCheck.app/Contents/MacOS/home-check" log="$work/HomeCheckCovers.log" rc=0
    local covers="$work/home-covers" metrics="${REMARP_EVIDENCE:+$REMARP_EVIDENCE/home}"
    if [[ ! -x "$out" ]]; then
        result HomeCheckCovers FAIL "HomeCheck did not compile"
        return
    fi
    CFFIXED_USER_HOME="$work/home-preferences" REMARP_LIBRARY="$work/home-library" \
        "$out" --covers cold "$covers" ${metrics:+"$metrics"} >"$log" 2>&1 || rc=$?
    if [[ "$rc" == 0 ]]; then
        CFFIXED_USER_HOME="$work/home-preferences" REMARP_LIBRARY="$work/home-library" \
            "$out" --covers warm "$covers" ${metrics:+"$metrics"} >>"$log" 2>&1 || rc=$?
    fi
    grep -hE '^     home metric' "$log" 2>/dev/null || true
    if [[ "$rc" -gt 128 ]]; then
        result HomeCheckCovers FAIL "terminated by signal $((rc - 128))"
        cat "$log"
        echo "stopping: HomeCheckCovers crashed; no further checks run (logs: $work)"
        exit 1
    fi
    if [[ "$rc" == 0 ]]; then
        result HomeCheckCovers PASS
    else
        result HomeCheckCovers FAIL
        cat "$log"
    fi
}

# The phone remote in the app. The binary runs inside a bundle with a test-only identifier and a
# home folder under $work, so defaults, caches and the library never reach the user's. It binds
# to loopback. Its power assertion is read from pmset for its own PID; a second run is killed
# with SIGKILL to show macOS drops the assertion when the app dies.
phone_remote_check() {
    local app="$work/PhoneRemoteCheck.app" log="$work/PhoneRemoteCheck.log"
    local id="studio.reactive.presenter.test.remote.$(uuidgen | tr '[:upper:]' '[:lower:]')"
    mkdir -p "$app/Contents/MacOS" "$work/home" "$PWD/build/screenshots"
    printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
        '<plist version="1.0"><dict>' \
        "<key>CFBundleIdentifier</key><string>$id</string>" \
        '<key>CFBundleExecutable</key><string>phone-remote-check</string>' \
        '<key>CFBundleName</key><string>PhoneRemoteCheck</string>' \
        '<key>CFBundlePackageType</key><string>APPL</string>' \
        '</dict></plist>' > "$app/Contents/Info.plist"
    if ! xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0" -framework AppKit -framework WebKit \
            -framework AuthenticationServices -framework Security "${core[@]}" "${app_sources[@]}" \
            tests/swift/PhoneRemoteCheck/main.swift -o "$app/Contents/MacOS/phone-remote-check" >"$work/PhoneRemoteCheck.build.log" 2>&1; then
        result PhoneRemoteCheck FAIL "compile (see $work/PhoneRemoteCheck.build.log)"
        grep -E "error:" "$work/PhoneRemoteCheck.build.log" | head -20
        return
    fi
    local bin="$app/Contents/MacOS/phone-remote-check" rc=0
    CFFIXED_USER_HOME="$work/home" "$bin" "$PWD/tests/fixtures/steps.remarp.md" "$PWD/build/screenshots" >"$log" 2>&1 || rc=$?
    if [[ "$rc" -ne 0 ]]; then result PhoneRemoteCheck FAIL; cat "$log"; return; fi
    # SIGKILL path: the assertion belongs to the killed PID only and is gone once it dies.
    local hold="$work/PhoneRemoteHold.log"
    CFFIXED_USER_HOME="$work/home" "$bin" --hold "$PWD/tests/fixtures/steps.remarp.md" >"$hold" 2>&1 &
    local pid=$!
    local waited=0
    for _ in $(seq 1 150); do grep -q '^READY\|^FAIL' "$hold" && break; sleep 0.2; waited=$((waited + 1)); done
    # Read pmset whole first: under pipefail, grep -q closing the pipe early fails the pipeline.
    local listed
    listed="$(pmset -g assertions)"
    if ! grep -q "^READY $pid" "$hold" || ! grep -q "pid $pid(.*PreventUserIdleDisplaySleep" <<<"$listed"; then
        kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
        local why="no READY after $((waited / 5)) s"
        grep -q '^READY\|^FAIL' "$hold" && why="no assertion listed for $pid"
        result PhoneRemoteCheck FAIL "held session: $why ($(tail -1 "$hold"))"; return
    fi
    kill -9 "$pid"; wait "$pid" 2>/dev/null
    sleep 1
    listed="$(pmset -g assertions)"
    if grep -q "pid $pid(" <<<"$listed"; then
        result PhoneRemoteCheck FAIL "an assertion outlived the killed app ($pid)"; return
    fi
    echo "ok   SIGKILL releases the assertion of pid $pid" >>"$log"
    result PhoneRemoteCheck PASS
}

# A deck site on 127.0.0.1 for the URL checks: the steps fixture compiled into $work/site and
# served by RemoteCheck/serve.py ($server, its base URL in $work/site.url). False, with the
# server stopped, when the deck does not compile or the server gives no URL.
start_site() {
    site="$work/site"
    mkdir -p "$site"
    local compiler="../../plugins/aws-content-plugin/skills/reactive-presentation/scripts/remarp_to_slides.py"
    python3 -B "$compiler" build tests/fixtures/steps.remarp.md -o "$site/deck" >"$work/site.log" 2>&1 || return 1
    # The same deck missing one file, the deck at the host root, a plain page, a PDF, foreign
    # decks (one to copy with its files) and a v1 deck with its framework. A step that fails
    # says so in site.log.
    if ! { cp -R "$site/deck" "$site/broken" && rm "$site/broken/common/deck-pen.css" &&
           cp -R "$site/deck/." "$site/" &&
           printf '<!doctype html><html><head><title>x</title></head><body>hi</body></html>' > "$site/plain.html" &&
           printf '%%PDF-1.4\n' > "$site/file.pdf" &&
           cp -R tests/fixtures/foreign "$site/foreign" &&
           cp -R tests/fixtures/fetched "$site/fetched" &&
           cp -R ../../tests/fixtures/remarp-v1/basic "$site/v1" &&
           mkdir -p "$site/v1/_fw" &&
           cp -R ../../plugins/aws-content-plugin/skills/reactive-presentation/framework/4.0 "$site/v1/_fw/"
         } 2>>"$work/site.log"; then
        echo "the fixture site's files could not be put in place" >>"$work/site.log"
        return 1
    fi
    python3 -B tests/swift/RemoteCheck/serve.py "$site" </dev/null >"$work/site.url" 2>>"$work/site.log" &
    server=$!
    # A fresh runner can take seconds to start Python: wait up to 30 s, or until the server exits.
    local tries=0
    while [[ ! -s "$work/site.url" ]] && kill -0 "$server" 2>/dev/null && (( tries < 150 )); do
        sleep 0.2; tries=$((tries + 1))
    done
    if [[ ! -s "$work/site.url" ]]; then
        if kill -0 "$server" 2>/dev/null; then
            echo "the fixture server gave no URL in 30 s" >>"$work/site.log"
        else
            echo "the fixture server exited before giving a URL" >>"$work/site.log"
        fi
        stop_site
        return 1
    fi
    echo "the fixture server answered at $(head -1 "$work/site.url") after $((tries * 2 / 10)) s" >>"$work/site.log"
}
stop_site() {
    [[ -n "${server:-}" ]] && { kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; }
    server=
    return 0
}

export REMARP_PRESENTER_JS="$PWD/app/presenter.js"
export REMARP_COMPAT_JS="$PWD/app/compat.js"
app_sources=()
while IFS= read -r file; do app_sources+=("$file"); done < <(find app/Sources -name '*.swift' ! -path '*/App/main.swift' | sort)
swift_check PresentationAssistCheck presentation-assist-check app/Sources/Core/*.swift tests/swift/PresentationAssistCheck/main.swift -- "$work"
swift_check EditFlowCheck edit-flow-check "${app_sources[@]}" tests/swift/EditFlowCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
page="$work/page"
cp -R tests/fixtures/page "$page"
REMARP_LIBRARY="$work/page-library" swift_check PageEditCheck page-edit-check "${app_sources[@]}" tests/swift/PageEditCheck/main.swift -- "$page"
swift_check RehearsalCheck rehearsal-check "${app_sources[@]}" tests/swift/RehearsalCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
# Live translation with a fake sound source and a fake platform: the switch, the captions on the
# slide and the controls beside every start.
mkdir -p "$work/translation-home"
CFFIXED_USER_HOME="$work/translation-home" REMARP_LIBRARY="$work/translation-library" swift_check TranslationCheck translation-check \
    "${app_sources[@]}" tests/swift/TranslationCheck/*.swift -- "$PWD/tests/fixtures/steps.remarp.md" "${REMARP_EVIDENCE:-$work/evidence}/translation"
# HTML pages Remarp did not build: edited in place (render and bytes before and after), and the
# app's own pen, from a test bundle so its mouse events reach its own windows only.
# REMARP_EVIDENCE=<dir> keeps their snapshots and measurements.
general="$work/general"
cp -R tests/fixtures/general "$general"
REMARP_LIBRARY="$work/general-library" swift_check GeneralHTMLCheck general-html-check "${app_sources[@]}" \
    tests/swift/GeneralHTMLCheck/main.swift -- "$general" ${REMARP_EVIDENCE:+"$REMARP_EVIDENCE"}
mkdir -p "$work/PenCheck.app/Contents/MacOS"
cp tests/swift/PenCheck/Info.plist "$work/PenCheck.app/Contents/Info.plist"
rm -rf "$general" && cp -R tests/fixtures/general "$general"
REMARP_LIBRARY="$work/pen-library" swift_check PenCheck PenCheck.app/Contents/MacOS/pen-check "${app_sources[@]}" \
    tests/swift/PenCheck/main.swift -- "$general" ${REMARP_EVIDENCE:+"$REMARP_EVIDENCE"}
# Picking text on the stage, multi-line editors and the live preview on synthetic decks, from a
# test bundle so its mouse events and screenshots are of its own window only.
mkdir -p "$work/EditSelectCheck.app/Contents/MacOS" "$work/edit-select"
cp tests/swift/EditSelectCheck/Info.plist "$work/EditSelectCheck.app/Contents/Info.plist"
REMARP_LIBRARY="$work/edit-select-library" swift_check EditSelectCheck EditSelectCheck.app/Contents/MacOS/edit-select-check \
    "${app_sources[@]}" tests/swift/EditSelectCheck/main.swift -- "$work/edit-select" ${REMARP_EVIDENCE:+"$REMARP_EVIDENCE/edit-select"}
# HomeCheck runs as a regular app and activates its test window for the mouse/keyboard checks.
# The home in each state (signed out and in, narrow, offline, system dark mode), drawn by AppKit
# into PNGs with their measurements: kept under REMARP_EVIDENCE/home, else in the logs folder.
mkdir -p "$work/HomeCheck.app/Contents/MacOS" "$work/home-preferences"
cp tests/swift/HomeCheck/Info.plist "$work/HomeCheck.app/Contents/Info.plist"
CFFIXED_USER_HOME="$work/home-preferences" REMARP_LIBRARY="$work/home-library" swift_check HomeCheck HomeCheck.app/Contents/MacOS/home-check "${app_sources[@]}" tests/swift/HomeCheck/main.swift tests/swift/HomeCheck/CoverCacheCheck.swift -- \
    "${REMARP_EVIDENCE:-$work/evidence}/home"
home_covers_check

swift_check RemoteProtocolCheck remote-protocol-check app/Sources/Remote/*.swift tests/swift/RemoteProtocolCheck/main.swift -- loopback
phone_remote_check
swift_check RelayCheck relay-check "${app_sources[@]}" tests/swift/RelayCheck/*.swift -- "$PWD/build/screenshots"

if [[ "$guards" == true ]]; then
    # RemoteCheck (URL decks: opening, reloading, recents and the launch restore racing the home)
    # on the loopback deck site. A site that cannot be prepared fails the guards.
    if start_site; then
        swift_check RemoteCheck remote-check "${app_sources[@]}" tests/swift/RelayCheck/RelayFixtures.swift tests/swift/RemoteCheck/main.swift -- "$(head -1 "$work/site.url")" "$site/deck/default.html"
        # A deck opened by address copied with its same-origin files (design kept), on the same site.
        REMARP_LIBRARY="$work/url-import-library" swift_check URLImportCheck url-import-check "${app_sources[@]}" \
            tests/swift/URLImportCheck/main.swift -- "$(head -1 "$work/site.url")"
        stop_site
    else
        result RemoteCheck FAIL "could not prepare the fixture site (see $work/site.log)"
        result URLImportCheck FAIL "could not prepare the fixture site"
        cat "$work/site.log" 2>/dev/null
    fi
    echo "logs: $work"
    exit "$failed"
fi

REMARP_LIBRARY="$work/core-library" swift_check CoreCheck core-check app/Sources/Core/*.swift tests/swift/CoreCheck/main.swift -- "$PWD/tests/example.remarp.md"

web=(app/Sources/Core/*.swift app/Sources/Web/*.swift)
swift_check PresenterCheck presenter-check "${web[@]}" tests/swift/PresenterCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
swift_check ThumbCheck thumb-check "${web[@]}" app/Sources/Main/ThumbnailRenderer.swift tests/swift/ThumbCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
swift_check ScreenshotCheck screenshot-check "${app_sources[@]}" tests/swift/ScreenshotCheck/main.swift -- \
    "$PWD/tests/fixtures/steps.remarp.md" "$PWD/build/screenshots"
swift_check StageKeysCheck stage-keys-check "${app_sources[@]}" tests/swift/StageKeysCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
if scripts/auth-check.sh >"$work/auth-check.log" 2>&1; then result AuthCheck PASS
else result AuthCheck FAIL "$(tail -5 "$work/auth-check.log" | tr '\n' ' ')"; fi
if start_site; then
    swift_check RemoteCheck remote-check "${app_sources[@]}" tests/swift/RelayCheck/RelayFixtures.swift tests/swift/RemoteCheck/main.swift -- "$(head -1 "$work/site.url")" "$site/deck/default.html"
    swift_check NotesEditCheck notes-edit-check "${app_sources[@]}" tests/swift/NotesEditCheck/main.swift -- \
        "$PWD/tests/fixtures/steps.remarp.md" "$site/deck/default.html"
    swift_check ForeignDeckCheck foreign-deck-check "${app_sources[@]}" tests/swift/ForeignDeckCheck/main.swift -- "$(head -1 "$work/site.url")" "$PWD/tests/fixtures/foreign"
    REMARP_LIBRARY="$work/url-import-library" swift_check URLImportCheck url-import-check "${app_sources[@]}" \
        tests/swift/URLImportCheck/main.swift -- "$(head -1 "$work/site.url")"
    stop_site
else
    result RemoteCheck SKIP "could not prepare the fixture site (see $work/site.log)"
    result URLImportCheck SKIP "could not prepare the fixture site"
    result NotesEditCheck SKIP "could not prepare the fixture site"
    result ForeignDeckCheck SKIP "could not prepare the fixture site"
fi
# Optional: a real deck with scenes and workshop assets (REMARP_EXTRA_DECK=<.md or .html>).
if [[ -n "${REMARP_EXTRA_DECK:-}" ]]; then
    swift_check PresenterDeck presenter-deck "${web[@]}" tests/swift/PresenterCheck/main.swift -- "$REMARP_EXTRA_DECK"
else
    result PresenterDeck SKIP "set REMARP_EXTRA_DECK to check a real deck"
fi

echo "logs: $work"
exit "$failed"
