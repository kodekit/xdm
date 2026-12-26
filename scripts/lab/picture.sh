#!/bin/bash
# The picture for the README: real downloads of free films and programs, as sharp as the screen allows.
. "$(dirname "$0")/common.sh"; clean; [ -x out/hand ] || swiftc -O scripts/lab/hand.swift -o out/hand || exit 1
APP=$ROOT/build/XDM.app RUN=$APP/Contents/MacOS/XDM CLI=$APP/Contents/Helpers/xdm; export XDM_HOME=/tmp/picture; rm -rf $XDM_HOME out/films; mkdir -p $XDM_HOME out/films
cp -R out/home/tools $XDM_HOME/; B=https://download.blender.org F=https://video.blender.org/w
settings() { echo "{\"folder\":\"file://$ROOT/out/films/\",\"speedLimit\":$1,\"maximumActive\":3,\"updatesYTDLP\":false,\"showsNotifications\":false}" > $XDM_HOME/settings.json; }
until_socket() { for i in $(seq 100); do [ -S "$XDM_HOME/xdm.sock" ] && "$CLI" add 2>&1 | grep -qv "not running" && break; sleep 0.1; done; }
states() { python3 -c "import json;print([(i['title'][:40],i['state'],i['received'],i.get('error','')) for i in json.load(open('$XDM_HOME/downloads.json'))])"; }
settings 0; "$RUN" > out/picture1.log 2>&1 & until_socket; "$CLI" add "$B/durian/trailer/sintel_trailer-1080p.mp4"; sleep 1; "$CLI" add "$F/pkDDcE7HiLU3UTGmRV1nJG"
for i in $(seq 40); do sleep 1; [ "$(states | grep -o completed | wc -l)" -ge 2 ] && break; done; states; T 10 osascript -e 'tell application "XDM" to quit'; sleep 2; clean
out/hand display 960 540 2; sleep 2
settings 9000000; "$RUN" > out/picture2.log 2>&1 & until_socket; "$CLI" add "$B/release/Blender4.5/blender-4.5.0-macos-x64.dmg"; sleep 0.5; "$CLI" add "$F/8B5QmoLSS3mWJ4fmZZu3Ye"; sleep 0.5
"$CLI" add "$B/demo/movies/BBB/bbb_sunflower_1080p_60fps_normal.mp4.zip"; sleep 0.5; "$CLI" add "$F/dmhvQNzwBnrWy1iYzVv5g7"
ui 'set frontmost to true'; for i in 1 2 3; do sleep 5; n=$(out/hand window XDM); screencapture -x -o -l $n out/shots/list-$i.png; done; states; sips -g pixelWidth -g pixelHeight out/shots/list-3.png | tail -2
out/hand display 1920 1080 1; clean; rm -rf out/films $XDM_HOME; true
