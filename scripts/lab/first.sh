#!/bin/bash
# What someone meets who downloads the app: quarantine, the disk image, the browser starting the app, the extensions page.
. "$(dirname "$0")/common.sh"
unset XDM_HOME; A=/Applications/XDM.app; mkdir -p out/shots; rm -rf "$A"; ditto build/XDM.app "$A"
shot() { screencapture -x "out/shots/$1.png"; }
mark() { find "$A" -print0 | xargs -0 xattr -w com.apple.quarantine "$1;$(printf %x $(date +%s));Google Chrome;$(uuidgen)" 2>/dev/null; }
try() { T 6 "$A/Contents/Helpers/$1" "${@:2}" > out/try.txt 2>&1 < /dev/null; echo "   $1: exit $? | $(head -1 out/try.txt | cut -c1-80)"; }
for flags in 0081 00c1 01c1; do echo "== helpers alone, quarantine $flags"; mark $flags; try ffmpeg -version; try xdm-js --help; try xdm; shot quarantine-$flags; killall CoreServicesUIAgent 2>/dev/null; done
echo "== opening the app as downloaded"; mark 0081; T 8 open "$A"; echo "open: $?"; sleep 4; shot gatekeeper; pgrep -lx XDM || echo "not running"; killall CoreServicesUIAgent XDM 2>/dev/null
for flags in 00c1 01c1; do echo "== opening it once allowed ($flags)"; mark $flags; T 8 open "$A"; sleep 4; pgrep -lx XDM && ps -o command= -p $(pgrep -x XDM); shot allowed-$flags
  "$A/Contents/Helpers/xdm" add 2>&1 | head -1; xattr -p com.apple.quarantine "$A" "$A/Contents/Helpers/ffmpeg" 2>&1 | cut -c1-90; killall XDM CoreServicesUIAgent 2>/dev/null; sleep 1; done
xattr -dr com.apple.quarantine "$A"; echo "after removing the mark: $(xattr -lr "$A" | grep -c quarantine) left"
echo "== started from the disk image"; hdiutil attach -quiet -nobrowse build/XDM.dmg && { T 8 open /Volumes/XDM/XDM.app; sleep 3; shot diskimage; ls -la /Volumes/XDM | tail -3; killall XDM; sleep 1; hdiutil detach -quiet /Volumes/XDM; }
echo "== the browser starts the app"; (mkdir -p out/pw && cd out/pw && [ -d node_modules ] || npm i --silent playwright-core > /dev/null 2>&1); export PLAYWRIGHT=$ROOT/out/pw/node_modules/playwright-core
export XDM_BROWSER="/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"; HEADED=1 T 60 node scripts/lab/start.js "$A"
echo "== the extensions page"; open -a "Google Chrome" --args --no-first-run --no-default-browser-check; sleep 5; open -a "Google Chrome" "chrome://extensions/"; sleep 3
T 10 osascript -e 'tell application "Google Chrome" to get URL of active tab of front window'; shot extensions-page
ls ~/Library/Application\ Support/Google/Chrome/NativeMessagingHosts ~/Library/Application\ Support/XDM ~/Library/Application\ Support/XDM/Chrome\ Extension 2>&1 | head -30
killall "Google Chrome" 2>/dev/null; rm -rf out/pw; true
