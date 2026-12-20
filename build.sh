#!/bin/sh
# build.sh: VJ Mantra.app, swiftc straight, signed "${SIGN:-Mantra Apps}". Run by the GitHub workflow only (never on the Mac).
set -e
cd "$(dirname "$0")"
V=$(sed -n 's/^let VERSION = \([0-9]*\)/\1/p' app/App.swift)
NAME="VJ Mantra"
APP="build/$NAME.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web/vendor"
swiftc -O -swift-version 5 -parse-as-library -o "$APP/Contents/MacOS/VJMantra" app/*.swift
cp web/*.html web/*.js web/*.json "$APP/Contents/Resources/web/"   # VJ8: layers.js, milkfeed.js, pattern.js, didgeridoo.pattern.json
cp web/vendor/* "$APP/Contents/Resources/web/vendor/"
(cd icon && swift make_icon.swift "$V" >/dev/null)
I=build/AppIcon.iconset; rm -rf $I; mkdir -p $I
for s in 16 32 128 256 512; do
  sips -z $s $s icon/icon_1024.png --out $I/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) icon/icon_1024.png --out $I/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $I -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>community.auroville.vjmantra</string>
<key>CFBundleExecutable</key><string>VJMantra</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$V</string>
<key>CFBundleVersion</key><string>$V</string>
<key>VJBuild</key><string>v$V $(git rev-parse --short HEAD 2>/dev/null) $(date -u +%Y-%m-%dT%H:%MZ)</string>
<key>LSMinimumSystemVersion</key><string>14.2</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>VJ Mantra listens to the sound in (BlackHole or any input) to play the pictures to it.</string>
<key>NSAudioCaptureUsageDescription</key><string>VJ Mantra can take one app's own sound to play the pictures to it.</string>
</dict></plist>
PL
codesign --force -s "${SIGN:-Mantra Apps}" "$APP"
echo "built $APP (v$V)"
