#!/usr/bin/env bash
# Builds an entry point as an unsigned macOS debug app and opens it.
# Usage: run-unsigned-macos.sh <entry point> <bundle id> <build folder> [flutter build arguments]
# VIZOR_RUST_FEATURES adds Rust features (rust_builder/cargokit/build_tool).
set -euo pipefail

cd "$(dirname "$0")/.."
ENTRY="$1" BUNDLE_ID="$2" SYMROOT="$PWD/build/$3"
shift 3
APP="$SYMROOT/Debug/Vizor.app"

free_gib=$(df -g /System/Volumes/Data | awk 'NR == 2 { print $4 }')
if [ "$free_gib" -lt 30 ]; then
  echo "Only ${free_gib} GiB free on /System/Volumes/Data; the build needs about 30." >&2
  exit 1
fi

# Points the generated Xcode settings at the entry point. A later plain
# `fvm flutter build macos` points them back at lib/main.dart.
fvm flutter build macos --debug --config-only -t "$ENTRY" "$@"

xcodebuild \
  -workspace macos/Runner.xcworkspace \
  -scheme Runner \
  -configuration Debug \
  -destination 'platform=macOS' \
  SYMROOT="$SYMROOT" \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  build

# A Mac with no camera of its own, like a Mac Studio, can scan a device's
# replies with an iPhone as its Continuity Camera. macOS shows that camera only
# to apps that ask for it.
plutil -replace NSCameraUseContinuityCameraDeviceType -bool YES "$APP/Contents/Info.plist"

pkill -f "$APP/Contents/MacOS/Vizor" || true
sleep 1
if [ -n "${SSH_CONNECTION:-}" ]; then
  # Over SSH, `open` starts the app outside the desktop session. Terminal
  # runs the open inside it instead.
  launcher="$SYMROOT/open.command"
  printf '#!/bin/sh\nopen -F -n "%s"\n' "$APP" > "$launcher"
  chmod +x "$launcher"
  open -a Terminal "$launcher"
else
  open -F -n "$APP"
fi
echo "Opened $APP ($BUNDLE_ID)"
