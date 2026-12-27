#!/bin/bash
# Three ways to fetch a file over eight connections: URLSession, Network.framework and macOS's libcurl.
. "$(dirname "$0")/common.sh"
mkdir -p /tmp/t; cd /tmp/t; clang -O2 -o serve $ROOT/scripts/lab/serve.c; swiftc -O -swift-version 5 -o bench $ROOT/scripts/lab/bench.swift 2>&1 | grep error; clang -O2 -o bench-curl $ROOT/scripts/lab/bench-curl.c -lcurl || exit 1
mkfile -n 4g big.bin; ./serve 8099 big.bin & serve=$!; sleep 0.5
for n in 1 8; do for how in session network; do T 60 ./bench $how http://127.0.0.1:8099/big.bin $n 2048 out.bin; done; T 60 ./bench-curl http://127.0.0.1:8099/big.bin $n 2048 out.bin; done
echo "=== pieces of 32 KB and of 1 MB"; for p in 32768 1048576; do T 60 ./bench network http://127.0.0.1:8099/big.bin 8 2048 out.bin $p; done; T 60 ./bench-curl http://127.0.0.1:8099/big.bin 8 2048 out.bin 524288
for at in https://ash-speed.hetzner.com/1GB.bin https://hil-speed.hetzner.com/1GB.bin; do echo "=== $at"; for round in 1 2; do for how in session network; do T 60 ./bench $how $at 8 512 out.bin; done; T 60 ./bench-curl $at 8 512 out.bin; done; done
kill $serve; true
