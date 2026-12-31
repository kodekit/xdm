#!/bin/bash
# Temporary: starts the app with a list and takes pictures.
cd "$(dirname "$0")/.."; S=$PWD/build/shots; mkdir -p $S; A=$PWD/build/XDM.app/Contents/MacOS/XDM
export XDM_HOME=/tmp/xh; node dev/seed.js /tmp/xh "$HOME/Downloads" & NODE=$!; until [ -s /tmp/xh/settings.json ]; do sleep 0.5; done; sleep 0.5
"$A" > /tmp/app.log 2>&1 & sleep 8
swiftc -o /tmp/win dev/win.swift
shot() { /tmp/win | tee -a /tmp/win.log; ID=$(/tmp/win | head -1 | cut -d' ' -f1); screencapture -x -o -l$ID $S/$1.png; echo "shot $1 $ID"; }
key() { osascript -e "tell application \"System Events\" to keystroke \"$1\" using $2" 2>&1; sleep ${3:-1.5}; }
mem() { for p in $(pgrep -f 'XDM.app/Contents/MacOS/XDM'); do echo "$1: $(ps -o args= -p $p | sed 's/.*MacOS.//') $(footprint -p $p 2>/dev/null | grep -Eo 'Footprint: .*' | head -1)"; done; }
sleep 6; shot 01-first; mem list
if [ -z "$(/tmp/win)" ]; then for p in $(pgrep -f 'XDM --window'); do sample $p 2 -file /tmp/sample.txt; head -120 /tmp/sample.txt; done; ps aux | grep XDM; log show --last 1m --predicate 'process == "XDM"' --style compact | grep -iE "error|exception|fault|constraint" | tail -40; cat /tmp/app.log; exit 1; fi
osascript -e 'tell application "System Events" to key code 125' ; sleep 1; osascript -e 'tell application "System Events" to key code 125'; sleep 1; shot 02-selected; screencapture -x $S/02-screen.png
source dev/steps.sh
mem end; cat /tmp/app.log
osascript -e 'tell application "System Events" to keystroke "w" using command down'; sleep 20; mem closed; kill $NODE; pkill -f XDM.app; true
