#!/usr/bin/env bash
# Regenerate Pomni's app, menu bar and web artwork from the selected still.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export SOURCE_DATE_EPOCH=0
brand=assets/brand
public=website/public
native=Sources/Pomni/Resources
mkdir -p "$work/AppIcon.iconset" website/src/assets/brand

# Keep the legacy ICNS square. Only standalone marks need rounded corners.
magick -size 1024x1024 gradient:'#a471ff-#5421b9' \
  \( "$brand/pomni-face.png" -resize 940x940 \
    \( +clone -background '#240958' -shadow 52x20+0+17 \) +swap \
    -background none -layers merge +repage \) \
  -gravity center -compose over -composite -depth 8 -strip "$work/square.png"
magick "$work/square.png" \
  \( -size 2048x2048 xc:black -fill white -draw 'roundrectangle 0,0 2047,2047 452,452' -resize 1024x1024 \) \
  -alpha off -compose CopyOpacity -composite -strip PNG32:"$brand/pomni.png"

for pt in 16 32 128 256 512; do
  magick "$work/square.png" -resize "$pt" -strip "$work/AppIcon.iconset/icon_${pt}x${pt}.png"
  magick "$work/square.png" -resize "$((pt * 2))" -strip "$work/AppIcon.iconset/icon_${pt}x${pt}@2x.png"
done
iconutil -c icns "$work/AppIcon.iconset" -o Resources/AppIcon.icns

rsvg-convert -f pdf "$brand/launch.svg" -o "$native/PomniLaunchLockup.pdf"
rsvg-convert -f pdf "$brand/status.svg" -o "$native/PomniStatusTemplate.pdf"
cp "$brand/status.svg" "$public/safari-pinned-tab.svg"
magick "$brand/pomni.png" -resize 256 -strip website/src/assets/brand/pomni.png
magick "$work/square.png" -resize 180 -strip "$public/apple-touch-icon.png"
for px in 16 32; do
  magick "$brand/pomni.png" -resize "$px" -strip "$public/favicon-${px}x${px}.png"
done
magick "$public/favicon-16x16.png" "$public/favicon-32x32.png" "$public/favicon.ico"
rsvg-convert "$brand/launch.svg" -w 968 -o "$work/wordmark.png"
magick -size 1200x630 gradient:'#351466-#180b37' "$work/wordmark.png" \
  -gravity center -composite -depth 8 -strip "$public/og.png"
cp "$public/og.png" .github/social-preview.png
