#!/bin/bash
# Exercise only a temporary app directory and report the tested storage mode.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
    app/Sources/Core/Digest.swift app/Sources/Core/SessionStore.swift \
    tests/swift/SessionStoreCheck/main.swift -o "$work/session-check"
"$work/session-check" "$work" | tee "$work/result.log"
if grep -q '^SessionStore PASS (enclave round trip,' "$work/result.log"; then
    mode="Secure Enclave round trip, permissions, host binding, tamper detection and deletion"
elif grep -q '^SessionStore PASS (no enclave,' "$work/result.log"; then
    mode="Secure Enclave unavailable, memory-only fallback"
else
    echo "Missing session storage coverage result" >&2
    exit 1
fi
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    echo "SessionStoreCheck passed — $mode" >> "$GITHUB_STEP_SUMMARY"
fi
