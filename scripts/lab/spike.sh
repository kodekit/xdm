#!/bin/bash
# Why does Chrome stop answering on the test machine, once when a download starts and once when it is asked what is on the screen?
# Then the whole way in Google Chrome, with the app built by an earlier run.
. "$(dirname "$0")/common.sh"; clean; unset XDM_HOME
APP=/Applications/XDM.app; rm -rf $APP; T 40 hdiutil attach -quiet -nobrowse -mountpoint /tmp/dmg last/build/XDM.dmg && ditto /tmp/dmg/XDM.app $APP; T 20 hdiutil detach -quiet /tmp/dmg
(swiftc -O scripts/lab/hand.swift -o out/hand 2> out/hand-build.log || tail -5 out/hand-build.log) & (mkdir -p out/pw && cd out/pw && npm i --silent playwright-core > /dev/null 2>&1) &
echo "== the icon service"; T 90 scripts/lab/repair.sh; wait
export PLAYWRIGHT=$ROOT/out/pw/node_modules/playwright-core XDM_BROWSER="/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" XDM_APP=$APP/Contents/MacOS/XDM XDM_BIN=$APP/Contents/Helpers XDM_FFMPEG=$APP/Contents/Helpers/ffmpeg
echo "== an ordinary download without XDM"; node scripts/lab/page.js out > out/plain-page.log & SERVER=$!; sleep 0.5
T 60 node scripts/lab/plain.js --headless=new & A=$!; T 60 node scripts/lab/plain.js & B=$!; wait $A $B; cut -c1-60 out/plain-page.log | sort | uniq -c; kill $SERVER; clean
echo "== with XDM"; T 40 node Tests/e2e/run.js ordinary > out/ordinary.log 2>&1 & A=$!; sleep 12; p=$(pgrep -f "Google Chrome for Testing.*--remote-debugging-port" | head -1); kill -0 $A 2>/dev/null && [ -n "$p" ] && T 25 sudo -n spindump $p 1 10 -file $ROOT/out/ordinary.txt > /dev/null 2>&1; wait $A; cut -c1-300 out/ordinary.log; clean
echo "== the way in with Google Chrome"; T 150 scripts/lab/chrome.sh "Google Chrome" chrome
for f in out/plain-headless out/plain-headed out/ordinary out/chrome-ax; do [ -f $f.txt ] && { awk '/^Process: /{p = /Google Chrome|XDM|xdm/} p' $f.txt | cut -c1-260 > $f-chrome.txt; rm $f.txt; }; done
rm -rf out/pw out/icons; true
