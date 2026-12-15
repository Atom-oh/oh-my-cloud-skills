#!/bin/bash
# Local checks that need the core library, a compiled deck or WebKit. Not part of the
# release gate (scripts/build.sh runs the AppKit-only checks). Each check prints PASS,
# FAIL or SKIP <reason>; the script exits 1 if any check failed.
set -uo pipefail
cd "$(dirname "$0")/.."
arch="$(uname -m)"
work="$(mktemp -d)"
failed=0
result() { # name status [reason]
    printf '%-16s %s\n' "$1" "$2${3:+ $3}"
    [[ "$2" == FAIL ]] && failed=1
    return 0
}

if ! MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --release --quiet --manifest-path core/Cargo.toml; then
    result core FAIL "cargo build"
    exit 1
fi
core=(-import-objc-header core/include/remarp_core.h core/target/release/libremarp_core.a)
export REMARP_LIBRARY="$work/library" REMARP_COMPILE_PY="$PWD/app/compile.py"

swift_check() { # name output sources... -- args...
    local name="$1" out="$work/$2"; shift 2
    local sources=() args=()
    while [[ $# -gt 0 && "$1" != -- ]]; do sources+=("$1"); shift; done
    [[ $# -gt 0 ]] && shift
    args=("$@")
    if ! xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0" -framework AppKit -framework WebKit \
            -framework AuthenticationServices -framework Security "${core[@]}" "${sources[@]}" -o "$out" >"$work/$name.build.log" 2>&1; then
        result "$name" FAIL "compile (see $work/$name.build.log)"
        return
    fi
    # Exit 3 means the check decided not to run here; its last line says why.
    local rc=0
    "$out" "${args[@]}" >"$work/$name.log" 2>&1 || rc=$?
    case "$rc" in
        0) result "$name" PASS ;;
        3) result "$name" SKIP "$(tail -1 "$work/$name.log")" ;;
        *)
            result "$name" FAIL
            cat "$work/$name.log"
            ;;
    esac
}

export REMARP_PRESENTER_JS="$PWD/app/presenter.js"
export REMARP_COMPAT_JS="$PWD/app/compat.js"
app_sources=()
while IFS= read -r file; do app_sources+=("$file"); done < <(find app/Sources -name '*.swift' ! -path '*/App/main.swift' | sort)
swift_check EditFlowCheck edit-flow-check "${app_sources[@]}" tests/swift/EditFlowCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
page="$work/page"
cp -R tests/fixtures/page "$page"
REMARP_LIBRARY="$work/page-library" swift_check PageEditCheck page-edit-check "${app_sources[@]}" tests/swift/PageEditCheck/main.swift -- "$page"
swift_check RehearsalCheck rehearsal-check "${app_sources[@]}" tests/swift/RehearsalCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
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

if [[ "${1:-}" == --update-guards ]]; then
    echo "logs: $work"
    exit "$failed"
fi

swift_check CoreCheck core-check app/Sources/Core/*.swift tests/swift/CoreCheck/main.swift -- "$PWD/tests/example.remarp.md"

web=(app/Sources/Core/*.swift app/Sources/Web/*.swift)
swift_check PresenterCheck presenter-check "${web[@]}" tests/swift/PresenterCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
swift_check ThumbCheck thumb-check "${web[@]}" app/Sources/Main/ThumbnailRenderer.swift tests/swift/ThumbCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
swift_check ScreenshotCheck screenshot-check "${app_sources[@]}" tests/swift/ScreenshotCheck/main.swift -- \
    "$PWD/tests/fixtures/steps.remarp.md" "$PWD/build/screenshots"
swift_check StageKeysCheck stage-keys-check "${app_sources[@]}" tests/swift/StageKeysCheck/main.swift -- "$PWD/tests/fixtures/steps.remarp.md"
if scripts/auth-check.sh >"$work/auth-check.log" 2>&1; then result AuthCheck PASS
else result AuthCheck FAIL "$(tail -5 "$work/auth-check.log" | tr '\n' ' ')"; fi
# A deck site on 127.0.0.1 for the URL checks.
site="$work/site"
mkdir -p "$site"
compiler="../../plugins/aws-content-plugin/skills/reactive-presentation/scripts/remarp_to_slides.py"
if python3 -B "$compiler" build tests/fixtures/steps.remarp.md -o "$site/deck" >"$work/site.log" 2>&1; then
    cp -R "$site/deck" "$site/broken" && rm "$site/broken/common/deck-pen.css"
    cp -R "$site/deck/." "$site/"   # the same deck at the host root
    printf '<!doctype html><html><head><title>x</title></head><body>hi</body></html>' > "$site/plain.html"
    printf '%%PDF-1.4\n' > "$site/file.pdf"
    cp -R tests/fixtures/foreign "$site/foreign"
    cp -R ../../tests/fixtures/remarp-v1/basic "$site/v1"
    mkdir -p "$site/v1/_fw"
    cp -R ../../plugins/aws-content-plugin/skills/reactive-presentation/framework/4.0 "$site/v1/_fw/"
    python3 -B tests/swift/RemoteCheck/serve.py "$site" </dev/null >"$work/site.url" 2>>"$work/site.log" &
    server=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$work/site.url" ]] && break; sleep 0.2; done
    swift_check RemoteCheck remote-check "${app_sources[@]}" tests/swift/RemoteCheck/main.swift -- "$(head -1 "$work/site.url")"
    swift_check NotesEditCheck notes-edit-check "${app_sources[@]}" tests/swift/NotesEditCheck/main.swift -- \
        "$PWD/tests/fixtures/steps.remarp.md" "$site/deck/default.html"
    swift_check ForeignDeckCheck foreign-deck-check "${app_sources[@]}" tests/swift/ForeignDeckCheck/main.swift -- "$(head -1 "$work/site.url")" "$PWD/tests/fixtures/foreign"
    kill "$server" 2>/dev/null; wait "$server" 2>/dev/null
else
    result RemoteCheck SKIP "could not compile the fixture site (see $work/site.log)"
    result NotesEditCheck SKIP "could not compile the fixture site"
    result ForeignDeckCheck SKIP "could not compile the fixture site"
fi
# Optional: a real deck with scenes and workshop assets (REMARP_EXTRA_DECK=<.md or .html>).
if [[ -n "${REMARP_EXTRA_DECK:-}" ]]; then
    swift_check PresenterDeck presenter-deck "${web[@]}" tests/swift/PresenterCheck/main.swift -- "$REMARP_EXTRA_DECK"
else
    result PresenterDeck SKIP "set REMARP_EXTRA_DECK to check a real deck"
fi

echo "logs: $work"
exit "$failed"
