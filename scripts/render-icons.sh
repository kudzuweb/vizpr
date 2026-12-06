#!/usr/bin/env bash
# Regenerates the app-icon PNGs and the menu-bar icon in the asset catalog from
# the master SVGs in design/icon/. Needs Google Chrome (headless render) and sips.
#
# Usage: scripts/render-icons.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
SVG="$ROOT/design/icon/app-icon.svg"
CATALOG="$ROOT/Vizpr/Assets.xcassets"
ICONSET="$CATALOG/AppIcon.appiconset"

[ -x "$CHROME" ] || { echo "Chrome not found at $CHROME (set CHROME=...)" >&2; exit 1; }
mkdir -p "$ICONSET" "$CATALOG/MenuBarIcon.imageset"

# Chrome renders the master once at 1024 px with a transparent background.
"$CHROME" --headless=new --disable-gpu --hide-scrollbars \
  --default-background-color=00000000 --window-size=1024,1024 \
  --screenshot="$ICONSET/icon_1024.png" "file://$SVG" >/dev/null 2>&1

# Every other size is a downscale of that render (names match Contents.json).
for px in 16 32 64 128 256 512; do
  sips -z "$px" "$px" "$ICONSET/icon_1024.png" --out "$ICONSET/icon_$px.png" >/dev/null
done

cp "$ROOT/design/icon/menu-bar-icon.svg" "$CATALOG/MenuBarIcon.imageset/menu-bar-icon.svg"
echo "Rendered icons into $CATALOG"
