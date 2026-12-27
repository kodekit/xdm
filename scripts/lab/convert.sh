#!/bin/bash
# Conversions with the complete FFmpeg as XDM installs it, what macOS thinks of the results, and the installer's memory.
. "$(dirname "$0")/common.sh"
swiftc -O scripts/lab/plays.swift -o "$TMPDIR/plays" 2>&1 | grep error &
swift build -c release --product xdm 2>&1 | grep -E "error|warning|Build" | tail -5; wait
X=$PWD/.build/release/xdm; export XDM_FFMPEG=$PWD/build/XDM.app/Contents/Helpers/ffmpeg XDM_HOME="$HOME/Library/Application Support/XDM Lab"
get() { t=$(now); T 200 /usr/bin/time -l "$X" tools install $1 > out/install-$1.txt 2>&1; echo "$1: exit $?, $(since $t), $(grep "peak memory" out/install-$1.txt | awk '{printf "%.1f MB", $1/1048576}')"; }
get ffmpeg; get lux; get yt-dlp; F=$(ls "$XDM_HOME"/tools/ffmpeg/*/ffmpeg); echo "$F"
for e in libvpx-vp9 libx265 libsvtav1; do echo "$e $("$F" -hide_banner -h encoder=$e 2>/dev/null | grep "pixel formats")"; done
D=$TMPDIR/convert; mkdir -p "$D/out"; cd "$D"
"$F" -v error -y -i "$ROOT/Tests/XDMCoreTests/Fixtures/media/clip.mp4" -vf scale=320:180 -c:v libx264 -c:a aac clip.mkv
one() { d="$D/out/$1"; mkdir -p "$d"; cp clip.mkv "$d/$1.mkv"; t=$(now); r=$(T 60 "$X" convert "$d/$1.mkv" $1 2>&1); c=$?; echo "$1 exit $c $(since $t) $([ $c = 0 ] || echo "$r" | tail -1 | cut -c1-200)"; rm -f "$d/$1.mkv"; }
export -f one now since T; export D X F
"$X" convert 2>&1 | sed 1d | awk '{print $1}' > formats; xargs -P 4 -I{} bash -c 'one {}' < formats | sort
echo "== what macOS plays"; "$TMPDIR/plays" "$D"/out/*/* 2>&1 | sort
echo "== a real video"; T 100 /usr/bin/time -l "$X" get "https://www.facebook.com/cnn/videos/10155529876156509/" -n real 2>&1 | grep -vE "^ +[0-9]+  (average|swaps|block|page|message|signals|vol|invol|instr|cycles)"; ls -l real*
for f in h264 hevc mp3 av1; do t=$(now); r=$(T 200 "$X" convert "$D/$(ls | grep '^real\.' | head -1)" $f 2>&1 | tail -1); echo "$f $(since $t) $(ls -l "$r" | awk '{print $5}') $r"; done
"$TMPDIR/plays" real*; cp "$D"/real* "$ROOT/out/" 2>/dev/null; du -sh "$ROOT/out"
