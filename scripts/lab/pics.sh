#!/bin/bash
# The settings page of the tools, and the picture of the list and of Properties for the README
scripts/vm-icons.sh | tail -1; . "$(dirname "$0")/two.sh"
picture() { local n=$(hand window $w); T 10 screencapture -x -o -l $n out/shots/$1.png; }
hidden; $X add "https://download.blender.org/durian/trailer/sintel_trailer-1080p.mp4" "https://video.blender.org/w/8B5QmoLSS3mWJ4fmZZu3Ye" > /dev/null
open $A; sleep 3; w=$(window); hand press $w "Tools and Formats…"; sleep 2; shot 1-tools; key 'keystroke "w" using command down'
sleep 20; $X add "https://download.blender.org/release/Blender4.5/blender-4.5.0-macos-x64.dmg" "https://download.blender.org/demo/movies/BBB/bbb_sunflower_1080p_60fps_normal.mp4.zip" > /dev/null
for i in 1 2 3 4; do sleep 3; picture list-$i; done
at=$(hand where $w "blender-4.5.0-macos-x64.dmg" AXStaticText); [[ "$at" =~ ^[0-9]+\ [0-9]+$ ]] && hand click $at; key 'keystroke "i" using command down'; sleep 2; shot 2-properties
files; clean; true
