#!/bin/bash
# The whole way in a browser as people have it, without any test switches: set the extension up by dragging its folder with the
# mouse, then download a video and an ordinary file by clicking.   chrome.sh "Google Chrome" chrome
. "$(dirname "$0")/common.sh"
clean; unset XDM_HOME; A=/Applications/XDM.app; H="$HOME/Library/Application Support/XDM"; C=$1; S=$2; [ -d "$A" ] || ditto build/XDM.app "$A"; xattr -dr com.apple.quarantine "$A" 2>/dev/null
shot() { screencapture -x "out/shots/$S-$1.png"; }
[ -x out/hand ] || swiftc -O scripts/lab/hand.swift -o out/hand || exit 1
at() { place=$(T 12 out/hand where "$@"); echo "   ${*:2}: $place"; [ "${place#not}" = "$place" ]; }
do_() { T 12 out/hand "$@"; }
echo "== $C"; rm -f ~/Downloads/A\ holiday\ film* ~/Downloads/big*
node scripts/lab/page.js out > out/$S-page.log & SERVER=$!
open -a "$C" --args --no-first-run --no-default-browser-check; sleep 4; T 8 open "$A"; sleep 2; pgrep -lx XDM; ls ~/Library/Application\ Support/Google/Chrome/NativeMessagingHosts ~/Library/Application\ Support/Microsoft\ Edge/NativeMessagingHosts 2>&1
open -a "$C" "chrome://extensions/"; sleep 2; T 8 osascript -e "tell application \"$C\" to set bounds of front window to {620, 40, 1700, 860}" -e "tell application \"$C\" to get URL of active tab of front window"
at "$C" "Developer mode" AXCheckBox || at "$C" "Developer mode"; do_ click $place; sleep 1
T 8 open -R "$H/Chrome Extension"; sleep 1.5; T 8 osascript -e 'tell application "Finder" to set bounds of front window to {20, 60, 600, 560}'; sleep 0.7; shot before
if at Finder "Chrome Extension"; then do_ drag $place 1150 560; sleep 2.5; else T 20 out/hand tree Finder | head -60; fi; shot installed
at "$C" "XDM" || T 20 out/hand tree "$C" | head -80
open -a "$C" "http://127.0.0.1:8099/"; sleep 2.5; at "$C" "the film" && do_ move $place; sleep 0.8; shot button
at "$C" "Download" && do_ click $place; sleep 0.3; at "$C" "MP4"; shot list; do_ click $place; sleep 2; shot added
at "$C" "the archive" && do_ click $place; sleep 3; shot archive
ls -l ~/Downloads | tail -n +2; cmp ~/Downloads/A\ holiday\ film.mp4 Tests/XDMCoreTests/Fixtures/media/clip.mp4 && echo "the video is right"
[ "$(shasum -a 256 ~/Downloads/big.zip | cut -c1-64)" = "$(cat out/big.sum)" ] && echo "the archive is right"; grep -c "GET /big.zip bytes" out/$S-page.log; cut -c1-90 out/$S-page.log | sort | uniq -c | sort -rn | head -12
kill $SERVER; T 5 osascript -e "tell application \"$C\" to quit"; clean; true
