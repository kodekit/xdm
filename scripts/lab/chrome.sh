#!/bin/bash
# The whole way in a browser as people have it: set the extension up with the buttons of XDM and Load unpacked, then download
# a video and an ordinary file by clicking. The only switch that matters replaces the keychain, which is locked here.
#   chrome.sh "Google Chrome" chrome [more switches for the browser]
. "$(dirname "$0")/common.sh"
clean; unset XDM_HOME; A=/Applications/XDM.app; H="$HOME/Library/Application Support/XDM"; C=$1; S=$2; shift 2
rm -rf "$A"; ditto build/XDM.app "$A"; begin=$(now)
took() { perl -MTime::HiRes=time -e 'printf "%d", time - $ARGV[0]' "$1"; }
part() { echo "== $1 (after $(took $begin) s)"; }
shot() { T 10 screencapture -x "out/shots/$S-$1.png" || { echo "   (no picture: $1)"; false; }; }
se() { T 8 osascript -e "tell application \"System Events\" to tell process \"$C\" to $1" 2>&1; }
right=0; yes() { echo "   YES: $1"; right=$((right + 1)); }
stop() { echo "STOPPED: $1"; [ -n "$B" ] && T 20 sudo -n spindump $B 2 10 -file "$ROOT/out/$S-hang.txt" > /dev/null 2>&1; [ -n "$SERVER" ] && kill $SERVER; clean; exit 1; }

part "$C"; shot desktop || stop "the screen of this machine is stuck"
[ -x out/hand ] || swiftc -O scripts/lab/hand.swift -o out/hand || exit 1
at() { place=$(T 12 out/hand where "$@"); echo "   ${*:2}: $place"; [ "${place#not}" = "$place" ] && [ "${place#(}" = "$place" ] && [ "${place#no }" = "$place" ]; }
do_() { T 12 out/hand "$@"; }
rm -f ~/Downloads/A\ holiday\ film* ~/Downloads/big* ~/Downloads/clip*
node scripts/lab/page.js out > out/$S-page.log & SERVER=$!
# Not with `open`: that would first check the browser's whole signature, which takes minutes on a fresh machine.
s=$(now); "/Applications/$C.app/Contents/MacOS/$C" --no-first-run --no-default-browser-check --use-mock-keychain "$@" > out/$S.log 2>&1 & B=$!
n=0; while [ $(took $s) -lt 45 ]; do n=$(se 'count windows'); [ "$n" -gt 0 ] 2>/dev/null && break; sleep 0.5; done; echo "   a window after $(since $s): $n"
[ "$n" -gt 0 ] 2>/dev/null || { shot hang; stop "the browser does not open a window"; }
se 'set position of window 1 to {620, 40}' > /dev/null; se 'set size of window 1 to {1080, 820}' > /dev/null
s=$(now); T 20 open "$A"; sleep 2; echo "   XDM: $(pgrep -lx XDM), open took $(since $s)"; ls ~/Library/Application\ Support/Google/Chrome/NativeMessagingHosts 2>&1

part "setting the browser up with the buttons of XDM"
ui 'click menu item "Set Up Browser…" of menu 1 of menu bar item "Help" of menu bar 1' | cut -c1-90; sleep 1.2; shot setup
do_ press XDM "Copy Path"; sleep 0.3; [ "$(pbpaste)" = "$H/Chrome Extension" ] && yes "the path is copied" || echo "   the clipboard has: $(pbpaste)"
at XDM "Open Extensions Page" && { do_ click $place; sleep 0.8; at XDM "$C" && { shot browsers; do_ click $place; }; }; sleep 2
PATIENCE=6 at "$C" "Developer mode" && yes "XDM opened the page for extensions" || { T 15 open -a "/Applications/$C.app" "chrome://extensions/"; sleep 2; }
type() { T 8 osascript -e "tell application \"System Events\" to $1" 2>&1; }
PATIENCE=2 at "$C" "Load unpacked" || { do_ click 1675 155; sleep 1; PATIENCE=5 at "$C" "Load unpacked" || place="708 211"; }; shot developer
do_ click $place; PATIENCE=6 at "$C" "Select the extension directory."; sleep 0.7; shot choose
type 'keystroke "g" using {command down, shift down}'; sleep 1.2; type 'keystroke "v" using command down'; sleep 0.8; shot pasted
type 'key code 36'; sleep 1.3; shot chosen; type 'key code 36'; sleep 2.5
at "$C" "XDM Download Button" && yes "installed with Load unpacked"; shot unpacked
PATIENCE=4 at XDM "Connected ✓" && yes "XDM says: connected"

