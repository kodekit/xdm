#!/bin/bash
# Three ways to fetch a file over eight connections: URLSession, Network.framework and macOS's libcurl.
. "$(dirname "$0")/common.sh"
mkdir -p /tmp/t; cd /tmp/t; clang -O2 -o serve $ROOT/scripts/lab/serve.c; swiftc -O -swift-version 5 -o bench $ROOT/scripts/lab/bench.swift 2>&1 | grep error; clang -O2 -o bench-curl $ROOT/scripts/lab/bench-curl.c -lcurl || exit 1
mkfile -n 4g big.bin; ./serve 8099 big.bin & serve=$!; sleep 0.5
for n in 1 8; do for how in session network; do T 60 ./bench $how http://127.0.0.1:8099/big.bin $n 2048 out.bin; done; T 60 ./bench-curl http://127.0.0.1:8099/big.bin $n 2048 out.bin; done
echo "=== pieces of 32 KB and of 1 MB"; for p in 32768 1048576; do T 60 ./bench network http://127.0.0.1:8099/big.bin 8 2048 out.bin $p; done; T 60 ./bench-curl http://127.0.0.1:8099/big.bin 8 2048 out.bin 524288
for at in "https://releases.ubuntu.com/noble/ubuntu-24.04.3-live-server-amd64.iso 1024" "https://download.blender.org/release/Blender4.2/blender-4.2.0-macos-x64.dmg 256" "https://download.pytorch.org/whl/cpu/torch-2.2.2-cp312-none-macosx_10_9_x86_64.whl 128"; do set -- $at; echo "=== $1"; for round in 1 2; do for how in session network; do T 60 ./bench $how $1 8 $2 out.bin | sort | uniq -c; done; T 60 ./bench-curl $1 8 $2 out.bin | sort | uniq -c; T 60 ./bench-curl $1 8 $2 out.bin 262144 | sort | uniq -c; done; done
kill $serve; true
