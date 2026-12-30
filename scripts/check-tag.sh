#!/bin/sh
# Fails unless the tag is "v" and the version in the extension's manifest, which build-app.sh gives to the app as well.
set -eu
cd "$(dirname "$0")/.."
VERSION=$(sed -n 's/.*"version": "\(.*\)".*/\1/p' Extension/manifest.json | head -1)
[ "${1:-}" = "v$VERSION" ] || { echo "The tag is '${1:-}', but the app is version $VERSION." >&2; exit 1; }
