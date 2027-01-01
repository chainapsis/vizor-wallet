#!/usr/bin/env bash
# Run from a Mac that has SSH access to the private voting host.
# Keep this terminal open for voting. Ctrl-C closes only this gateway and tunnel.
set -euo pipefail
cd "$(dirname "$0")/../.."
host=${1:?usage: run-voting-macos.sh SSH_HOST}
[[ "$host" != -* ]] || exit 2
ssh-reachable --timeout 30 "$host"
export NU9_BUNDLE_ID=dev.vizor.nu9.receivers
export VIZOR_NU9_VOTING=1
dir=$(mktemp -d)
gateway=http://127.0.0.1:17480
cleanup() {
  if [[ -n ${proxy:-} ]]; then kill "$proxy" || true; fi
  if [[ -n ${tunnel:-} ]]; then kill "$tunnel" || true; fi
  rm -rf "$dir"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 \
  -o ExitOnForwardFailure=yes -NT \
  -L 127.0.0.1:17481:127.0.0.1:16481 \
  -L 127.0.0.1:17487:127.0.0.1:16487 \
  -L 127.0.0.1:17489:127.0.0.1:16489 "$host" &
tunnel=$!
# Authentication may take longer than the loopback HTTP retry window.
# Wait for this SSH process to own the listener before querying the node.
for ((attempt=0; attempt<45; attempt++)); do
  if ! kill -0 "$tunnel" 2>/dev/null; then
    wait "$tunnel"
    exit 1
  fi
  if lsof -nP -a -p "$tunnel" -iTCP:17487 -sTCP:LISTEN >/dev/null; then
    break
  fi
  sleep 1
done
if ((attempt == 45)); then
  echo "The private voting tunnel did not open within 45 seconds." >&2
  exit 1
fi
fetch() {
  curl --noproxy '*' --fail --silent --show-error --max-time 30 \
    --retry 5 --retry-delay 1 --retry-connrefused "$1" -o "$dir/$2"
}
fetch http://127.0.0.1:17487/commit commit.json
kill -0 "$tunnel"
fetch http://127.0.0.1:17481/shielded-vote/v1/rounds/active active.json
fetch http://127.0.0.1:17489/root root.json
source_url=$(cd rust && cargo run --locked --example nu9_voting_config -- "$dir")
python3 scripts/e2e/voting-regtest-gateway.py --port 17480 --config-dir "$dir" \
  --vote-target http://127.0.0.1:17481 --rpc-target http://127.0.0.1:17487 \
  --pir-target http://127.0.0.1:17489 &
proxy=$!
fetch "$gateway/v1/voting/discovery/stage" discovery.json
kill -0 "$proxy" "$tunnel"
if [[ ${VIZOR_NU9_CHECK_ONLY:-0} == 1 ]]; then
  export VIZOR_WALLET_FFI="$PWD/build/nu9_devnet/Debug/Vizor.app/Contents/Frameworks/rust_lib_zcash_wallet.framework/Versions/A/rust_lib_zcash_wallet"
  test -f "$VIZOR_WALLET_FFI"
  fvm flutter test --no-pub -r expanded \
    --dart-define=ZCASH_DEFAULT_NETWORK=test \
    --dart-define=ZCASH_TESTNET_NU9_ACTIVATION_HEIGHT=4795153 \
    --dart-define=VIZOR_NU9_VOTING=1 \
    --dart-define=ZCASH_STAGE_VOTING_ALLOW_RELEASE_HARNESS=true \
    --dart-define=ZCASH_STAGE_VOTING_STATIC_CONFIG_URL="$source_url" \
    --dart-define=ZCASH_STAGE_VOTING_GATEWAY_URL="$gateway" \
    --dart-define=VIZOR_VOTING_DISCOVERY_STAGE_URL="$gateway/v1/voting/discovery/stage" \
    test/services/voting/nu9_gateway_test.dart
  echo "Connected to the private vote chain and verified discovery."
  exit 0
fi
scripts/nu9-devnet/run-macos.sh \
  --dart-define=VIZOR_NU9_VOTING=1 \
  --dart-define=ZCASH_STAGE_VOTING_ALLOW_RELEASE_HARNESS=true \
  --dart-define=ZCASH_STAGE_VOTING_STATIC_CONFIG_URL="$source_url" \
  --dart-define=ZCASH_STAGE_VOTING_GATEWAY_URL="$gateway" \
  --dart-define=VIZOR_VOTING_DISCOVERY_STAGE_URL="$gateway/v1/voting/discovery/stage"
echo "Keep this terminal open while voting. Press Ctrl-C to disconnect."
wait "$tunnel"
