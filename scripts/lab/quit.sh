#!/bin/bash
# Closing, quitting and coming back, and the icon in the Dock
. "$(dirname "$0")/two.sh"
kinds() { lsappinfo list 2>/dev/null | grep -A6 '"XDM"' | grep -E 'ASN|type|flavor|bundleID' | cut -c1-160; }
dock() { $H tree Dock 2>/dev/null | grep -c '| XDM\|XDM$\| XDM '; }
hidden; sleep 1; p=$(agent); say "hidden"
open $A; sleep 4; echo "in the Dock: $(dock)"; kinds; shot 1-open; $H tree Dock > out/dock.txt
key 'keystroke "w" using command down'; sleep 2; check "closing the only window ends it" $(there) no; check "the background goes on" "$(agent)" "$p"; say "closed"
open $A; sleep 3; check "it comes back" $(there) yes; echo "in the Dock: $(dock)"; shot 2-again
key 'keystroke "," using command down'; sleep 1; key 'keystroke "w" using command down'; sleep 1; check "closing one of two" $(there) yes; key 'keystroke "w" using command down'; sleep 2; check "closing the other" $(there) no
open $A; sleep 3; key 'keystroke "q" using command down'; sleep 1.5; shot 3-quit; check "quitting ends the window" $(there) no; check "and the background" "$(agent)" ""
[ -n "$(agent)" ] && { sleep 3; check "and the background, later" "$(agent)" ""; T 20 sample $(agent) 1 -mayDie -file out/agent.txt > /dev/null 2>&1; log show --last 20s --info --predicate 'process == "XDM"' 2>/dev/null | tail -100 | cut -c1-300 > out/log.txt; kill -9 $(agent); }
open $A; sleep 4; check "a normal start shows the window" $(there) yes; echo "in the Dock: $(dock)"; shot 4-normal; say "normal start"
kill -9 $(window); sleep 1; open $A; sleep 3; check "back after a crash" $(there) yes; key 'keystroke "q" using command down'; sleep 2; check "quitting after a crash" "$(agent)" ""
[ -n "$(agent)" ] && { T 20 sample $(agent) 1 -mayDie -file out/agent2.txt > /dev/null 2>&1; }
clean; true
