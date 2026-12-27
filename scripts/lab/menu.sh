#!/bin/bash
# Quitting from the menu bar item, without and with a download at the speed of a usual line
scripts/vm-icons.sh | tail -1; . "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 3g /tmp/t/big.bin
mkdir -p "$D"; echo '{"speedLimit":15000000,"showsNotifications":false}' > "$D/settings.json"
gone() { local s=$(now); for i in $(seq 60); do [ -z "$(agent)$(window)" ] && { echo "ok    $1: everything ended after $(since $s)"; return; }; sleep 0.25; done; echo "WRONG $1: still there after 15 s"; shot "$2-stuck"; }
quit() { hand click 1705 15; sleep 1.2; shot "$1"; key 'keystroke "Quit"'; sleep 0.4; key 'key code 36'; }
hidden; sleep 2; quit 1-menu; gone "from the menu bar" 1
hidden; sleep 1; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!; sleep 1; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; T 20 open -a Calculator; sleep 4
quit 2-menu; sleep 3; shot 2-question; echo "in front: $(front)"; check "the window program asks" "$(there)" yes; quit 2-again; sleep 1.5; shot 2-asked-twice
key 'key code 53'; sleep 2.5; shot 2-goes-on; check "Escape: the question is gone" "$(there)" no; [ -n "$(agent)" ] && echo "ok    the download goes on"; say "after the question"
open $A; sleep 3.5; T 20 open -a Calculator; sleep 1.5; quit 3-menu; sleep 2.5; shot 3-question; key 'key code 53'; sleep 2; check "Escape with a window: it stays" "$(there)" yes; key 'keystroke "w" using command down'; sleep 2; shot 3-closed
quit 4-menu; sleep 3; key 'key code 36'; gone "from the menu bar, with a download" 4
open $A; sleep 4; shot 5-paused; grep -o '"state":"[a-z]*"' "$D/downloads.json"; key 'key code 125'; key 'keystroke space'; sleep 3; shot 5-resumed; key 'keystroke "q" using command down'; sleep 1.5; key 'key code 36'; gone "with Command-Q and a download" 5
kill $serve; clean; true
