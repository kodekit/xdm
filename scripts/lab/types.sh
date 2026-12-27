#!/bin/bash
# The quickest way to hear what the compiler has to say about the app.
. "$(dirname "$0")/common.sh"
s=$(now); swift build --product XDMApp > out/build.txt 2>&1; echo "debug build: exit $?, $(since $s)"
grep -E "^/.*(error|warning):" out/build.txt | sort -u | sed "s|$ROOT/||" | cut -c1-300 | head -70
! grep -q "error:" out/build.txt
