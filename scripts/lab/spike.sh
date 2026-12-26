#!/bin/bash
# Repairs the icon service of the test machine, then goes the whole way in Chrome with the app built by an earlier run.
. "$(dirname "$0")/common.sh"; clean; unset XDM_HOME
APP=/Applications/XDM.app; rm -rf $APP; T 40 hdiutil attach -quiet -nobrowse -mountpoint /tmp/dmg last/build/XDM.dmg && ditto /tmp/dmg/XDM.app $APP; T 20 hdiutil detach -quiet /tmp/dmg
(swiftc -O scripts/lab/hand.swift -o out/hand 2> out/hand-build.log || tail -5 out/hand-build.log) & (mkdir -p out/pw && cd out/pw && npm i --silent playwright-core > /dev/null 2>&1) &
echo "== the icon service"; T 90 scripts/lab/repair.sh; OK=$?; wait
export PLAYWRIGHT=$ROOT/out/pw/node_modules/playwright-core XDM_BROWSER="/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" XDM_APP=$APP/Contents/MacOS/XDM XDM_BIN=$APP/Contents/Helpers XDM_FFMPEG=$APP/Contents/Helpers/ffmpeg
[ $OK = 0 ] && { echo "== downloads in Chrome for Testing"; for t in ordinary "cannot repeat"; do (T 40 node Tests/e2e/run.js "$t" 2>&1 | cut -c1-300 > "out/download-${t%% *}.log") & done; wait; cat out/download-*.log; clean; }
echo "== the way in with Google Chrome"; T 170 scripts/lab/chrome.sh "Google Chrome" chrome
rm -rf out/pw out/icons; true
