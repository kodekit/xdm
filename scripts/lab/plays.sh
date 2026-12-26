#!/bin/bash
# Which of the files that XDM writes can macOS itself play, and which program does it open them with?
. "$(dirname "$0")/common.sh"
A=$ROOT/build/XDM.app/Contents/Helpers; F=$A/ffmpeg; D=out/plays; mkdir -p $D out/home; cp scripts/lab/clips/*.mp4 $D/; export XDM_HOME=$ROOT/out/home
"$F" -v error -y -i $D/hevc.mp4 -c copy -tag:v hvc1 $D/hevc-as-xdm-writes-it.mp4
for c in vp9 av1; do "$F" -v error -y -i $D/$c.mp4 -c copy $D/$c.mkv; done
cp Tests/XDMCoreTests/Fixtures/media/clip.webm $D/vp9-opus.webm
T 60 swiftc -O -o out/ask scripts/lab/plays.swift & T 40 "$A/xdm" update; wait
get() { T 60 "$A/xdm" get "$2" -q "$3" -o "$D/$1" 2>/dev/null | tail -2; }
get facebook "https://www.facebook.com/cnn/videos/10155529876156509/" 720 & get instagram "https://www.instagram.com/reel/CDUMkliABpa/" 480 & get instagram-mp3 "https://www.instagram.com/reel/CDUMkliABpa/" mp3 & wait
T 40 out/ask $D/*.{mp4,mkv,webm} $D/*/*; rm -rf $D; true
