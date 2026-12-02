#!/bin/bash
# Turns a 1024 px PNG of assets/icon.svg into app/AppIcon.icns.
# Render the PNG first with a transparent background, for example:
#   "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new \
#     --default-background-color=00000000 --hide-scrollbars --window-size=1024,1024 \
#     --screenshot=icon1024.png file://$PWD/assets/icon.svg
# then: bash app/make-icon.sh icon1024.png
set -euo pipefail
SRC="${1:?usage: make-icon.sh <1024px png>}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z "$s" "$s" "$SRC" --out "$SET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z "$d" "$d" "$SRC" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$HERE/AppIcon.icns"
echo "wrote $HERE/AppIcon.icns"
