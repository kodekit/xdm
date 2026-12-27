#!/bin/bash
# Where does a command wait that is run from the window, and a lookup?
. "$(dirname "$0")/two.sh"
hidden; sleep 1; s=$(now); $X run yt-dlp --version; echo "from the command line: $(since $s)"
open $A; sleep 3; key 'keystroke "t" using command down'; sleep 1.5; key 'keystroke "--version"'; s=$(now); key 'key code 36'
for i in 1 2 3 4 5 6; do sleep 1.5; echo "--- $(since $s)"; tree_of; done
shot command; w=$(window); T 20 sample $w 1 -mayDie -file out/window.txt > /dev/null 2>&1; T 20 sample $(agent) 1 -mayDie -file out/agent.txt > /dev/null 2>&1
p=$(pgrep -f 'python3.13 -I' | head -1); [ -n "$p" ] && { T 20 sample $p 1 -mayDie -file out/python.txt > /dev/null 2>&1; lsof -p $p 2>/dev/null | tail -15 | cut -c1-200; }
T 30 log show --last 40s --predicate 'process == "tccd" OR process == "syspolicyd" OR process == "XprotectService"' 2>/dev/null | tail -300 | cut -c1-400 > out/system.txt
key 'keystroke "w" using command down'; sleep 1; shot command-closed; key 'keystroke "n" using command down'; sleep 1; key 'keystroke "https://archive.org/details/BigBuckBunny_124"'; s=$(now)
for i in 1 2 3 4 5; do sleep 4; echo "--- $(since $s)"; tree_of; done; shot add
s=$(now); T 60 $X look "https://archive.org/details/BigBuckBunny_124" | head -5; echo "from the command line: $(since $s)"; shot add-later
clean; true
