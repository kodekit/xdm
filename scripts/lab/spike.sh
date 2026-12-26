#!/bin/bash
# Repairs the icon service of the test machine for good, then downloads in Chrome for Testing, then goes the whole way in
# Google Chrome, with the app built by an earlier run.
. "$(dirname "$0")/common.sh"; clean; unset XDM_HOME
APP=/Applications/XDM.app; rm -rf $APP; T 40 hdiutil attach -quiet -nobrowse -mountpoint /tmp/dmg last/build/XDM.dmg && ditto /tmp/dmg/XDM.app $APP; T 20 hdiutil detach -quiet /tmp/dmg
(swiftc -O scripts/lab/hand.swift -o out/hand 2> out/hand-build.log || tail -5 out/hand-build.log) & (mkdir -p out/pw && cd out/pw && npm i --silent playwright-core > /dev/null 2>&1) &
echo "== the icon service"; T 100 scripts/lab/repair.sh; OK=$?; wait
TESTING="/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"; export BRANDED="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if [ $OK != 0 ]; then echo "instead, the browsers go without icons"
  for b in "$TESTING:testing" "$BRANDED:branded"; do printf '#!/bin/bash\nexport DYLD_INSERT_LIBRARIES=/tmp/xdm-lab.dylib XDM_LAB=dock\nexec "%s" "$@"\n' "${b%:*}" > /tmp/xdm-${b##*:}; chmod +x /tmp/xdm-${b##*:}; done; TESTING=/tmp/xdm-testing; BRANDED=/tmp/xdm-branded; fi
export PLAYWRIGHT=$ROOT/out/pw/node_modules/playwright-core XDM_BROWSER=$TESTING XDM_APP=$APP/Contents/MacOS/XDM XDM_BIN=$APP/Contents/Helpers XDM_FFMPEG=$APP/Contents/Helpers/ffmpeg
echo "== an ordinary download without XDM"; node scripts/lab/page.js out > out/plain-page.log & SERVER=$!; sleep 0.5
T 40 node scripts/lab/plain.js --headless=new; kill $SERVER; clean
echo "== with XDM"; for t in ordinary "cannot repeat"; do (T 40 node Tests/e2e/run.js "$t" 2>&1 | cut -c1-300 > "out/download-${t%% *}.log") & done; wait; cat out/download-*.log; clean
launchctl print gui/$(id -u)/com.apple.iconservices.iconservicesagent 2>&1 | grep -E "^.(state|runs|pid|last)" | tr -s '\t\n ' ' '; echo
echo "== the way in with Google Chrome"; T 150 scripts/lab/chrome.sh "Google Chrome" chrome
for f in out/plain-headless out/chrome-ax out/chrome-hang; do [ -f $f.txt ] && { awk '/^Process: /{p = /Google Chrome|XDM|xdm/} p' $f.txt | cut -c1-260 > $f-chrome.txt; rm $f.txt; }; done
rm -rf out/pw out/icons; true
