#!/bin/bash
# The whole way in a browser as people have it: set the extension up by dragging its folder with the mouse, then download a
# video and an ordinary file by clicking. The only switch that matters replaces the keychain, which is locked here.
#   chrome.sh "Google Chrome" chrome
. "$(dirname "$0")/common.sh"
clean; unset XDM_HOME; A=/Applications/XDM.app; H="$HOME/Library/Application Support/XDM"; C=$1; S=$2; [ -d "$A" ] || ditto build/XDM.app "$A"; xattr -dr com.apple.quarantine "$A" 2>/dev/null
shot() { screencapture -x "out/shots/$S-$1.png"; }
se() { T 8 osascript -e "tell application \"System Events\" to tell process \"$C\" to $1" 2>&1; }
[ -x out/hand ] || swiftc -O scripts/lab/hand.swift -o out/hand || exit 1
at() { place=$(T 12 out/hand where "$@"); echo "   ${*:2}: $place"; [ "${place#not}" = "$place" ] && [ "${place#(}" = "$place" ]; }
do_() { T 12 out/hand "$@"; }
address() { echo "   address: $(T 12 out/hand read "$C" "Address and search bar")"; }
echo "== $C"; rm -f ~/Downloads/A\ holiday\ film* ~/Downloads/big*
node scripts/lab/page.js out > out/$S-page.log & SERVER=$!
# Not with `open`: that would first check the browser's whole signature, which takes minutes on a fresh machine.
s=$(now); "/Applications/$C.app/Contents/MacOS/$C" --no-first-run --no-default-browser-check --use-mock-keychain > out/$S.log 2>&1 & B=$!
for i in $(seq 60); do n=$(se 'count windows'); [ "$n" -gt 0 ] 2>/dev/null && break; sleep 0.5; done; echo "a window after $(since $s): $n"
[ "$n" -gt 0 ] 2>/dev/null || { T 25 sudo -n spindump $B 2 10 -file "$ROOT/out/$S-hang.txt" > /dev/null 2>&1; shot hang; }
se 'set position of window 1 to {620, 40}'; se 'set size of window 1 to {1080, 820}'
s=$(now); T 20 open "$A"; sleep 2; echo "XDM: $(pgrep -lx XDM), open took $(since $s)"; ls ~/Library/Application\ Support/Google/Chrome/NativeMessagingHosts 2>&1
echo "the page for extensions, opened from outside the way the app does it:"; T 15 open -a "/Applications/$C.app" "chrome://extensions/"; sleep 2; shot extensions
do_ click 1675 155; sleep 1.5; shot developer
T 8 open -R "$H/Chrome Extension"; sleep 2; T 8 osascript -e 'tell application "Finder" to set bounds of front window to {20, 60, 600, 560}'; sleep 1; shot before
do_ drag 271 158 1150 560; sleep 2.5; shot dragged
if at "$C" "XDM Download Button"; then echo "INSTALLED by dragging the folder"; else
  type() { T 8 osascript -e "tell application \"System Events\" to $1" 2>&1; }
  at "$C" "Load unpacked" || place="708 211"; do_ click $place; sleep 2; shot choose
  type 'keystroke "g" using {command down, shift down}'; sleep 1; type "keystroke \"$H/Chrome Extension\""; sleep 1; type 'key code 36'; sleep 1.5; shot chosen; type 'key code 36'; sleep 2.5; shot unpacked
  at "$C" "XDM Download Button" && echo "INSTALLED with Load unpacked"
fi
T 15 open -a "/Applications/$C.app" "http://127.0.0.1:8099/"; sleep 2.5; do_ move 940 330; sleep 0.8; shot button
at "$C" "Download" || place="1227 181"; do_ click $place; sleep 1.5; shot list; do_ click 1115 249; sleep 2.5; shot added
do_ click 733 574; sleep 4; shot archive
ls -l ~/Downloads | tail -n +2; cmp ~/Downloads/A\ holiday\ film.mp4 Tests/XDMCoreTests/Fixtures/media/clip.mp4 && echo "the video is right"
[ "$(shasum -a 256 ~/Downloads/big.zip | cut -c1-64)" = "$(cat out/big.sum)" ] && echo "the archive is right"; grep -c "GET /big.zip bytes" out/$S-page.log; cut -c1-90 out/$S-page.log | sort | uniq -c | sort -rn | head -12
kill $SERVER; kill $B; sleep 3; ls -d "$HOME/Library/Application Support/Google/Chrome/"*/Preferences; python3 -I - "$HOME/Library/Application Support/Google/Chrome/Default" <<'P'
import json, sys, os
for f in ('Preferences', 'Secure Preferences'):
    try: e = json.load(open(os.path.join(sys.argv[1], f))).get('extensions', {})
    except Exception as x: print(f, x); continue
    print(f, 'developer mode:', e.get('ui', {}).get('developer_mode'), {k: v.get('path', '')[-40:] for k, v in e.get('settings', {}).items() if v.get('location') == 4})
P
clean; true
