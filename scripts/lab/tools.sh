#!/bin/bash
# XDM's own installer with the real sources, in a folder like the one the app uses, and what the tools say about real pages.
. "$(dirname "$0")/common.sh"
swift build -c release --product xdm 2>&1 | grep -E "error|warning|Compiling|Build" | tail -5
X=$PWD/.build/release/xdm; export XDM_FFMPEG=$PWD/build/XDM.app/Contents/Helpers/ffmpeg XDM_HOME="$HOME/Library/Application Support/XDM Lab"; ls -l "$X" "$XDM_FFMPEG" | awk '{print $5,$NF}'
get() { t=$(now); T 200 /usr/bin/time -l "$X" tools install $1 > out/install-$1.txt 2>&1; echo "$1: exit $?, $(since $t), $(grep "peak memory" out/install-$1.txt | awk '{printf "%.1f MB", $1/1048576}')"; grep -iE "could not|error" out/install-$1.txt; }
get yt-dlp; for p in gallery-dl you-get lux ffmpeg; do get $p & done; wait; "$X" tools
for p in yt-dlp gallery-dl you-get lux; do t=$(now); echo "$p $("$X" run $p --version 2>&1 | head -1) $(since $t)"; done
look() { t=$(now); T 80 "$X" look "$3" ${2:+-w $2} > out/look-$1.txt 2>&1; echo "exit $?, $(since $t)" >> out/look-$1.txt; }
look iq "" https://www.iq.com/play/when-i-meet-the-moon-episode-1-1gq89cmt26w & look fb "" https://www.facebook.com/cnn/videos/10155529876156509/ & look fb-gallery gallery-dl https://www.facebook.com/cnn/videos/10155529876156509/ &
look ig-lux lux https://www.instagram.com/p/BQ0eAlwhDrw/ & look archive you-get https://archive.org/details/BigBuckBunny_124 & look danbooru gallery-dl https://danbooru.donmai.us/posts/1 & wait
for f in out/look-*.txt; do echo "=== $f"; cut -c1-200 "$f" | head -20; done
"$X" tools | grep PhantomJS; P=$(ls -d "$XDM_HOME"/tools/phantomjs/*/phantomjs); echo "console.log(require('fs').list('$HOME').length + ' things in the home folder'); try { require('fs').write('$HOME/planted.txt', 'x', 'w'); } catch (e) { console.log('refused: ' + e) } phantom.exit();" > "$TMPDIR/x.js"
T 40 "$P" "$TMPDIR/x.js"; ls "$HOME/planted.txt" 2>&1; ls "$XDM_HOME" "$XDM_HOME/tools"
