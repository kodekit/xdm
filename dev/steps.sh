P=$(pgrep -f 'XDM --window')
press() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $P) to click (first UI element of entire contents of window 1 whose description is \"$1\" or name is \"$1\")" 2>&1 | cut -c1-200; sleep 1; }
press Segments; shot 12-segments; press Log; press Connections; shot 13-log; press Statistics; press Details; shot 14-statistics; press Speed
osascript -e 'tell application "System Events" to key code 125' ; sleep 12; shot 02b-graph
key 2 "command down"; shot 03-videos
key 3 "command down"; shot 04-galleries
key 4 "command down"; shot 05-scheduler
key 5 "command down"; shot 06-queues
key 6 "command down"; shot 07-settings
key 1 "command down"
key b "command down"; shot 08-batch; osascript -e 'tell application "System Events" to key code 53'; sleep 1
key g "command down"; osascript -e 'tell application "System Events" to keystroke "http://127.0.0.1:8099/page"' -e 'tell application "System Events" to key code 36'; sleep 2; shot 09-grabber; osascript -e 'tell application "System Events" to keystroke "w" using command down'; sleep 1
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'; sleep 3; shot 10-dark; mem dark
P=$(pgrep -f 'XDM --window')
osascript -e "tell application \"System Events\" to tell (first process whose unix id is $P) to set size of window 1 to {900, 600}"; sleep 2; shot 11-small
