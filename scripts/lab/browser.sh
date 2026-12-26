#!/bin/bash
# The browser tests, with the real app instead of `xdm serve`.
. "$(dirname "$0")/common.sh"; clean; APP=$ROOT/build/XDM.app
mkdir -p out/pw && (cd out/pw && npm i --silent playwright-core > /dev/null 2>&1); export PLAYWRIGHT=$ROOT/out/pw/node_modules/playwright-core SHOTS=$ROOT/out/shots
export XDM_BROWSER="/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" XDM_APP=$APP/Contents/MacOS/XDM XDM_BIN=$APP/Contents/Helpers XDM_FFMPEG=$ROOT/vendor/ffmpeg/ffmpeg
s=$(now); for p in 1 2 3; do T 160 node Tests/e2e/run.js $p/3 > out/browser-$p.log 2>&1 & done; wait; cat out/browser-?.log | cut -c1-300; echo "took $(since $s)"; clean; true
