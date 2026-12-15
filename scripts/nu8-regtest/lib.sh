#!/usr/bin/env bash
# Shared settings for the NU8 boundary chain: zakurad plus ztreamerd as native
# processes, with NU6 through NU6.3, NU7 and NU8 at heights the caller chooses.
# Source this file; do not run it.
set -euo pipefail

NU8_ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# A lane is one independent chain. Each lane owns a state directory and a port
# block, so several lanes run side by side on one machine.
NU8_REGTEST_LANE="${NU8_REGTEST_LANE:-0}"
if ! [[ "$NU8_REGTEST_LANE" =~ ^[0-9]$ ]]; then
  echo "NU8_REGTEST_LANE must be a digit from 0 to 9" >&2
  exit 1
fi
NU8_REGTEST_DIR="${NU8_REGTEST_DIR:-$NU8_ROOT_DIR/.nu8-regtest/lane-$NU8_REGTEST_LANE}"
# A lane keeps the ports it started with: up.sh pins them in $PORTS_FILE, so a
# change to the defaults never strands a running lane. An explicit
# NU8_REGTEST_*_PORT still wins.
PORTS_FILE="$NU8_REGTEST_DIR/ports"
if [[ -f "$PORTS_FILE" ]]; then
  while IFS='=' read -r key value; do
    if [[ "$key" =~ ^NU8_REGTEST_[A-Z0-9]+_PORT$ && "$value" =~ ^[0-9]+$ && -z "${!key:-}" ]]; then
      printf -v "$key" '%s' "$value"
    fi
  done <"$PORTS_FILE"
fi
# The defaults sit below Linux's ephemeral range (32768-60999). Inside it, an
# outgoing connection or the Android emulator's netsimd can hold a lane port.
port_base=$((NU8_REGTEST_LANE * 100))
NU8_REGTEST_RPC_PORT="${NU8_REGTEST_RPC_PORT:-$((21232 + port_base))}"
NU8_REGTEST_P2P_PORT="${NU8_REGTEST_P2P_PORT:-$((21233 + port_base))}"
NU8_REGTEST_ZAKURA_PORT="${NU8_REGTEST_ZAKURA_PORT:-$((21234 + port_base))}"
NU8_REGTEST_LIGHTWALLETD_PORT="${NU8_REGTEST_LIGHTWALLETD_PORT:-$((23067 + port_base))}"
NU8_REGTEST_METRICS_PORT="${NU8_REGTEST_METRICS_PORT:-$((23099 + port_base))}"
# Ports are not exported: a child that resets the lane must not inherit them as
# overrides. Programs outside these scripts read $PORTS_FILE.
export NU8_REGTEST_LANE NU8_REGTEST_DIR

# Binaries. The defaults match the builds that env-e2e's setup produces.
ZAKURAD="${ZAKURAD:-$HOME/src/valar/zakura.e2e/target/release/zakurad}"
PQNET_SMOKE="${PQNET_SMOKE:-$HOME/src/valar/zakura.e2e/target/release/pqnet-smoke}"
ZTREAMERD="${ZTREAMERD:-$HOME/src/valar/ztreamer/target/release/ztreamerd}"

# Coinbase pays the anyone-can-spend OP_TRUE P2SH address, so pqnet-smoke can
# fund any address from a mature coinbase output without a wallet.
NU8_REGTEST_MINER_ADDRESS="t2SRyAR26tXTnZHfpa3jPqeyYmxCbAZxUnh"
NU8_REGTEST_COINBASE_MATURITY=100

HEIGHTS_FILE="$NU8_REGTEST_DIR/activation-heights"

# A chain keeps the heights it was created with. Read them back unless the
# caller set any height explicitly.
if [[ -z "${NU8_REGTEST_NU63_HEIGHT:-}${NU8_REGTEST_NU7_HEIGHT:-}${NU8_REGTEST_NU8_HEIGHT:-}" &&
  -f "$HEIGHTS_FILE" ]]; then
  read -r NU8_REGTEST_NU63_HEIGHT NU8_REGTEST_NU7_HEIGHT NU8_REGTEST_NU8_HEIGHT <"$HEIGHTS_FILE"
