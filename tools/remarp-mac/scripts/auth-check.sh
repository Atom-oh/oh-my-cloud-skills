#!/bin/bash
# Builds the Rust core and the app sources (minus main.swift) with every tests/swift/AuthCheck source,
# then runs the sign-in core, publish browser (including topic folders), pre-publish score and home
# library checks.
# macOS only; exits non-zero when the check fails or does not compile.
set -euo pipefail
cd "$(dirname "$0")/.."
arch="$(uname -m)"
work="$(mktemp -d)"
MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --release --quiet --manifest-path core/Cargo.toml
app_sources=()
while IFS= read -r file; do app_sources+=("$file"); done < <(find app/Sources -name '*.swift' ! -path '*/App/main.swift' | sort)
if ! xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0" \
        -framework AppKit -framework WebKit -framework AuthenticationServices -framework Security \
        -import-objc-header core/include/remarp_core.h core/target/release/libremarp_core.a \
        "${app_sources[@]}" tests/swift/AuthCheck/*.swift -o "$work/auth-check" >"$work/build.log" 2>&1; then
    cat "$work/build.log"
    echo "AuthCheck FAIL compile"
    exit 1
fi
# The pre-publish check opens decks in an offscreen browser with the app's HTML deck adapter.
export REMARP_LIBRARY="$work/library" REMARP_COMPILE_PY="$PWD/app/compile.py" REMARP_COMPAT_JS="$PWD/app/compat.js" \
  REMARP_DECK_ASSETS="$PWD/../../plugins/aws-content-plugin/skills/reactive-presentation/assets"
if "$work/auth-check"; then
    echo "AuthCheck PASS"
else
    echo "AuthCheck FAIL"
    exit 1
fi
