#!/usr/bin/env bash
# Connects a Keystone that holds a wallet of the shared NU9 test network, to a Vizor that
# run-macos.sh started with NU9_QR_BRIDGE set to the same folder. Run it while Vizor waits for
# the Keystone's QR code. The Keystone simulator with the same words does the rest.
# Usage: NU9_TEST_WALLETS=<wallets.json> NU9_QR_BRIDGE=<folder> connect-keystone.sh <wallet> <copy number>
set -euo pipefail

cd "$(dirname "$0")/../../rust"
KEYSTONE_WORDS=$(python3 - "$NU9_TEST_WALLETS" "$1" "$2" <<'PY'
import json, sys
path, wallet, copy = sys.argv[1:]
# Vizor's own Testnet wallets use another coin type than a Keystone's.
kind = next(w for w in json.load(open(path)) if w["id"] == wallet and w["app"] == "key-switch")
print(kind["words"][int(copy) - 1])
PY
)
export KEYSTONE_WORDS
codes=$(cargo run --quiet --example nu9_keystone_connect)
printf '%s\n' "$codes" > "$NU9_QR_BRIDGE/sim_out.txt"