part "a video and a file"; T 15 open -a "/Applications/$C.app" "http://127.0.0.1:8099/"; sleep 2.5; do_ move 940 330; sleep 0.8; shot button
at "$C" "Download" || place="1227 181"; do_ click $place; sleep 1.5; shot list; do_ click 1115 249; sleep 2.5; shot added
do_ click 733 574; sleep 4; shot archive; ls -l ~/Downloads | tail -n +2
cmp ~/Downloads/A\ holiday\ film.mp4 Tests/XDMCoreTests/Fixtures/media/clip.mp4 && yes "the video is right"
[ "$(shasum -a 256 ~/Downloads/big.zip | cut -c1-64)" = "$(cat out/big.sum)" ] && [ "$(grep -c "GET /big.zip bytes" out/$S-page.log)" -gt 1 ] && yes "the archive is right and came through several connections"
cut -c1-90 out/$S-page.log | sort | uniq -c | sort -rn | head -12

part "the notification"; agent=gui/$(id -u)/com.apple.notificationcenterui.agent
pgrep -lx NotificationCenter || { launchctl enable $agent; launchctl bootstrap gui/$(id -u) /System/Library/LaunchAgents/com.apple.notificationcenterui.plist 2>&1; launchctl kickstart $agent 2>&1; sleep 3; echo "   started: $(pgrep -lx NotificationCenter)"; }
once() { T 15 "$A/Contents/Helpers/xdm" add "http://127.0.0.1:8099/clip.mp4"; sleep 3; }
once; shot asked; do_ press NotificationCenter Allow; sleep 1.5; once; shot notification
do_ click 1708 15; sleep 0.8; shot menubar; T 8 osascript -e 'tell application "System Events" to key code 53'

part "opening at login"; T 15 open "$A"; sleep 1; ui 'keystroke "," using command down'; sleep 1.2; ui 'click button "General" of toolbar 1 of window 1' | cut -c1-80; sleep 0.8; T 12 out/hand read XDM "Open XDM in the menu bar"; place=$(T 12 out/hand where XDM "Open XDM in the menu bar"); do_ click $place; sleep 2; shot login
T 12 out/hand read XDM "Open XDM in the menu bar"; T 15 sudo -n sfltool dumpbtm 2>/dev/null | grep -iE "Name: .*xdm|Identifier: .*xdm|URL: .*xdm|Disposition" | grep -iA3 xdm | head -8; do_ click $place; sleep 1; T 12 out/hand read XDM "Open XDM in the menu bar"

part "a setting that was just typed counts"; limit() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("speedLimit"))' "$H/settings.json"; }
ui 'click button "Downloads" of toolbar 1 of window 1' | cut -c1-80; sleep 1; do_ press XDM "Limit to"; sleep 0.5; echo "   saved limit: $(limit)"
place=$(T 12 out/hand where XDM "Megabytes per second"); do_ click $place; ui 'keystroke "a" using command down'; ui 'keystroke "7"'; sleep 0.4; shot typed; ui 'keystroke "w" using command down'; sleep 1
[ "$(limit)" = 7000000 ] && yes "saved when the window closed" || echo "   saved limit: $(limit)"
ui 'keystroke "," using command down'; sleep 1; do_ click $place; ui 'keystroke "a" using command down'; ui 'keystroke "9"'; sleep 0.4; ui 'keystroke "q" using command down'; sleep 2.5
[ "$(limit)" = 9000000 ] && yes "saved when quitting" || echo "   saved limit: $(limit)"
if pgrep -lx XDM; then shot not-gone; else yes "XDM is gone"; fi

part "end"; kill $SERVER; kill $B; sleep 2; clean; echo "$right of 9 right"; [ $right = 9 ]
