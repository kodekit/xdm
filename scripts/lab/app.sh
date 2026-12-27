#!/bin/bash
# The two programs of XDM 2 on Tahoe: do they build, what do they weigh, and do they come and go as they should?
. "$(dirname "$0")/common.sh"
s=$(now); swift build -c release --arch x86_64 > out/build.txt 2>&1; code=$?; echo "build: exit $code, $(since $s)"; grep -E "error:|warning:" out/build.txt | sort -u | sed "s|$ROOT/||" | cut -c1-260 | head -60
[ $code = 0 ] || exit 1
BIN=$(swift build -c release --arch x86_64 --show-bin-path)
cp "$BIN/XDMApp" build/XDM.app/Contents/MacOS/XDM; cp "$BIN/xdm" "$BIN/xdm-host" "$BIN/xdm-js" build/XDM.app/Contents/Helpers/
rm -rf build/XDM.app/Contents/Resources/Extension; cp -R Extension build/XDM.app/Contents/Resources/Extension
sed "s/@VERSION@/2.0.0/" Support/Info.plist > build/XDM.app/Contents/Info.plist
strip -x build/XDM.app/Contents/MacOS/XDM build/XDM.app/Contents/Helpers/xdm*; codesign --force --sign - build/XDM.app/Contents/Helpers/* 2>/dev/null; codesign --force --sign - build/XDM.app
A=/Applications/XDM.app; rm -rf $A; ditto build/XDM.app $A; mkdir -p /tmp/t; clang -O2 -o /tmp/t/fp scripts/lab/fp.c; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; swiftc -O -o /tmp/t/hand scripts/lab/hand.swift 2>/dev/null
X=$A/Contents/Helpers/xdm; D="$HOME/Library/Application Support/XDM"
agent() { pgrep -f 'XDM.app/Contents/MacOS/XDM' | while read p; do ps -o args= -p $p | grep -q -- --window || echo $p; done | head -1; }
window() { pgrep -f 'XDM.app/Contents/MacOS/XDM --window' | head -1; }
say() { printf '%-44s background %s' "$1" "$(/tmp/t/fp $(agent))"; local w=$(window); [ -n "$w" ] && printf '%-44s window     %s' "" "$(/tmp/t/fp $w)"; true; }
win() { T 15 osascript -e "tell application \"System Events\" to tell (first process whose unix id is $(window)) to $1" 2>&1 | cut -c1-600; }
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "WRONG $1: $2 instead of $3"; fi; }
there() { [ -n "$(window)" ] && echo yes || echo no; }
parts() { T 20 vmmap --summary $1 2>/dev/null | awk '/REGION TYPE/{f=1} f' | cut -c1-110 > out/parts-$2.txt; T 20 footprint $1 2>/dev/null | head -45 > out/footprint-$2.txt; }
mkfile -n 3g /tmp/t/big.bin; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!

echo "=== first start, hidden, installs yt-dlp"
rm -rf "$D"; open -g $A --args --background; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do sleep 2.5; [ -f "$D/tools/yt-dlp/installed.json" ] && break; done; sleep 3; say "after the installation"; check "no window" $(there) no; parts $(agent) agent
echo "=== windows"
open $A; sleep 4; check "open brings the window" $(there) yes; say "window open, empty list"; shot 1-empty; win 'get name of every window'
for i in 1 2 3 4 5 6; do $X add "http://127.0.0.1:1/file$i.zip" > /dev/null; done; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; sleep 5; say "window open, 7 rows"; shot 2-rows; parts $(window) window
win 'set value of attribute "AXSelectedRows" of table 1 of scroll area 1 of group 1 of splitter group 1 of group 1 of window 1 to {row 7 of table 1 of scroll area 1 of group 1 of splitter group 1 of group 1 of window 1}'
/tmp/t/hand tree XDM > out/tree.txt 2>&1
win 'keystroke "i" using command down'; sleep 2; shot 3-properties; win 'get name of every window'; win 'keystroke "w" using command down'; sleep 1
for tab in General Downloads Tools Sign-ins Browser; do win 'keystroke "," using command down' > /dev/null; sleep 0.7; win "click button \"$tab\" of toolbar 1 of window 1" > /dev/null; sleep 1.2; shot 4-$tab; done; win 'keystroke "w" using command down'; sleep 1
win 'keystroke "n" using command down'; sleep 1; win 'keystroke "https://archive.org/details/BigBuckBunny_124"'; sleep 14; shot 5-add; win 'keystroke "w" using command down'; sleep 1
win 'keystroke "t" using command down'; sleep 1.5; win 'keystroke "--version"'; win 'key code 36'; sleep 3; shot 6-command; win 'keystroke "w" using command down'; sleep 1
say "after all windows were open"
echo "=== coming and going"
p=$(agent); win 'keystroke "w" using command down'; sleep 2.5; check "closing the last window ends the window" $(there) no; check "the background goes on" "$(agent)" "$p"; say "window closed"
open $A; sleep 3; check "open brings it back" $(there) yes; kill -9 $(window); sleep 1; check "a crash of the window" "$(agent)" "$p"; open $A; sleep 3; check "open after the crash" $(there) yes
win 'keystroke "q" using command down'; sleep 3; check "quitting ends the window" $(there) no; check "and the background" "$(agent)" ""
open $A; sleep 4; check "a normal start shows the window" $(there) yes; kill -9 $(agent); sleep 2; check "the window ends with the background" $(there) no
echo "=== downloading 3 GB from this machine, hidden"
open -g $A --args --background; sleep 5; say "before"; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; /tmp/t/fp -w 6 $(agent); sleep 4; say "afterwards"
open $A; sleep 3; shot 7-list; win 'keystroke "w" using command down'; sleep 2.5; say "after a window in between"
kill $serve; clean; true
