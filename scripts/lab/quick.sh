#!/bin/bash
# Which way of asking gets the keyboard? 1: as it is. 2: the question is on the screen before XDM asks to come to the front. 3: 2, and once more when it is there.
s0=$(date +%s); scripts/vm-icons.sh | tail -1
python3 - <<'P'
p='Sources/XDMApp/Controls.swift'; s=open(p).read(); a='''        NSApp.activate(ignoringOtherApps: true)
        return runModal()
'''
assert s.count(a)==1
s=s.replace(a,'''        let way = (try? String(contentsOfFile: "/tmp/way", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "1"
        if way != "1" { layout(); window.center(); window.orderFrontRegardless() }
        NSApp.activate(ignoringOtherApps: true)
        if way == "3" { RunLoop.main.perform(inModes: [.modalPanel]) { NSApp.activate(ignoringOtherApps: true) } }
        return runModal()
''')
open(p,'w').write(s)
P
swift build --arch x86_64 --product XDMApp 2>&1 | grep -E "error|Compiling|Build" | tail -3
cp "$(swift build --arch x86_64 --show-bin-path)/XDMApp" build/XDM.app/Contents/MacOS/XDM && codesign --force --sign - build/XDM.app 2>&1 | tail -1; echo "built after $(( $(date +%s) - s0 )) s"
. "$(dirname "$0")/two.sh"; clang -O2 -o /tmp/t/serve scripts/lab/serve.c; mkfile -n 3g /tmp/t/big.bin; /tmp/t/serve 8099 /tmp/t/big.bin & serve=$!
mkdir -p "$D"; echo '{"speedLimit":15000000,"showsNotifications":false}' > "$D/settings.json"
fpid() { T 5 osascript -e 'tell application "System Events" to get unix id of first process whose frontmost is true' 2>&1; }
start() { [ -n "$(agent)" ] || { open -g $A --args --background; until_true 15 test -S "$D/xdm.sock"; sleep 1.5; }; }
ask() { hand click 1705 15; sleep 1.5; key 'keystroke "Quit"'; sleep 0.4; key 'key code 36'; t=$(now); }
watch() { for i in $(seq 24); do w=$(window); n=0; [ -n "$w" ] && n=$(press $w 'count windows'); [ "$n" -ge 1 ] 2>/dev/null && { echo "   the question is there after $(since $t)"; break; }; sleep 0.25; done
  for i in 1 2 3 4; do f=$(fpid); [ "$f" = "$w" ] && { echo "   in front after $(since $t)"; return; }; sleep 0.6; done; echo "   NOT in front after $(since $t): $f, window $w, background $(agent)"; }
gone() { local s=$(now); for i in $(seq 32); do [ -z "$(agent)$(window)" ] && { echo "   ok    $1: ended after $(since $s)"; return; }; sleep 0.25; done; echo "   WRONG $1: still there. background $(agent), window $(window), its windows: $(press $(window) 'name of windows')"
  for p in $(agent) $(window); do T 12 sample $p 1 -mayDie -file /tmp/t/s.txt > /dev/null 2>&1; echo "   -- $p"; sed -n '/Call graph/,/Binary Images/p' /tmp/t/s.txt | grep -A28 "com.apple.main-thread" | cut -c1-170 | head -30; done; shot "$2"; clean; }
for round in 1 2; do for way in 1 2 3; do echo $way > /tmp/way; rm -f "$D/downloads.json"; echo "== way $way, round $round"; start; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; T 20 open -a Calculator; sleep 2.5
  ask; watch; key 'key code 53'; sleep 1.5; echo "   after Escape: window '$(window)', background $(agent)"; T 20 open -a Calculator; sleep 1; ask; watch; [ $round$way = 12 ] && shot question; key 'key code 36'; gone "Return" "stuck-$way-$round"; done; done
echo "== Command-Q"; rm -f "$D/downloads.json"; start; $X add "http://127.0.0.1:8099/big.bin" > /dev/null; open $A; sleep 4; key 'keystroke "q" using command down'; sleep 1.5; key 'key code 36'; gone "Command-Q" cmdq
kill $serve; clean; true
