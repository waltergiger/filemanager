#!/bin/sh
# Builds a release binary and wraps it in build/Dualis.app (unsigned, for local use).
set -eu
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Dualis.app
# The version lives in one file; the build number is the commit count, so it rises by itself.
VERSION=$(cat VERSION)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
# Shown in About Dualis. Date and author come from git, so nothing personal is written into the sources.
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "")
BUILD_DATE=$(git log -1 --format=%cs 2>/dev/null || date +%F)
AUTHOR=$(git config user.name 2>/dev/null | sed 's/[<>&]//g' || echo "")
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Dualis "$APP/Contents/MacOS/Dualis"
# The SMB client wraps libsmb2 (LGPL) and is therefore linked dynamically; it has to travel inside the bundle.
mkdir -p "$APP/Contents/Frameworks"
cp .build/release/libAMSMB2.dylib "$APP/Contents/Frameworks/"
# Same for the NFS client (libnfs, LGPL), built from Vendor/CNFS.
cp .build/release/libCNFS.dylib "$APP/Contents/Frameworks/"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Dualis"
mkdir -p "$APP/Contents/Resources"
cp design/icon/Dualis.icns "$APP/Contents/Resources/Dualis.icns"
# The command line tool and the sample plugin travel inside the bundle; the tool links the same SMB library.
mkdir -p "$APP/Contents/SharedSupport/bin" "$APP/Contents/SharedSupport/Plugins/memory"
cp .build/release/dualisctl "$APP/Contents/SharedSupport/bin/dualisctl"
install_name_tool -add_rpath @executable_path/../../Frameworks "$APP/Contents/SharedSupport/bin/dualisctl"
cp .build/release/dualis-plugin-memory "$APP/Contents/SharedSupport/Plugins/memory/"
printf '{"id": "memory", "name": "Memory volume (sample)", "executable": "dualis-plugin-memory", "version": "1.0", "description": "Keeps files in memory until the volume is closed. Shows how a plugin is built."}\n' > "$APP/Contents/SharedSupport/Plugins/memory/plugin.json"
# App Transport Security is opened up because a file manager connects to servers the user names, including a
# self-signed NAS and, only when the user ticks "plain HTTP", unencrypted WebDAV. Certificate checks stay in the code.
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Dualis</string>
  <key>CFBundleIdentifier</key><string>dev.dualis.app</string>
  <key>CFBundleExecutable</key><string>Dualis</string>
  <key>CFBundleIconFile</key><string>Dualis</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>DualisCommit</key><string>$COMMIT</string>
  <key>DualisBuildDate</key><string>$BUILD_DATE</string>
  <key>DualisAuthor</key><string>$AUTHOR</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
# Editing the load commands voids the linker's ad-hoc signature, and Apple silicon refuses to run unsigned code.
codesign --force --sign - "$APP/Contents/Frameworks/libAMSMB2.dylib" "$APP/Contents/Frameworks/libCNFS.dylib" "$APP/Contents/SharedSupport/bin/dualisctl" \
  "$APP/Contents/SharedSupport/Plugins/memory/dualis-plugin-memory" "$APP"
echo "Built $APP"
