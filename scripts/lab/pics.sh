#!/bin/bash
# The settings page of the tools, and the picture of the list and of Properties for the README
scripts/vm-icons.sh | tail -1; . "$(dirname "$0")/two.sh"
picture() { local n=$(hand window XDM); T 10 screencapture -x -o -l $n out/shots/$1.png; }
mkdir -p "$D"; echo '{"speedLimit":9000000,"maximumActive":3,"showsNotifications":false}' > "$D/settings.json"; hidden; $X add "https://download.blender.org/durian/trailer/sintel_trailer-1080p.mp4" "https://archive.org/download/testmp3testfile/mpthreetest.mp3" > /dev/null
open $A; sleep 3; w=$(window); hand press $w "Tools and Formats…"; sleep 2; shot 1-tools; key 'keystroke "w" using command down'
sleep 4; for u in https://download.blender.org/release/Blender4.5/blender-4.5.0-macos-x64.dmg https://video.blender.org/w/8B5QmoLSS3mWJ4fmZZu3Ye https://download.blender.org/demo/movies/BBB/bbb_sunflower_1080p_60fps_normal.mp4.zip https://video.blender.org/w/dmhvQNzwBnrWy1iYzVv5g7; do $X add $u > /dev/null; sleep 0.7; done
for i in 1 2 3 4; do sleep 3; picture list-$i; done
at=$(hand where $w "blender-4.5.0-macos-x64.dmg" AXStaticText); [[ "$at" =~ ^[0-9]+\ [0-9]+$ ]] && hand click $at; key 'keystroke "i" using command down'; sleep 2; shot 2-properties
files; clean; true
