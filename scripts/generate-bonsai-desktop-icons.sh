#!/usr/bin/env bash
# Compile the existing native icon artwork with a Bonsai-only green background.
# PNG/ICO are required by the desktop operating-system icon formats.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
"$ictool" "$root/macos/Runner/BonsaiAppIcon.icon" --export-image \
  --output-file "$work/icon.png" --platform macOS --rendition Default \
  --width 1024 --height 1024 --scale 1
for size in 16 32 48 64 256; do
  output="$root/linux/icons/hicolor/${size}x${size}/apps/app.keplr.vizor.bonsai.png"
  magick "$work/icon.png" -resize "${size}x${size}" "$output"
done
magick "$work/icon.png" -define icon:auto-resize=256,128,64,48,32,16 \
  "$root/windows/runner/resources/app_icon_bonsai.ico"
