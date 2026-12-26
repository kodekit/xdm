#!/bin/bash
# Works the finished app the way a person does, and takes pictures.
. "$(dirname "$0")/common.sh"
APP=$ROOT/build/XDM.app RUN=$APP/Contents/MacOS/XDM CLI=$APP/Contents/Helpers/xdm G=https://dl.google.com/go
export XDM_HOME=$ROOT/out/home; mkdir -p "$XDM_HOME" out/files; clean
until_socket() { for i in $(seq 100); do [ -S "$XDM_HOME/xdm.sock" ] && "$CLI" add 2>&1 | grep -qv "not running" && break; sleep 0.1; done; }
use() { echo "$1: $(ps -o rss= -p $2 | awk '{printf "%d MB resident", $1/1024}'), footprint $(T 10 footprint -p $2 2>/dev/null | grep -m1 -oE 'Footprint: [0-9.]+ [KMG]B')"; }
# watch NAME SECONDS PID COMMAND...: if the command takes longer than that, says so and records what the app is doing
watch() { local n=$1 t=$2 p=$3; shift 3; local s=$(now); "$@" & local w=$!; (sleep $t; kill -0 $w 2>/dev/null && { echo "SLOW: $n"; look_into $p slow-$n; shot slow-$n; }) & local k=$!; wait $w; echo "$n: $(since $s)"; kill $k 2>/dev/null; }
alive() { kill -0 $PID 2>/dev/null; }
states() { python3 -c "import json;print([(i['title'][:24],i['state'],i['received'],i.get('error','')) for i in json.load(open('$XDM_HOME/downloads.json'))])"; }

swiftc -O scripts/lab/icons.swift -o out/icons && T 100 out/icons
echo "== yt-dlp"; "$CLI" update
echo "{\"folder\":\"file://$ROOT/out/files/\",\"speedLimit\":4000000,\"updatesYTDLP\":false}" > "$XDM_HOME/settings.json"
s=$(now); "$RUN" -NSApplicationCrashOnExceptions YES > out/run.log 2>&1 & PID=$!
until_socket; echo "ready after $(since $s)"; sleep 1; use "idle with window" $PID; shot empty
watch add1 3 $PID "$CLI" add "$G/go1.25.0.linux-arm64.tar.gz"
watch add5 3 $PID "$CLI" add "$G/go1.25.0.windows-amd64.zip" "https://www.facebook.com/watch/?v=647537299265662" "$G/nothing-here.zip" "https://www.instagram.com/p/aye83DjauH/" "$G/go1.25.0.src.tar.gz"
sleep 6; ui 'set frontmost to true'; use "downloading" $PID; shot main
ui 'key code 125'; ui 'key code 125'; sleep 0.4; shot selected; ui 'keystroke space'; sleep 1; shot paused; ui 'keystroke space'
echo "== add"; ui 'keystroke "n" using command down'; sleep 0.8; ui 'keystroke "https://www.instagram.com/p/aye83DjauH/"'; sleep 0.6; shot add-looking; sleep 5; shot add-found
ui 'key code 53'; sleep 0.5; ui 'keystroke "," using command down'; sleep 1; shot settings-general; ui 'keystroke "w" using command down'; sleep 0.4
echo "== quit while downloading"; watch key 4 $PID ui 'keystroke "q" using command down'; sleep 1; shot quit-question; ui 'key code 36'; sleep 2.5
if alive; then echo "STILL RUNNING"; look_into $PID quit; shot quit; T 10 osascript -e 'tell application "XDM" to quit' 2>&1; sleep 2; alive && { echo "STILL RUNNING after an Apple event"; kill -9 $PID; }; fi
wait $PID; echo "gone, exit $?"; states

echo "== again, hidden, and everything resumed"; sed -i '' 's/4000000/0/' "$XDM_HOME/settings.json"
"$RUN" --background -NSApplicationCrashOnExceptions YES > out/run2.log 2>&1 & PID=$!; until_socket; sleep 2; echo "windows: $(ui 'count windows')"; use "in the menu bar" $PID
c=$(ps -o cputime= -p $PID); sleep 10; echo "processor time while idle for 10 s: $c -> $(ps -o cputime= -p $PID)"
"$CLI" add "$G/go1.25.0.src.tar.gz.sha256"; sleep 1; echo "windows: $(ui 'count windows')"; T 15 open "$APP"; sleep 1.5; echo "after opening it: $(ui 'count windows')"
ui 'click menu item "Resume All" of menu 1 of menu bar item "Downloads" of menu bar 1' > /dev/null; sleep 12; shot resumed; states
curl -s "$G/go1.25.0.windows-amd64.zip" | cmp - out/files/go1.25.0.windows-amd64.zip && echo "the resumed file is right"; ls -l out/files | cut -c1-150
echo "== quit while idle"; ui 'keystroke "q" using command down'; sleep 2.5; if alive; then echo "STILL RUNNING"; look_into $PID quit2; shot quit2; kill -9 $PID; fi; wait $PID; echo "gone, exit $?"

echo "== what the start spends its time on"; T 20 sudo -n sample XDM 3 -wait -mayDie -file out/launch.txt > /dev/null 2>&1 & sleep 1; "$RUN" > out/run3.log 2>&1 & PID=$!; sleep 6
T 10 osascript -e 'tell application "XDM" to quit' 2>&1; sleep 2; alive && { echo "STILL RUNNING after an Apple event"; look_into $PID quit3; kill -9 $PID; }; wait $PID; echo "gone, exit $?"
cat out/run.log out/run2.log out/run3.log | head -20; mkdir -p out/crashes; cp ~/Library/Logs/DiagnosticReports/*XDM* out/crashes/ 2>/dev/null; ls out/crashes; clean; rm -rf out/files; true
