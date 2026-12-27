#!/bin/bash
# Does macOS ask before XDM saves to Downloads? And what does XDM say after a No?
. "$(dirname "$0")/common.sh"
clean; unset XDM_HOME; A=/Applications/XDM.app; X="$A/Contents/Helpers/xdm"; rm -rf "$A"; swiftc -O scripts/lab/hand.swift -o out/hand & s=$(now)
swift build -c release --arch x86_64 --product XDMApp 2>&1 | grep -E "error|Build" | tail -4; wait; echo "built after $(since $s)"
ditto build/XDM.app "$A"; cp "$(swift build -c release --arch x86_64 --show-bin-path)/XDMApp" "$A/Contents/MacOS/XDM" && codesign --force --sign - "$A" || exit 1
node scripts/lab/page.js out > out/denied-page.log & SERVER=$!
tcc() { T 30 log show --last "$1" --info --debug --predicate 'process == "tccd"' 2>/dev/null | grep -iE "kodekit|XDM" | grep -iE "Downloads|SystemPolicy|AUTHREQ_RESULT|prompt" | cut -c1-330 | tail -${2:-8}; }
in_db() { sudo -n sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "$1"; }
right=0; yes() { echo "   YES: $1"; right=$((right + 1)); }
echo "== the first download"; rm -f ~/Downloads/clip*; T 20 open "$A"; sleep 3; T 15 "$X" add "http://127.0.0.1:8099/clip.mp4"; sleep 4; shot denied-first; ls ~/Downloads
cmp ~/Downloads/clip.mp4 Tests/XDMCoreTests/Fixtures/media/clip.mp4 && yes "saved without a question"; tcc 12s
echo "== refused"; T 15 osascript -e 'tell application "XDM" to quit'; sleep 1; in_db ".schema access" | head -20
in_db "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, indirect_object_identifier, flags) VALUES ('kTCCServiceSystemPolicyDownloadsFolder', 'com.kodekit.xdm', 0, 0, 2, 1, 'UNUSED', 0);"
in_db "SELECT service, client, auth_value FROM access WHERE client LIKE '%xdm%';"; sudo -n killall tccd; sleep 1
T 20 open "$A"; sleep 3; T 15 "$X" add "http://127.0.0.1:8099/clip.mp4"; sleep 4; shot denied-refused; ls ~/Downloads; tcc 12s
T 12 out/hand tree XDM | grep -iE "save|allow|System Settings|Could not" | head -5
kill $SERVER; clean; echo "$right"; true
