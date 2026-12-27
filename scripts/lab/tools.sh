#!/bin/bash
# The official sources of all tools on the Mac: what can be fetched, how large it is and how quickly it starts.
. "$(dirname "$0")/common.sh"
W=/tmp/t/tools; mkdir -p $W; cd $W
best() { local b=99; for i in 1 2 3 4; do local s=$(now); "$@" > /tmp/t/o.txt 2>&1 || echo "failed: $(tail -2 /tmp/t/o.txt)"; local e=$(perl -MTime::HiRes=time -e 'printf "%.2f", time - $ARGV[0]' $s); b=$(echo "$e $b" | awk '{print ($1<$2)?$1:$2}'); [ $i = 1 ] && printf 'first %s s, ' $e; done; echo "best $b s"; }
get() { curl -fsSL -m 90 -o "$2" -w '%{http_code} %{size_download} bytes in %{time_total} s\n' "$1"; }
echo "=== Python"
curl -fsSL https://raw.githubusercontent.com/astral-sh/python-build-standalone/latest-release/latest-release.json; echo
tag=$(curl -fsSL https://raw.githubusercontent.com/astral-sh/python-build-standalone/latest-release/latest-release.json | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag"])')
gh api "repos/astral-sh/python-build-standalone/releases/tags/$tag" > release.json; python3 - <<'P'
import json
for a in json.load(open('release.json'))['assets']:
    if 'x86_64-apple-darwin-install_only' in a['name'] or 'SHA' in a['name']: print(a['name'], a['size'], a.get('digest'))
P
for v in 3.13 3.14; do u=$(python3 -c "import json; print([a['browser_download_url'] for a in json.load(open('release.json'))['assets'] if a['name'].startswith('cpython-$v') and a['name'].endswith('x86_64-apple-darwin-install_only_stripped.tar.gz')][0])")
  echo "$u"; get "$u" py$v.tgz; shasum -a 256 py$v.tgz; mkdir -p py$v; s=$(now); tar -xzf py$v.tgz -C py$v; echo "unpacked in $(since $s): $(du -sh py$v | cut -f1)"; done
du -sh py3.13/python/lib/* py3.13/python/lib/python3.13/* 2>/dev/null | sort -h | tail -14; xattr -r py3.13 | head -3; codesign -dv py3.13/python/bin/python3.13 2>&1 | head -4
for v in 3.13 3.14; do P=$W/py$v/python/bin/python3
  echo "=== the tools with Python $v"; printf 'python itself: '; best $P -I -c pass
  for what in "ytdlp yt-dlp[default,curl-cffi]" "gallery gallery-dl" "youget you-get"; do set -- $what; s=$(now); $P -m pip install -q --disable-pip-version-check --no-input --no-cache-dir --only-binary :all: --target $W/$1-$v "$2" 2>&1 | tail -3; echo "$2 installed in $(since $s): $(du -sh $W/$1-$v | cut -f1), $(ls $W/$1-$v | grep dist-info | tr '\n' ' ')"; done
  for what in "ytdlp yt_dlp" "gallery gallery_dl" "youget you_get"; do set -- $what; printf "$1 --version: "; PYTHONPATH=$W/$1-$v best $P -s -P -m $2 --version; done
done
echo "=== yt-dlp's own build for the Mac"
get https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos.zip y.zip; mkdir -p own; unzip -q y.zip -d own; du -sh own; printf 'yt-dlp_macos --version: '; best ./own/yt-dlp_macos --version
F=https://www.facebook.com/cnn/videos/10155529876156509/
for i in 1 2; do s=$(now); ./own/yt-dlp_macos --ignore-config -J $F 2>/dev/null | wc -c | tr -d '\n'; echo " bytes from the own build in $(since $s)"; for v in 3.13 3.14; do s=$(now); PYTHONPATH=$W/ytdlp-$v py$v/python/bin/python3 -s -P -m yt_dlp --ignore-config -J $F 2>/dev/null | wc -c | tr -d '\n'; echo " bytes from the package with $v in $(since $s)"; done; done
echo "=== lux"
curl -fsSLI -o /dev/null -w '%{url_effective}\n' https://github.com/iawia002/lux/releases/latest; get https://github.com/iawia002/lux/releases/download/v0.24.1/lux_0.24.1_checksums.txt sums.txt; cat sums.txt | head -20
get https://github.com/iawia002/lux/releases/download/v0.24.1/lux_0.24.1_Darwin_x86_64.tar.gz lux.tgz; shasum -a 256 lux.tgz; mkdir -p lux; tar -xzf lux.tgz -C lux; ls -la lux; printf 'lux --version: '; best ./lux/lux --version; cat /tmp/t/o.txt; T 30 ./lux/lux -j https://www.instagram.com/p/BQ0eAlwhDrw/ | head -c 600; echo
echo "=== FFmpeg with everything"
curl -fsSL https://evermeet.cx/ffmpeg/info/ffmpeg/release | head -c 420; echo; curl -sS -m 20 -o /dev/null -D - https://evermeet.cx/ffmpeg/getrelease/zip | grep -i "^location\|^HTTP"
get https://evermeet.cx/ffmpeg/ffmpeg-9.1.zip ff.zip; get https://evermeet.cx/ffmpeg/ffmpeg-9.1.zip.sig ff.zip.sig; get https://evermeet.cx/ffmpeg/ffmpeg-9.1.7z ff.7z; get https://evermeet.cx/ffmpeg/ffmpeg-9.1.7z.sig ff.7z.sig; curl -fsSL -o key.asc https://evermeet.cx/ffmpeg/0x1A660874.asc; ls -la ff.*; shasum -a 256 ff.zip
which gpg && { gpg -q --import key.asc 2>&1 | tail -1; gpg --verify ff.zip.sig ff.zip 2>&1 | head -6; gpg --list-packets ff.zip.sig | head; }
cp ff.zip.sig key.asc $ROOT/out/; unzip -q ff.zip -d ff; ls -la ff; codesign -dv ff/ffmpeg 2>&1 | head -4; printf 'ffmpeg -version: '; best ./ff/ffmpeg -hide_banner -version; head -3 /tmp/t/o.txt; ./ff/ffmpeg -hide_banner -encoders > $ROOT/out/encoders.txt; ./ff/ffmpeg -hide_banner -decoders > $ROOT/out/decoders.txt; ./ff/ffmpeg -hide_banner -muxers > $ROOT/out/muxers.txt; ./ff/ffmpeg -hide_banner -buildconf > $ROOT/out/buildconf.txt
./ff/ffmpeg -v error -y -f lavfi -i testsrc2=size=1280x720:rate=30:duration=10 -f lavfi -i sine=frequency=440:duration=10 -c:v libx264 -preset veryfast -c:a aac -shortest in.mp4 && ls -la in.mp4
for c in "h264 mp4 -c:v libx264 -preset veryfast -c:a aac" "hevc mp4 -c:v libx265 -preset veryfast -tag:v hvc1 -c:a aac" "vp9 webm -c:v libvpx-vp9 -deadline realtime -cpu-used 6 -row-mt 1 -c:a libopus" "av1 mkv -c:v libaom-av1 -cpu-used 8 -row-mt 1 -usage realtime -c:a libopus" "prores mov -c:v prores_ks -c:a pcm_s16le" "hwh264 mp4 -c:v h264_videotoolbox -b:v 5M -c:a aac_at" "mp3 mp3 -vn -c:a libmp3lame -q:a 0" "opus opus -vn -c:a libopus -b:a 160k" "vorbis ogg -vn -c:a libvorbis -q:a 6" "flac flac -vn -c:a flac" "alac m4a -vn -c:a alac" "wav wav -vn -c:a pcm_s16le" "aiff aiff -vn -c:a pcm_s16be" "ac3 ac3 -vn -c:a ac3" "wma wma -vn -c:a wmav2"; do set -- $c; n=$1; e=$2; shift 2; s=$(now); T 40 ./ff/ffmpeg -v error -y -i in.mp4 "$@" out-$n.$e 2>&1 | tail -2; echo "$n: $(since $s), $(stat -f %z out-$n.$e 2>/dev/null) bytes"; done
true
