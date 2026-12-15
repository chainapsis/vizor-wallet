#!/usr/bin/env bash
# Calls one node RPC method and prints the JSON result.
#   scripts/nu8-regtest/rpc.sh getblockchaininfo
#   scripts/nu8-regtest/rpc.sh getrawtransaction '["<txid>", 1]'
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
nu8_rpc "${1:?usage: rpc.sh METHOD [JSON_PARAMS]}" "${2:-[]}"
