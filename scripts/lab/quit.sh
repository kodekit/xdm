#!/bin/bash
# Closing, quitting and coming back, and the icon in the Dock
scripts/vm-icons.sh | tail -1; . "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 3g /tmp/t/big.bin
dock() { hand tree Dock | grep 'AXDockItem.* XDM' | awk '{print $2, $3}' | tr '\n' ' '; }
in_dock() { local s=$(now) d; for i in $(seq 30); do d=$(dock); [ -n "$d" ] && { echo "in the Dock after $(since $s): $d"; return; }; sleep 0.3; done; echo "NOT in the Dock after $(since $s)"; }
hidden; sleep 1; p=$(agent); say "hidden"; echo "Dock while hidden: '$(dock)'"
open $A; sleep 1; in_dock; sleep 2; shot 1-open; key 'keystroke "w" using command down'; sleep 2; check "closing the only window ends it" $(there) no; check "the background goes on" "$(agent)" "$p"; say "closed"; echo "Dock afterwards: '$(dock)'"
open $A; sleep 3; check "it comes back" $(there) yes
key 'keystroke "," using command down'; sleep 1; key 'keystroke "w" using command down'; sleep 1.5; check "closing one of two" $(there) yes; key 'keystroke "w" using command down'; sleep 2; check "closing the other" $(there) no
open $A; sleep 3; key 'keystroke "q" using command down'; sleep 2; check "quitting ends the window" $(there) no; check "and the background" "$(agent)" ""
open $A; sleep 4; check "a normal start shows the window" $(there) yes; say "normal start"
kill -9 $(window); sleep 1; open $A; sleep 3; check "back after a crash" $(there) yes; key 'keystroke "q" using command down'; sleep 2; check "quitting after a crash" "$(agent)" ""
/tmp/t/serve 8099 /tmp/t/big.bin & serve=$!; open $A; sleep 3; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; sleep 2; key 'keystroke "q" using command down'; sleep 1.5; shot 2-question; check "it asks first" $(there) yes
key 'key code 53'; sleep 1; check "Escape: nothing ends" $(there) yes; key 'keystroke "q" using command down'; sleep 1; key 'key code 36'; sleep 2.5; check "Quit: everything ends" "$(agent)$(window)" ""
hidden; sleep 3; $X tools > /dev/null; shot 3-paused; press $(agent) 'click menu item "Quit XDM" of menu 1 of menu bar item 1 of menu bar 2' ; sleep 2; check "quitting from the menu bar" "$(agent)" ""
[ -n "$(agent)" ] && { T 20 sample $(agent) 1 -mayDie -file out/agent.txt > /dev/null 2>&1; shot 4-still-there; }
kill $serve; clean; true
