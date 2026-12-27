# For the experiments with the two programs of XDM 2: puts the app in place and says what they are doing. To be sourced.
. "$(dirname "$0")/common.sh"
A=/Applications/XDM.app; rm -rf $A; ditto build/XDM.app $A; mkdir -p /tmp/t; clang -O2 -o /tmp/t/fp scripts/lab/fp.c & swiftc -O -o /tmp/t/hand scripts/lab/hand.swift 2>/dev/null & wait
X=$A/Contents/Helpers/xdm; D="$HOME/Library/Application Support/XDM"; H=/tmp/t/hand
agent() { pgrep -f 'XDM.app/Contents/MacOS/XDM' | while read p; do ps -o args= -p $p | grep -q -- --window || echo $p; done | head -1; }
window() { pgrep -f 'XDM.app/Contents/MacOS/XDM --window' | head -1; }
say() { printf '%s\n  background %s\n' "$1" "$(/tmp/t/fp $(agent))"; local w=$(window); [ -n "$w" ] && printf '  window     %s\n' "$(/tmp/t/fp $w)"; true; }
key() { T 15 osascript -e "tell application \"System Events\" to $1" 2>&1 | cut -c1-300; }
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "WRONG $1: $2 instead of $3"; fi; }
there() { [ -n "$(window)" ] && echo yes || echo no; }
until_true() { local n=$(( $1 * 4 )); shift; while [ $n -gt 0 ]; do "$@" > /dev/null 2>&1 && return 0; n=$((n-1)); sleep 0.25; done; return 1; }
tree_of() { ps -axo pid,ppid,stat,etime,args | grep -E "XDM|python|yt-dlp" | grep -v grep | cut -c1-230; }
hidden() { open -g $A --args --background; until_true 40 test -f "$D/tools/yt-dlp/installed.json" || echo "(not installed after 40 s)"; }
hand() { T 14 $H "$@"; }
press() { T 10 osascript -e "tell application \"System Events\" to tell (first process whose unix id is $1) to $2" 2>&1 | cut -c1-300; } # PROCESS WHAT
front() { T 8 osascript -e 'tell application "System Events" to get name of first process whose frontmost is true' 2>&1; }
files() { ls -l ~/Downloads | awk 'NR>1{print "   ", $5, $9, $10, $11}'; }
