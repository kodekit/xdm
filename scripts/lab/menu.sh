#!/bin/bash
# Quitting from the menu bar item, without and with a download at the speed of a usual line
scripts/vm-icons.sh | tail -1; . "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 3g /tmp/t/big.bin
mkdir -p "$D"; echo '{"speedLimit":25000000,"showsNotifications":false}' > "$D/settings.json"
gone() { local s=$(now); for i in $(seq 60); do [ -z "$(agent)$(window)" ] && { echo "ok    $1: everything ended after $(since $s)"; return; }; sleep 0.25; done; echo "WRONG $1: still there after 15 s"; T 20 sample $(agent) 1 -mayDie -file "out/$2.txt" > /dev/null 2>&1; shot "$2-stuck"; }
quit() { hand click 1705 15; sleep 1.2; shot "$1"; key 'keystroke "Quit"'; sleep 0.4; key 'key code 36'; }
hidden; sleep 2; quit 1-menu; gone "from the menu bar" 1
hidden; sleep 1; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!; sleep 1; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; sleep 6
quit 2-menu; sleep 1.5; shot 2-question; [ -n "$(agent)" ] && echo "ok    it asks first"; key 'key code 53'; sleep 1.5; [ -n "$(agent)" ] && echo "ok    Escape: it goes on"; shot 2-goes-on
quit 3-menu; sleep 1.5; key 'key code 36'; gone "from the menu bar, with a download" 3
open $A; sleep 4; shot 4-paused; grep -o '"state":"[a-z]*"' "$D/downloads.json"; key 'key code 125'; key 'keystroke space'; sleep 3; shot 5-resumed; say "goes on"; key 'keystroke "q" using command down'; sleep 1.5; key 'key code 36'; gone "with Command-Q and a download" 5
kill $serve; clean; true