fi
NU8_REGTEST_NU63_HEIGHT="${NU8_REGTEST_NU63_HEIGHT:-2}"
NU8_REGTEST_NU7_HEIGHT="${NU8_REGTEST_NU7_HEIGHT:-2}"
NU8_REGTEST_NU8_HEIGHT="${NU8_REGTEST_NU8_HEIGHT:-300}"
export NU8_REGTEST_NU63_HEIGHT NU8_REGTEST_NU7_HEIGHT NU8_REGTEST_NU8_HEIGHT

nu8_require() {
  local cmd
  for cmd in "$@"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "missing required command: $cmd" >&2
      exit 1
    fi
  done
}

nu8_require_binary() {
  local name="$1" value="${!1:-}"
  if [[ -z "$value" || ! -x "$value" ]]; then
    echo "set $name to an executable (now: ${value:-unset})" >&2
    exit 1
  fi
}

# The wallet requires NU6.3 >= 2, NU7 >= NU6.3 and NU8 >= NU7
# (rust/src/wallet/network.rs). The node needs NU6.1 after height 1 for the
# lockbox disbursement, and NU6 through NU6.2 activate with NU6.3.
nu8_validate_heights() {
  local h
  for h in "$NU8_REGTEST_NU63_HEIGHT" "$NU8_REGTEST_NU7_HEIGHT" "$NU8_REGTEST_NU8_HEIGHT"; do
    if ! [[ "$h" =~ ^[0-9]+$ ]]; then
      echo "activation heights must be integers" >&2
      exit 1
    fi
  done
  if ((NU8_REGTEST_NU63_HEIGHT < 2 || NU8_REGTEST_NU7_HEIGHT < NU8_REGTEST_NU63_HEIGHT ||
    NU8_REGTEST_NU8_HEIGHT < NU8_REGTEST_NU7_HEIGHT)); then
    echo "need 2 <= NU6.3 <= NU7 <= NU8 (now $NU8_REGTEST_NU63_HEIGHT, $NU8_REGTEST_NU7_HEIGHT, $NU8_REGTEST_NU8_HEIGHT)" >&2
    exit 1
  fi
}

nu8_pin_ports() {
  mkdir -p "$NU8_REGTEST_DIR"
  [[ -f "$PORTS_FILE" ]] && return 0
  local name
  for name in RPC P2P ZAKURA LIGHTWALLETD METRICS; do
    name="NU8_REGTEST_${name}_PORT"
    printf '%s=%s\n' "$name" "${!name}"
  done >"$PORTS_FILE"
}

nu8_pin_heights() {
  mkdir -p "$NU8_REGTEST_DIR"
  local want="$NU8_REGTEST_NU63_HEIGHT $NU8_REGTEST_NU7_HEIGHT $NU8_REGTEST_NU8_HEIGHT"
  if [[ -f "$HEIGHTS_FILE" ]]; then
    local pinned
    pinned="$(<"$HEIGHTS_FILE")"
    if [[ "$pinned" != "$want" ]]; then
      echo "lane $NU8_REGTEST_LANE pins NU6.3/NU7/NU8 at $pinned; run down.sh --reset before changing them" >&2
      exit 1
    fi
  else
    printf '%s\n' "$want" >"$HEIGHTS_FILE"
  fi
}

nu8_rpc() {
  curl -sf -m 600 -H 'content-type: text/plain' \
    --data-binary "{\"jsonrpc\":\"1.0\",\"id\":1,\"method\":\"$1\",\"params\":${2:-[]}}" \
    "http://127.0.0.1:$NU8_REGTEST_RPC_PORT" |
    python3 -c '
import json, sys
r = json.load(sys.stdin)
if r.get("error"):
    sys.exit("RPC %s failed: %s" % (sys.argv[1], json.dumps(r["error"])))
print(json.dumps(r["result"]))' "$1"
}

nu8_lightd_info() {
  grpcurl -plaintext -max-time 5 "127.0.0.1:$NU8_REGTEST_LIGHTWALLETD_PORT" \
    cash.z.wallet.sdk.rpc.CompactTxStreamer/GetLightdInfo
}

nu8_lightwalletd_height() {
  nu8_lightd_info 2>/dev/null |
    python3 -c 'import json,sys; print(json.load(sys.stdin).get("blockHeight", 0))' 2>/dev/null ||
    echo 0
}

nu8_node_height() {
  nu8_rpc getblockcount
}

