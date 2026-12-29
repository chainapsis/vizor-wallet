#!/bin/bash
# Wallet <-> Vault external peer tests.
#
# run.sh --local-vault /path/to/vault [--png | --flutter | --ffi] [-- parity::send_to_tex]
# run.sh --vault-mode cli|gui [--local-vault DIR] [-- vault.bonsai ...]
# With no local path, require the exact clean simulator pin. --legacy runs
# the historical case-pinned v1 peer (including its approval policy tests).
# VIZOR_VAULT_CHECKOUT  an existing vizor-vault clone to fetch the pin into
# VIZOR_VAULT_E2E_CACHE where the clone and pinned worktree live
#                       (default ~/.cache/vizor-vault-e2e)
# SAPLING_PARAMS_DIR    Sapling params for the Sapling-funded scenarios
#                       (default ~/.zcash-params)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)

export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}" RUST_TEST_THREADS="${RUST_TEST_THREADS:-2}"
unset VIZOR_VAULT_SIM VIZOR_VAULT_QR_PEER VIZOR_VAULT_E2E_OPTICAL VAULT_FLUTTER_SOCKET
local_tree=
legacy=0
vault_mode=
smoke=0
ffi=0
png=0
flutter=0
filter=external_peer::
while [ $# -gt 0 ]; do
  case "$1" in
    --vault-mode) shift; vault_mode=${1:?expected cli or gui}
      case "$vault_mode" in cli|gui) ;; *) echo "Expected --vault-mode cli|gui" >&2; exit 2 ;; esac ;;
    --local-vault) shift; local_tree=$(cd "${1:?Vault path}" && pwd -P) ;;
    --legacy) legacy=1 ;;
    --ffi) ffi=1 ;;
    --simulator) smoke=1 ;;
    --png) png=1 ;;
    --flutter) png=1; flutter=1 ;;
    --) shift; : "${1:?scenario filter}"; break ;;
    *) echo "usage: $0 [--vault-mode cli|gui] [--local-vault DIR | --legacy] [--png | --flutter | --ffi] [-- <scenario>]" >&2; exit 2 ;;
  esac
  shift
done

if [[ -n "$vault_mode" ]]; then
  if ((legacy || ffi || png)); then
    echo "The Vault Flutter scenarios cannot be combined with parity, FFI or legacy lanes." >&2
    exit 2
  fi
  if [[ $# == 0 ]]; then set -- vault; fi
  # The simulator-only entry point never starts a Regtest chain.
  for scenario in "$@"; do
    case "$scenario" in vault|vault.*) ;; *) echo "Expected a vault.* scenario" >&2; exit 2 ;; esac
  done
  if [[ -n "$local_tree" ]]; then set -- --local-vault "$local_tree" "$@"; fi
  exec "$root/scripts/e2e/run-suite.sh" --vault-mode "$vault_mode" "$@"
fi
if [[ $# -gt 0 ]]; then filter="external_peer::$1"; fi

if (( (smoke && (flutter || ffi)) || (ffi && png) )) ||
   { ((smoke || ffi)) && [[ "$filter" != external_peer:: ]]; }; then
  echo "Select one lane. Filters apply only to parity and widget runs." >&2
  exit 2
fi
. "$here/peer.sh"
if ((ffi)); then
  build_ffi
  exec fvm flutter test -j 2 test/features/send/vault_simulator_ffi_test.dart
fi
if [ "$png" = 1 ]; then
  optical_target="$root/tools/vault-e2e-optical/target"
  (cd "$root/tools/vault-e2e-optical" && cargo build --locked -j 2 --release -q --target-dir "$optical_target")
  export VIZOR_VAULT_E2E_OPTICAL="$optical_target/release/vizor-vault-e2e-optical"
fi
cd "$root/rust"
if [ "$flutter" = 0 ]; then
  if ((smoke)); then
    cargo test --locked -j 2 --lib wallet::vault::signing::round_plan::simulator:: -- --ignored --test-threads=1 2>&1 | python3 "$here/results.py" --simulator
  else
    set --
    if ((legacy)); then set -- --skip external_peer::parity::mobile_; fi
    cargo test --locked -j 2 --lib "$filter" -- --ignored --test-threads=1 "$@" 2>&1 | python3 "$here/results.py"
  fi
  exit
fi

# The Flutter host starts the Wallet test executable itself and renders every
# QR it is asked for.
build_wallet_tests
# By default the Flutter lane draws the shared transport scenarios and one
# Quantum-Safe parity scenario, the linked TEX pair approved once, not the
# whole parity set, and requires every QR family. A filtered run checks only
# the frames its scenarios exchange. WALLET_TEST_FILTER holds one or more
# space-separated test filters.
full=0
if [ "$filter" = external_peer:: ]; then
  filter="external_peer::external_ external_peer::dynamic:: external_peer::parity::quantum_safe_to_tex::testnet"
  full=1
fi
export WALLET_TEST_FILTER="$filter" WALLET_TEST_FULL="$full" WALLET_RUST_DIR="$root/rust"
export CI=true FLUTTER_SUPPRESS_ANALYTICS=true
cd "$here/flutter_host"
python3 prepare.py "$tree"
fvm flutter --no-version-check pub get --enforce-lockfile >/dev/null
fvm flutter --no-version-check test -j 2 --no-pub --reporter expanded test/host_test.dart 2>&1 | python3 filter.py
