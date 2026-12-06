#!/usr/bin/env bash
# Stops the local Bonsai Regtest stack. --reset also deletes its chain and index.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

for name in ztreamerd zakurad; do
  if bonsai_pid_alive "$name"; then
    pid="$(<"$BONSAI_REGTEST_DIR/$name.pid")"
    kill "$pid"
    for ((attempt = 0; attempt < 60; attempt++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.5
    done
  fi
  rm -f "$BONSAI_REGTEST_DIR/$name.pid"
done
if [[ "${1:-}" == "--reset" ]]; then
  rm -rf -- "$BONSAI_REGTEST_DIR"
  echo "Bonsai Regtest stopped and deleted"
else
  echo "Bonsai Regtest stopped; chain kept in $BONSAI_REGTEST_DIR"
fi
