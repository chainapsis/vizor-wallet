#!/usr/bin/env bash
# Moves a whole balance out of a closing pool through the app's own screens, on
# a real chain. Pass orchard or sapling. FLUTTER_DEVICE and
# VIZOR_FORM_FACTOR=mobile run it on a simulator.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pool="${1:-}"
FLUTTER_DEVICE="${FLUTTER_DEVICE:-macos}"
VIZOR_FORM_FACTOR="${VIZOR_FORM_FACTOR:-desktop}"
if [[ "$VIZOR_FORM_FACTOR" == mobile ]]; then
  TEST_FILE=integration_test/regtest_mobile_one_step_migration_test.dart
else
  TEST_FILE=integration_test/regtest_one_step_migration_test.dart
fi
cd "$ROOT_DIR"

if [[ "$pool" == orchard ]]; then
  export FLUTTER_DEVICE VIZOR_FORM_FACTOR E2E_TEST_FILE="$TEST_FILE"
  export E2E_ORCHARD_FUNDING_NOTE_COUNT="${E2E_NOTE_COUNT:-3}"
  exec scripts/e2e/flutter-macos-ironwood-migration-nu7.sh
fi
if [[ "$pool" != sapling ]]; then
  echo "usage: flutter-macos-one-step-migration.sh <orchard|sapling>" >&2
  exit 2
fi

MNEMONIC="winter shiver fetch refuse absurd mail pistol eight market lounge manual roast miracle ethics found child scare curve congress renew salute pig better used"
# The app has no setting for NU8 on regtest, so keep the chain below it.
export SAPLING_REGTEST_NU8_HEIGHT=100000 SAPLING_REGTEST_FREEZE_HEIGHT=""
source scripts/sapling-regtest/lib.sh
# The NU7 driver mines and reads any Zebra chain.
export NU7_REGTEST_RPC_PORT="$SAPLING_REGTEST_RPC_PORT"
export NU7_REGTEST_LIGHTWALLETD_PORT="$SAPLING_REGTEST_LIGHTWALLETD_PORT"
run_dir="$(mktemp -d "${TMPDIR:-/tmp}/vizor-one-step-XXXXXXXX")"
driver_pid=
cleanup() {
  if [[ -n "$driver_pid" ]]; then
    kill "$driver_pid" >/dev/null 2>&1 || true
    wait "$driver_pid" >/dev/null 2>&1 || true
  fi
  scripts/sapling-regtest/down.sh
  rm -rf -- "$run_dir"
}
trap cleanup EXIT

scripts/sapling-regtest/up.sh
address="$(cd rust && cargo run --quiet --example regtest_wallet_addresses -- "$MNEMONIC" |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["saplingAddress"])')"
node_rpc generate '[2]' >/dev/null
node_rpc generatetoaddress "[${E2E_NOTE_COUNT:-3}, \"$address\"]" >/dev/null
scripts/nu7-regtest/mine.sh 20 >/dev/null

port_file="$run_dir/driver.port"
python3 -u scripts/e2e/nu7-regtest-driver.py --repo-root "$ROOT_DIR" --port 0 \
  --port-file "$port_file" >"$run_dir/driver.log" 2>&1 &
driver_pid="$!"
for _ in $(seq 1 100); do
  [[ -s "$port_file" ]] && break
  sleep 0.1
done

form_factor_args=()
if [[ "$VIZOR_FORM_FACTOR" == mobile ]]; then
  form_factor_args=(--dart-define=VIZOR_FORM_FACTOR=mobile)
elif [[ "$FLUTTER_DEVICE" == macos ]]; then
  form_factor_args=(--dart-define=ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true)
fi
fvm flutter test "$TEST_FILE" -d "$FLUTTER_DEVICE" "${form_factor_args[@]}" \
  --dart-define=ZCASH_E2E_CROSSING=sapling_to_ironwood \
  --dart-define=ZCASH_DEFAULT_NETWORK=regtest \
  --dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT=2 \
  --dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT=3 \
  --dart-define=ZCASH_E2E_LIGHTWALLETD_URL="$SAPLING_REGTEST_LIGHTWALLETD_URL" \
  --dart-define=ZCASH_E2E_DRIVER_URL="http://127.0.0.1:$(<"$port_file")" \
  --dart-define=VIZOR_E2E_HIDDEN_WINDOW="${VIZOR_E2E_HIDDEN_WINDOW:-true}"
