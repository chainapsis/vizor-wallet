#!/usr/bin/env bash
# Runs integration_test/e2e/nu8_boundary_send_test.dart (plan A3): phase "prepare"
# sends across NU8, then phase "resume" starts the app again on the same wallet
# state and checks balances and history.
#
#   NU8_REGTEST_LANE=0 scripts/e2e/nu8-boundary-send.sh                            # Linux desktop
#   VIZOR_FORM_FACTOR=mobile NU8_REGTEST_LANE=2 scripts/e2e/nu8-boundary-send.sh   # mobile flows on Linux
#   FLUTTER_DEVICE=emulator-5560 NU8_REGTEST_LANE=3 scripts/e2e/nu8-boundary-send.sh   # Android emulator
#
# On Linux the resume phase reuses the desktop lane's keyring and data. On a device
# the prepare phase keeps the app installed (--no-uninstall), and resume reinstalls
# over it, which keeps its data. Extra arguments go to both `flutter test` runs.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export NU8_REGTEST_LANE="${NU8_REGTEST_LANE:-0}"
export NU8_REGTEST_NU63_HEIGHT="${NU8_REGTEST_NU63_HEIGHT:-2}"
export NU8_REGTEST_NU7_HEIGHT="${NU8_REGTEST_NU7_HEIGHT:-2}"
export NU8_REGTEST_NU8_HEIGHT="${NU8_REGTEST_NU8_HEIGHT:-300}"
FLUTTER_DEVICE="${FLUTTER_DEVICE:-linux}"
driver_port=$((23088 + 100 * NU8_REGTEST_LANE))
cd "$ROOT_DIR"

scripts/nu8-regtest/down.sh --reset
scripts/nu8-regtest/up.sh
lwd_port="$(sed -n 's/^NU8_REGTEST_LIGHTWALLETD_PORT=//p' ".nu8-regtest/lane-$NU8_REGTEST_LANE/ports")"

form_factor="${VIZOR_FORM_FACTOR:-}"
case "$FLUTTER_DEVICE" in
  linux | macos | windows) ;;
  *) [[ -z "$form_factor" ]] && form_factor=mobile ;;
esac

stamp="$(date -u +%Y%m%dT%H%M%SZ)"
log_dir="$ROOT_DIR/.e2e-lanes/logs"
mkdir -p "$log_dir"
driver_args=(--port "$driver_port" --results "$ROOT_DIR/.e2e-lanes/results/send-$stamp")
reverse=()
if [[ "$FLUTTER_DEVICE" == emulator-* ]]; then
  # A headless emulator under load can raise a System UI "not responding" dialog.
  # It takes focus from the app, and Android then denies the app the clipboard.
  adb -s "$FLUTTER_DEVICE" shell settings put global hide_error_dialogs 1
  adb -s "$FLUTTER_DEVICE" shell am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS >/dev/null
  # The device reaches every lane through lane 0's port numbers.
  adb -s "$FLUTTER_DEVICE" reverse tcp:23067 "tcp:$lwd_port"
  adb -s "$FLUTTER_DEVICE" reverse tcp:23088 "tcp:$driver_port"
  reverse=(1)
  driver_args+=(--app-lightwalletd-url http://127.0.0.1:23067)
fi
scripts/nu8-regtest/driver.py "${driver_args[@]}" \
  >"$log_dir/nu8-boundary-send-lane$NU8_REGTEST_LANE-$stamp.driver" 2>&1 &
driver_pid=$!
cleanup() {
  kill "$driver_pid" 2>/dev/null || true
  if ((${#reverse[@]})); then
    adb -s "$FLUTTER_DEVICE" reverse --remove tcp:23067 || true
    adb -s "$FLUTTER_DEVICE" reverse --remove tcp:23088 || true
  fi
}
trap cleanup EXIT
for ((attempt = 0; attempt < 50; attempt++)); do
  curl -sf "http://127.0.0.1:$driver_port/health" >/dev/null && break
  sleep 0.1
done

status=0
for phase in prepare resume; do
  log="$log_dir/nu8-boundary-send-$FLUTTER_DEVICE-${form_factor:-desktop}-$phase-lane$NU8_REGTEST_LANE-$stamp.log"
  echo "phase $phase: log $log"
  # A device gets the phase as a define; its process sees no host environment.
  test_args=(integration_test/e2e/nu8_boundary_send_test.dart -d "$FLUTTER_DEVICE"
    --dart-define=ZCASH_DEFAULT_NETWORK=regtest "--dart-define=NU8_E2E_PHASE=$phase")
  [[ -n "$form_factor" ]] && test_args+=("--dart-define=VIZOR_FORM_FACTOR=$form_factor")
  set +e
  if [[ "$FLUTTER_DEVICE" == linux ]]; then
    reset=1
    [[ "$phase" == resume ]] && reset=0
    E2E_LANE_RESET="$reset" NU8_E2E_PHASE="$phase" \
      NU8_E2E_DRIVER_URL="http://127.0.0.1:$driver_port" \
      scripts/e2e/linux-lane.sh "$NU8_REGTEST_LANE" -- fvm flutter test "${test_args[@]}" "$@" \
      2>&1 | grep --line-buffered -v '^dbus-daemon' >"$log"
  else
    [[ "$phase" == prepare ]] && test_args+=(--no-uninstall)
    fvm flutter test "${test_args[@]}" "$@" >"$log" 2>&1
  fi
  status="${PIPESTATUS[0]}"
  set -e
  grep -E 'nu8-send|All tests passed|Some tests failed' "$log" || true
  ((status == 0)) || break
done
exit "$status"
