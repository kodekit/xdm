#!/bin/bash
# On this virtual machine macOS's icon service crashes over the virtual graphics card. Whatever needs an icon then waits for
# minutes: Chrome when a download starts, and macOS itself for its message boxes. A real Mac has nothing of the kind. This starts
# the service again in a way in which it survives. It changes the test machine only, never what is being tested.
. "$(dirname "$0")/common.sh"
ID=com.apple.iconservices.iconservicesagent; D=gui/$(id -u); COPY=/tmp/xdm-icons.plist; P=/usr/libexec/PlistBuddy
clang -dynamiclib -fobjc-arc -framework Foundation -framework Metal scripts/lab/repair.m -o /tmp/xdm-icons.dylib 2>&1 | head -5
state() { launchctl print $D/$ID 2>&1 | grep -E "^.(state|runs|pid|last|environment)|METAL|DYLD|Could not" | tr -s '\t\n ' ' '; echo; }
# Starts the service with these variables in its surroundings
with() {
  launchctl bootout $D/$ID 2>&1 | head -2; cp /System/Library/LaunchAgents/$ID.plist $COPY; chmod 644 $COPY
  $P -c "Add :EnvironmentVariables dict" $COPY 2>/dev/null; for v in "$@"; do $P -c "Add :EnvironmentVariables:${v%%=*} string ${v#*=}" $COPY; done
  for i in 1 2 3 4 5 6; do launchctl bootstrap $D $COPY 2> /tmp/xdm-boot && break; sleep 0.5; done; head -2 /tmp/xdm-boot
}
state; icons_work 6 && exit 0
echo "without giving up over errors:"; with METAL_ERROR_MODE=0 METAL_DEBUG_ERROR_MODE=0; state; icons_work && { echo "repaired with the setting"; exit 0; }
echo "without ready-made shaders:"; with DYLD_INSERT_LIBRARIES=/tmp/xdm-icons.dylib; state; icons_work && { echo "repaired with the library"; exit 0; }
echo "both:"; with METAL_ERROR_MODE=0 DYLD_INSERT_LIBRARIES=/tmp/xdm-icons.dylib; state; icons_work && { echo "repaired with both"; exit 0; }
state; T 25 log show --last 40s --info --predicate 'process == "iconservicesagent"' 2>/dev/null | tail -150 | cut -c1-400 > out/repair-log.txt
c=$(ls -t ~/Library/Logs/DiagnosticReports/iconservicesagent* 2>/dev/null | head -1); [ -n "$c" ] && cp "$c" out/repair-crash.txt
echo "not repaired"; exit 1
