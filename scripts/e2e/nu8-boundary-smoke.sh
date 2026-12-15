#!/usr/bin/env bash
# Runs integration_test/e2e/nu8_boundary_smoke_test.dart against a fresh NU8
# boundary chain lane and its HTTP driver.
#
#   scripts/e2e/nu8-boundary-smoke.sh                       # Linux desktop lane
#   VIZOR_FORM_FACTOR=mobile scripts/e2e/nu8-boundary-smoke.sh      # mobile flows on Linux
#   FLUTTER_DEVICE=emulator-5560 scripts/e2e/nu8-boundary-smoke.sh   # Android emulator
#   FLUTTER_DEVICE=macos scripts/e2e/nu8-boundary-smoke.sh           # macOS desktop
#   FLUTTER_DEVICE=<simulator UDID> scripts/e2e/nu8-boundary-smoke.sh # iOS simulator
#
# NU8_REGTEST_LANE picks the chain lane (and the desktop lane), NU8_REGTEST_NU8_HEIGHT
# the activation height. Extra arguments go to `flutter test`.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export NU8_REGTEST_LANE="${NU8_REGTEST_LANE:-0}"
export NU8_REGTEST_NU63_HEIGHT="${NU8_REGTEST_NU63_HEIGHT:-2}"
export NU8_REGTEST_NU7_HEIGHT="${NU8_REGTEST_NU7_HEIGHT:-2}"
export NU8_REGTEST_NU8_HEIGHT="${NU8_REGTEST_NU8_HEIGHT:-300}"
FLUTTER_DEVICE="${FLUTTER_DEVICE:-linux}"
driver_port=$((23088 + 100 * NU8_REGTEST_LANE))
cd "$ROOT_DIR"

if [[ "${RESET_CHAIN:-1}" == 1 ]]; then
  scripts/nu8-regtest/down.sh --reset
fi
scripts/nu8-regtest/up.sh
# up.sh pins the lane's ports; read lightwalletd's back.
lwd_port="$(sed -n 's/^NU8_REGTEST_LIGHTWALLETD_PORT=//p' ".nu8-regtest/lane-$NU8_REGTEST_LANE/ports")"

log_dir="$ROOT_DIR/.e2e-lanes/logs"
mkdir -p "$log_dir"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
log="$log_dir/nu8-boundary-smoke-$FLUTTER_DEVICE-lane$NU8_REGTEST_LANE-$stamp.log"

driver_args=(--port "$driver_port" --results "$ROOT_DIR/.e2e-lanes/results/$stamp")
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
scripts/nu8-regtest/driver.py "${driver_args[@]}" >"$log.driver" 2>&1 &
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

echo "log: $log"
test_args=(integration_test/e2e/nu8_boundary_smoke_test.dart -d "$FLUTTER_DEVICE"
  --dart-define=ZCASH_DEFAULT_NETWORK=regtest "$@")
# Phones and simulators default to the mobile form factor, desktops to desktop.
# VIZOR_FORM_FACTOR=mobile on the Linux lane runs the mobile Dart flows without an
# emulator.
form_factor="${VIZOR_FORM_FACTOR:-}"
case "$FLUTTER_DEVICE" in
  linux | macos | windows) ;;
  *) [[ -z "$form_factor" ]] && form_factor=mobile ;;
esac
[[ -n "$form_factor" ]] && test_args+=("--dart-define=VIZOR_FORM_FACTOR=$form_factor")
if [[ "$FLUTTER_DEVICE" == linux ]]; then
  NU8_E2E_DRIVER_URL="http://127.0.0.1:$driver_port" \
    scripts/e2e/linux-lane.sh "$NU8_REGTEST_LANE" -- fvm flutter test "${test_args[@]}" \
    2>&1 | grep --line-buffered -v '^dbus-daemon' | tee "$log"
else
  fvm flutter test "${test_args[@]}" 2>&1 | tee "$log"
fi
exit "${PIPESTATUS[0]}"
