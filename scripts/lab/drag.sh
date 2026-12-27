#!/bin/bash
# The first way to install the extension, with the mouse: the buttons of XDM, then dragging the folder onto the page.
. "$(dirname "$0")/common.sh"
clean; unset XDM_HOME; A=/Applications/XDM.app; C="Google Chrome"; rm -rf "$A"; ditto build/XDM.app "$A"
[ -x out/hand ] || swiftc -O scripts/lab/hand.swift -o out/hand || exit 1
se() { T 8 osascript -e "tell application \"System Events\" to tell process \"$C\" to $1" 2>&1; }
do_() { T 12 out/hand "$@"; }
at() { place=$(T 12 out/hand where "$@"); echo "   ${*:2}: $place"; [[ "$place" =~ ^[0-9]+\ [0-9]+$ ]]; }
"/Applications/$C.app/Contents/MacOS/$C" --no-first-run --no-default-browser-check --use-mock-keychain > out/drag.log 2>&1 & B=$!
for i in $(seq 60); do n=$(se 'count windows'); [ "$n" -gt 0 ] 2>/dev/null && break; sleep 0.5; done
se 'set position of window 1 to {620, 40}' > /dev/null; se 'set size of window 1 to {1080, 820}' > /dev/null
T 20 open "$A"; sleep 2; ui 'click menu item "Set Up Browser…" of menu 1 of menu bar item "Help" of menu bar 1' | cut -c1-90; sleep 1.2
at XDM "Open Extensions Page" && { do_ click $place; sleep 0.8; at XDM "$C" && do_ click $place; }; sleep 2
PATIENCE=2 at "$C" "Load unpacked" || { do_ click 1675 155; sleep 1; }; PATIENCE=6 at "$C" "Load unpacked" && echo "   Developer mode is on"
do_ press XDM "Show Folder in Finder"; sleep 2; T 8 osascript -e 'tell application "Finder" to set bounds of front window to {20, 60, 600, 560}' > /dev/null; sleep 1; at Finder "Chrome Extension"; shot drag-before
T 60 out/hand drag 271 158 1150 660 "$C" "Drop to install" & D=$!
sleep 4; shot drag-over; wait $D; sleep 2; shot drag-after
r=1; PATIENCE=8 at "$C" "XDM Download Button" && { echo "YES: installed by dragging the folder"; r=0; } || echo "NOT installed by dragging"
PATIENCE=6 at XDM "Connected ✓" && echo "YES: XDM says: connected"
kill $B; sleep 1; clean; exit $r
