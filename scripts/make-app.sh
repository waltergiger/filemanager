#!/bin/sh
# Builds a release binary and wraps it in build/Dualis.app (unsigned, for local use).
set -eu
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Dualis.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Dualis "$APP/Contents/MacOS/Dualis"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Dualis</string>
  <key>CFBundleIdentifier</key><string>dev.dualis.app</string>
  <key>CFBundleExecutable</key><string>Dualis</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
echo "Built $APP"
