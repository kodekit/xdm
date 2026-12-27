#!/bin/bash
# What the smallest programs of each kind cost, on a usual and on a Retina screen.
. "$(dirname "$0")/common.sh"
mkdir -p /tmp/t; clang -O2 -o /tmp/t/fp scripts/lab/fp.c; swiftc -O -o /tmp/t/hand scripts/lab/hand.swift 2>/dev/null; swiftc -O -o /tmp/t/proto scripts/lab/proto.swift || exit 1
for mode in usual retina; do
  if [ $mode = retina ]; then /tmp/t/hand display 960 540 2; sleep 3; fi
  echo "=== $mode"
  for what in nothing plain symbol drawn window window-drawn window-table window-split window-full "window-full 8bit" "window-full closes" "symbol window-full closes"; do
    if [ $mode = retina ]; then case "$what" in nothing|plain|symbol|drawn) continue;; esac; fi
    /tmp/t/proto $what > /dev/null 2>&1 & p=$!; sleep 4.5; printf '%-28s' "$what"; /tmp/t/fp $p
    f=$(echo "$mode-$what" | tr ' ' '-'); T 20 vmmap --summary $p 2>/dev/null | awk '/REGION TYPE/{f=1} f' > out/$f.txt; case "$what" in window*) shot $f;; esac
    kill $p; wait $p 2>/dev/null
  done
done
true
