#!/bin/bash
# Wallet <-> Vault external peer tests.
#
# run.sh --local-vault /path/to/vault [--png | --flutter | --ffi] [-- parity::send_to_tex]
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
smoke=0
ffi=0
png=0
flutter=0
filter=external_peer::
while [ $# -gt 0 ]; do
  case "$1" in
    --local-vault) shift; local_tree=$(cd "${1:?Vault path}" && pwd -P) ;;
    --legacy) legacy=1 ;;
    --ffi) ffi=1 ;;
    --simulator) smoke=1 ;;
    --png) png=1 ;;
    --flutter) png=1; flutter=1 ;;
    --) shift; filter="external_peer::${1:?scenario filter}"; break ;;
    *) echo "usage: $0 [--local-vault DIR | --legacy] [--png | --flutter | --ffi] [-- <scenario>]" >&2; exit 2 ;;
  esac
  shift
done

if (( (smoke && (flutter || ffi)) || (ffi && png) )) ||
   { ((smoke || ffi)) && [[ "$filter" != external_peer:: ]]; }; then
  echo "Select one lane. Filters apply only to parity and widget runs." >&2
  exit 2
fi
ulimit -c 0
unset RUST_LOG RUST_BACKTRACE
cache=${VIZOR_VAULT_E2E_CACHE:-$HOME/.cache/vizor-vault-e2e}
mkdir -p "$cache"
cache=$(cd "$cache" && pwd -P)
pin="$here/vault-simulator.pin"
if ((legacy)); then
  [[ "$ffi" == 0 && -z "$local_tree" && "$smoke" == 0 && "$flutter" == 0 ]] || exit 2
  pin="$here/vault-peer.pin"
fi
if [[ -n "$local_tree" ]]; then
  tree="$local_tree"
  [[ -f "$tree/crates/vizor-vault-simulator/Cargo.toml" && "$(git -C "$tree" rev-parse --show-toplevel)" == "$tree" ]] || exit 2
else
  repository=$(sed -n 's/^repository=//p' "$here/vault-peer.pin")
  commit=$(sed -n 's/^commit=//p' "$pin")
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || exit 2
  checkout=${VIZOR_VAULT_CHECKOUT:-$cache/vizor-vault}
  if ! git -C "$checkout" rev-parse --git-dir >/dev/null 2>&1; then
    git clone --quiet --no-checkout "$repository" "$checkout"
  fi
  git -C "$checkout" cat-file -e "$commit^{commit}" 2>/dev/null ||
    git -C "$checkout" fetch --quiet origin "$commit"
  tree="$cache/peer-$commit"
  if [ ! -d "$tree" ]; then
    git -C "$checkout" worktree add --quiet --detach "$tree" "$commit"
  fi
  [ "$(git -C "$tree" rev-parse HEAD)" = "$commit" ] || { echo "peer checkout is not at the pin" >&2; exit 1; }
  changes=$(git -C "$tree" status --porcelain)
  [ -z "$changes" ] || { echo "peer checkout has local changes" >&2; exit 1; }

  echo "MODE=PINNED commit=$commit"
fi

if ((legacy)); then
  peer_target="$cache/legacy-target"
  (cd "$tree" && cargo build --locked -j 2 -q --target-dir "$peer_target" -p vizor-vault-test-host --bin vault_qr_peer)
  (cd "$tree" && cargo test --locked -j 2 -q --target-dir "$peer_target" -p vizor-vault-test-host --bin vault_qr_peer)
  export VIZOR_VAULT_QR_PEER="$peer_target/debug/vault_qr_peer"
  python3 "$here/controls.py" "$VIZOR_VAULT_QR_PEER"
else
  if [[ -n "$local_tree" ]]; then
    key=$(python3 "$here/cache_key.py" "$tree" "$cache")
    echo "MODE=LOCAL_DEV source=$key"
    bin="$cache/sim-$key/vault-sim"
  else
    target="$cache/pinned-$commit"
    (cd "$tree" && cargo build --locked -j 2 -q --release --target-dir "$target" -p vizor-vault-simulator)
    changes=$(git -C "$tree" status --porcelain)
    [[ "$(git -C "$tree" rev-parse HEAD)" == "$commit" && -z "$changes" ]] || exit 1
    bin="$target/release/vault-sim"
  fi
  [[ -x "$bin" && ! -L "$bin" ]] || exit 1
  export VIZOR_VAULT_SIM="$bin"
  export VIZOR_VAULT_HWKS_FIXTURES="$tree/crates/vizor-vault-store/tests/hwks"
  echo "vault-sim=$bin"
fi
python3 "$here/authority.py" "$root" "$tree"
if ((ffi)); then
  cd "$root"
  case "$(uname -s)" in
    Darwin) ext=dylib ;;
    Linux) ext=so ;;
    *) echo "Unsupported FFI host" >&2; exit 2 ;;
  esac
  cargo build --locked -j 2 --manifest-path rust/Cargo.toml --target-dir "$root/rust/target" --lib
  export VIZOR_WALLET_FFI="$root/rust/target/debug/librust_lib_zcash_wallet.$ext"
  export VIZOR_NU9_WIDGET_INPUT
  VIZOR_NU9_WIDGET_INPUT=$(mktemp)
  trap 'rm -f "$VIZOR_NU9_WIDGET_INPUT"' EXIT
  cargo test --locked -j 2 --manifest-path rust/Cargo.toml --lib export_nu9_widget_frames -- --ignored
  fvm flutter test --concurrency=2 test/features/send/vault_simulator_ffi_test.dart
  for form in desktop mobile; do
    fvm flutter test --concurrency=2 --dart-define="VIZOR_FORM_FACTOR=$form" \
      test/features/send/vault_sign_dialog_test.dart --plain-name 'NU9 native 65-frame'
  done
  exit 0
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
    if ((legacy)); then
      set -- --skip external_peer::parity::mobile_ --skip external_peer::nu9::
    elif [[ -z "$local_tree" && "$filter" == external_peer:: ]]; then
      echo "Run the pinned NU9 scenarios separately with scripts/vault-e2e/run.sh -- nu9."
      set -- --skip external_peer::nu9::
    fi
    cargo test --locked -j 2 --lib "$filter" -- --ignored --test-threads=1 "$@" 2>&1 | python3 "$here/results.py"
  fi
  exit
fi

# The Flutter host starts the Wallet test executable itself and renders every
# QR it is asked for.
WALLET_TEST_BIN=$(cargo test --locked -j 2 --lib --no-run --message-format=json 2>/dev/null |
  python3 -c 'import json,sys
for line in sys.stdin:
    item = json.loads(line)
    if item.get("reason") == "compiler-artifact" and item["target"]["name"] == "rust_lib_zcash_wallet" and item["profile"]["test"] and item.get("executable"):
        print(item["executable"])')
export WALLET_TEST_BIN
[ -x "$WALLET_TEST_BIN" ] || { echo "Wallet test executable not found" >&2; exit 1; }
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
