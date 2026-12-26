#!/bin/bash
# Works the finished app the way a person does, and takes pictures.
. "$(dirname "$0")/common.sh"
APP=$ROOT/build/XDM.app RUN=$APP/Contents/MacOS/XDM CLI=$APP/Contents/Helpers/xdm
export XDM_HOME=$ROOT/out/home; mkdir -p "$XDM_HOME" out/files out/shots
ui() { T 15 osascript -e "tell application \"System Events\" to tell process \"XDM\" to $1" 2>&1; }
shot() { screencapture -x "out/shots/$1.png"; }
until_socket() { for i in $(seq 100); do [ -S "$XDM_HOME/xdm.sock" ] && "$CLI" add 2>&1 | grep -qv "not running" && break; sleep 0.1; done; }
use() { echo "$1: $(ps -o rss=,%cpu= -p $2 | awk '{printf "%d MB resident, %s %% CPU", $1/1024, $2}'), footprint $(footprint -p $2 2>/dev/null | grep -m1 -oE 'Footprint: [0-9.]+ [KMG]B')"; }

echo "== size"; du -sh "$APP" build/XDM.dmg; ls -l "$APP"/Contents/MacOS "$APP"/Contents/Helpers | awk 'NF>8{print $5,$9}'; lipo -archs "$RUN" "$APP"/Contents/Helpers/*; codesign -dv "$APP" 2>&1 | grep -E "Identifier|Signature|flags"

echo "== window"
cat > "$XDM_HOME/settings.json" <<J
{"folder":"file://$ROOT/out/files/","speedLimit":4000000,"updatesYTDLP":false,"showsNotifications":true}
J
start=$(date +%s); "$RUN" > out/run.log 2>&1 & PID=$!
until_socket; echo "ready after about $(($(date +%s) - start)) s"; sleep 1.5; use "idle with window" $PID; shot empty
G=https://dl.google.com/go
"$CLI" add "$G/go1.25.0.linux-arm64.tar.gz" "$G/go1.25.0.windows-amd64.zip" "https://www.facebook.com/watch/?v=647537299265662" "$G/nothing-here.zip" "https://www.instagram.com/p/aye83DjauH/" "$G/go1.25.0.src.tar.gz"
sleep 7; ui 'set frontmost to true'; use "downloading" $PID; shot main
ui 'get {position, size, title} of window 1'; T 15 osascript -e 'tell application "System Events" to tell process "XDM" to get {role, title, description, value} of every UI element of window 1' 2>&1 | cut -c1-600
ui 'key code 125'; ui 'key code 125'; sleep 0.4; shot selected; ui 'keystroke space'; sleep 1; shot paused; ui 'keystroke space'

echo "== add"
ui 'keystroke "n" using command down'; sleep 0.8; shot add-empty; ui 'keystroke "https://www.facebook.com/watch/?v=647537299265662"'; sleep 6; shot add-found
ui 'click pop up button 1 of window 1' & sleep 1.5; shot add-qualities; ui 'key code 53'; wait %2 2>/dev/null
ui 'key code 53'; sleep 0.5
echo "== settings"
ui 'keystroke "," using command down'; sleep 1; shot settings-general
for pane in Downloads Videos Browser; do ui "click button \"$pane\" of toolbar 1 of window 1"; sleep 0.9; shot "settings-$pane"; done
ui 'keystroke "w" using command down'
echo "== menu bar"; ui 'click menu bar item 1 of menu bar 2' & sleep 1.5; shot menubar; ui 'key code 53'; sleep 0.5
echo "== dark"; osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'; sleep 1.2; shot dark
ui 'keystroke "," using command down'; sleep 1; shot dark-settings; ui 'keystroke "w" using command down'; osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'
echo "== quit"; ui 'keystroke "q" using command down'; sleep 1; shot quit; ui 'key code 36'; sleep 2; kill -0 $PID 2>/dev/null && echo "STILL RUNNING" || echo "gone"
python3 -c "import json;print([(i['title'][:40],i['state'],i['received'],i.get('error','')) for i in json.load(open('$XDM_HOME/downloads.json'))])"
echo "== again, hidden, with everything resumed"
sed -i '' 's/4000000/0/' "$XDM_HOME/settings.json"; "$RUN" --background > out/run2.log 2>&1 & PID=$!; until_socket; sleep 2; ui 'get {visible, count of windows}'; use "idle in the menu bar" $PID
"$CLI" add "$G/go1.25.0.darwin-amd64.pkg"; sleep 3; open -g "$APP" --args --background; sleep 1; ui 'count of windows'; shot reopened; kill $PID; ls -l out/files | cut -c1-150
top -l 1 -n 5 -o mem -stats pid,command,cpu,mem | tail -6
cat out/run.log out/run2.log | head -20

echo "== browser, with the app"
(mkdir -p out/pw && cd out/pw && npm i --silent playwright-core > /dev/null 2>&1); export PLAYWRIGHT=$ROOT/out/pw/node_modules/playwright-core
export XDM_BROWSER="/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" XDM_APP=$RUN XDM_BIN=$APP/Contents/Helpers XDM_FFMPEG=$ROOT/vendor/ffmpeg/ffmpeg
unset XDM_HOME; SHOTS=out/shots T 100 scripts/test-browser.sh; echo "exit $?"
rm -rf out/pw out/files; true
