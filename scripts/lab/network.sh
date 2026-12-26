#!/bin/bash
# What can only be found out on a Mac: whether every connection really is one, whether the speed limit holds, and the real sites.
. "$(dirname "$0")/common.sh"
BIN=$(swift build --show-bin-path); export XDM_HOME=$PWD/out/home XDM_FFMPEG=$PWD/vendor/ffmpeg/ffmpeg; mkdir -p "$XDM_HOME" out/files
BIG=https://dl.google.com/go/go1.25.0.windows-amd64.zip # HTTP/2, with ranges

connections() { # how many sockets does a download hold?
  "$BIN/xdm" get "$BIG" -c $1 -n big-$1 -o out/files -l 8000000 > out/get-$1.log 2>&1 & local pid=$!
  sleep 2.2; echo "asked for $1 connections: $(lsof -nP -a -p $pid -i | grep -c -E 'ESTABLISHED|UDP') sockets, $(lsof -nP -a -p $pid -i | awk 'NR>1{print $8,$10}' | sort | uniq -c | tr '\n' ';')"
  echo "  memory after 2 s at 8 MB/s: $(ps -o rss= -p $pid | awk '{print int($1/1024)}') MB; line: $(tr '\r' '\n' < out/get-$1.log | tail -1)"
  sleep 2; echo "  two seconds later: $(tr '\r' '\n' < out/get-$1.log | tail -1)"; kill $pid; wait $pid 2>/dev/null
}
connections 1 & connections 8 & wait
for c in 1 8; do /usr/bin/time -p "$BIN/xdm" get "$BIG" -c $c -n full-$c -o out/files 2>&1 | tr '\r' '\n' | grep -E "real|full|Fail"; done
cmp out/files/full-1 out/files/full-8 && echo "both copies are the same: $(shasum -a 256 out/files/full-8 | cut -c1-16)"; rm -rf out/files/full* out/files/big*

/usr/bin/time -p "$BIN/xdm" update 2>&1 | grep -E "yt-dlp|real"
du -sh "$XDM_HOME/tools"; ls "$XDM_HOME/tools/yt-dlp"
site() { { echo "== $1"; T 60 "$BIN/xdm" look "$2"; T 100 "$BIN/xdm" get "$2" -q "$3" -o "out/files/$1"; } 2>&1 | tr '\r' '\n' | grep -v "%\|^$\|Looking\|Finishing" > out/site-$1.log; }
site youtube "https://www.youtube.com/watch?v=jNQXAC9IVRw" best & site youtube-mp3 "https://www.youtube.com/watch?v=jNQXAC9IVRw" mp3 &
site instagram "https://www.instagram.com/p/aye83DjauH/" best & site facebook "https://www.facebook.com/watch/?v=647537299265662" best &
site hls "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8" 540 & wait
cat out/site-*.log
for f in out/files/*/*; do ls -l "$f" | awk '{printf "%s ", $5}'; vendor/ffmpeg/ffprobe -v error -show_entries stream=codec_name,height:format=duration -of compact=p=0:nk=1 "$f" | tr '\n' ' '; echo "$f"; done
xattr -r out/files | head -3; rm -rf out/files; true
