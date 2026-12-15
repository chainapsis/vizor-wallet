#!/usr/bin/env bash
# Runs integration_test/e2e/nu8_boundary_send_test.dart (plan A3) phase by phase on
# one lane and one wallet. "prepare" sends across NU8, "resume" restarts the app and
# compares balances and history, and "after" receives, shields and sends after A.
#
#   NU8_REGTEST_LANE=0 scripts/e2e/nu8-boundary-send.sh                            # Linux desktop
#   VIZOR_FORM_FACTOR=mobile NU8_REGTEST_LANE=2 scripts/e2e/nu8-boundary-send.sh   # mobile flows on Linux
#   FLUTTER_DEVICE=emulator-5560 NU8_REGTEST_LANE=3 scripts/e2e/nu8-boundary-send.sh   # Android emulator
#
# NU8_E2E_PHASES picks the phases (default "prepare resume after resume").
# Phase "pq" runs integration_test/e2e/nu8_pq_after_test.dart, the Quantum-Safe
# vault after A, which exists on bonsai only (desktop form factor). Every run passes
# the lane's heights as defines (NU6.3, NU7, and A for Bonsai), as bonsai's own
# runner does: a bonsai build configures them at startup and shows its PQ screens
# only with them. A bonsai build also needs VIZOR_BONSAI_REGTEST=1 in the
# environment.
# NU8_E2E_PREPARE_ROOT names another worktree, for example a release, whose build
# runs prepare; this worktree's build runs the rest. That is an app update across
# NU8. The other worktree needs this harness copied in (scripts/e2e/matrix.py does).
#
# On Linux every phase uses this worktree's desktop lane directory, so later phases
# see the keyring and data. On a device every phase but the last keeps the app
# installed (--no-uninstall), and the next reinstalls over it, which keeps its
# data. Extra arguments go to every `flutter test` run.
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

read -r -a phases <<<"${NU8_E2E_PHASES:-prepare resume after resume}"
prepare_root="$(cd "${NU8_E2E_PREPARE_ROOT:-$ROOT_DIR}" && pwd)"
export E2E_LANE_DIR="$ROOT_DIR/.e2e-lanes/lane-$NU8_REGTEST_LANE"
status=0
for index in "${!phases[@]}"; do
  phase="${phases[$index]}"
  root="$ROOT_DIR"
  [[ "$phase" == prepare ]] && root="$prepare_root"
  log="$log_dir/nu8-boundary-send-$FLUTTER_DEVICE-${form_factor:-desktop}-$index-$phase-lane$NU8_REGTEST_LANE-$stamp.log"
  echo "phase $phase in $root: log $log"
  # A device gets the phase as a define; its process sees no host environment.
  target=integration_test/e2e/nu8_boundary_send_test.dart
  [[ "$phase" == pq ]] && target=integration_test/e2e/nu8_pq_after_test.dart
  test_args=("$target" -d "$FLUTTER_DEVICE"
    --dart-define=ZCASH_DEFAULT_NETWORK=regtest "--dart-define=NU8_E2E_PHASE=$phase"
    "--dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT=$NU8_REGTEST_NU63_HEIGHT"
    "--dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT=$NU8_REGTEST_NU7_HEIGHT"
    "--dart-define=ZCASH_REGTEST_NU7_1_ACTIVATION_HEIGHT=$NU8_REGTEST_NU8_HEIGHT"
    "--dart-define=ZCASH_REGTEST_BONSAI_ACTIVATION_HEIGHT=$NU8_REGTEST_NU8_HEIGHT")
  [[ -n "$form_factor" ]] && test_args+=("--dart-define=VIZOR_FORM_FACTOR=$form_factor")
  set +e
  if [[ "$FLUTTER_DEVICE" == linux ]]; then
    reset=0
    ((index == 0)) && reset=1
    (cd "$root" && E2E_LANE_RESET="$reset" NU8_E2E_PHASE="$phase" \
      NU8_E2E_DRIVER_URL="http://127.0.0.1:$driver_port" \
      scripts/e2e/linux-lane.sh "$NU8_REGTEST_LANE" -- fvm flutter test "${test_args[@]}" "$@") \
      2>&1 | grep --line-buffered -v '^dbus-daemon' >"$log"
  else
    ((index < ${#phases[@]} - 1)) && test_args+=(--no-uninstall)
    (cd "$root" && fvm flutter test "${test_args[@]}" "$@") >"$log" 2>&1
  fi
  status="${PIPESTATUS[0]}"
  set -e
  grep -E 'nu8-send|All tests passed|Some tests failed' "$log" || true
  ((status == 0)) || break
done
exit "$status"
