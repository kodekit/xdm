#!/bin/bash
# The app from the last full run, and what the browser tests need.
set -e
cd "$(dirname "$0")/../.."
gh run download 52059393388 -n XDM -D /tmp/xdm & npm install --silent --prefix /tmp/playwright playwright-core & scripts/vm-icons.sh & wait
hdiutil attach -quiet -nobrowse -readonly -mountpoint /tmp/disk /tmp/xdm/XDM.dmg
mkdir -p build out && ditto /tmp/disk/XDM.app build/XDM.app && hdiutil detach -quiet /tmp/disk
ls -d build/XDM.app "/Applications/Google Chrome.app" "/Applications/Microsoft Edge.app"
