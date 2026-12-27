#!/bin/bash
# The Properties window, by keyboard and with the (i) button, on a download that is broken off and one with a dead link
. "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 3g /tmp/t/big.bin; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!
hidden; $X add "http://127.0.0.1:1/file.zip" > /dev/null; sleep 1; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; open $A; sleep 3
key 'key code 125'; sleep 0.5; shot 1-selected; key 'keystroke "i" using command down'; sleep 1.5; shot 2-properties; key 'keystroke "w" using command down'; sleep 0.5
at=$($H where XDM "Properties" AXButton 2>&1 | tail -1); echo "a button called Properties: $at"; $H tree XDM > out/tree.txt 2>&1; [ "${at%% *}" -gt 0 ] 2>/dev/null && { $H click $at; sleep 1.5; shot 3-button; }
kill $serve; sleep 3; key 'keystroke "w" using command down'; sleep 0.5; shot 4-broken; key 'key code 125'; key 'keystroke "i" using command down'; sleep 1; shot 5-dead-link
clean; true
