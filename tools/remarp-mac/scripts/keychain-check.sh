#!/bin/bash
# Keep the existing verification entry point. The probe only uses a temporary app directory.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
    app/Sources/Core/Digest.swift app/Sources/Core/SessionStore.swift \
    tests/swift/KeychainCheck/main.swift -o "$work/session-check"
"$work/session-check" "$work"
