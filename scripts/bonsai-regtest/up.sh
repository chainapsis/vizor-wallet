#!/usr/bin/env bash
# Starts the local Bonsai Regtest stack, or reuses it if it is already running, and
# mines until coinbase outputs mature. Needs BONSAI_ZAKURAD and BONSAI_ZTREAMERD.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

bonsai_require curl grpcurl python3
mkdir -p "$BONSAI_REGTEST_DIR"

if ! bonsai_pid_alive zakurad; then
  bonsai_require_binary BONSAI_ZAKURAD
  sed -e "s#@STATE_DIR@#$BONSAI_REGTEST_DIR/zakura-state#" \
    -e "s#@RPC_PORT@#$BONSAI_LOCAL_RPC_PORT#" \
    -e "s#@P2P_PORT@#$BONSAI_LOCAL_P2P_PORT#" \
    -e "s#@ZAKURA_PORT@#$BONSAI_LOCAL_ZAKURA_PORT#" \
    "$BONSAI_ROOT_DIR/scripts/bonsai-regtest/zakurad.toml.in" >"$BONSAI_REGTEST_DIR/zakurad.toml"
  "$BONSAI_ZAKURAD" -c "$BONSAI_REGTEST_DIR/zakurad.toml" start \
    >>"$BONSAI_REGTEST_DIR/zakurad.log" 2>&1 &
  echo "$!" >"$BONSAI_REGTEST_DIR/zakurad.pid"
fi
for ((attempt = 0; attempt < 120; attempt++)); do
  bonsai_rpc getblockcount >/dev/null 2>&1 && break
  bonsai_pid_alive zakurad || { tail -20 "$BONSAI_REGTEST_DIR/zakurad.log" >&2; exit 1; }
  sleep 0.5
done
height="$(bonsai_rpc getblockcount)"
# A fresh chain needs mature coinbase outputs to fund from.
if [[ "$height" -lt 110 ]]; then
  bonsai_rpc generate "[$((110 - height))]" >/dev/null
fi

if ! bonsai_pid_alive ztreamerd; then
  bonsai_require_binary BONSAI_ZTREAMERD
  "$BONSAI_ZTREAMERD" --remote-rpc "http://127.0.0.1:$BONSAI_LOCAL_RPC_PORT" \
    --index-dir "$BONSAI_REGTEST_DIR/ztreamer-index" --index-map-size 4294967296 \
    --grpc-listen "127.0.0.1:$BONSAI_LOCAL_LIGHTWALLETD_PORT" \
    --metrics-listen "127.0.0.1:$BONSAI_LOCAL_METRICS_PORT" --max-tip-age 0 \
    >>"$BONSAI_REGTEST_DIR/ztreamerd.log" 2>&1 &
  echo "$!" >"$BONSAI_REGTEST_DIR/ztreamerd.pid"
fi
tip="$(bonsai_rpc getblockcount)"
for ((attempt = 0; attempt < 240; attempt++)); do
  lwd="$(grpcurl -plaintext -max-time 5 "127.0.0.1:$BONSAI_LOCAL_LIGHTWALLETD_PORT" \
    cash.z.wallet.sdk.rpc.CompactTxStreamer/GetLightdInfo 2>/dev/null |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["blockHeight"])' 2>/dev/null || echo 0)"
  [[ "$lwd" -ge "$tip" ]] && break
  bonsai_pid_alive ztreamerd || { tail -20 "$BONSAI_REGTEST_DIR/ztreamerd.log" >&2; exit 1; }
  sleep 0.5
done
if [[ "$lwd" -lt "$tip" ]]; then
  echo "ztreamerd stayed at $lwd, below the node's $tip" >&2
  exit 1
fi
echo "Bonsai Regtest is ready at height $tip"
echo "node RPC: http://127.0.0.1:$BONSAI_LOCAL_RPC_PORT"
echo "lightwalletd: http://127.0.0.1:$BONSAI_LOCAL_LIGHTWALLETD_PORT"
