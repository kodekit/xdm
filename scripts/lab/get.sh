#!/bin/bash
# The app of the last full run
cd "$(dirname "$0")/../.."; id=$(gh api repos/$GITHUB_REPOSITORY/actions/runs/52133815122/artifacts --jq '.artifacts[] | select(.name=="XDM") | .id')
for i in 1 2 3; do perl -e 'alarm 40; exec @ARGV' sh -c "gh api repos/$GITHUB_REPOSITORY/actions/artifacts/$id/zip > /tmp/xdm.zip" && break; done
mkdir -p /tmp/xdm build out && unzip -q -o /tmp/xdm.zip -d /tmp/xdm && hdiutil attach -quiet -nobrowse -readonly -mountpoint /tmp/disk /tmp/xdm/XDM.dmg
ditto /tmp/disk/XDM.app build/XDM.app && hdiutil detach -quiet /tmp/disk; shasum -a 256 /tmp/xdm/XDM.dmg; ls -d build/XDM.app
