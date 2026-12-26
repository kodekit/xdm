#!/bin/bash
# On this virtual machine macOS's icon service crashes over the virtual graphics card. Whatever needs an icon then waits for
# minutes: Chrome when a download starts, and macOS itself for its message boxes. A real Mac has nothing of the kind. This starts
# the service again in a way in which it survives. It changes the test machine only, never what is being tested.
. "$(dirname "$0")/common.sh"
ID=com.apple.iconservices.iconservicesagent; D=gui/$(id -u); COPY=/tmp/xdm-icons.plist; P=/usr/libexec/PlistBuddy
(clang -dynamiclib -framework AppKit -framework Metal scripts/lab/repair.m -o /tmp/xdm-lab.dylib 2>&1 | grep -E "error|warning" | head -5) & (swiftc -O scripts/lab/icons.swift -o out/icons 2>&1 | head -5) & wait
state() { launchctl print $D/$ID 2>&1 | grep -E "^.(state|runs|pid|last)|Could not" | tr -s '\t\n ' ' '; }
crashes() { ls ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -c iconservicesagent; }
# Starts the service with these variables in its surroundings, and tries it
with() {
  local n=$(crashes) i; launchctl bootout $D/$ID 2>&1 | head -2; cp /System/Library/LaunchAgents/$ID.plist $COPY; chmod 644 $COPY
  $P -c "Add :EnvironmentVariables dict" $COPY 2>/dev/null; for v in "$@"; do $P -c "Add :EnvironmentVariables:${v%%=*} string ${v#*=}" $COPY; done
  for i in 1 2 3 4 5 6; do launchctl bootstrap $D $COPY 2> /tmp/xdm-boot && break; sleep 0.5; done; head -2 /tmp/xdm-boot
  echo "== $*"; T 12 out/icons "/Applications/Google Chrome.app" "/Applications/Google Chrome for Testing.app" /Applications/XDM.app /Applications/Safari.app > /tmp/xdm-icons.txt 2>&1
  tail -3 /tmp/xdm-icons.txt | tr '\n' ';'; echo; sleep 1; echo "   $(state) $(($(crashes) - n)) new crashes"
  [ $(crashes) -gt $n ] && python3 -I - "$(ls -t ~/Library/Logs/DiagnosticReports/iconservicesagent* | head -1)" <<'E2'
import json, sys
t = open(sys.argv[1]).read(); d = json.loads(t[t.index('\n'):]); names = [i.get('name', '?') for i in d['usedImages']]; print('  ', d.get('exception', {}).get('type'), d.get('exception', {}).get('signal'), str(d.get('asi'))[:300])
for f in [f for f in d['threads'][d.get('faultingThread', 0)]['frames'] if 'libsystem' not in names[f['imageIndex']]][:9]: print('     ', names[f['imageIndex']], f.get('symbol', '?')[:130])
E2
  grep -q "all icons" /tmp/xdm-icons.txt && [ $(crashes) = $n ]
}
L=DYLD_INSERT_LIBRARIES=/tmp/xdm-lab.dylib
state; echo
with $L XDM_LAB=archives METAL_ERROR_MODE=0 || with $L XDM_LAB=archives || with $L XDM_LAB=device || with $L XDM_LAB=device METAL_ERROR_MODE=0 METAL_DEBUG_ERROR_MODE=0 || { echo "not repaired"; exit 1; }
echo "repaired"
