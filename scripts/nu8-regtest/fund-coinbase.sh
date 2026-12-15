#!/usr/bin/env bash
# Mines BLOCKS blocks (default 1) whose coinbase pays ADDRESS, then mines
# MATURITY more blocks to the OP_TRUE address (default 100, so the coinbase is
# spendable). Works on either side of NU8, unlike fund.sh.
#
# Zakura has no generatetoaddress, so this restarts zakurad with ADDRESS as its
# miner address and restarts it again with the OP_TRUE address. A unified
# address receives Ironwood coinbase after NU6.3 (Orchard before it); a
# transparent address receives transparent coinbase, which must be shielded
# before it can be spent.
#
#   scripts/nu8-regtest/fund-coinbase.sh uregtest1... 2
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
address="${1:-}"
blocks="${2:-1}"
maturity="${3:-$NU8_REGTEST_COINBASE_MATURITY}"
if [[ -z "$address" ]] || ! [[ "$blocks" =~ ^[1-9][0-9]*$ && "$maturity" =~ ^[0-9]+$ ]]; then
  echo "usage: fund-coinbase.sh ADDRESS [BLOCKS] [MATURITY]" >&2
  exit 1
fi
mkdir -p "$NU8_REGTEST_DIR"
exec 9>"$NU8_REGTEST_DIR/fund.lock"
flock 9
restore() {
  nu8_stop zakurad
  nu8_start_zakurad
}
trap restore EXIT
nu8_stop zakurad
nu8_start_zakurad "$address"
nu8_rpc generate "[$blocks]" >/dev/null
first=$(($(nu8_node_height) - blocks + 1))
restore
trap - EXIT
nu8_mine "$maturity"
echo "coinbase of blocks $first..$((first + blocks - 1)) pays $address; tip $(nu8_node_height)"
