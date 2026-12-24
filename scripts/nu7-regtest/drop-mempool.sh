#!/usr/bin/env bash
set -euo pipefail

# Restarts Zebra, which keeps no mempool across restarts, so transactions
# broadcast so far are never mined.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# Zebra writes new blocks to disk seconds after it accepts them, and a restart
# before that drops them from the chain.
tip="$(zebra_rpc getbestblockhash | tr -d '"')"
for _ in $(seq 1 30); do
  saved="$(compose exec -T zebra find /var/cache/zebrad-cache/non_finalized_state -name "$tip" 2>/dev/null || true)"
  [[ -n "$saved" ]] && break
  sleep 1
done
if [[ -z "$saved" ]]; then
  echo "Zebra did not save block $tip" >&2
  exit 1
fi

compose restart zebra >/dev/null
wait_for_zebra
# lightwalletd shares Zebra's network namespace, so it is recreated after it.
compose up -d --force-recreate --no-deps lightwalletd >/dev/null
wait_for_lightwalletd
wait_for_lightwalletd_tip
size="$(zebra_rpc getrawmempool | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')"
if [[ "$size" != "0" ]]; then
  echo "Zebra mempool still holds $size transactions after restart" >&2
  exit 1
fi
