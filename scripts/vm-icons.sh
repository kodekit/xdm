#!/bin/bash
# Only for GitHub's virtual Macs, never needed on a real one. macOS's icon service crashes there over the virtual graphics
# card, and Chrome waits for that service whenever a download starts. This starts the service again without the card.
set -e
id=com.apple.iconservices.iconservicesagent domain=gui/$(id -u) work=$(mktemp -d)
cat > "$work/no-card.m" <<'CODE'
#import <Metal/Metal.h>
static id<MTLDevice> card(void) { return nil; }
static NSArray<id<MTLDevice>> *cards(void) { return @[]; }
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *with, *what; } swaps[] = {
  { (const void *)card, (const void *)MTLCreateSystemDefaultDevice }, { (const void *)cards, (const void *)MTLCopyAllDevices } };
CODE
clang -dynamiclib -framework Foundation -framework Metal "$work/no-card.m" -o "$work/no-card.dylib"
cp /System/Library/LaunchAgents/$id.plist "$work/agent.plist"
chmod 644 "$work/agent.plist"
/usr/libexec/PlistBuddy -c "Add :EnvironmentVariables dict" "$work/agent.plist" || true
variable() { /usr/libexec/PlistBuddy -c "Add :EnvironmentVariables:$1 string $2" "$work/agent.plist"; }
variable DYLD_INSERT_LIBRARIES "$work/no-card.dylib"
variable METAL_ERROR_MODE 0
variable METAL_DEBUG_ERROR_MODE 0
launchctl bootout $domain/$id || true
for attempt in 1 2 3 4 5 6; do
  if launchctl bootstrap $domain "$work/agent.plist"; then echo "The icon service runs without the graphics card."; exit; fi
  sleep 1
done
exit 1
