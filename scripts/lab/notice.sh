#!/bin/bash
# XDM's notification, from the question whether it may send any to a click on one. No other program asks for anything meanwhile.
. "$(dirname "$0")/common.sh"
clean; unset XDM_HOME; A=/Applications/XDM.app; rm -rf "$A"; ditto build/XDM.app "$A"
[ -x out/hand ] || swiftc -O scripts/lab/hand.swift -o out/hand || exit 1
do_() { T 12 out/hand "$@"; }
at() { place=$(T 12 out/hand where "$@"); echo "   ${*:2}: $place"; [[ "$place" =~ ^[0-9]+\ [0-9]+$ ]]; }
part() { echo "== $1"; shot "notice-$1"; T 10 out/hand tree NotificationCenter | cut -c1-230 | grep -v "offers.*Edit Widgets" | head -${2:-30}; }
agent=gui/$(id -u)/com.apple.notificationcenterui.agent; launchctl enable $agent
launchctl bootstrap gui/$(id -u) /System/Library/LaunchAgents/com.apple.notificationcenterui.plist 2>&1; launchctl kickstart $agent 2>&1; sleep 12; pgrep -lx NotificationCenter
rm -f ~/Downloads/clip* ~/Downloads/big*; node scripts/lab/page.js out > out/notice-page.log & SERVER=$!
T 20 open "$A"; sleep 3; front() { T 8 osascript -e 'tell application "Finder" to activate' -e 'tell application "System Events" to get name of first process whose frontmost is true'; }; front; sleep 1; part before 12
T 15 "$A/Contents/Helpers/xdm" add "http://127.0.0.1:8099/clip.mp4"; sleep 2.5; part asked
do_ press NotificationCenter Allow XDM; sleep 2; part allowed
front; T 15 "$A/Contents/Helpers/xdm" add "http://127.0.0.1:8099/big.zip"; sleep 3; part finished
r=1; at NotificationCenter "Download finished" && { echo "YES: the notification is there"; r=0; do_ click $place; sleep 2.5; shot notice-clicked
  echo "   the Finder shows: $(T 8 osascript -e 'tell application "Finder" to get POSIX path of (selection as alias)' 2>&1)"; }
T 10 defaults read com.apple.ncprefs apps 2>/dev/null | grep -A8 -B3 "com.kodekit.xdm" | head -14
[ $r = 0 ] || T 30 log show --last 40s --info --predicate 'subsystem == "com.apple.usernotifications" OR process == "XDM"' 2>/dev/null | grep -i "xdm" | cut -c1-300 | tail -40
kill $SERVER; clean; ls -l ~/Downloads; exit $r
