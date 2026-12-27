#!/bin/bash
# Does the window that the menu bar item opens get to the front, with the keyboard?
scripts/vm-icons.sh | tail -1; . "$(dirname "$0")/two.sh"; mkdir -p "$D"; echo '{"showsNotifications":false}' > "$D/settings.json"
pick() { hand click 1705 15; sleep 2.5; shot "menu-${1%% *}"; key "keystroke \"$1\""; sleep 0.4; key 'key code 36'; }
state() { echo "$1: in front $(front), pid $(T 8 osascript -e 'tell application "System Events" to get unix id of first process whose frontmost is true'), background $(agent), window $(window), its windows: $(press $(window) 'name of windows')"; shot "$2"; }
hidden; sleep 1; T 20 open -a Calculator; sleep 6; pick "Show"; sleep 5; state "Show XDM over the Calculator" 1-show
key 'keystroke "," using command down'; sleep 1.5; state "Command-comma" 2-settings; key 'keystroke "w" using command down'; sleep 0.5; key 'keystroke "w" using command down'; sleep 1.5; check "closed" "$(there)" no
T 20 open -a Calculator; sleep 1.5; pick "Settings"; sleep 3.5; state "Settings over the Calculator" 3-settings
T 20 open -a Calculator; sleep 1.5; pick "Add"; sleep 3; state "Add, with the window behind" 4-add; clean; true
