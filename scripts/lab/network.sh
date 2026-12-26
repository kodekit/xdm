#!/bin/bash
# What can only be found out on a Mac: whether every connection really is one, whether the speed limit holds, and the real sites.
. "$(dirname "$0")/common.sh"
CLI=$ROOT/build/XDM.app/Contents/Helpers/xdm; [ -x "$CLI" ] || CLI=$(swift build --scratch-path .build/tests --show-bin-path)/xdm
export XDM_HOME=$PWD/out/home XDM_FFMPEG=$PWD/vendor/ffmpeg/ffmpeg; mkdir -p "$XDM_HOME" out/files
last() { tr '\r' '\n' < "$1" | sed 's/.*\[K//' | grep . | tail -1; }
seconds() { python3 -c "import time;print(time.time())"; }

echo "== HTTP/2 server that gives each connection 5 MB/s; the file has 40 MB"
openssl req -x509 -newkey rsa:2048 -nodes -keyout out/k.pem -out out/c.pem -days 30 -subj /CN=localhost -addext "subjectAltName=DNS:localhost" -addext "extendedKeyUsage=serverAuth" 2>/dev/null
sudo security authorizationdb write com.apple.trust-settings.admin allow 2>/dev/null; T 20 sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain out/c.pem; echo "trust: $?"
node scripts/lab/h2.js out & SERVER=$!; for i in $(seq 50); do curl -sk https://localhost:8443/count > /dev/null && break; sleep 0.1; done
for c in 1 4 8 16; do s=$(seconds); T 30 "$CLI" get https://localhost:8443/file.bin -c $c -n h2-$c -o out/files > out/h2-$c.log 2>&1; e=$(seconds); echo "$c asked for: $(python3 -c "print(round($e-$s,2))") s, server saw $(curl -sk https://localhost:8443/count) $(last out/h2-$c.log | grep -v "^/")"; done; kill $SERVER

echo "== a real server"
BIG=https://dl.google.com/go/go1.25.0.windows-amd64.zip
limited() { "$CLI" get "$BIG" -c 8 -n limited -o out/files -l 6000000 > out/limited.log 2>&1 & local pid=$!; sleep 6; echo "limited to 6 MB/s, after 6 s: $(last out/limited.log), $(ps -o rss= -p $pid | awk '{print int($1/1024)}') MB of memory"; kill $pid; wait $pid 2>/dev/null; }
full() { for c in 1 8; do s=$(seconds); "$CLI" get "$BIG" -c $c -n full-$c -o out/files > out/full.log 2>&1; e=$(seconds); echo "67 MB with $c: $(python3 -c "print(round($e-$s,2))") s"; done; cmp out/files/full-1 out/files/full-8 && echo "same content"; }
limited; full; rm -rf out/files/*

echo "== yt-dlp"; s=$(seconds); "$CLI" update; e=$(seconds); echo "installed in $(python3 -c "print(round($e-$s,1))") s, $(du -sh "$XDM_HOME/tools" | cut -f1)"; ls "$XDM_HOME/tools/yt-dlp"
site() { { echo "== $1"; T 60 "$CLI" look "$2"; T 100 "$CLI" get "$2" -q "$3" -o "out/files/$1"; } 2>&1 | tr '\r' '\n' | sed 's/.*\[K//' | grep -v "%\|^$\|Looking\|Finishing\|0 connections" > out/site-$1.log; }
site youtube "https://www.youtube.com/watch?v=jNQXAC9IVRw" best & site youtube-mp3 "https://www.youtube.com/watch?v=jNQXAC9IVRw" mp3 &
site instagram "https://www.instagram.com/p/aye83DjauH/" best & site facebook "https://www.facebook.com/watch/?v=647537299265662" best &
site hls "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8" 540 & wait
cat out/site-*.log
for f in out/files/*/*; do ls -l "$f" | awk '{printf "%s ", $5}'; vendor/ffmpeg/ffprobe -v error -show_entries stream=codec_name,height:format=duration -of compact=p=0:nk=1 "$f" | tr '\n' ' '; echo "$f"; done
rm -rf out/files; true
