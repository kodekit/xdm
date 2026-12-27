#!/bin/bash
# The unit tests on the Mac.
. "$(dirname "$0")/common.sh"
export XDM_FFMPEG=$PWD/build/XDM.app/Contents/Helpers/ffmpeg
swift build --build-tests 2>&1 | grep -E "error|warning|Build" | sort -u | head -60
swift test --skip-build --parallel --num-workers 4 > out/tests.txt 2>&1; s=$?; grep -E "^\[[0-9]+/[0-9]+\] Testing" out/tests.txt | tail -1; grep -E "error:|failed|hung" out/tests.txt | head -40; exit $s
