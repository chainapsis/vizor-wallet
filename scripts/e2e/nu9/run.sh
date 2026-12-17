#!/usr/bin/env bash
# Build the isolated Linux target and drive a disposable two-node network.
# No running node or desktop wallet is used. See also gallery.py --help.
set -euo pipefail
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:$PATH"

if [[ $# -lt 1 || $# -gt 2 || $1 == --help || (${2:-} != "" && $2 != --inspect) ]]; then
    echo "Usage: ZIGGURA_DIR=/path/to/ziggura IRONWOOD_PIR_DIR=/path/to/ironwood-pki-pir $0 NEW_DIRECTORY [--inspect]"
    echo "Use Ziggura 01677a0 and ironwood-pki-pir bd6f731, FVM and Rust 1.97.1."
    echo "The verified gallery is in NEW_DIRECTORY/site and offline files are in NEW_DIRECTORY/offline."
    echo "--inspect saves PNGs instead of videos."
    if [[ ${1:-} == --help ]]; then exit 0; fi
    exit 2
fi
umask 077
out=$(realpath -m "$1")
if [[ -e "$out" ]]; then
    echo "Choose a new output directory" >&2
    exit 2
fi
shift
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../../.."
zig=$(realpath "${ZIGGURA_DIR:-$HOME/dev/zcash/ziggura}")
pir=$(realpath "${IRONWOOD_PIR_DIR:-$HOME/dev/zcash/ironwood-pki-pir}")
if [[ ! -x "$zig/tools/zig" || ! -f "$pir/crates/regtest/src/lib.rs" ]]; then
    echo "Set ZIGGURA_DIR and IRONWOOD_PIR_DIR to the two NU9 sources. See --help." >&2
    exit 1
fi
tools=(fvm cargo ffmpeg xvfb-run xdotool xclip dbus-run-session python3 gio update-desktop-database)
if [[ $# == 0 ]]; then tools+=(ffprobe zbarimg); fi
for cmd in "${tools[@]}"; do
    command -v "$cmd" >/dev/null || { echo "Missing $cmd" >&2; exit 1; }
done
mkdir -p build/nu9
link=build/nu9/ironwood-pki-pir
if [[ ! -L "$link" && ! -e "$link" ]]; then ln -s "$pir" "$link"; fi
if [[ ! -L "$link" || $(realpath "$link") != "$pir" ]]; then
    echo "Unexpected source at $link. Check the existing build directory." >&2
    exit 1
fi
(cd "$zig" && ./tools/zig build -Doptimize=ReleaseSafe -j4)
cargo +1.97.1 build --locked --manifest-path rust/nu9/Cargo.toml --target-dir build/nu9/target
fvm flutter pub get --enforce-lockfile
# Height 1 here is Vizor’s existing NU6.3 setting. Modern Ziggura activates
# NU9 at 256, checked independently by the Rust host and wallet. Use AOT
# for capture so the first click and toast cannot trigger JIT compilation.
CMAKE_POLICY_VERSION_MINIMUM=3.5 CARGO_PROFILE_DEV_DEBUG=0 CARGO_BUILD_JOBS=12 \
    fvm flutter build linux --profile --no-pub -t lib/nu9_regtest.dart \
        --dart-define=VIZOR_NU9_RECORDING=true \
        --dart-define=ZCASH_DEFAULT_NETWORK=regtest \
        --dart-define=VIZOR_PAYMENT_LINK_REGTEST_ENABLED=true \
        --dart-define=VIZOR_DEEPLINK_BASE_URL=https://example.invalid \
        --dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT=1
install -Dm755 build/nu9/target/debug/vizor-nu9 build/linux/x64/profile/bundle/libexec/vizor-nu9
install -Dm644 lib/src/features/nu9/copy.json build/linux/x64/profile/bundle/libexec/nu9.json
unset WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE
export XDG_CURRENT_DESKTOP=X11 GTK_USE_PORTAL=0 RAYON_NUM_THREADS=10 GDK_BACKEND=x11
export LIBGL_ALWAYS_SOFTWARE=1 GDK_SCALE=1 NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
export LC_ALL=C.UTF-8
xvfb-run -a -s '-screen 0 1620x1080x24 -nolisten tcp -noreset' \
    dbus-run-session -- python3 -Bu "$here/record.py" --ziggura "$zig" --output "$out" "$@"
if [[ $# == 0 ]]; then
    python3 -Bu "$here/gallery.py" "$out" "$out/site"
    printf 'Verified static gallery in %s/site\n' "$out"
    python3 -Bu "$here/package_gallery.py" "$out/site" "$out/offline"
fi
