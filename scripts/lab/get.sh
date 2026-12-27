#!/bin/bash
# The app from a full run, and what the experiments need.
set -e
cd "$(dirname "$0")/../.."
gh run download "${1:-52060646137}" -n XDM -D /tmp/xdm
hdiutil attach -quiet -nobrowse -readonly -mountpoint /tmp/disk /tmp/xdm/XDM.dmg
mkdir -p build out && ditto /tmp/disk/XDM.app build/XDM.app && hdiutil detach -quiet /tmp/disk
ls -d build/XDM.app
