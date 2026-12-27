#!/bin/bash
# Memory: hidden, while a tool is installed, while downloading, after windows, and what a notification does
. "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 1500m /tmp/t/big.bin; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!
open -g $A --args --background; sleep 1.5; say "just started"; until_true 40 test -f "$D/tools/yt-dlp/installed.json"; sleep 3; say "yt-dlp installed"
$X add "http://127.0.0.1:8099/big.bin" > /dev/null; /tmp/t/fp -w 5 $(agent); say "while downloading"; sleep 3
for w in "Allow" ; do PATIENCE=6 $H press NotificationCenter "$w" XDM; done
open $A; sleep 3; say "with the window"; key 'keystroke "w" using command down'; sleep 3; say "closed again"
T 50 $X look "https://www.facebook.com/cnn/videos/10155529876156509/" | head -4; say "after a real lookup"
kill $serve; clean; true
