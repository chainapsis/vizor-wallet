#!/usr/bin/env bash
# Shared settings for the local Bonsai Regtest stack: zakurad plus ztreamerd, as
# native processes. See scripts/e2e/README.md "Bonsai" for how to build both.
set -euo pipefail

BONSAI_ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BONSAI_REGTEST_DIR="${BONSAI_REGTEST_DIR:-$BONSAI_ROOT_DIR/.bonsai-regtest}"
BONSAI_LOCAL_RPC_PORT="${BONSAI_LOCAL_RPC_PORT:-38232}"
BONSAI_LOCAL_LIGHTWALLETD_PORT="${BONSAI_LOCAL_LIGHTWALLETD_PORT:-39067}"
BONSAI_LOCAL_P2P_PORT="${BONSAI_LOCAL_P2P_PORT:-38233}"
BONSAI_LOCAL_ZAKURA_PORT="${BONSAI_LOCAL_ZAKURA_PORT:-38234}"
BONSAI_LOCAL_METRICS_PORT="${BONSAI_LOCAL_METRICS_PORT:-39999}"
export BONSAI_LOCAL_RPC_PORT BONSAI_LOCAL_LIGHTWALLETD_PORT

bonsai_require() {
  for cmd in "$@"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "missing required command: $cmd" >&2
      exit 1
    fi
  done
}

bonsai_require_binary() {
  local name="$1" value="${!1:-}"
  if [[ -z "$value" || ! -x "$value" ]]; then
    echo "set $name to an executable; see scripts/e2e/README.md \"Bonsai\"" >&2
    exit 1
  fi
}

bonsai_rpc() {
  curl -sf -m 600 -H 'content-type: text/plain' \
    --data-binary "{\"jsonrpc\":\"1.0\",\"id\":1,\"method\":\"$1\",\"params\":${2:-[]}}" \
    "http://127.0.0.1:$BONSAI_LOCAL_RPC_PORT" |
    python3 -c 'import json,sys; r=json.load(sys.stdin); print(json.dumps(r["result"]))'
}

bonsai_pid_alive() {
  local file="$BONSAI_REGTEST_DIR/$1.pid"
  [[ -s "$file" ]] && kill -0 "$(<"$file")" 2>/dev/null
}
