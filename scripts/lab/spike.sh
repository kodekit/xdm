#!/bin/bash
# Finds a way to test on this machine although its icon service crashes, and tries it with the app built by an earlier run.
. "$(dirname "$0")/common.sh"; clean; unset XDM_HOME; B=$ROOT/out/bin; mkdir -p $B; ID=com.apple.iconservices.iconservicesagent
APP=/Applications/XDM.app; rm -rf $APP; T 40 hdiutil attach -quiet -nobrowse -mountpoint /tmp/dmg last/build/XDM.dmg && ditto /tmp/dmg/XDM.app $APP; T 20 hdiutil detach -quiet /tmp/dmg
for p in icons patience hand; do (swiftc -O scripts/lab/$p.swift -o $B/$p 2> out/$p-build.log || tail -5 out/$p-build.log) & done
(mkdir -p out/pw && cd out/pw && npm i --silent playwright-core > /dev/null 2>&1) & wait; cp $B/hand out/hand
T 30 $B/patience > out/patience.log 2>&1 & PATIENCE=$!

echo "== the icon service; this job runs in the session $(launchctl managername) of $(launchctl manageruid)"
service() { for d in user gui; do echo "$d: $(launchctl print $d/$(id -u)/$ID 2>&1 | grep -E "^.(state|runs|pid|last|spawn type|immediate)|throttle|penalty" | tr -s '\t ' ' ' | tr '\n' ';')"; done; }
service
crash=$(ls -t ~/Library/Logs/DiagnosticReports/iconservices* /Library/Logs/DiagnosticReports/iconservices* 2>/dev/null | head -1); ls -t ~/Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports 2>/dev/null | sed 's/-20.*//' | sort | uniq -c | head -20
[ -n "$crash" ] && { cp "$crash" out/crash.txt; python3 -I - "$crash" <<'P'
import json, sys
t = open(sys.argv[1]).read(); d = json.loads(t[t.index('\n'):]); print(d.get('exception'), d.get('termination'), d.get('asi'))
images = [i.get('name', '?') for i in d['usedImages']]
for f in d['threads'][d.get('faultingThread', 0)]['frames'][:28]: print('  ', images[f['imageIndex']], f.get('symbol', hex(f.get('imageOffset', 0))))
P
}
try() { local s=$(now) l; l=$(T 15 "$@" 2>&1 | head -2 | tr '\n' ';'); echo "   $(since $s): $l"; case "$l" in *drawn*) return 0;; esac; return 1; }
echo "as it is:"; try $B/icons && WAY=plain
echo "in the session of the screen:"; try "${INSIDE[@]}" $B/icons && WAY=inside
nurse & NURSE=$!; sleep 1
echo "with the service started again at once:"; try $B/icons && WAY=${WAY:-nurse}
echo "both:"; try "${INSIDE[@]}" $B/icons && WAY=${WAY:-both}
service; echo "way: ${WAY:=none}"; [ $WAY = nurse ] || [ $WAY = both ] || { kill $NURSE; }
case $WAY in inside|both) IN=("${INSIDE[@]}");; *) IN=();; esac
wait $PATIENCE; cat out/patience.log

export PLAYWRIGHT=$ROOT/out/pw/node_modules/playwright-core XDM_BROWSER="/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" XDM_APP=$APP/Contents/MacOS/XDM XDM_BIN=$APP/Contents/Helpers XDM_FFMPEG=$APP/Contents/Helpers/ffmpeg
echo "== downloads in Chrome for Testing"; for t in ordinary "cannot repeat"; do (T 40 "${IN[@]}" "$(which node)" Tests/e2e/run.js "$t" 2>&1 | cut -c1-300 > "out/download-${t%% *}.log") & done; wait $(jobs -p | grep -vx $NURSE); cat out/download-*.log; clean
echo "== the way in with Google Chrome"; T 170 "${IN[@]}" scripts/lab/chrome.sh "Google Chrome" chrome
rm -rf out/bin out/pw; kill $NURSE 2>/dev/null; true
