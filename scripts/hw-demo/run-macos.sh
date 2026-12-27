#!/usr/bin/env bash
# Builds the hardware wallet key switch demo (lib/hw_demo_main.dart with the
# `hw-demo` Rust feature) as an unsigned macOS app and opens it.
# HW_DEMO_NODE, host:port of a node from run-node.sh, puts that in place of the demo's own
# chain. See rust/hw_demo/README.md.
set -euo pipefail

cd "$(dirname "$0")/../.."
ROOT="$PWD"
BUNDLE_ID="${HW_DEMO_BUNDLE_ID:-dev.adamtucker.vizor.hwdemo}"
SYMROOT="$ROOT/build/hw_demo"
APP="$SYMROOT/Debug/Vizor.app"

free_gib=$(df -g /System/Volumes/Data | awk 'NR == 2 { print $4 }')
if [ "$free_gib" -lt 30 ]; then
  echo "Only ${free_gib} GiB free on /System/Volumes/Data; the build needs about 30." >&2
  exit 1
fi

# Points the generated Xcode settings at the demo entry point. A later plain
# `fvm flutter build macos` points them back at lib/main.dart. Arguments, such
# as --dart-define=VIZOR_E2E_QR_BRIDGE_DIR=<dir>, go to this step.
fvm flutter build macos --debug --config-only -t lib/hw_demo_main.dart "$@"

# Cargokit reads VIZOR_RUST_FEATURES (rust_builder/cargokit/build_tool).
VIZOR_RUST_FEATURES=hw-demo xcodebuild \
  -workspace macos/Runner.xcworkspace \
  -scheme Runner \
  -configuration Debug \
  -destination 'platform=macOS' \
  SYMROOT="$SYMROOT" \
  CODE_SIGNING_ALLOWED=NO \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  build

# A Mac with no camera of its own, like a Mac Studio, can scan the device's
# replies with an iPhone as its Continuity Camera. macOS shows that camera only
# to apps that ask for it.
plutil -replace NSCameraUseContinuityCameraDeviceType -bool YES "$APP/Contents/Info.plist"

pkill -f "$APP/Contents/MacOS/Vizor" || true
sleep 1
if [ -n "${SSH_CONNECTION:-}" ]; then
  # Over SSH, `open` starts the app outside the desktop session. Terminal
  # runs the open inside it instead.
  launcher="$SYMROOT/open-demo.command"
  printf '#!/bin/sh\nopen -F -n "%s"\n' "$APP" > "$launcher"
  chmod +x "$launcher"
  open -a Terminal "$launcher"
else
  open -F -n "$APP"
fi
echo "Opened $APP ($BUNDLE_ID)"
