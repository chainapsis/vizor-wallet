#!/usr/bin/env bash
set -euo pipefail
out="${1:?supply a simulator output directory}"
mode="${2:?supply stock, regtest or bonsai}"
here="$(cd "$(dirname "$0")" && pwd)"
case "$mode" in
  stock|regtest)
    firmware="${KEYSTONE_FIRMWARE_DIR:-$HOME/keplr-workspace/refs/keystone3-signer-check}"
    remote=https://github.com/KeystoneHQ/keystone3-firmware.git
    revision=f74496eedd0978a0de5c43fefd8291b201674e8e ;;
  bonsai)
    # The firmware fork that shares Bonsai Regtest keys and signs Bonsai payments.
    firmware="${KEYSTONE_BONSAI_FIRMWARE_DIR:-$HOME/keplr-workspace/refs/keystone3-bonsai}"
    remote=https://github.com/valargroup/keystone3-firmware.git
    revision=a8cdbfdcbc82344c92abf0e3526b82a9c566ad2b ;;
  *) echo "usage: $0 simulator-directory stock|regtest|bonsai" >&2; exit 2 ;;
esac
if [[ ! -e "$firmware" ]]; then
  git init --quiet "$firmware"
  git -C "$firmware" fetch --quiet --depth 1 "$remote" "$revision"
  git -C "$firmware" checkout --quiet --detach FETCH_HEAD
fi
firmware="$(CDPATH= cd -- "$firmware" && pwd)"
if [[ "$(git -C "$firmware" rev-parse HEAD)" != "$revision" ]] ||
   [[ -n "$(git -C "$firmware" status --porcelain --untracked-files=no)" ]]; then
  echo "Expected a clean checkout of $revision at $firmware" >&2
  exit 1
fi
rust_firmware="$firmware"
set --
# Keep the production checkout pristine and build only the host simulator.
scratch="$(mktemp -d "$(dirname "$firmware")/keystone-build.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
git clone --quiet --local --no-checkout "$firmware" "$scratch/firmware"
firmware="$scratch/firmware"
git -C "$firmware" checkout --quiet --detach "$revision"
features=simulator-cypherpunk
patch="$here/gui/simulator.patch"
seed=
if [[ "$mode" == regtest ]]; then
  git -C "$firmware" apply "$here/regtest.patch"
  rust_firmware="$firmware"
  set -- -DKEYSTONE_ZEBRA_REGTEST
elif [[ "$mode" == bonsai ]]; then
  # The Rust build writes the C header for its features into the checkout, and a
  # cached build doesn't rewrite it, so build in the clone.
  rust_firmware="$firmware"
  features+=,bonsai-regtest
  patch="$here/gui/simulator-bonsai.patch"
  # A random account per build, so runs on a shared chain never reuse its addresses.
  seed="$scratch/fixture.seed"
  set -- -DKEYSTONE_ZEBRA_REGTEST
fi
if [[ -n "${KEYSTONE_IOS_SIMULATOR_UDID:-}" ]]; then
  git -C "$firmware" apply "$here/gui/ios-camera.patch"
  rust_firmware="$firmware"
fi
# Keep the firmware archive separate from the wallet fixture's Cargo target.
(cd "$rust_firmware/rust" && CARGO_TARGET_DIR=target cargo build --locked --release -p rust_c --no-default-features --features "$features")
cc "$@" -Wall -Wextra -Werror -I"$rust_firmware/rust/rust_c/bindings/simulator-cypherpunk" \
  "$here/export_account.c" "$rust_firmware/rust/target/release/librust_c.a" \
  -framework CoreFoundation -framework CoreGraphics -framework Security -framework SystemConfiguration \
  -lresolv -o "$scratch/export-account"
KEYSTONE_FIXTURE_SEED="$seed" "$here/gui/build.sh" "$out" "$firmware" "$rust_firmware/rust" "$patch"
"$scratch/export-account" ${seed:+"$seed"} > "$out/account.ur"
# Names the firmware in Bonsai property reports.
repo="${remote#https://github.com/}"
echo "${repo%.git} ${revision:0:7}" > "$out/firmware"
