#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_BUNDLE_ID="com.keplr.vizor"
TEST_FILE="integration_test/mainnet_mobile_keychain_reinstall_test.dart"

source "$ROOT_DIR/scripts/e2e/lib-mobile.sh"

require_cmd fvm
require_cmd xcrun

cd "$ROOT_DIR"
UDID="$(pick_simulator)"

# Use a disposable simulator. Keychain state from any app can be lost.
echo "resetting simulator keychain and app state on ${UDID}"
xcrun simctl uninstall "$UDID" "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl keychain "$UDID" reset

run_mobile_mainnet_e2e "$TEST_FILE" "$UDID" \
  --no-uninstall --dart-define=ZCASH_E2E_SEED_KEYCHAIN_WALLET=true "$@"

echo "uninstalling ${APP_BUNDLE_ID} while preserving Keychain"
xcrun simctl uninstall "$UDID" "$APP_BUNDLE_ID"

run_mobile_mainnet_e2e "$TEST_FILE" "$UDID" "$@"
