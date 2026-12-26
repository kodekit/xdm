#!/bin/bash
# What someone meets who downloads the app: quarantine, the disk image, the browser starting the app.
. "$(dirname "$0")/common.sh"; clean
unset XDM_HOME; A=/Applications/XDM.app; rm -rf "$A"; ditto build/XDM.app "$A"
mark() { find "$A" -print0 | xargs -0 xattr -w com.apple.quarantine "$1;$(printf %x $(date +%s));Google Chrome;$(uuidgen)" 2>/dev/null; }
# Waits for a window of the app and says what is in it
seen() { local s=$(now) n p m; for i in $(seq 40); do n=$(ui 'count windows'); [ "$n" -gt 0 ] 2>/dev/null && break; sleep 0.3; done; p=$(pgrep -f 'XDM\.app/Contents/MacOS/XDM' | head -1)
  echo "   after $(since $s): $([ -n "$p" ] && ps -o command= -p $p || echo "not running"); windows: $n"
  for i in 1 2 3 4 5 6; do m=$(ui 'get value of static texts of sheet 1 of window 1'); [ "${m#*rror}" = "$m" ] && break; sleep 0.4; done; echo "   message after $(since $s): $(echo "$m" | cut -c1-300)"; }
echo "== as downloaded"; mark 0081; (T 25 open "$A"; echo "   open: $?") & sleep 14; shot gatekeeper; pgrep -fl 'XDM\.app/Contents/MacOS' || echo "   not running"; T 10 osascript -e 'tell application "System Events" to get value of static texts of windows of process "CoreServicesUIAgent"' 2>&1 | cut -c1-500
T 10 osascript -e 'tell application "System Events" to click button "Done" of window 1 of process "CoreServicesUIAgent"' > /dev/null 2>&1; wait; clean
echo "== allowed, but not moved to Applications by hand"; mark 00c1; T 15 open "$A"; seen; shot allowed-00c1; clean
echo "== allowed and moved"; mark 01c1; T 15 open "$A"; seen; shot allowed-01c1; clean
echo "== from the disk image"; T 20 hdiutil attach -quiet -nobrowse build/XDM.dmg; T 15 open /Volumes/XDM/XDM.app; seen; shot diskimage; clean; T 20 hdiutil detach -quiet /Volumes/XDM
echo "== the browser starts the app, which still carries the mark"; export PLAYWRIGHT=/tmp/playwright/node_modules/playwright-core XDM_BROWSER="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
HEADED=1 T 70 node scripts/lab/start.js "$A"; xattr -p com.apple.quarantine "$A/Contents/Helpers/xdm-host"; clean; true
