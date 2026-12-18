#!/bin/bash
# Compatibility for existing local check commands.
set -euo pipefail
exec "$(dirname "$0")/session-store-check.sh" "$@"
