#!/usr/bin/env bash
# Builds a Ledger Zcash app and runs its own Ragger suites on Speculos (Nano S+):
# tests/standalone with the Mainnet app, then tests/testnet with the Testnet
# variant. Builds and tests run inside a named Docker volume, so no root-owned
# files land on the host. Host networking avoids Docker's NAT, which fails on a
# kernel upgraded without a reboot.
#
#   VIZOR_LEDGER_APP_REPO=https://github.com/valargroup/app-zcash.git \
#   VIZOR_LEDGER_APP_COMMIT=6f6c8083e4 scripts/e2e/ledger-app-ragger.sh
#
# VIZOR_LEDGER_RAGGER_SUITES picks suites (default "standalone testnet").
# VIZOR_LEDGER_RAGGER_LOG_DIR holds the build and test logs.
set -euo pipefail
APP_REPO="${VIZOR_LEDGER_APP_REPO:-https://github.com/LedgerHQ/app-zcash.git}"
APP_COMMIT="${VIZOR_LEDGER_APP_COMMIT:?set VIZOR_LEDGER_APP_COMMIT}"
BUILDER="${VIZOR_LEDGER_BUILDER_IMAGE:-ghcr.io/ledgerhq/ledger-app-builder/ledger-app-builder@sha256:73a08f71a336229de246074f8de276aa583372254a5f36a72542ce13e5fc4180}"
DEVTOOLS="${VIZOR_LEDGER_DEVTOOLS_IMAGE:-ghcr.io/ledgerhq/ledger-app-builder/ledger-app-dev-tools@sha256:e31031ea60f4037b1750d6d34e326a58ebb1c5718b606959998996fe2af69e0e}"
SUITES="${VIZOR_LEDGER_RAGGER_SUITES:-standalone testnet}"
LOG_DIR="${VIZOR_LEDGER_RAGGER_LOG_DIR:-$HOME/.cache/vizor-e2e/logs/ledger-ragger-${APP_COMMIT:0:7}}"
VOL="vizor-ledger-ragger-${APP_COMMIT:0:7}"
mkdir -p "$LOG_DIR"

SRC="$(mktemp -d)"
trap 'rm -rf "$SRC"; docker volume rm "$VOL" >/dev/null 2>&1 || true' EXIT
git clone --quiet "$APP_REPO" "$SRC/app"
git -C "$SRC/app" checkout --quiet --detach "$APP_COMMIT"
echo "source $(git -C "$SRC/app" log -1 --format='%h %s')"

docker volume create "$VOL" >/dev/null
docker run --rm -v "$VOL:/app" -v "$SRC/app:/src:ro" --entrypoint sh "$BUILDER" -c 'cp -a /src/. /app/'
run() { docker run --rm --network host -v "$VOL:/app" -w /app "$@"; }

suite() { # $1 suite (standalone or testnet)
  local features=()
  [[ "$1" == testnet ]] && features=(-- --features variant_testnet)
  echo "=== build for $1"
  if ! run "$BUILDER" cargo ledger build nanosplus "${features[@]}" >"$LOG_DIR/build-$1.log" 2>&1; then
    echo "build for $1 failed; log: $LOG_DIR/build-$1.log"
    return 1
  fi
  echo "=== test $1"
  local status=0
  run --entrypoint bash "$DEVTOOLS" -c "
    [ -d /app/.venv ] || python3 -m venv /app/.venv
    . /app/.venv/bin/activate
    pip install -q -r tests/$1/requirements.txt
    pytest tests/$1 --device nanosp --tb=short -q -p no:cacheprovider" >"$LOG_DIR/test-$1.log" 2>&1 || status=$?
  tail -3 "$LOG_DIR/test-$1.log"
  return $status
}

status=0
for name in $SUITES; do
  suite "$name" || status=1
done
exit $status
