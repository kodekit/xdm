#!/bin/bash
# The other way to install the extension: dragging its folder from the Finder onto chrome://extensions, in a fresh profile.
. "$(dirname "$0")/common.sh"
clean; H="$HOME/Library/Application Support/XDM"; C="Google Chrome"; P=$(mktemp -d)
mkdir -p "$P/Default"; echo '{"extensions":{"ui":{"developer_mode":true}}}' > "$P/Default/Preferences"
se() { T 8 osascript -e "tell application \"System Events\" to tell process \"$C\" to $1" 2>&1; }
"/Applications/$C.app/Contents/MacOS/$C" --user-data-dir="$P" --no-first-run --no-default-browser-check --use-mock-keychain > out/drag.log 2>&1 & B=$!
for i in $(seq 40); do n=$(se 'count windows'); [ "$n" -gt 0 ] 2>/dev/null && break; sleep 0.5; done
se 'set position of window 1 to {620, 40}' > /dev/null; se 'set size of window 1 to {1080, 820}' > /dev/null
T 15 open -a "/Applications/$C.app" "chrome://extensions/"; sleep 2; PATIENCE=6 T 12 out/hand where "$C" "Load unpacked"
T 8 open -R "$H/Chrome Extension"; sleep 2; T 8 osascript -e 'tell application "Finder" to set bounds of front window to {20, 60, 600, 560}' > /dev/null; sleep 1; shot drag-before
T 60 out/hand drag 271 158 1150 660 "$C" "Drop to install" & D=$!
sleep 12; shot drag-over; wait $D; sleep 2; shot drag-after
if PATIENCE=5 T 12 out/hand where "$C" "XDM Download Button"; then echo "YES: installed by dragging the folder"; r=0; else echo "NOT installed by dragging"; T 10 sudo -n sample $B 1 -mayDie -file out/drag-chrome.txt > /dev/null 2>&1; r=1; fi
kill $B; sleep 1; clean; exit $r
