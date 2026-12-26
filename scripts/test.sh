#!/bin/sh
# Runs the unit tests, each in its own process and four at a time.
set -e
cd "$(dirname "$0")/.."
swift build --build-tests
swift test --skip-build --parallel --num-workers "${WORKERS:-4}" "$@"
