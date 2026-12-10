#!/bin/bash
# Builds Glass Can.app (Apple Silicon + Intel) into ./build, and a zip ready to attach to a GitHub release.
#   ./build.sh            build only
#   ./build.sh --install  build, copy to ~/Applications and start it
set -euo pipefail
cd "$(dirname "$0")"

VERSION="1.0.0"
APP="build/Glass Can.app"

if grep -qE 'GITHUB_USER|KOFI_USER' main.swift; then
  echo "Note: main.swift still has the GITHUB_USER / KOFI_USER placeholders. Fill them in before publishing."
fi

rm -rf build && mkdir -p build
echo "Compiling (Apple Silicon + Intel)…"
swiftc -O -swift-version 5 -target arm64-apple-macos14  main.swift -o build/GlassCan-arm64
swiftc -O -swift-version 5 -target x86_64-apple-macos14 main.swift -o build/GlassCan-x86_64
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create build/GlassCan-arm64 build/GlassCan-x86_64 -output "$APP/Contents/MacOS/GlassCan"
rm build/GlassCan-arm64 build/GlassCan-x86_64

echo "Making the app icon…"
ICONSET=build/AppIcon.iconset; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>            <string>io.github.glasscan.GlassCan</string>
    <key>CFBundleName</key>                  <string>Glass Can</string>
    <key>CFBundleDisplayName</key>           <string>Glass Can</string>
    <key>CFBundleExecutable</key>            <string>GlassCan</string>
    <key>CFBundlePackageType</key>           <string>APPL</string>
    <key>CFBundleShortVersionString</key>    <string>$VERSION</string>
    <key>CFBundleVersion</key>               <string>$VERSION</string>
    <key>CFBundleIconFile</key>              <string>AppIcon</string>
    <key>LSUIElement</key>                   <true/>
    <key>LSMinimumSystemVersion</key>        <string>14.0</string>
    <key>LSApplicationCategoryType</key>     <string>public.app-category.utilities</string>
    <key>NSHumanReadableCopyright</key>      <string>Free and open source (MIT License)</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Glass Can asks Finder to move the items you drop on it to the Trash, so “Put Back” keeps working.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1
ditto -c -k --keepParent "$APP" "build/GlassCan-$VERSION.zip"
echo "Built: $APP"
echo "Release zip: build/GlassCan-$VERSION.zip"

if [ "${1:-}" = "--install" ]; then
  pkill -x GlassCan 2>/dev/null && sleep 0.5 || true
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Glass Can.app"
  ditto "$APP" "$HOME/Applications/Glass Can.app"
  open "$HOME/Applications/Glass Can.app"
  echo "Installed and started from ~/Applications."
fi
