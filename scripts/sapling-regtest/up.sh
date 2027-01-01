#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# The chain keeps no volume, so every start begins at genesis.
compose down --volumes --remove-orphans >/dev/null 2>&1 || true
mkdir -p "$STATE_DIR"
cat >"$STATE_DIR/zebrad.toml" <<TOML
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
  cat >>"$STATE_DIR/zebrad.toml" <<TOML

[consensus.shielded_pool_freeze_heights]
sapling = $SAPLING_REGTEST_FREEZE_HEIGHT
TOML
fi

compose up -d
for _ in $(seq 1 60); do
  if node_rpc getblockcount >/dev/null 2>&1; then
    echo "NU8 at $SAPLING_REGTEST_NU8_HEIGHT, Sapling freeze at ${SAPLING_REGTEST_FREEZE_HEIGHT:-never}"
    echo "Zebra RPC: $SAPLING_REGTEST_RPC_URL"
    echo "lightwalletd: $SAPLING_REGTEST_LIGHTWALLETD_URL"
    exit 0
  fi
  sleep 1
done
compose logs --tail=40 zebra >&2
exit 1
