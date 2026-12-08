#!/bin/sh
# Builds a release binary and wraps it in build/Dualis.app (unsigned, for local use).
set -eu
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Dualis.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Dualis "$APP/Contents/MacOS/Dualis"
# The SMB client wraps libsmb2 (LGPL) and is therefore linked dynamically; it has to travel inside the bundle.
mkdir -p "$APP/Contents/Frameworks"
cp .build/release/libAMSMB2.dylib "$APP/Contents/Frameworks/"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Dualis"
# App Transport Security is opened up because a file manager connects to servers the user names, including a
# self-signed NAS and, only when the user ticks "plain HTTP", unencrypted WebDAV. Certificate checks stay in the code.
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
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
# Editing the load commands voids the linker's ad-hoc signature, and Apple silicon refuses to run unsigned code.
codesign --force --sign - "$APP/Contents/Frameworks/libAMSMB2.dylib" "$APP"
echo "Built $APP"
