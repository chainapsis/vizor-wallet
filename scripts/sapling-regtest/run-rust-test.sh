#!/usr/bin/env bash
# Moves Sapling funds on a chain that freezes the pool, then on one that does not.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib.sh"

export REGTEST_SAPLING_PARAMS_DIR="${SAPLING_PARAMS_DIR:-$HOME/.zcash-params}"
for file in sapling-spend.params sapling-output.params; do
  if [[ ! -f "$REGTEST_SAPLING_PARAMS_DIR/$file" ]]; then
    echo "missing $REGTEST_SAPLING_PARAMS_DIR/$file" >&2
    exit 1
  fi
done

trap '"$DIR/down.sh"' EXIT
for freeze in "$SAPLING_REGTEST_FREEZE_HEIGHT" ""; do
  SAPLING_REGTEST_FREEZE_HEIGHT="$freeze" "$DIR/up.sh"
  (cd "$ROOT_DIR/rust" && cargo test --features regtest-tests \
    --test sapling_regtest_migration -- --ignored --nocapture)
done
