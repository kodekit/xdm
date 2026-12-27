#!/bin/bash
# The app from the newest full run on this branch, which may still be at work.
cd "$(dirname "$0")/../.."
id=52131618602; gh run download "$id" -n XDM -D /tmp/xdm
echo "the app of run $id"; hdiutil attach -quiet -nobrowse -readonly -mountpoint /tmp/disk /tmp/xdm/XDM.dmg
mkdir -p build out && ditto /tmp/disk/XDM.app build/XDM.app && hdiutil detach -quiet /tmp/disk
ls -d build/XDM.app
