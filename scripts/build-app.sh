#!/bin/sh
# Builds XDM.app for Intel Macs with everything it needs inside, and a disk image to install it from.
#
#   scripts/build-app.sh            -> build/XDM.app, build/XDM.dmg
#   ARCH=arm64 scripts/build-app.sh    for Apple silicon
#
# Needs Xcode or its command line tools. Signs with the identity in SIGN_IDENTITY; without one the app only
# gets a local signature and macOS asks for confirmation when it is opened for the first time (see README).
set -eu
cd "$(dirname "$0")/.."
VERSION=$(sed -n 's/.*"version": "\(.*\)".*/\1/p' Extension/manifest.json | head -1)
export ARCH="${ARCH:-x86_64}"
APP="$PWD/build/XDM.app"

scripts/build-ffmpeg.sh
swift build -c release --arch "$ARCH"
BIN=$(swift build -c release --arch "$ARCH" --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/Licenses"
cp "$BIN/XDMApp" "$APP/Contents/MacOS/XDM"
cp "$BIN/xdm" "$BIN/xdm-host" "$BIN/xdm-js" vendor/ffmpeg/ffmpeg vendor/ffmpeg/ffprobe "$APP/Contents/Helpers/"
cp -R Extension "$APP/Contents/Resources/Extension"
cp vendor/ffmpeg/LICENSE-*.txt "$APP/Contents/Resources/Licenses/"
sed "s/@VERSION@/$VERSION/" Support/Info.plist > "$APP/Contents/Info.plist"

ICONS=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONS"
for size in 16 32 128 256 512; do
  sips -z $size $size assets/icon.png --out "$ICONS/icon_${size}x$size.png" > /dev/null
  sips -z $((size * 2)) $((size * 2)) assets/icon.png --out "$ICONS/icon_${size}x$size@2x.png" > /dev/null
done
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONS")"

strip -x "$APP/Contents/MacOS/XDM" "$APP/Contents/Helpers/xdm" "$APP/Contents/Helpers/xdm-host" "$APP/Contents/Helpers/xdm-js"
xattr -cr "$APP"
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"/Contents/Helpers/*
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --deep --strict "$APP"

DISK=$(mktemp -d)
cp -R "$APP" "$DISK/"
ln -s /Applications "$DISK/Applications"
rm -f build/XDM.dmg
for attempt in 1 2 3; do # now and then the disk image service is busy for a moment
  hdiutil create -quiet -volname XDM -srcfolder "$DISK" -fs HFS+ -format ULMO build/XDM.dmg && break
  [ $attempt = 3 ] && exit 1
  sleep 3
done
rm -rf "$DISK"
du -sh "$APP" build/XDM.dmg
