#!/bin/bash
# The app from the newest full run on this branch, which may still be at work.
cd "$(dirname "$0")/../.."; sleep 25
R="repos/$GITHUB_REPOSITORY/actions/workflows/macos.yml/runs?branch=$GITHUB_REF_NAME&per_page=1"
for i in $(seq 70); do
  id=$(gh api "$R" --jq '.workflow_runs[0].id'); gh run download "$id" -n XDM -D /tmp/xdm 2>/dev/null && break
  [ "$(gh api "$R" --jq '.workflow_runs[0].status')" = completed ] && { echo "run $id has no app"; exit 1; }; sleep 8
done
echo "the app of run $id"; hdiutil attach -quiet -nobrowse -readonly -mountpoint /tmp/disk /tmp/xdm/XDM.dmg
mkdir -p build out && ditto /tmp/disk/XDM.app build/XDM.app && hdiutil detach -quiet /tmp/disk
ls -d build/XDM.app
