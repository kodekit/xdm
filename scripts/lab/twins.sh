#!/bin/bash
# Do two programs of one app get along? Who is in front, what does the Dock show, who is told when the app is opened again?
. "$(dirname "$0")/common.sh"
mkdir -p /tmp/t; A=/Applications/Twins.app; mkdir -p $A/Contents/MacOS $A/Contents/Resources; swiftc -O -o $A/Contents/MacOS/Twins scripts/lab/twins.swift 2>&1 | grep error; cp build/XDM.app/Contents/Resources/AppIcon.icns $A/Contents/Resources/
sed -e 's/com.kodekit.xdm/com.kodekit.twins/; s/>XDM</>Twins</; s/@VERSION@/1/' -e 's|<key>NSPrincipalClass</key>|<key>LSUIElement</key><true/><key>NSPrincipalClass</key>|' Support/Info.plist > $A/Contents/Info.plist; codesign --force --sign - $A
front() { osascript -e 'tell application "System Events"' -e 'set p to first process whose frontmost is true' -e 'return (name of p) & " " & (unix id of p)' -e 'end tell'; }
dock() { osascript -e 'tell application "System Events" to tell process "Dock" to get name of every UI element of list 1' | tr ',' '\n' | grep -c Twins | sed 's/^/tiles named Twins in the Dock: /'; }
log() { echo "--- $1"; sleep "${2:-3}"; cat /tmp/t/twins.log; : > /tmp/t/twins.log; echo "in front: $(front)"; dock; pgrep -fl Twins.app | cut -c1-90; }
: > /tmp/t/twins.log
T 20 open $A; log "opened for the first time" 4; shot twins-1
T 10 open -a Finder; sleep 2; T 20 open $A; log "opened again while the window is there"; shot twins-2
T 10 open -a Finder; sleep 2; osascript -e 'tell application "System Events" to tell process "Dock" to click UI element "Twins" of list 1' | cut -c1-90; log "clicked in the Dock"
osascript -e 'tell application "System Events" to tell (first process whose unix id is '$(pgrep -f "Twins --window" | head -1)') to click button 1 of window 1' | cut -c1-90; log "window closed"; shot twins-3
T 20 open $A; log "opened again without a window"
osascript -e 'tell application "System Events" to keystroke "q" using command down'; log "Command-Q in the window"
defaults write com.apple.dock persistent-apps -array-add "<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>file://$A/</string><key>_CFURLStringType</key><integer>15</integer></dict></dict></dict>"; killall Dock; sleep 4; log "kept in the Dock, no window" 1
osascript -e 'tell application "System Events" to tell process "Dock" to click UI element "Twins" of list 1' | cut -c1-90; log "clicked there" 4; shot twins-4
pkill -f Twins.app; sleep 1; T 20 open -g $A --args --background; log "started quietly" 4; shot twins-5
osascript -e 'tell application "System Events" to tell process "Dock" to click UI element "Twins" of list 1' | cut -c1-90; log "clicked in the Dock after that" 4; shot twins-6
pkill -f Twins.app; true
