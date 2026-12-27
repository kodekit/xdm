#!/bin/bash
# Quitting with a download running: from the menu bar item without and with a window, and with Command-Q
s0=$(date +%s); scripts/vm-icons.sh | tail -1
swift build --arch x86_64 --product XDMApp 2>&1 | grep -E "error|Build" | tail -3
cp "$(swift build --arch x86_64 --show-bin-path)/XDMApp" build/XDM.app/Contents/MacOS/XDM && codesign --force --sign - build/XDM.app 2>&1 | tail -1; echo "built after $(( $(date +%s) - s0 )) s"
. "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 3g /tmp/t/big.bin; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!
mkdir -p "$D"; echo '{"speedLimit":15000000,"showsNotifications":false}' > "$D/settings.json"
fpid() { T 5 osascript -e 'tell application "System Events" to get unix id of first process whose frontmost is true' 2>&1; }
# XDM ignores a request for its window in the first 3 s after a start in the background
start() { rm -f "$D/downloads.json"; open -g $A --args --background; until_true 15 test -S "$D/xdm.sock"; sleep 4; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; }
ask() { hand click 1705 15; sleep 1.5; key 'keystroke "Quit"'; sleep 0.4; key 'key code 36'; t=$(now); }
asked() { for i in $(seq 16); do w=$(window); [ -n "$w" ] && [ "$(fpid)" = "$w" ] && { n=$(press $w 'get subrole of windows'); echo "ok    $1: in front with the keyboard after $(since $t); windows: $n"; return; }; sleep 0.4; done; echo "WRONG $1: in front is $(fpid), window '$(window)', background $(agent)"; shot "wrong-$RANDOM"; }
gone() { local s=$(now); for i in $(seq 32); do [ -z "$(agent)$(window)" ] && { echo "ok    $1: ended after $(since $s)"; return; }; sleep 0.25; done; echo "WRONG $1: still there. background $(agent), window '$(window)'"; shot "stuck-$RANDOM"; clean; }
for round in 1 2; do echo "== round $round"; start; T 20 open -a Calculator; sleep 2
  ask; asked "without a window"; [ $round = 1 ] && shot 1-question; first=$w; ask; sleep 1; asked "asked again"; check "the same question" "$(window)" "$first"; [ $round = 1 ] && shot 1-again; key 'key code 53'; sleep 2; check "Escape: the question is gone" "$(there)" no; [ -n "$(agent)" ] && echo "ok    the download goes on: $(grep -o '"state":"[a-z]*"' "$D/downloads.json" | head -1)"
  T 20 open -a Calculator; sleep 1.5; ask; asked "once more"; key 'key code 36'; gone "Return"
  start; open $A; sleep 4; T 20 open -a Calculator; sleep 1.5; ask; asked "with a window"; [ $round = 1 ] && shot 2-question; ask; sleep 1; asked "with a window, asked again"; key 'key code 53'; sleep 2; check "Escape: the window stays" "$(there)" yes
  T 20 open -a Calculator; sleep 1.5; ask; asked "with a window, once more"; key 'key code 36'; gone "Return with a window"
  start; open $A; sleep 4; echo "      in front: $(fpid), window $(window)"; key 'keystroke "q" using command down'; sleep 1.5; [ $round = 1 ] && shot 3-commandq; key 'key code 36'; gone "Command-Q and Return"; done
start; open $A; sleep 3; T 20 osascript -e 'tell application "XDM" to quit' > /dev/null 2>&1 & sleep 9; echo "      quit by a script: windows $(press $(window) 'get subrole of windows')"; key 'key code 36'; gone "Quit by a script and Return"
open $A; sleep 5; echo "      afterwards: $(grep -o '"state":"[a-z]*"' "$D/downloads.json" | head -1)"; shot 4-paused
kill $serve; clean; true
