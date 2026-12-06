#!/usr/bin/env bash
# Regenerates the app-icon PNGs in the asset catalog from the master SVG
# design/icon/app-icon.svg. Needs Google Chrome (headless render) and sips.
# The menu-bar icon's master is the SVG inside MenuBarIcon.imageset; edit it there.
#
# Usage: scripts/render-icons.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
SVG="$ROOT/design/icon/app-icon.svg"
CATALOG="$ROOT/Vizpr/Assets.xcassets"
ICONSET="$CATALOG/AppIcon.appiconset"

[ -x "$CHROME" ] || { echo "Chrome not found at $CHROME (set CHROME=...)" >&2; exit 1; }
[ -f "$SVG" ] || { echo "Missing $SVG" >&2; exit 1; }
mkdir -p "$ICONSET"

# Chrome renders the master once at 1024 px with a transparent background.
rm -f "$ICONSET/icon_1024.png"
"$CHROME" --headless=new --disable-gpu --hide-scrollbars \
  --default-background-color=00000000 --window-size=1024,1024 \
  --screenshot="$ICONSET/icon_1024.png" "file://$SVG" >/dev/null
[ -s "$ICONSET/icon_1024.png" ] || { echo "Chrome produced no render" >&2; exit 1; }

# Every other size is a downscale of that render (names match Contents.json).
for px in 16 32 64 128 256 512; do
  sips -z "$px" "$px" "$ICONSET/icon_1024.png" --out "$ICONSET/icon_$px.png" >/dev/null
done

echo "Rendered icons into $CATALOG"
