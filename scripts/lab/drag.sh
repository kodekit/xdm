#!/bin/bash
# The first way to install the extension, with the mouse: the buttons of XDM, then dragging the folder onto the page.
#   drag.sh finder|own page|extensions     where the folder comes from, and whether it goes onto an ordinary page or the real one
. "$(dirname "$0")/common.sh"
FROM=$1 TO=$2; clean; unset XDM_HOME; A=/Applications/XDM.app; C="Google Chrome"; H="$HOME/Library/Application Support/XDM"; rm -rf "$A"; ditto build/XDM.app "$A"
swiftc -O scripts/lab/hand.swift -o out/hand & swiftc -O scripts/lab/dragsource.swift -o out/dragsource & wait; [ -x out/hand ] && [ -x out/dragsource ] || exit 1
se() { T 8 osascript -e "tell application \"System Events\" to tell process \"$C\" to $1" 2>&1; }
do_() { T 12 out/hand "$@"; }
at() { place=$(T 12 out/hand where "$@"); echo "   ${*:2}: $place"; [[ "$place" =~ ^[0-9]+\ [0-9]+$ ]]; }
"/Applications/$C.app/Contents/MacOS/$C" --no-first-run --no-default-browser-check --use-mock-keychain > out/drag.log 2>&1 & B=$!
for i in $(seq 60); do n=$(se 'count windows'); [ "$n" -gt 0 ] 2>/dev/null && break; sleep 0.5; done
se 'set position of window 1 to {620, 40}' > /dev/null; se 'set size of window 1 to {1080, 820}' > /dev/null
T 20 open "$A"; sleep 2; TEXT="Drop to install"
if [ $TO = extensions ]; then
  ui 'click menu item "Set Up Browser…" of menu 1 of menu bar item "Help" of menu bar 1' | cut -c1-90; sleep 1.2
  at XDM "Open Extensions Page" && { do_ click $place; sleep 0.8; at XDM "$C" && do_ click $place; }; sleep 2
  PATIENCE=2 at "$C" "Load unpacked" || { do_ click 1675 155; sleep 1; }; PATIENCE=6 at "$C" "Load unpacked" && echo "   Developer mode is on"
else
  TEXT="the page noticed"; node scripts/lab/droppage.js & SERVER=$!; sleep 1; T 15 open -a "/Applications/$C.app" "http://127.0.0.1:8098/"; sleep 3
fi
if [ $FROM = finder ]; then
  do_ press XDM "Show Folder in Finder" || T 8 open -R "$H/Chrome Extension"; T 8 open -R "$H/Chrome Extension"; sleep 3
  T 8 osascript -e 'tell application "Finder" to set bounds of front window to {20, 60, 600, 560}' > /dev/null; sleep 2; X="271 158"
else out/dragsource "$H/Chrome Extension" & SOURCE=$!; sleep 2; X="200 300"; fi
shot drag-before
T 60 out/hand drag $X 1150 660 "$C" "$TEXT" & D=$!
n=0; for s in 3 3 5 9; do sleep $s; shot drag-$((n += s)); done; wait $D; echo "   the hand says: $?"; sleep 2; shot drag-after
if [ $TO = extensions ]; then
  r=1; PATIENCE=8 at "$C" "XDM Download Button" && { echo "YES: installed by dragging the folder"; r=0; } || echo "NOT installed by dragging"
  PATIENCE=6 at XDM "Connected ✓" && echo "YES: XDM says: connected"
else PATIENCE=4 at "$C" "dropped: Chrome Extension" && { echo "YES: an ordinary page gets the folder"; r=0; } || r=1; fi
kill $B $SERVER $SOURCE 2>/dev/null; sleep 1; clean; exit $r
