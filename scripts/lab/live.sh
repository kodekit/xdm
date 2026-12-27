#!/bin/bash
# Real pages in Google Chrome on the Mac with the app itself: button, list, choice, finished file. Can macOS play it?
. "$(dirname "$0")/common.sh"
clean; A=$ROOT/build/XDM.app/Contents; D=$ROOT/out/live; mkdir -p $D
export XDM_HOME=$(mktemp -d)/home OUT=$D SHOTS=$ROOT/out/shots PLAYWRIGHT=/tmp/playwright/node_modules/playwright-core XDM_APP=$A/MacOS/XDM XDM_BIN=$A/Helpers XDM_FFMPEG=$A/Helpers/ffmpeg
export XDM_BROWSER="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"; mkdir -p $XDM_HOME; T 60 $A/Helpers/xdm update
one() { echo "== $1"; T 120 node Tests/e2e/live.js "$@"; }
one instagram-reel "https://www.instagram.com/reel/CDUMkliABpa/" 720p
one facebook-reel "https://www.facebook.com/reel/1195289147628387" 480p
one facebook-video "https://www.facebook.com/cnn/videos/10155529876156509/" 720p
one peertube "https://video.blender.org/w/8B5QmoLSS3mWJ4fmZZu3Ye" 480p
one youtube "https://www.youtube.com/watch?v=aqz-KE-bpKQ" 1080p
one youtube-old "https://www.youtube.com/watch?v=jNQXAC9IVRw" 240p
one hls-demo "https://hlsjs.video-dev.org/demo/?src=https%3A%2F%2Ftest-streams.mux.dev%2Fx36xhzz%2Fx36xhzz.m3u8" 184p
clean; find $D -type f -size +1k -exec ls -l {} + | awk '{$1=$2=$3=$4="";print}'
