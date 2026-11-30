#!/bin/bash
set -eu
cd "$(dirname "$0")"
exec ./scripts/build.sh --run
