#!/bin/bash
# What someone sees after a click on "Download finished" or "Download failed".
. "$(dirname "$0")/common.sh"
clean; unset XDM_HOME; A=/Applications/XDM.app; X="$A/Contents/Helpers/xdm"; rm -rf "$A"
swiftc -O scripts/lab/hand.swift -o out/hand & s=$(now)
swift build --arch x86_64 --product XDMApp 2>&1 | grep -E "error|Compiling|Build" | tail -4; wait; echo "built after $(since $s)"
ditto build/XDM.app "$A"; cp "$(swift build --arch x86_64 --show-bin-path)/XDMApp" "$A/Contents/MacOS/XDM" && codesign --force --sign - "$A" || exit 1
do_() { T 12 out/hand "$@"; }
at() { place=$(T 12 out/hand where "$@"); [[ "$place" =~ ^[0-9]+\ [0-9]+$ ]]; }
front() { T 8 osascript -e 'tell application "System Events" to get name of first process whose frontmost is true'; }
agent=gui/$(id -u)/com.apple.notificationcenterui.agent; launchctl enable $agent
launchctl bootstrap gui/$(id -u) /System/Library/LaunchAgents/com.apple.notificationcenterui.plist 2>&1; launchctl kickstart $agent 2>&1; sleep 6
node scripts/lab/page.js out > out/click-page.log & SERVER=$!; : > /tmp/xdm-lab.log
try() { # MODE ADDRESS TITLE EXPECTED
  T 8 osascript -e 'tell application "Finder" to close every window' > /dev/null 2>&1; T 20 open -a Calculator; sleep 1.5; T 15 "$X" add "http://127.0.0.1:$2"; sleep 2.5
  [ -n "$asked" ] || { do_ press NotificationCenter Allow XDM; asked=1; sleep 7; T 15 "$X" add "http://127.0.0.1:$2"; sleep 2; }
  echo "== $1, $3; in front: $(front)"; at NotificationCenter "$3" || { echo "   no notification"; shot "click-$1-none"; return; }
  shot "click-$1-before"; do_ click $place; sleep 3; shot "click-$1"; f=$(front); n=$(T 8 osascript -e 'tell application "System Events" to count windows of process "XDM"')
  echo "   in front: $f, XDM has $n windows, the Finder shows: $(T 20 osascript -e 'tell application "Finder" to get name of (selection as alias)' 2>&1 | tail -1)"
  [ "$f $n" = "$4" ] && { echo "   YES"; right=$((right + 1)); } || echo "   NO, expected: $4"
}
right=0; T 20 open -g "$A"; sleep 3; try window 8099/clip.mp4 "Download finished" "Finder 1"; try failed-window 8097/nothing.zip "Download failed" "XDM 1"
T 8 osascript -e 'tell application "System Events" to tell process "XDM" to click (first button of window 1 whose subrole is "AXCloseButton")' > /dev/null; sleep 1
try menu-bar 8099/clip.mp4 "Download finished" "Finder 0"; try failed-menu-bar 8097/nothing.zip "Download failed" "XDM 1"
sleep 2; T 15 open -a Calculator; T 15 open "$A"; sleep 1.5; echo "== opened as from the Dock: in front $(front)"; [ "$(front)" = XDM ] && right=$((right + 1))
kill $SERVER; clean; echo "$right of 5 right"; [ $right = 5 ]
