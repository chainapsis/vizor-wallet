#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# The chain keeps no volume, so every start begins at genesis.
compose down --volumes --remove-orphans >/dev/null 2>&1 || true
mkdir -p "$STATE_DIR"
write_sapling_config "$STATE_DIR/zebrad.toml"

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
