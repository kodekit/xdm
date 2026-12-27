#!/bin/bash
# Where the memory of XDM 1.0.1 goes: hidden, with its window, after closing it, on a Retina screen, while downloading.
. "$(dirname "$0")/common.sh"
A=/Applications/XDM.app; rm -rf $A; ditto build/XDM.app $A; mkdir -p /tmp/t; clang -O2 -o /tmp/t/fp scripts/lab/fp.c; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; swiftc -O -o /tmp/t/hand scripts/lab/hand.swift 2>/dev/null
mkfile -n 3g /tmp/t/big.bin; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!
pid() { pgrep -f 'XDM.app/Contents/MacOS/XDM' | head -1; }
say() { printf '%-44s' "$1"; /tmp/t/fp $(pid); }
parts() { T 20 vmmap --summary $(pid) 2>/dev/null | awk '/REGION TYPE/{f=1} f' | awk 'NR<3 || ($4 ~ /[KM]$/ && ($4 ~ /M$/ || $4+0 >= 200)) || ($5 ~ /[KM]$/ && $5 ~ /M$/)' | cut -c1-110 > out/parts-$1.txt; T 20 footprint $(pid) 2>/dev/null | head -45 > out/footprint-$1.txt; }
close_window() { ui 'click button 1 of window 1' | cut -c1-80; }
for mode in usual retina; do
  if [ $mode = retina ]; then /tmp/t/hand display 960 540 2; sleep 3; fi
  echo "=== $mode"
  open -g $A --args --background; sleep 7; say "hidden after 7 s"; parts $mode-hidden
  open $A; sleep 5; say "window open, empty list"; shot $mode-empty
  for i in 1 2 3 4 5 6 7 8; do $A/Contents/Helpers/xdm add "http://127.0.0.1:1/file$i.zip" > /dev/null; done; sleep 4; say "window open, 8 rows"; shot $mode-rows; parts $mode-window
  ui 'click menu item "Settings…" of menu 1 of menu bar item "XDM" of menu bar 1' | cut -c1-80; sleep 2; say "and the settings"; ui 'click button 1 of window 1' > /dev/null; sleep 1
  close_window; sleep 3; say "window closed for 3 s"; sleep 12; say "window closed for 15 s"; parts $mode-closed
  clean; sleep 1; rm -rf ~/Library/Application\ Support/XDM/downloads.json
done
echo "=== downloading 3 GB from this machine, hidden"
open -g $A --args --background; sleep 6; say "before"; $A/Contents/Helpers/xdm add "http://127.0.0.1:8099/big.bin"; /tmp/t/fp -w 4 $(pid); sleep 3; say "afterwards"
echo "=== downloading 1 GB over the internet, hidden"
s=$(now); $A/Contents/Helpers/xdm add "https://ash-speed.hetzner.com/1GB.bin"; /tmp/t/fp -w 12 $(pid); ls -la ~/Downloads | tail -4; sleep 2; parts download; say "afterwards"
kill $serve; clean; true
