#!/bin/bash
# The browser tests in Microsoft Edge, and first whether it starts at all.
. "$(dirname "$0")/common.sh"
export XDM_BROWSER="/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"; T 60 "$XDM_BROWSER" --version; P=$(mktemp -d); s=$(now)
T 150 "$XDM_BROWSER" --user-data-dir="$P" --remote-debugging-port=0 --no-first-run --headless=new about:blank > out/edge-start.log 2>&1 & B=$!
for i in $(seq 280); do grep -q "DevTools listening" out/edge-start.log && break; sleep 0.5; done; echo "first start after $(since $s): $(grep -m1 "DevTools" out/edge-start.log)"; kill $B; sleep 1
for part in 1 2 3; do ( T 170 node Tests/e2e/run.js $part/3 > out/edge-$part.txt 2>&1; echo "exit $?" >> out/edge-$part.txt ) & done; wait; cat out/edge-[123].txt; ! grep -q "exit [^0]" out/edge-[123].txt
