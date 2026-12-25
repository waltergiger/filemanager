#!/bin/sh
# Builds a release binary and wraps it in build/Dualis.app (ad-hoc signed, not notarized).
set -eu
cd "$(dirname "$0")/../../.."
# Two packages, two build folders: the app from apps/macos, the command line tool and the sample plugin from core.
swift build -c release --package-path apps/macos
swift build -c release --package-path core --product dualisctl
swift build -c release --package-path core --product dualis-plugin-memory
APPBUILD=apps/macos/.build/release
COREBUILD=core/.build/release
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
cp $APPBUILD/Dualis "$APP/Contents/MacOS/Dualis"
# The SMB client wraps libsmb2 (LGPL) and is therefore linked dynamically; it has to travel inside the bundle.
mkdir -p "$APP/Contents/Frameworks"
cp $APPBUILD/libAMSMB2.dylib "$APP/Contents/Frameworks/"
# Same for the NFS client (libnfs, LGPL), built from Vendor/CNFS.
cp $APPBUILD/libCNFS.dylib "$APP/Contents/Frameworks/"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Dualis"
# Swift 6.2 code needs libswiftCompatibilitySpan. macOS 26 and later bring it along; on macOS 14 and 15 it exists only
# inside Xcode, so without a copy in the bundle the app would not start on a Mac that has no Xcode. /usr/lib/swift
# comes first in the search path, so newer systems keep using their own.
SPAN=$(ls "$(dirname "$(xcrun --find swiftc)")"/../lib/swift-*/macosx/libswiftCompatibilitySpan.dylib 2>/dev/null | tail -1)
if otool -L "$APP/Contents/MacOS/Dualis" | grep -q libswiftCompatibilitySpan; then
  [ -n "$SPAN" ] || { echo "libswiftCompatibilitySpan.dylib not found in the toolchain" >&2; exit 1; }
  cp "$SPAN" "$APP/Contents/Frameworks/"
fi
mkdir -p "$APP/Contents/Resources"
cp design/icon/Dualis.icns "$APP/Contents/Resources/Dualis.icns"
# The LGPL parts (libnfs, libsmb2) ask that their notice and licence text travel with the binary.
NFS=core/Vendor/CNFS/Sources/CNFS/libnfs
mkdir -p "$APP/Contents/Resources/Licences"
cp LICENSE "$APP/Contents/Resources/Licences/LICENSE.txt"
cp THIRD-PARTY.md "$NFS/LICENCE-LGPL-2.1.txt" "$NFS/LICENCE-BSD.txt" "$APP/Contents/Resources/Licences/"
# The command line tool and the sample plugin travel inside the bundle; the tool links the same SMB library.
mkdir -p "$APP/Contents/SharedSupport/bin" "$APP/Contents/SharedSupport/Plugins/memory"
cp $COREBUILD/dualisctl "$APP/Contents/SharedSupport/bin/dualisctl"
install_name_tool -add_rpath @executable_path/../../Frameworks "$APP/Contents/SharedSupport/bin/dualisctl"
cp $COREBUILD/dualis-plugin-memory "$APP/Contents/SharedSupport/Plugins/memory/"
install_name_tool -add_rpath @executable_path/../../../Frameworks "$APP/Contents/SharedSupport/Plugins/memory/dualis-plugin-memory"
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
  <key>NSAppleEventsUsageDescription</key><string>Dualis asks Finder to show its Get Info window for the files you selected.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
# Editing the load commands voids the linker's ad-hoc signature, and Apple silicon refuses to run unsigned code.
# Security: the Keychain lets a program read an item without asking only while its signature still names the program
# that was allowed. An ad-hoc signature is the hash of one build, so every new build was asked for every share's
# password again. A certificate gives all builds one identity; "Always Allow" then holds. The certificate is taken
# from this Mac's Keychain (or DUALIS_SIGN_IDENTITY), never from the repo; without one the build stays ad hoc.
SIGN=${DUALIS_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) .*/\1/p' | head -1)}
SIGN=${SIGN:--}
[ "$SIGN" = "-" ] && echo "No signing certificate found: ad-hoc signature, the Keychain will ask again after each build."
codesign --force --sign "$SIGN" "$APP/Contents/Frameworks/libAMSMB2.dylib" "$APP/Contents/Frameworks/libCNFS.dylib" "$APP/Contents/SharedSupport/bin/dualisctl" \
  "$APP/Contents/SharedSupport/Plugins/memory/dualis-plugin-memory" "$APP"
echo "Built $APP"
