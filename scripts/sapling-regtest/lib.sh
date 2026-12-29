#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STATE_DIR="$ROOT_DIR/.sapling-regtest"
# Sapling takes new funds only before NU8, so fund wallets below this height.
export SAPLING_REGTEST_NU8_HEIGHT="${SAPLING_REGTEST_NU8_HEIGHT:-40}"
# Empty leaves Sapling open, as on a node that has not adopted the freeze.
export SAPLING_REGTEST_FREEZE_HEIGHT="${SAPLING_REGTEST_FREEZE_HEIGHT-60}"
export SAPLING_REGTEST_RPC_PORT="${SAPLING_REGTEST_RPC_PORT:-48332}"
export SAPLING_REGTEST_LIGHTWALLETD_PORT="${SAPLING_REGTEST_LIGHTWALLETD_PORT:-49167}"
export SAPLING_REGTEST_RPC_URL="http://127.0.0.1:$SAPLING_REGTEST_RPC_PORT"
export SAPLING_REGTEST_LIGHTWALLETD_URL="http://127.0.0.1:$SAPLING_REGTEST_LIGHTWALLETD_PORT"

write_sapling_config() {
  cat >"$1" <<TOML
[network]
network = "Regtest"
listen_addr = "127.0.0.1:0"

[network.testnet_parameters.activation_heights]
BeforeOverwinter = 1
Overwinter = 1
Sapling = 1
Blossom = 1
Heartwood = 1
Canopy = 1
NU5 = 1
NU6 = 1
"NU6.1" = 1
"NU6.2" = 1
"NU6.3" = 2
NU7 = 3
NU8 = $SAPLING_REGTEST_NU8_HEIGHT

[mining]
miner_address = "t27eWDgjFYJGVXmzrXeVjnb5J3uXDM9xH9v"

[rpc]
listen_addr = "0.0.0.0:18232"
enable_cookie_auth = false

[state]
cache_dir = "/var/cache/zebrad-cache"
TOML
  if [[ -n "$SAPLING_REGTEST_FREEZE_HEIGHT" ]]; then
    cat >>"$1" <<TOML

[consensus.shielded_pool_freeze_heights]
sapling = $SAPLING_REGTEST_FREEZE_HEIGHT
TOML
  fi
}

compose() {
  docker compose -f "$ROOT_DIR/docker/regtest/compose.sapling.yml" "$@"
}

# Usage: node_rpc METHOD [JSON_PARAMS_ARRAY]
node_rpc() {
  curl -fsS --max-time 60 -H 'content-type: application/json' \
    --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":${2:-[]}}" \
    "$SAPLING_REGTEST_RPC_URL"
}
