#!/bin/bash
# The first start of a large app on a fresh machine takes minutes, because macOS checks all of it. This gets it over with while other things compile.
. "$(dirname "$0")/common.sh"
s=$(now); "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --version; echo "version after $(since $s)"
"/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing" --version; echo "testing after $(since $s)"
s=$(now); "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --no-first-run --no-default-browser-check > out/warm-chrome.log 2>&1 & P=$!
for i in $(seq 60); do n=$(T 10 osascript -e 'tell application "System Events" to tell process "Google Chrome" to count windows' 2>&1); [ "$n" != 0 ] && [ "${n#*rror}" = "$n" ] && break; sleep 2; done
echo "Chrome window after $(since $s): $n"; sleep 2; shot warm; kill $P; wait $P 2>/dev/null; tail -5 out/warm-chrome.log | cut -c1-300
