#!/bin/bash
# Answers open questions about macOS and this test machine in one short run, with the app built by an earlier run.
. "$(dirname "$0")/common.sh"; clean; unset XDM_HOME; B=$ROOT/out/bin; mkdir -p $B
APP=/Applications/XDM.app; rm -rf $APP; T 40 hdiutil attach -quiet -nobrowse -mountpoint /tmp/dmg last/build/XDM.dmg && ditto /tmp/dmg/XDM.app $APP; T 20 hdiutil detach -quiet /tmp/dmg
for p in icons flow alert hand; do (swiftc -O scripts/lab/$p.swift -o $B/$p 2> out/$p-build.log || tail -5 out/$p-build.log) & done
(mkdir -p out/pw && cd out/pw && npm i --silent playwright-core > /dev/null 2>&1) & wait
sample_() { T 25 sudo -n sample $1 2 -mayDie -file "out/$2.txt" > /dev/null 2>&1; }
main_() { pgrep -f "$1" | while read p; do ps -o command= -p $p | grep -q -- "--type=" || { echo $p; break; }; done; }

{ echo "== icons"; sw_vers; ps -Ao %cpu,etime,comm | sort -rn | head -8
  T 50 $B/icons & sleep 4
  for n in iconservicesagent iconservicesd; do p=$(pgrep -x $n | head -1); echo "$n: $(ps -o pid=,%cpu=,rss=,etime= -p $p)"; sample_ $p $n; done
  sample_ $(pgrep -x icons) icons; wait $!; wait; } > out/icons.log 2>&1 &
ICONS=$!
T 60 $B/flow > out/flow.log 2>&1 &
FLOW=$!
{ export PLAYWRIGHT=$ROOT/out/pw/node_modules/playwright-core XDM_BROWSER="/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" XDM_APP=$APP/Contents/MacOS/XDM XDM_BIN=$APP/Contents/Helpers XDM_FFMPEG=$APP/Contents/Helpers/ffmpeg
  T 45 node Tests/e2e/run.js ordinary & sleep 14; p=$(main_ "Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"); echo "still running: ${p:-no}"; [ -n "$p" ] && sample_ $p chrome-testing; wait; } > out/download.log 2>&1 &
DOWNLOAD=$!
wait $FLOW $DOWNLOAD; cat out/flow.log; echo "== a download in Chrome for Testing"; cut -c1-300 out/download.log; wait $ICONS; cat out/icons.log; clean

echo "== the first download into the Downloads folder"; H="$HOME/Library/Application Support/XDM"; rm -rf "$H"; rm -f ~/Downloads/go1*
states() { python3 -c "import json;print([(i['title'][:24],i['state'],i['received'],i.get('error','')) for i in json.load(open('$H/downloads.json'))])"; }
T 15 open $APP; for i in $(seq 60); do [ -S "$H/xdm.sock" ] && break; sleep 0.25; done; T 10 $APP/Contents/Helpers/xdm add https://dl.google.com/go/go1.25.0.src.tar.gz; echo "added: $?"
sleep 5; shot downloads-folder; s=$(now); echo "windows: $(ui 'count windows') ($(since $s))"; states
for n in UserNotificationCenter tccd CoreServicesUIAgent; do echo "$n: $(T 10 $B/hand where $n Allow 2>&1 | tail -1)"; done
place=$(T 10 $B/hand where UserNotificationCenter Allow | tail -1); case "$place" in [0-9]*) T 8 $B/hand click $place; sleep 5; shot downloads-allowed; states;; esac; ls -l ~/Downloads | tail -3; clean

probe() { local d=/tmp/Probe$1.app; mkdir -p $d/Contents/MacOS $d/Contents/Resources; cp $B/alert $d/Contents/MacOS/XDM; cp $APP/Contents/Resources/AppIcon.icns $d/Contents/Resources/; sed "s/com.kodekit.xdm/com.kodekit.probe$1/" $APP/Contents/Info.plist > $d/Contents/Info.plist; codesign -s - $d; echo $d/Contents/MacOS/XDM; }
echo "== a question with its own icon"; T 40 $(probe 1) $APP/Contents/Resources/AppIcon.icns; echo "== with the icon macOS finds"; P=$(probe 2); T 40 $P & sleep 5; p=$(pgrep -f Probe2.app | tail -1); [ -n "$p" ] && sample_ $p alert; wait $!

chrome() { rm -rf /tmp/profile$1; "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --user-data-dir=/tmp/profile$1 --no-first-run --no-default-browser-check --use-mock-keychain > out/chrome$1.log 2>&1 & P=$!; s=$(now)
  for i in $(seq 20); do n=$(T 5 osascript -e 'tell application "System Events" to tell process "Google Chrome" to count windows' 2>&1); case "$n" in [1-9]*) break;; esac; sleep 1; done; echo "after $(since $s): windows: $n"; shot chrome$1; case "$n" in [1-9]*) ;; *) sample_ $P chrome$1;; esac; kill $P; sleep 1; kill -9 $P 2>/dev/null; wait $P 2>/dev/null; }
echo "== Google Chrome with a new profile"; chrome 1
echo "== after starting the icon service anew"; T 10 sudo -n killall -9 iconservicesagent iconservicesd; T 20 sudo -n rm -rf /Library/Caches/com.apple.iconservices.store; sleep 1; T 50 $B/icons; chrome 2
T 30 log show --last 8m --info --predicate 'process CONTAINS "iconservices"' 2>/dev/null | tail -300 | cut -c1-400 > out/iconservices-log.txt; clean; rm -rf out/bin out/pw; true
