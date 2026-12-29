# Sourced by both host lanes. Resolve one reviewed pin or an explicitly
# selected development tree, verify the signer boundary, then build Wallet.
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
  if [[ "${vault_mode:-}" == gui ]]; then
    [[ -f "$tree/scripts/vault-gui.py" && -f "$tree/simulator/lib/main.dart" ]] || {
      echo "GUI requires a Vault checkout with simulator/ and scripts/vault-gui.py. Pass --local-vault DIR." >&2
      exit 2
    }
    key=$(python3 "$here/cache_key.py" "$tree")
    if [[ -n "$local_tree" ]]; then echo "MODE=LOCAL_DEV source=$key"; fi
    python3 -B "$here/gui/build.py" "$tree" "$stage"
    [[ "$(python3 "$here/cache_key.py" "$tree")" == "$key" ]] || {
      echo "Vault source changed during GUI build" >&2
      exit 1
    }
    export VIZOR_VAULT_GUI="$stage/Vizor Vault Simulator.app/Contents/MacOS/Vizor Vault Simulator"
    bin="$stage/Vizor Vault Simulator.app/Contents/Helpers/vault-sim"
  elif [[ -n "$local_tree" ]]; then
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
  echo "vault-sim=$bin"
fi
python3 "$here/authority.py" "$root" "$tree"

build_ffi() {
  cd "$root"
  case "$(uname -s)" in
    Darwin) ext=dylib ;;
    Linux) ext=so ;;
    *) echo "Unsupported FFI host" >&2; exit 2 ;;
  esac
  cargo build --locked -j 2 --manifest-path rust/Cargo.toml --target-dir "$root/rust/target" --lib
  export VIZOR_WALLET_FFI="$root/rust/target/debug/librust_lib_zcash_wallet.$ext"
}

build_wallet_tests() {
  cd "$root/rust"
  WALLET_TEST_BIN=$(cargo test --locked -j 2 --lib --no-run --message-format=json-render-diagnostics |
    python3 -c 'import json,sys
for line in sys.stdin:
    item = json.loads(line)
    if item.get("reason") == "compiler-artifact" and item["target"]["name"] == "rust_lib_zcash_wallet" and item["profile"]["test"] and item.get("executable"):
        print(item["executable"])')
  export WALLET_TEST_BIN
  [ -x "$WALLET_TEST_BIN" ] || { echo "Wallet test executable not found" >&2; exit 1; }
}
