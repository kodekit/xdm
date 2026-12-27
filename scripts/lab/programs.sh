#!/bin/bash
# Whether the programs that XDM will fetch on demand run on this system: PhantomJS from 2016 and the complete FFmpeg.
. "$(dirname "$0")/common.sh"
W=$(mktemp -d); mkdir -p "$W/bin" "$W/home/tools/phantomjs/2.1.1"; sw_vers | tr '\n' ' '; echo
phantom() {
  echo "== PhantomJS"
  curl -fsSL -m 90 -o "$W/p.zip" https://github.com/Medium/phantomjs/releases/download/v2.1.1/phantomjs-2.1.1-macosx.zip
  [ "$(shasum -a 256 "$W/p.zip" | cut -d' ' -f1)" = 538cf488219ab27e309eafc629e2bcee9976990fe90b1ec334f541779150f8c1 ] && echo "checksum right"
  unzip -qo "$W/p.zip" -d "$W/p"; cp "$W"/p/*/bin/phantomjs "$W/home/tools/phantomjs/2.1.1/phantomjs"; B="$W/home/tools/phantomjs/2.1.1/phantomjs"
  codesign -dv "$B" 2>&1 | head -3; ls -la /usr/lib/libstdc++* 2>&1 | head -3
  t=$(now); T 40 "$B" --version; echo "version: exit $?, $(since $t)"; t=$(now); T 40 "$B" --version; echo "again: exit $?, $(since $t)"
  cat > "$W/s.js" <<J
var page = require('webpage').create(); var fs = require('fs');
page.onLoadFinished = function(status) {
  if (page.url === "") { page.setContent('<!DOCTYPE html>', 'https://www.iq.com/play/x'); return; }
  console.log(page.evaluate(function() { var s = 0; for (var i = 0; i < 1e6; i++) s = (s * 31 + i) % 1000003; return document.location.href + ' ' + s; }));
  fs.write('$W/t/answer.txt', 'written', 'w'); phantom.exit();
};
page.open("");
J
  mkdir -p "$W/t"; t=$(now); T 40 /usr/bin/time -l "$B" --ssl-protocol=any "$W/s.js" > "$W/o" 2> "$W/e"; echo "script: exit $?, $(since $t): $(cat "$W/o")"; grep -E "maximum resident|peak memory" "$W/e"; grep -vE "^ +[0-9]" "$W/e" | head; cat "$W/t/answer.txt"; echo
  cat > "$W/profile" <<P
(version 1)
(allow default)
(deny file-write*)
(allow file-write* (subpath "/dev") (subpath "$(cd "$W" && pwd -P)/t") (subpath "/private/var/folders"))
(deny file-read* (subpath "/Users"))
(allow file-read* (subpath "$(cd "$W" && pwd -P)"))
(deny process-exec*)
(allow process-exec* (literal "$(cd "$(dirname "$B")" && pwd -P)/phantomjs"))
P
  rm -f "$W/t/answer.txt"; T 40 /usr/bin/sandbox-exec -f "$W/profile" "$B" --ssl-protocol=any "$W/s.js"; echo "confined: exit $?, $(cat "$W/t/answer.txt")"
  echo "console.log(require('fs').list('$HOME').length + ' things in the home folder'); try { require('fs').write('$HOME/planted.txt', 'x', 'w'); } catch (e) { console.log('refused: ' + e) } phantom.exit();" > "$W/x.js"
  T 40 "$B" "$W/x.js"; ls "$HOME/planted.txt"; rm -f "$HOME/planted.txt"; T 40 /usr/bin/sandbox-exec -f "$W/profile" "$B" "$W/x.js"; ls "$HOME/planted.txt" 2>&1
  printf '#!/bin/sh\nexec /usr/bin/sandbox-exec -f "%s" "%s" "$@"\n' "$W/profile" "$B" > "$W/bin/phantomjs"; chmod +x "$W/bin/phantomjs"
  python3 -m venv "$W/venv" && "$W/venv/bin/pip" -q install "yt-dlp[default,curl-cffi]" 2>&1 | tail -2
  for how in plain confined; do
    if [ $how = plain ]; then P=$(dirname "$B"); else P=$W/bin; fi; t=$(now)
    PATH="$P:$PATH" T 120 "$W/venv/bin/yt-dlp" --ignore-config --color never --cache-dir "$W/cache" -F https://www.iq.com/play/when-i-meet-the-moon-episode-1-1gq89cmt26w > "$W/iq-$how.txt" 2>&1
    echo "iq.com, $how: exit $?, $(since $t)"; grep -vE "module JS" "$W/iq-$how.txt" | tail -12
  done
}
complete() {
  echo "== FFmpeg"
  t=$(now); L=$(curl -fsS -m 30 -o /dev/null -w '%{redirect_url}' https://ffmpeg.martin-riedl.de/redirect/latest/macos/amd64/release/ffmpeg.zip); echo "$L"
  curl -fsSL -m 200 -o "$W/f.zip" "$L"; echo "$(curl -fsSL -m 30 "$L.sha256" | cut -c1-64) $(shasum -a 256 "$W/f.zip" | cut -c1-64) $(since $t)"
  mkdir -p "$W/f"; tar -xf "$W/f.zip" -C "$W/f"; F=$W/f/ffmpeg; ls -l "$W/f"
  codesign --verify --strict '-R=anchor apple generic and certificate leaf[subject.OU] = "KU3N25YGLU"' "$F"; echo "signature: $?"
  codesign --verify --strict '-R=anchor apple generic and certificate leaf[subject.OU] = "AAAAAAAAAA"' "$F" 2>&1 | tail -1; codesign -dv "$F" 2>&1 | grep -E "Authority|Team|Runtime|flags"
  t=$(now); "$F" -hide_banner -version | head -1; echo "first start $(since $t)"; t=$(now); "$F" -hide_banner -version > /dev/null; echo "second start $(since $t)"
  "$F" -v error -y -f lavfi -i testsrc2=s=1280x720:r=30:d=8 -f lavfi -i sine=440:d=8 -c:v libx264 -preset veryfast -c:a aac "$W/in.mp4" && ls -l "$W/in.mp4" | awk '{print $5}'
  try() { t=$(now); T 60 "$F" -v error -y -i "$W/in.mp4" "${@:2}" "$W/out.$1" 2>&1 | tail -2; [ -s "$W/out.$1" ] && echo "$(since $t) $(stat -f %z "$W/out.$1") .$1 ${*:2}"; rm -f "$W/out.$1"; }
  try mp4 -c:v h264_videotoolbox -q:v 60; try mp4 -c:v hevc_videotoolbox -q:v 60 -tag:v hvc1; try mp4 -c:v libx264 -crf 20 -preset veryfast; try mp4 -c:v libx265 -crf 24 -preset fast -tag:v hvc1
  try mp4 -c:v libsvtav1 -crf 32 -preset 8; try webm -c:v libvpx-vp9 -crf 32 -b:v 0 -row-mt 1 -cpu-used 4 -c:a libopus; try mov -c:v prores_ks -profile:v 3 -c:a pcm_s16le; try mov -c:v prores_videotoolbox -c:a pcm_s16le; try mp4 -c:v libvvenc -preset faster -t 2
  for a in "mp3 libmp3lame" "m4a aac" "m4a alac" "flac flac" "wav pcm_s16le" "aiff pcm_s16be" "opus libopus" "ogg libvorbis" "ac3 ac3" "eac3 eac3" "wma wmav2" "mka truehd -strict -2" "mka dca -strict -2" "wv wavpack" "tta tta"; do set -- $a; try $1 -vn -c:a "${@:2}"; done
}
(phantom) > out/phantom.txt 2>&1 & (complete) > out/ffmpeg.txt 2>&1 & wait; cat out/phantom.txt out/ffmpeg.txt
