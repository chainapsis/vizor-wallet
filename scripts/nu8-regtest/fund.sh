#!/usr/bin/env bash
# Pays ZATOSHI from a mature coinbase output to a transparent or PQ address,
# then mines CONFIRMATIONS blocks (default 1; 0 leaves it in the mempool).
# Prints the funding txid.
#
#   scripts/nu8-regtest/fund.sh tmXXXX 100000000 1
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
address="${1:-}"
zatoshi="${2:-}"
confirmations="${3:-1}"
if [[ -z "$address" ]] || ! [[ "$zatoshi" =~ ^[1-9][0-9]*$ && "$confirmations" =~ ^[0-9]+$ ]]; then
  echo "usage: fund.sh ADDRESS ZATOSHI [CONFIRMATIONS]" >&2
  exit 1
fi
nu8_require_binary PQNET_SMOKE
# pqnet-smoke picks a mature OP_TRUE coin. Serialize funding within a lane so
# two calls never pick the same coin.
mkdir -p "$NU8_REGTEST_DIR"
exec 9>"$NU8_REGTEST_DIR/fund.lock"
flock 9
output="$("$PQNET_SMOKE" --rpc "http://127.0.0.1:$NU8_REGTEST_RPC_PORT" --to "$address" \
  --value "$zatoshi" 2>&1)" || {
  echo "$output" >&2
  exit 1
}
# pqnet-smoke prints one JSON object with sorted keys, so the spent coin
# ("funded_outpoint") comes before the new transaction's "txid".
txid="$(grep -oE '"txid": ?"[0-9a-f]{64}"' <<<"$output" | grep -oE '[0-9a-f]{64}' | tail -1)"
if [[ -z "$txid" ]]; then
  echo "pqnet-smoke printed no txid:" >&2
  echo "$output" >&2
  exit 1
fi
nu8_mine "$confirmations"
echo "$txid"
