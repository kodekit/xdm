# Shared by the experiments on the Mac test machine.
cd "$(dirname "$0")/../.."; mkdir -p out
ROOT=$PWD
T() { perl -e 'alarm shift; exec @ARGV' "$@"; } # at most this many seconds
