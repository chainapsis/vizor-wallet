#!/usr/bin/env bash
# Builds the hardware wallet key switch demo for an iPhone, signs it with a
# development profile and installs it. See rust/hw_demo/README.md.
#
#   HW_DEMO_PROFILE   a .mobileprovision for the bundle id that covers the phone
#   HW_DEMO_IDENTITY  the SHA-1 of a signing identity in that profile
#   HW_DEMO_DEVICE    the phone's UDID
#   HW_DEMO_NODE      host:port of a node from run-node.sh, for a demo without its own chain
set -euo pipefail

: "${HW_DEMO_PROFILE:?}" "${HW_DEMO_IDENTITY:?}" "${HW_DEMO_DEVICE:?}"

cd "$(dirname "$0")/../.."
ROOT="$PWD"
BUNDLE_ID="${HW_DEMO_BUNDLE_ID:-dev.adamtucker.vizor.hwdemo}"
SYMROOT="$ROOT/build/hw_demo_ios"
APP="$SYMROOT/Release-iphoneos/Runner.app"

# A release build, since iOS opens a Flutter debug build only from a debugger.
fvm flutter build ios --release --config-only --no-codesign \
  -t lib/hw_demo_main.dart --dart-define=VIZOR_FORM_FACTOR=mobile "$@"

# Cargokit reads VIZOR_RUST_FEATURES (rust_builder/cargokit/build_tool).
# Keep +sha3 enabled for this demo on SHA-3-capable iPhones. Disabling it
# makes Hinoki benchmark the slower binary field multiplication path.
CARGO_TARGET_AARCH64_APPLE_IOS_RUSTFLAGS="${CARGO_TARGET_AARCH64_APPLE_IOS_RUSTFLAGS:-} -C target-feature=+sha3" \
VIZOR_RUST_FEATURES=hw-demo xcodebuild \
  -workspace ios/Runner.xcworkspace \
  -scheme Runner \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  SYMROOT="$SYMROOT" \
  CODE_SIGNING_ALLOWED=NO \
  build

# Its own app, next to any installed Vizor: no sync widget, and none of Vizor's
# links.
rm -rf "$APP/PlugIns"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Info.plist"
plutil -replace CFBundleDisplayName -string "HW demo" "$APP/Info.plist"
plutil -replace NSLocalNetworkUsageDescription \
  -string "The demo talks to a Zakura node on your network." "$APP/Info.plist"
plutil -remove CFBundleURLTypes "$APP/Info.plist" 2>/dev/null || true

entitlements="$SYMROOT/entitlements.plist"
security cms -D -i "$HW_DEMO_PROFILE" | plutil -extract Entitlements xml1 -o "$entitlements" -
cp "$HW_DEMO_PROFILE" "$APP/embedded.mobileprovision"
codesign --force --sign "$HW_DEMO_IDENTITY" "$APP"/Frameworks/*
codesign --force --sign "$HW_DEMO_IDENTITY" --entitlements "$entitlements" "$APP"

xcrun devicectl device install app --device "$HW_DEMO_DEVICE" "$APP"
echo "Installed $BUNDLE_ID on $HW_DEMO_DEVICE"
