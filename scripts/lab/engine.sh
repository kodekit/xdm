#!/bin/bash
# The engine at work: memory, speed and processor time of version 1.0.1 and of the present state.
. "$(dirname "$0")/common.sh"
swift build -c release --product xdm 2>&1 | grep -E "error|Compiling|Build" | tail -3; new=$PWD/.build/release/xdm; old=$(ls build/XDM.app/Contents/*/xdm | head -1); [ -x "$new" ] || exit 1
mkdir -p /tmp/t; clang -O2 -o /tmp/t/fp scripts/lab/fp.c; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; cd /tmp/t
mkfile -n 4g big.bin; ./serve 8099 big.bin & serve=$!; sleep 0.5
run() { # program address: fetches it and tells what that took
  rm -rf dl home; mkdir dl home; local t=$(now)
  XDM_HOME=$PWD/home "$1" get -o dl "$2" > get.txt 2> get.err & local p=$!; ./fp -w 100 $p; wait $p; echo "   exit $?, $(since $t), $(du -m dl | tail -1 | cut -f1) MB $(tail -1 get.txt | cut -c1-120)"
}
for at in http://127.0.0.1:8099/big.bin https://releases.ubuntu.com/noble/ubuntu-24.04.3-live-server-amd64.iso https://download.blender.org/release/Blender4.2/blender-4.2.0-macos-x64.dmg https://download.pytorch.org/whl/cpu/torch-2.2.2-cp312-none-macosx_10_9_x86_64.whl; do
  echo "=== $at"; for n in 1 2; do echo -n "1.0.1: "; run "$old" $at; echo -n "now:   "; run "$new" $at; done
done
echo "=== waiting, with nothing to do"
for x in "$old" "$new"; do rm -rf home; XDM_HOME=$PWD/home "$x" serve & p=$!; sleep 3; ./fp $p; kill $p; wait $p; done
kill $serve; true
