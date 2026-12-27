#!/bin/bash
# Memory of the program in the background: just started, with real videos, a large file, and after windows
. "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 3g /tmp/t/big.bin; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!
FB="https://www.facebook.com/cnn/videos/10155529876156509/"
open -g $A --args --background; sleep 1.5; say "just started"; until_true 40 test -f "$D/tools/yt-dlp/installed.json"; sleep 3; say "yt-dlp installed"
$X add $FB > /dev/null; /tmp/t/fp -w 12 $(agent); say "a video from Facebook, looked up, downloaded and joined"; files
$X add "http://127.0.0.1:8099/big.bin" > /dev/null; /tmp/t/fp -w 8 $(agent); say "3 GB at full speed"
open $A; sleep 3; say "with the window"; shot 1-list; key 'keystroke "w" using command down'; sleep 3; say "closed again"; $X tools
sleep 20; say "20 seconds later"; T 20 footprint $(agent) 2>/dev/null | head -30
kill $serve; clean; true
