#!/usr/bin/env bash
# Starts one lane of the NU8 boundary chain, or reuses it if it already runs,
# and mines until coinbase outputs mature.
#
#   NU8_REGTEST_NU8_HEIGHT=300 scripts/nu8-regtest/up.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

nu8_require curl grpcurl python3
nu8_validate_heights
nu8_pin_heights
nu8_pin_ports

if ! nu8_pid_alive zakurad; then
  nu8_start_zakurad
fi
height="$(nu8_node_height)"
target=$((NU8_REGTEST_COINBASE_MATURITY + 10))
if ((height < target)); then
  if ((target >= NU8_REGTEST_NU8_HEIGHT - 30)); then
    echo "NU8 at $NU8_REGTEST_NU8_HEIGHT leaves no room before activation; use 150 or more" >&2
    exit 1
  fi
  nu8_rpc generate "[$((target - height))]" >/dev/null
fi

if ! nu8_pid_alive ztreamerd; then
  nu8_require_binary ZTREAMERD
  "$ZTREAMERD" --remote-rpc "http://127.0.0.1:$NU8_REGTEST_RPC_PORT" \
    --index-dir "$NU8_REGTEST_DIR/ztreamer-index" --index-map-size 4294967296 \
    --grpc-listen "127.0.0.1:$NU8_REGTEST_LIGHTWALLETD_PORT" \
    --metrics-listen "127.0.0.1:$NU8_REGTEST_METRICS_PORT" --max-tip-age 0 \
    ${NU8_REGTEST_PQ_COMPACT:+--pq-compact-support} \
    >>"$NU8_REGTEST_DIR/ztreamerd.log" 2>&1 &
  echo "$!" >"$NU8_REGTEST_DIR/ztreamerd.pid"
fi
nu8_wait_for_lightwalletd_tip
echo "NU8 boundary chain lane $NU8_REGTEST_LANE ready at height $(nu8_node_height)"
echo "heights: NU6.3=$NU8_REGTEST_NU63_HEIGHT NU7=$NU8_REGTEST_NU7_HEIGHT NU8=$NU8_REGTEST_NU8_HEIGHT"
echo "node RPC: http://127.0.0.1:$NU8_REGTEST_RPC_PORT"
echo "lightwalletd: http://127.0.0.1:$NU8_REGTEST_LIGHTWALLETD_PORT"
