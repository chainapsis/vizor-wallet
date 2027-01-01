#!/usr/bin/env bash
# Run from a Mac that has SSH access to the private voting host.
# Keep this terminal open for voting. Ctrl-C closes only this gateway and tunnel.
set -euo pipefail
cd "$(dirname "$0")/../.."
host=${1:?usage: run-voting-macos.sh SSH_HOST}
[[ "$host" != -* ]] || exit 2
if command -v ssh-reachable >/dev/null; then ssh-reachable "$host"; fi
export NU9_BUNDLE_ID=dev.vizor.nu9.voting
export VIZOR_NU9_VOTING=1
dir=$(mktemp -d)
gateway=http://127.0.0.1:15480
cleanup() {
  if [[ -n ${proxy:-} ]]; then kill "$proxy" || true; fi
  if [[ -n ${tunnel:-} ]]; then kill "$tunnel" || true; fi
  rm -rf "$dir"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 \
  -o ExitOnForwardFailure=yes -NT \
  -L 127.0.0.1:15481:127.0.0.1:15481 \
  -L 127.0.0.1:15487:127.0.0.1:15487 \
  -L 127.0.0.1:15489:127.0.0.1:15489 "$host" &
tunnel=$!
fetch() {
  curl --noproxy '*' --fail --silent --show-error --max-time 30 \
    --retry 5 --retry-delay 1 --retry-connrefused "$1" -o "$dir/$2"
}
fetch http://127.0.0.1:15487/commit commit.json
kill -0 "$tunnel"
fetch http://127.0.0.1:15481/shielded-vote/v1/rounds/active active.json
fetch http://127.0.0.1:15489/root root.json
source_url=$(cd rust && cargo run --locked --example nu9_voting_config -- "$dir")
python3 scripts/e2e/voting-regtest-gateway.py --port 15480 --config-dir "$dir" \
  --vote-target http://127.0.0.1:15481 --rpc-target http://127.0.0.1:15487 \
  --pir-target http://127.0.0.1:15489 &
proxy=$!
fetch "$gateway/v1/voting/discovery/stage" discovery.json
kill -0 "$proxy" "$tunnel"
scripts/nu9-devnet/run-macos.sh \
  --dart-define=VIZOR_NU9_VOTING=1 \
  --dart-define=ZCASH_STAGE_VOTING_ALLOW_RELEASE_HARNESS=true \
  --dart-define=ZCASH_STAGE_VOTING_STATIC_CONFIG_URL="$source_url" \
  --dart-define=ZCASH_STAGE_VOTING_GATEWAY_URL="$gateway" \
  --dart-define=VIZOR_VOTING_DISCOVERY_STAGE_URL="$gateway/v1/voting/discovery/stage"
echo "Keep this terminal open while voting. Press Ctrl-C to disconnect."
wait "$tunnel"