nu8_pid_alive() {
  local file="$NU8_REGTEST_DIR/$1.pid"
  [[ -s "$file" ]] && kill -0 "$(<"$file")" 2>/dev/null
}

nu8_wait_for_lightwalletd_tip() {
  local tip lwd attempt
  tip="$(nu8_node_height)"
  for ((attempt = 0; attempt < 600; attempt++)); do
    lwd="$(nu8_lightwalletd_height)"
    [[ "$lwd" -ge "$tip" ]] && return 0
    if ! nu8_pid_alive ztreamerd; then
      tail -20 "$NU8_REGTEST_DIR/ztreamerd.log" >&2
      return 1
    fi
    sleep 0.2
  done
  echo "ztreamerd stayed at $lwd, below the node's $tip" >&2
  return 1
}

# Writes the node config with MINER_ADDRESS (default: the OP_TRUE address) and
# starts zakurad, then waits for its RPC.
nu8_start_zakurad() {
  local miner="${1:-$NU8_REGTEST_MINER_ADDRESS}" attempt
  nu8_require_binary ZAKURAD
  mkdir -p "$NU8_REGTEST_DIR"
  sed -e "s#@STATE_DIR@#$NU8_REGTEST_DIR/zakura-state#" \
    -e "s#@RPC_PORT@#$NU8_REGTEST_RPC_PORT#" \
    -e "s#@P2P_PORT@#$NU8_REGTEST_P2P_PORT#" \
    -e "s#@ZAKURA_PORT@#$NU8_REGTEST_ZAKURA_PORT#" \
    -e "s#@NU63@#$NU8_REGTEST_NU63_HEIGHT#g" \
    -e "s#@NU7@#$NU8_REGTEST_NU7_HEIGHT#g" \
    -e "s#@NU8@#$NU8_REGTEST_NU8_HEIGHT#g" \
    -e "s#@MINER_ADDRESS@#$miner#" \
    "$NU8_ROOT_DIR/scripts/nu8-regtest/zakurad.toml.in" >"$NU8_REGTEST_DIR/zakurad.toml"
  # Close fd 9 so zakurad does not inherit the funding lock from fund*.sh.
  "$ZAKURAD" -c "$NU8_REGTEST_DIR/zakurad.toml" start >>"$NU8_REGTEST_DIR/zakurad.log" 2>&1 9>&- &
  echo "$!" >"$NU8_REGTEST_DIR/zakurad.pid"
  # The RPC answers null while the node still bootstraps genesis; wait for a height.
  for ((attempt = 0; attempt < 240; attempt++)); do
    [[ "$(nu8_rpc getblockcount 2>/dev/null)" =~ ^[0-9]+$ ]] && return 0
    if ! nu8_pid_alive zakurad; then
      tail -30 "$NU8_REGTEST_DIR/zakurad.log" >&2
      return 1
    fi
    sleep 0.25
  done
  echo "zakurad RPC did not answer on port $NU8_REGTEST_RPC_PORT" >&2
  return 1
}

# Zakura keeps recent blocks in memory and writes them to a backup directory at
# most every 5 seconds. Stopping it before the backup holds the tip loses the
# newest blocks, so wait for the tip's backup file first.
nu8_wait_for_backup() {
  local tip attempt dir="$NU8_REGTEST_DIR/zakura-state/non_finalized_state/regtest"
  tip="$(nu8_rpc getbestblockhash 2>/dev/null | tr -d '"')" || return 0
  [[ -n "$tip" ]] || return 0
  for ((attempt = 0; attempt < 100; attempt++)); do
    [[ -e "$dir/$tip" ]] && return 0
    sleep 0.2
  done
  echo "warning: zakurad did not back up tip $tip within 20 s" >&2
}

nu8_stop() {
  local name="$1" pid attempt
  if nu8_pid_alive "$name"; then
    [[ "$name" == zakurad ]] && nu8_wait_for_backup
    pid="$(<"$NU8_REGTEST_DIR/$name.pid")"
    kill "$pid"
    for ((attempt = 0; attempt < 100; attempt++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
    kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$NU8_REGTEST_DIR/$name.pid"
}

# Mines one block per request and waits for ztreamerd after the last one.
nu8_mine() {
  local blocks="$1"
  ((blocks > 0)) || return 0
  nu8_rpc generate "[$blocks]" >/dev/null
  nu8_wait_for_lightwalletd_tip
}
