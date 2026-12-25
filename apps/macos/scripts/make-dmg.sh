#!/bin/sh
# Builds the app and packs it into build/Dualis-<version>-<arch>.dmg for installing on other Macs.
set -eu
cd "$(dirname "$0")/../../.."
./apps/macos/scripts/make-app.sh
APP=build/Dualis.app
VERSION=$(cat VERSION)
ARCH=$(lipo -archs "$APP/Contents/MacOS/Dualis" | tr ' ' '-')
DMG="build/Dualis-$VERSION-$ARCH.dmg"
# A bundle whose signature does not verify is reported as "damaged" on the target Mac, with no way to open it.
codesign --verify --deep --strict "$APP"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
# ditto keeps the signatures and extended attributes intact; cp -R does not promise that.
ditto "$APP" "$STAGE/Dualis.app"
ln -s /Applications "$STAGE/Applications"
cp -R "$APP/Contents/Resources/Licences" "$STAGE/Licences"
cat > "$STAGE/Read me first.txt" <<TEXT
Dualis $VERSION ($ARCH, macOS 14 or newer)

1. Drag Dualis onto Applications.
2. Open it once. macOS will refuse, because this build is not notarized by Apple.
3. System Settings > Privacy & Security > scroll down > "Open Anyway", then confirm.
   From then on it opens normally.

Volumes and passwords are not part of this image. Passwords are kept in the
Keychain of each Mac and are asked for again when a volume is first used.
TEXT
rm -f "$DMG"
hdiutil create -quiet -volname "Dualis $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 "$DMG"
hdiutil verify -quiet "$DMG"
echo "Built $DMG"
# Lets the receiving side check that the image arrived unchanged.
shasum -a 256 "$DMG"
