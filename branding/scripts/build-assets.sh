#!/bin/bash
# Regenerates every PulseDeck brand asset from branding/pulsedeck-logo.svg (requires macOS 14+).
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
BRAND="$ROOT/branding"
MAC="$ROOT/source/PulseDeck"
WIN="$ROOT/source/PulseDeck.Windows/src/PulseDeck.App"
SCRATCH="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/pulsedeck-brand.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

render() { /usr/bin/swift "$BRAND/scripts/render-svg.swift" "$@"; }

/usr/bin/python3 "$BRAND/scripts/compose.py" "$BRAND" "$SCRATCH"

# README / GitHub social preview.
render "$BRAND/social-preview.svg" "$BRAND/social-preview.png" 1280 640
render "$BRAND/pulsedeck-logo.svg" "$BRAND/pulsedeck-logo-512.png" 512

# macOS app icon on Apple's icon grid.
ICONSET="$SCRATCH/PulseDeck.iconset"
mkdir "$ICONSET"
for size in 16 32 128 256 512; do
    render "$SCRATCH/icon-macos.svg" "$ICONSET/icon_${size}x${size}.png" "$size"
    render "$SCRATCH/icon-macos.svg" "$ICONSET/icon_${size}x${size}@2x.png" "$((size * 2))"
done
/usr/bin/iconutil -c icns "$ICONSET" -o "$MAC/Packaging/PulseDeck.icns"

# Overlay title avatar (drawn clipped to a circle by the macOS app).
render "$BRAND/pulsedeck-logo.svg" "$MAC/Sources/PulseDeckMac/Resources/PulseDeckAvatar.png" 1024

# Windows app icon (PNG-compressed ICO) and overlay header image.
for size in 16 24 32 48 64 256; do
    render "$BRAND/pulsedeck-logo.svg" "$SCRATCH/win-$size.png" "$size"
done
/usr/bin/python3 - "$SCRATCH" "$WIN/PulseDeck.ico" <<'PY'
import pathlib, struct, sys
scratch, output = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
sizes = [16, 24, 32, 48, 64, 256]
images = [(scratch / f"win-{s}.png").read_bytes() for s in sizes]
offset, entries, data = 6 + 16 * len(images), b"", b""
for size, png in zip(sizes, images):
    dim = 0 if size == 256 else size
    entries += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(png), offset + len(data))
    data += png
output.write_bytes(struct.pack("<HHH", 0, 1, len(images)) + entries + data)
PY
render "$BRAND/pulsedeck-logo.svg" "$WIN/PulseDeckLogo.png" 64

echo "Regenerated brand assets from $BRAND/pulsedeck-logo.svg"
