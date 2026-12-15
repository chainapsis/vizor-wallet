#!/usr/bin/env bash
# Runs a command inside an isolated Linux desktop lane: its own Xvfb display,
# D-Bus session, unlocked gnome-keyring and XDG directories. The app's wallet
# DB, preferences and secure storage then belong to the lane, and lanes run side
# by side. HOME stays unchanged so fvm, pub, cargo and rustup keep working.
#
#   scripts/e2e/linux-lane.sh 0 -- fvm flutter test integration_test/... -d linux
#   E2E_LANE_RESET=0 scripts/e2e/linux-lane.sh 1 -- ./build/linux/x64/debug/bundle/zcash_wallet
#
# Lane N uses display :(90+N). E2E_LANE_RESET=1 (default) wipes the lane's state first.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lane="${1:?usage: linux-lane.sh LANE -- COMMAND...}"
shift
[[ "${1:-}" == "--" ]] && shift
(($#)) || { echo "usage: linux-lane.sh LANE -- COMMAND..." >&2; exit 1; }
[[ "$lane" =~ ^[0-9]$ ]] || { echo "LANE must be a digit" >&2; exit 1; }
for cmd in Xvfb dbus-run-session gnome-keyring-daemon; do
  command -v "$cmd" >/dev/null || { echo "missing $cmd; source env-e2e/env.sh" >&2; exit 1; }
done

lane_dir="${E2E_LANE_DIR:-$ROOT_DIR/.e2e-lanes/lane-$lane}"
if [[ "${E2E_LANE_RESET:-1}" == 1 ]]; then
  rm -rf "$lane_dir"
fi
mkdir -p "$lane_dir"/{data/keyrings,config,cache,run,logs}
chmod 700 "$lane_dir/run" "$lane_dir/data/keyrings"
# gnome-keyring creates the "login" collection from the password on stdin. Make it
# the default collection, or the first secret store opens a create-keyring prompt.
[[ -f "$lane_dir/data/keyrings/default" ]] || printf 'login' >"$lane_dir/data/keyrings/default"

display=$((90 + lane))
if [[ -e "/tmp/.X11-unix/X$display" ]]; then
  echo "display :$display is in use; is lane $lane already running?" >&2
  exit 1
fi
Xvfb ":$display" -screen 0 1440x900x24 -nolisten tcp >"$lane_dir/logs/xvfb.log" 2>&1 &
xvfb_pid=$!
trap 'kill "$xvfb_pid" 2>/dev/null || true' EXIT
for ((attempt = 0; attempt < 50; attempt++)); do
  [[ -e "/tmp/.X11-unix/X$display" ]] && break
  sleep 0.1
done
[[ -e "/tmp/.X11-unix/X$display" ]] || { cat "$lane_dir/logs/xvfb.log" >&2; exit 1; }

export DISPLAY=":$display" GDK_BACKEND=x11
unset WAYLAND_DISPLAY
export XDG_DATA_HOME="$lane_dir/data" XDG_CONFIG_HOME="$lane_dir/config"
export XDG_CACHE_HOME="$lane_dir/cache" XDG_RUNTIME_DIR="$lane_dir/run"
export E2E_LANE="$lane" E2E_LANE_DIR="$lane_dir"
# Keep pub and Flutter tool caches shared, outside the lane's XDG dirs.
export PUB_CACHE="${PUB_CACHE:-$HOME/.pub-cache}"

dbus-run-session -- bash -c '
  printf "vizor-e2e" | gnome-keyring-daemon --unlock --components=secrets --daemonize >/dev/null
  exec "$@"' lane-session "$@"
