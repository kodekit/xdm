P=$(pgrep -f 'XDM --window')
press() { osascript -l JavaScript -e "ObjC.import('CoreGraphics'); for (const t of [1, 2]) { \$.CGEventPost(0, \$.CGEventCreateMouseEvent(null, t, {x: $1, y: $2}, 0)); delay(0.05) }" 2>&1; sleep 1.5; }
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'; sleep 3; shot 10-dark
press 1495 244; press 665 662; shot 12-segments; press 780 662; press 1400 244; shot 13-stat; press 556 662
key 4 "command down"; shot 05-scheduler
key 5 "command down"; shot 06-queues
key 6 "command down"; shot 07-settings
key 1 "command down"
osascript -e "tell application \"System Events\" to tell (first process whose unix id is $P) to set size of window 1 to {860, 600}"; sleep 2; shot 11-small
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'; sleep 2; shot 12-light-small
