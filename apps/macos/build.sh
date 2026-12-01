#!/bin/sh
# Builds "NotesSync AI.app" and a DMG into dist/. Needs Xcode's Swift toolchain; the icon step (first
# run only, then cached in AppIcon.icns) needs Pillow: pip3 install pillow
set -e
cd "$(dirname "$0")"
VERSION=0.1.0
BUILD=1
APP="dist/NotesSync AI.app"
DMG="dist/NotesSync-AI-$VERSION.dmg"

swift build -c release

if [ ! -f AppIcon.icns ]; then
  python3 make-icon.py
  iconutil -c icns AppIcon.iconset -o AppIcon.icns
  rm -rf AppIcon.iconset icon-preview.png
fi

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/NotesSync "$APP/Contents/MacOS/NotesSync"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>NotesSync AI</string>
  <key>CFBundleDisplayName</key><string>NotesSync AI</string>
  <key>CFBundleIdentifier</key><string>com.openvibes.notessync</string>
  <key>CFBundleExecutable</key><string>NotesSync</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Copyright 2026 OpenVibes</string>
  <!-- The sync server is plain HTTP on a private (Tailscale) network. -->
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key><true/>
  </dict>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --sign - "$APP"
codesign --verify --verbose=1 "$APP"

STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "NotesSync AI" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
ls -lh dist
