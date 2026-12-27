#!/bin/bash
# The settings after the changes, the other tools at work in the windows, and a picture of the list for the README
scripts/vm-icons.sh | tail -1; . "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c
FB="https://www.facebook.com/cnn/videos/10155529876156509/"
hidden; open $A; sleep 3; key 'keystroke "," using command down'; sleep 1
w=$(window); for tab in Tools Sign-ins; do hand press $w "$tab"; sleep 1.2; shot "1-$tab"; done; key 'keystroke "w" using command down'
key 'keystroke "t" using command down'; sleep 1; key 'keystroke "gallery-dl --version"'; key 'key code 36'; sleep 14; shot 2-gallery; key 'keystroke "w" using command down'
$X add $FB > /dev/null; sleep 9; key 'key code 125'; sleep 0.5; shot 3-list; hand tree $w > out/tree.txt
at=$(hand where $w "Holocaust survivor becomes US citizen" AXStaticText); echo "the row: $at"
cat > /tmp/t/right.swift <<'S'
import CoreGraphics
import Foundation
let a = CommandLine.arguments.dropFirst().compactMap(Double.init), p = CGPoint(x: a[0], y: a[1]), s = CGEventSource(stateID: .hidSystemState)
for t in [CGEventType.mouseMoved, .rightMouseDown, .rightMouseUp] { CGEvent(mouseEventSource: s, mouseType: t, mouseCursorPosition: p, mouseButton: .right)!.post(tap: .cghidEventTap); usleep(80_000) }
S
T 40 swiftc -o /tmp/t/right /tmp/t/right.swift; [[ "$at" =~ ^[0-9]+\ [0-9]+$ ]] && /tmp/t/right $at; sleep 1.2; shot 4-menu; hand press $w "MP3"; sleep 1; shot 5-converting; sleep 14; shot 6-converted; files; say "at the end"
clean; true
