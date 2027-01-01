#!/usr/bin/env bash
# Builds Vizor for the shared NU9 test network, a private fork of Testnet, as an unsigned macOS
# debug app, and opens it with storage of its own.
# NU9_TEST_WALLETS, the network's wallets.json, adds its funded wallets to the import screen.
# NU9_QR_BRIDGE, a folder, carries QR codes to and from the Keystone simulator.
# Arguments go to the Flutter build.
set -euo pipefail

cd "$(dirname "$0")/../.."
BUNDLE_ID="${NU9_BUNDLE_ID:-dev.adamtucker.vizor.nu9}"
SYMROOT="$PWD/build/nu9_devnet"
APP="$SYMROOT/Debug/Vizor.app"

free_gib=$(df -g /System/Volumes/Data | awk 'NR == 2 { print $4 }')
if [ "$free_gib" -lt 30 ]; then
  echo "Only ${free_gib} GiB free on /System/Volumes/Data; the build needs about 30." >&2
  exit 1
fi

if [ -n "${NU9_TEST_WALLETS:-}" ]; then
  support="$HOME/Library/Application Support/$BUNDLE_ID"
  mkdir -p "$support"
  # Vizor derives Testnet keys, so it can only open the wallets made for it.
  python3 - "$NU9_TEST_WALLETS" > "$support/nu9_test_wallets.json" <<'PY'
import json, sys
wallets = json.load(open(sys.argv[1]))
ours = [w for w in wallets if w["app"] == "vizor" and w["id"] != "reserve"]
json.dump({"birthday": 4793853, "wallets": ours}, sys.stdout)
PY
fi

if [ -n "${NU9_QR_BRIDGE:-}" ]; then
  mkdir -p "$NU9_QR_BRIDGE"
  set -- --dart-define=VIZOR_E2E_QR_BRIDGE_DIR="$NU9_QR_BRIDGE" "$@"
fi

fvm flutter build macos --debug --config-only -t lib/main.dart \
  --dart-define=ZCASH_DEFAULT_NETWORK=test \
  --dart-define=ZCASH_TESTNET_NU9_ACTIVATION_HEIGHT=4795153 "$@"

xcodebuild \
  -workspace macos/Runner.xcworkspace \
  -scheme Runner \
  -configuration Debug \
  -destination 'platform=macOS' \
  SYMROOT="$SYMROOT" \
  VIZOR_NU9_VOTING="${VIZOR_NU9_VOTING:-0}" \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  build

# A Mac with no camera of its own, like a Mac Studio, can scan a device's
# replies with an iPhone as its Continuity Camera. macOS shows that camera only
# to apps that ask for it.
plutil -replace NSCameraUseContinuityCameraDeviceType -bool YES "$APP/Contents/Info.plist"

if lsof -t "$APP/Contents/MacOS/Vizor" >/dev/null; then
  echo "Quit this test build before opening a new voting session." >&2
  exit 1
fi
# Keystone uses the switched viewing key fixture even without Speculos.
launch=(open -F -n)
if [[ -n ${VIZOR_NU9_SIMULATOR_DIR:-} ]]; then
  launch+=(--env "VIZOR_NU9_SIMULATOR_DIR=$VIZOR_NU9_SIMULATOR_DIR")
fi
if [[ -n ${VIZOR_LEDGER_SPECULOS_UFVK_API_URL:-} && -n ${VIZOR_LEDGER_SPECULOS_SIGNING_API_URL:-} ]]; then
  launch+=(--env "VIZOR_LEDGER_SPECULOS_UFVK_API_URL=$VIZOR_LEDGER_SPECULOS_UFVK_API_URL"
           --env "VIZOR_LEDGER_SPECULOS_SIGNING_API_URL=$VIZOR_LEDGER_SPECULOS_SIGNING_API_URL")
fi
launch+=("$APP")
if [[ -n ${SSH_CONNECTION:-} ]]; then
  # Terminal runs the same command inside the desktop session.
  launcher="$SYMROOT/open.command"
  {
    printf '#!/bin/bash\n'
    printf '%q ' "${launch[@]}"
    printf '\n'
  } > "$launcher"
  chmod 700 "$launcher"
  open -a Terminal "$launcher"
else
  "${launch[@]}"
fi
echo "Opened $APP ($BUNDLE_ID)"
