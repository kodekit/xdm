# Shared by the experiments on the Mac test machine.
cd "$(dirname "$0")/../.."; mkdir -p out/shots
ROOT=$PWD
# T SECONDS COMMAND...: runs a command for at most this long and takes everything it started along with it
T() { perl -e 'my $t=shift; my $p=fork; if(!$p){setpgrp(0,0); exec @ARGV; exit 127} $SIG{ALRM}=sub{kill "KILL",-$p; waitpid $p,0; print "(stopped after $t s: @ARGV)\n"; exit 142}; alarm $t; waitpid $p,0; my $s=$?; kill "TERM",-$p; exit($s & 127 ? 128+($s & 127) : $s>>8)' "$@"; }
shot() { screencapture -x "out/shots/$1.png"; }
ui() { T 15 osascript -e "tell application \"System Events\" to tell process \"XDM\" to $1" 2>&1; }
# What these experiments start. Whatever was running before the first of them is left alone.
OURS='XDM\.app/Contents/|Google Chrome for Testing\.app/Contents/|Google Chrome\.app/Contents/|CoreServicesUIAgent\.app/Contents/'
[ -f out/before.pids ] || { pgrep -f "$OURS" > out/before.pids; true; }
ours() { pgrep -f "$OURS" | grep -vxFf out/before.pids; }
clean() { for i in 1 2 3; do local p=$(ours); [ -z "$p" ] && break; kill -9 $p 2>/dev/null; sleep 0.7; done; }
now() { perl -MTime::HiRes=time -e 'printf "%.2f", time'; }
since() { perl -MTime::HiRes=time -e 'printf "%.1f s", time - $ARGV[0]' "$1"; }
# What a process is doing right now, and what it wrote to the system log lately
look_into() { T 20 sudo -n sample $1 1 -mayDie -file "out/$2.txt" > /dev/null 2>&1; T 30 log show --last 20s --info --predicate 'process == "XDM"' 2>/dev/null | tail -200 | cut -c1-500 > "out/$2-log.txt"; }
# For running things in the session of the screen instead of the one of the job:  T 20 "${INSIDE[@]}" command
INSIDE=(sudo -n -E launchctl asuser "$(id -u)" sudo -n -E -u "$(id -un)" /usr/bin/env "PATH=$PATH" "HOME=$HOME" "TMPDIR=$TMPDIR")
# Starts the icon service again whenever it has crashed. macOS itself waits longer each time.
nurse() { while sleep 0.4; do for d in user gui; do launchctl kickstart $d/$(id -u)/com.apple.iconservices.iconservicesagent > /dev/null 2>&1; done; done; }
