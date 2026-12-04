#!/bin/sh
# Renders Assets/AppIcon.svg into Assets/AppIcon.icns, which scripts/build-app.sh puts in the app.
# The 16x16 image comes from Assets/AppIcon-16.svg, the same icon simplified for that size.
# Run it after changing the SVG. Needs rsvg-convert (brew install librsvg) and iconutil (macOS).
set -eu
cd "$(dirname "$0")/.."

set=$(mktemp -d)/AppIcon.iconset
mkdir -p "$set"
for size in 16 32 128 256 512; do
    rsvg-convert -w "$size" -h "$size" Assets/AppIcon.svg -o "$set/icon_${size}x${size}.png"
    rsvg-convert -w $((size * 2)) -h $((size * 2)) Assets/AppIcon.svg -o "$set/icon_${size}x${size}@2x.png"
done
rsvg-convert -w 16 -h 16 Assets/AppIcon-16.svg -o "$set/icon_16x16.png"
iconutil -c icns "$set" -o Assets/AppIcon.icns
rm -rf "$(dirname "$set")"
echo "Wrote Assets/AppIcon.icns"
