#!/bin/bash
# What happens, and in which order, when someone clicks on "Download finished": now, and in two other ways.
. "$(dirname "$0")/common.sh"
clean; unset XDM_HOME; A=/Applications/XDM.app; X="$A/Contents/Helpers/xdm"; rm -rf "$A"
python3 scripts/lab/click.py || exit 1; swiftc -O scripts/lab/hand.swift -o out/hand & s=$(now)
swift build --arch x86_64 --product XDMApp 2>&1 | grep -E "error|Compiling|Build" | tail -4; wait; echo "built after $(since $s)"
ditto build/XDM.app "$A"; cp "$(swift build --arch x86_64 --show-bin-path)/XDMApp" "$A/Contents/MacOS/XDM" && codesign --force --sign - "$A" || exit 1
do_() { T 12 out/hand "$@"; }
at() { place=$(T 12 out/hand where "$@"); [[ "$place" =~ ^[0-9]+\ [0-9]+$ ]]; }
front() { T 8 osascript -e 'tell application "System Events" to get name of first process whose frontmost is true'; }
agent=gui/$(id -u)/com.apple.notificationcenterui.agent; launchctl enable $agent
launchctl bootstrap gui/$(id -u) /System/Library/LaunchAgents/com.apple.notificationcenterui.plist 2>&1; launchctl kickstart $agent 2>&1; sleep 6
node scripts/lab/page.js out > out/click-page.log & SERVER=$!; : > /tmp/xdm-lab.log
try() { # WAY NAME
  T 8 osascript -e 'tell application "Finder" to close every window' > /dev/null 2>&1; T 20 open -a Calculator; sleep 1.5; T 15 "$X" add "http://127.0.0.1:8099/clip.mp4"; sleep 2.5
  [ -n "$asked" ] || { do_ press NotificationCenter Allow XDM; asked=1; sleep 2; }
  echo "== $1, $2; in front: $(front)"; : > /tmp/xdm-lab.log; at NotificationCenter "Download finished" || { echo "   no notification"; shot "click-$1-$2-none"; return; }
  do_ click $place; sleep 2.5; cat /tmp/xdm-lab.log; shot "click-$1-$2"
  echo "   RESULT: in front $(front), XDM has $(T 8 osascript -e 'tell application "System Events" to count windows of process "XDM"') windows, the Finder shows $(T 8 osascript -e 'tell application "Finder" to get name of (selection as alias)' 2>&1)"
}
for way in now at-once wait; do
  T 20 open -g --env XDM_LAB=$way "$A"; sleep 3; try $way window
  T 8 osascript -e 'tell application "System Events" to tell process "XDM" to click (first button of window 1 whose subrole is "AXCloseButton")' > /dev/null; sleep 1; try $way menu-bar
  if [ $way = wait ]; then echo "== the Dock, for comparison"; : > /tmp/xdm-lab.log; T 15 open "$A"; sleep 1.5; cat /tmp/xdm-lab.log; fi
  T 15 osascript -e 'tell application "XDM" to quit' > /dev/null 2>&1; sleep 1.5; pkill -x XDM; sleep 0.5
done
kill $SERVER; clean; true
