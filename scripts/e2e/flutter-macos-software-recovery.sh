#!/usr/bin/env bash
# A fresh chain for each run. The app sees only the local Ztreamer port.
set -euo pipefail
cd "$(dirname "$0")/../.."
for binary in "${ZAKURAD:?set ZAKURAD}" "${ZTREAMERD:?set ZTREAMERD}" "${RECOVERY_FUNDER:?set RECOVERY_FUNDER}"; do
  if [[ "$binary" != /* || ! -x "$binary" ]]; then
    echo "Expected an absolute path to an executable: $binary" >&2
    exit 1
  fi
done
tools=(cargo grpcurl python3)
if [[ "${1:-}" != --serve ]]; then
  tools+=(fvm)
fi
for tool in "${tools[@]}"; do
  command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done
export CARGO_TARGET_DIR="$PWD/rust/target"
cargo build --manifest-path rust/Cargo.toml --locked -p recovery_demo --features driver --bin recovery-fixture
case "${1:-}" in
  --serve) exec python3 scripts/e2e/software_recovery.py "$@" ;;
  --headless)
    export VIZOR_RECOVERY_HEADLESS=1
    cargo build --manifest-path rust/Cargo.toml --locked -p rust_lib_zcash_wallet --features recovery-demo
    ;;
  "") export VIZOR_RECOVERY_HEADLESS=0 ;;
  *) echo "usage: $0 [--headless | --serve PORT]" >&2; exit 2 ;;
esac
unset CARGO_TARGET_DIR
exec python3 scripts/e2e/software_recovery.py
