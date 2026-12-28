#!/usr/bin/env bash
# Builds Vizor for the shared NU9 test network, a private fork of Testnet, and opens it with
# storage of its own.
# NU9_TEST_WALLETS, the network's wallets.json, adds its funded wallets to the import screen.
# NU9_QR_BRIDGE, a folder, carries QR codes to and from the stand-in Keystone of keystone.sh.
# Arguments go to the Flutter build.
set -euo pipefail

cd "$(dirname "$0")/../.."
BUNDLE_ID="${NU9_BUNDLE_ID:-dev.adamtucker.vizor.nu9}"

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

exec scripts/run-unsigned-macos.sh lib/main.dart "$BUNDLE_ID" nu9_devnet \
  --dart-define=ZCASH_DEFAULT_NETWORK=test \
  --dart-define=ZCASH_TESTNET_NU9_ACTIVATION_HEIGHT=4795153 "$@"
