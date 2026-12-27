#!/bin/bash
# The menu of a row, Properties, and a download whose link dies: with a new one it goes on where it stopped
. "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 6g /tmp/t/big.bin; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!
hidden; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; open $A; sleep 3; w=$(window); hand tree $w > out/tree.txt
at=$(sed -nE 's/.*AXButton ([0-9]+),([0-9]+) 28x28 Properties.*/\1 \2/p' out/tree.txt | head -1); at="$((${at% *} + 14)) $((${at#* } + 14))"; echo "(i) in the row: $at"; hand click $at; sleep 1.5; shot 1-properties; press $w 'get name of every window'
kill $serve; sleep 6; shot 2-link-dead; hand tree $w > out/tree-dead.txt; grep -E "AXTextField|AXStaticText" out/tree-dead.txt | head -30
/tmp/t/serve 8100 /tmp/t/big.bin & serve=$!
at=$(hand where $w "http://127.0.0.1:8099/big.bin"); echo "the link: $at"; hand click $at; sleep 0.5; key 'keystroke "a" using command down'; key 'keystroke "http://127.0.0.1:8100/big.bin"'; sleep 0.5; shot 3-typed
at=$(hand where $w "Use This Link" AXButton); hand click $at; sleep 2.5; shot 4-goes-on; hand tree $w | grep -E "AXStaticText .* (of|Yes|MB|GB)" | head -8
key 'keystroke "w" using command down'; sleep 0.7; key 'key code 125'; at=$(hand where $w "big.bin" AXStaticText); echo "the row: $at"
cat > /tmp/t/right.swift <<'S'
import CoreGraphics
import Foundation
let a = CommandLine.arguments.dropFirst().compactMap(Double.init), p = CGPoint(x: a[0], y: a[1]), s = CGEventSource(stateID: .hidSystemState)
for t in [CGEventType.mouseMoved, .rightMouseDown, .rightMouseUp] { CGEvent(mouseEventSource: s, mouseType: t, mouseCursorPosition: p, mouseButton: .right)!.post(tap: .cghidEventTap); usleep(80_000) }
S
T 40 swiftc -o /tmp/t/right /tmp/t/right.swift; /tmp/t/right $at; sleep 1.2; shot 5-menu; key 'key code 53'; sleep 6; $X tools > /dev/null; shot 6-end; files; du -h ~/Downloads/big.bin
kill $serve; clean; true
