#!/usr/bin/env bash
# Runs a stand-in Keystone that holds a wallet of the shared NU9 test network, for a Vizor
# that run-macos.sh started with NU9_QR_BRIDGE set to the same folder.
# Usage: NU9_TEST_WALLETS=<wallets.json> NU9_QR_BRIDGE=<folder> keystone.sh <wallet> <copy number>
set -euo pipefail

cd "$(dirname "$0")/../../rust"
mkdir -p "$NU9_QR_BRIDGE"
read -r coin_type KEYSTONE_WORDS < <(python3 - "$NU9_TEST_WALLETS" "$1" "$2" <<'PY'
import json, sys
path, wallet, copy = sys.argv[1:]
kind = next(w for w in json.load(open(path)) if w["id"] == wallet)
# Vizor's own Testnet wallets use coin type 1, and a Keystone's use 133.
print(1 if kind["app"] == "vizor" else 133, kind["words"][int(copy) - 1])
PY
)
export KEYSTONE_WORDS
exec cargo run --quiet --example nu9_keystone -- "$NU9_QR_BRIDGE" "$coin_type"
