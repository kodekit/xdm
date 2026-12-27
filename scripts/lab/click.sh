#!/bin/bash
# What a click on "Download finished" does, without a window, with one behind another app, and with the main window in front
scripts/vm-icons.sh | tail -1; . "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 30m /tmp/t/holiday.zip; /tmp/t/serve 8099 /tmp/t/holiday.zip & serve=$!
n=gui/$(id -u)/com.apple.notificationcenterui.agent; launchctl enable $n; launchctl bootstrap gui/$(id -u) /System/Library/LaunchAgents/com.apple.notificationcenterui.plist 2>&1; launchctl kickstart $n 2>&1; sleep 5
try() {
  T 8 osascript -e 'tell application "Finder" to close every window' > /dev/null 2>&1; T 20 open -a Calculator; sleep 1.5; $X add "http://127.0.0.1:8099/holiday.zip" > /dev/null; sleep 2.5
  [ -n "$asked" ] || { shot "$2-question"; hand press NotificationCenter Allow XDM; asked=1; sleep 7; $X add "http://127.0.0.1:8099/holiday.zip" > /dev/null; sleep 2.5; }
  echo "== $1; in front: $(front)"; place=$(hand where NotificationCenter "Download finished"); shot "$2-before"; [[ "$place" =~ ^[0-9]+\ [0-9]+$ ]] || { echo "   no notification: $place"; return; }
  hand click $place; sleep 2.5; shot "$2-after"; echo "   in front: $(front); a window process: $(there); the Finder shows $(T 8 osascript -e 'tell application "Finder" to get name of (selection as alias)' 2>&1)"
}
hidden; sleep 1; try "no window" 1-none; try "no window, again" 2-none; open $A; sleep 3; try "a window behind another app" 3-behind
T 10 defaults read com.apple.ncprefs apps 2>/dev/null | grep -A8 -B3 "com.kodekit.xdm" | head -14
T 40 log show --last 90s --info --predicate 'process == "usernoted" OR process == "NotificationCenter" OR (process == "XDM" AND subsystem == "com.apple.usernotifications")' 2>/dev/null | grep -i "xdm" | cut -c1-400 | head -40
kill $serve; clean; true
