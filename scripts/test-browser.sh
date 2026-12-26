#!/bin/sh
# Runs the browser tests in three parts side by side. Needs a built xdm (swift build) and Playwright.
cd "$(dirname "$0")/.." || exit 1
out=$(mktemp -d)
for part in 1 2 3; do
  { node Tests/e2e/run.js $part/3 > "$out/$part" 2>&1; echo $? > "$out/$part.code"; } &
done
wait
cat "$out"/1 "$out"/2 "$out"/3
failed=$(cat "$out"/*.code | grep -vc '^0$')
rm -rf "$out"
exit "$failed"
