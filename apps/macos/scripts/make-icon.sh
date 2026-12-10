#!/bin/sh
# Redraws the app icon and packs it as design/icon/Dualis.icns. Run after changing apps/macos/scripts/make-icon.swift.
set -eu
cd "$(dirname "$0")/../../.."
OUT=design/icon
SET="$(mktemp -d)/Dualis.iconset"
mkdir -p "$OUT" "$SET"
swift apps/macos/scripts/make-icon.swift "$OUT/Dualis-1024.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$OUT/Dualis-1024.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$OUT/Dualis-1024.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$OUT/Dualis.icns"
echo "Wrote $OUT/Dualis.icns"
