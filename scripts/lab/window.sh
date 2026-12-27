#!/bin/bash
# How the window for setting up the browser looks with the current text. Also what macOS checks when XDM starts.
. "$(dirname "$0")/common.sh"
clean; unset XDM_HOME; A=/Applications/XDM.app; rm -rf "$A"; s=$(now)
swift build -c release --arch x86_64 --product XDMApp 2>&1 | grep -E "error|Build" | tail -4; echo "built after $(since $s)"
ditto build/XDM.app "$A"; cp "$(swift build -c release --arch x86_64 --show-bin-path)/XDMApp" "$A/Contents/MacOS/XDM" && codesign --force --sign - "$A" || exit 1
T 20 open "$A"; sleep 3; ui 'click menu item "Set Up Browser…" of menu 1 of menu bar item "Help" of menu bar 1' | cut -c1-90; sleep 1.5; shot window
T 30 log show --last 12s --info --debug --predicate 'process == "tccd"' 2>/dev/null | grep -A3 "ListenEvent" | cut -c1-900 | head -12
T 20 open -a Calculator; sleep 3; echo "== for comparison, Apple's Calculator"; T 30 log show --last 5s --info --debug --predicate 'process == "tccd"' 2>/dev/null | grep -i "ListenEvent" | grep -i calc | cut -c1-500 | head -4
clean; true
