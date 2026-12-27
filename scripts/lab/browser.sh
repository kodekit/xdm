#!/bin/bash
# Another browser the way people have it, with its usual profile: the buttons of XDM, the folder dragged onto the page, a download.
#   browser.sh "Microsoft Edge" "Microsoft Edge"  ·  browser.sh "Brave Browser" Brave
. "$(dirname "$0")/common.sh"
C=$1 N=$2; clean; unset XDM_HOME; A=/Applications/XDM.app; H="$HOME/Library/Application Support/XDM"; rm -rf "$A"; ditto build/XDM.app "$A"
swiftc -O scripts/lab/hand.swift -o out/hand & swiftc -O scripts/lab/dragsource.swift -o out/dragsource & [ -d "/Applications/$C.app" ] || { T 240 brew install --quiet --cask brave-browser 2>&1 | tail -2; xattr -dr com.apple.quarantine "/Applications/$C.app"; }; wait
"/Applications/$C.app/Contents/MacOS/$C" --version
se() { T 8 osascript -e "tell application \"System Events\" to tell process \"$C\" to $1" 2>&1; }
do_() { T 12 out/hand "$@"; }
at() { place=$(T 12 out/hand where "$@"); echo "   ${*:2}: $place"; [[ "$place" =~ ^[0-9]+\ [0-9]+$ ]]; }
right=0; yes() { echo "   YES: $1"; right=$((right + 1)); }
rm -f ~/Downloads/A\ holiday\ film*; node scripts/lab/page.js out > out/browser-page.log & SERVER=$!
"/Applications/$C.app/Contents/MacOS/$C" --no-first-run --no-default-browser-check --use-mock-keychain > out/browser.log 2>&1 & B=$!
for i in $(seq 80); do n=$(se 'count windows'); [ "$n" -gt 0 ] 2>/dev/null && break; sleep 0.5; done; echo "   windows: $n"
se 'set position of window 1 to {320, 40}' > /dev/null; se 'set size of window 1 to {1580, 900}' > /dev/null
T 20 open "$A"; sleep 2; ui 'click menu item "Set Up Browser…" of menu 1 of menu bar item "Help" of menu bar 1' | cut -c1-90; sleep 1.2
at XDM "Open Extensions Page" && { do_ click $place; sleep 0.8; shot browser-menu; at XDM "$N" && do_ click $place; }; sleep 3; shot browser-page
T 12 out/hand tree "$C" | grep -i -B4 -A6 "developer mode" | cut -c1-140; at "$C" "Developer mode"; set -- $place # the switch is to the right of its name, nearer or farther
for right_by in 84 64 110 140 170 200; do PATIENCE=2 at "$C" "Load unpacked" && break; do_ click $(($1 + right_by)) $2; sleep 1.2; done
PATIENCE=3 at "$C" "Load unpacked" && yes "Developer mode is on"; shot browser-developer
out/dragsource "$H/Chrome Extension" & SOURCE=$!; sleep 2; T 60 out/hand drag 200 300 1150 660 "$C" "Drop to install"; sleep 2; kill $SOURCE; shot browser-dropped
type() { T 8 osascript -e "tell application \"System Events\" to $1" 2>&1; }
if PATIENCE=6 at "$C" "XDM Download Button"; then yes "installed by dragging"; else
  echo "   NOT installed by dragging; now with Load unpacked"; do_ press XDM "Copy Path"; PATIENCE=5 at "$C" "Load unpacked" && do_ click $place; sleep 2
  type 'keystroke "g" using {command down, shift down}'; sleep 1.2; type 'keystroke "v" using command down'; sleep 0.8; type 'key code 36'; sleep 1.3; shot browser-chosen; type 'key code 36'; sleep 2.5
  PATIENCE=6 at "$C" "XDM Download Button" && echo "   installed with Load unpacked"; shot browser-unpacked
fi
PATIENCE=8 at XDM "Connected ✓" && yes "XDM says: connected"; shot browser-connected
T 15 open -a "/Applications/$C.app" "http://127.0.0.1:8099/"; sleep 3; do_ move 640 380; sleep 0.8; shot browser-button
at "$C" "Download" && { set -- $place; do_ click $1 $2; sleep 1.5; shot browser-list; do_ click $(($1 - 112)) $(($2 + 68)); sleep 3; shot browser-added; }
cmp ~/Downloads/A\ holiday\ film.mp4 Tests/XDMCoreTests/Fixtures/media/clip.mp4 && yes "the video is right"
ls "$HOME/Library/Application Support"/*/NativeMessagingHosts "$HOME/Library/Application Support"/*/*/NativeMessagingHosts 2>/dev/null
kill $SERVER $B; sleep 1; clean; echo "$right of 4 right"; [ $right = 4 ]
