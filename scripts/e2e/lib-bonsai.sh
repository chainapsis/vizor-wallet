#!/usr/bin/env bash
# Shared runner for Bonsai (Quantum-Safe) macOS E2Es. Source it and call
# run_bonsai_macos_e2e <scenario> <test file>[,<test file>...] [extra flutter test args].
#
# BONSAI_PROFILE selects the chain: devnet (default), local or testnet. The run
# checks the chain's identity, starts bonsai-devnet-driver.py, and saves the driver
# and Flutter logs under .bonsai-e2e-logs/<UTC time>-<scenario>-<profile>/, or
# BONSAI_LOG_DIR. Property result records go to BONSAI_RESULTS, or results.jsonl
# in the log directory.
#
# BONSAI_DEMO=1 runs the same test as a recorded demo: the app window is visible
# and captions each step, and bonsai-demo.py records the screen and writes
# <scenario>-demo.mp4, explorer screenshots and summary.md to the log directory.
# Recording needs ffmpeg and Screen Recording permission for the app running
# this script, so run it from Terminal rather than over SSH.
#
# BONSAI_SIMULATOR=<udid> runs the test on that booted iOS simulator with the
# phone layout, and a demo records the simulator's display instead of the screen.
set -euo pipefail

BONSAI_E2E_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

run_bonsai_macos_e2e() {
  local scenario="$1" test_file="$2"
  shift 2
  local profile="${BONSAI_PROFILE:-devnet}"
  local driver="$BONSAI_E2E_ROOT/scripts/e2e/bonsai-devnet-driver.py"

  local demo="${BONSAI_DEMO:-0}"
  local device=macos platform=mac
  local -a device_defines=() record_args=()
  if [[ -n "${BONSAI_SIMULATOR:-}" ]]; then
    device="$BONSAI_SIMULATOR" platform=iphone
    device_defines=(--dart-define=VIZOR_FORM_FACTOR=mobile)
    record_args=(--simulator "$BONSAI_SIMULATOR")
  fi
  local -a needs=(fvm grpcurl python3 curl)
  [[ "$demo" == 1 ]] && needs+=(ffmpeg ffprobe)
  for cmd in "${needs[@]}"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "missing required command: $cmd" >&2
      return 1
    fi
  done
  if [[ ! -x "${BONSAI_FUNDER:-}" ]]; then
    echo "set BONSAI_FUNDER to Zakura's pqnet-smoke; see scripts/e2e/README.md \"Bonsai\"" >&2
    return 1
  fi
  if [[ "$profile" == "local" ]]; then
    "$BONSAI_E2E_ROOT/scripts/bonsai-regtest/up.sh"
  fi

  local log_dir="${BONSAI_LOG_DIR:-}"
  [[ -n "$log_dir" ]] ||
    log_dir="$BONSAI_E2E_ROOT/.bonsai-e2e-logs/$(date -u +%Y%m%dT%H%M%SZ)-$scenario-$profile"
  mkdir -p "$log_dir"

  # Runs that build the same app ID share its wallet storage, and each run deletes
  # that wallet when it starts, so runs of one app ID on this Mac take turns.
  local lock="$HOME/.cache/vizor-bonsai-e2e/app-${FLUTTER_XCODE_PRODUCT_BUNDLE_IDENTIFIER:-default}.lock"
  local waited=0 holder
  mkdir -p "${lock%/*}"
  until mkdir "$lock" 2>/dev/null; do
    holder="$(cat "$lock/pid" 2>/dev/null || true)"
    if [[ -n "$holder" ]] && ! kill -0 "$holder" 2>/dev/null; then
      rm -rf "$lock" # its run exited without releasing it
      continue
    fi
    ((waited > 0)) || echo "waiting for run ${holder:-?}, which uses the same app ID; see $lock" >&2
    if ((waited >= ${BONSAI_LOCK_TIMEOUT:-3600})); then
      echo "gave up after ${waited}s waiting for $lock" >&2
      return 1
    fi
    sleep 5
    waited=$((waited + 5))
  done
  echo "$$" >"$lock/pid"
  # shellcheck disable=SC2064 # expand the path now
  trap "rm -rf '$lock'" EXIT
  local profile_json
  profile_json="$(python3 "$driver" profile --profile "$profile")"
  _bonsai_field() { python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$profile_json" "$1"; }

  local port_file="$log_dir/driver.port"
  python3 -u "$driver" serve --profile "$profile" \
    --port "${E2E_DRIVER_PORT:-0}" --port-file "$port_file" \
    --results "${BONSAI_RESULTS:-$log_dir/results.jsonl}" \
    --scenario "$scenario" --log "$log_dir/flutter.log" \
    >"$log_dir/driver.log" 2>&1 &
  local driver_pid="$!"
  # shellcheck disable=SC2064 # expand the PID now
  trap "rm -rf '$lock'; kill $driver_pid >/dev/null 2>&1 || true" EXIT
  for ((attempt = 0; attempt < 300; attempt++)); do
    [[ -s "$port_file" ]] && break
    kill -0 "$driver_pid" 2>/dev/null || break
    sleep 0.1
  done
  if [[ ! -s "$port_file" ]]; then
    echo "Bonsai driver did not start; see $log_dir/driver.log" >&2
    cat "$log_dir/driver.log" >&2
    return 1
  fi
  grep '^\[bonsai-driver\] identity' "$log_dir/driver.log"
  local driver_url
  driver_url="http://127.0.0.1:$(<"$port_file")"
  # The driver relays a remote lightwalletd to loopback, since the app allows
  # http:// endpoints only on localhost.
  local app_lightwalletd_url
  app_lightwalletd_url="$(curl -fsS "$driver_url/profile" | python3 -c 'import json,sys; print(json.load(sys.stdin)["appLightwalletdUrl"])')"

  # A scenario may be several test files, such as a run before and after a restart.
  # They run in order as separate app processes against one driver, and stop at the
  # first failure.
  local hidden_window="${VIZOR_E2E_HIDDEN_WINDOW:-true}"
  local -a demo_defines=()
  local demo_script="$BONSAI_E2E_ROOT/scripts/e2e/bonsai-demo.py"
  local recorder_pid=""
  if [[ "$demo" == 1 ]]; then
    hidden_window=false
    demo_defines=(--dart-define=VIZOR_E2E_DEMO=true)
    rm -f "$log_dir/demo.stop"
    python3 -u "$demo_script" record --flutter-log "$log_dir/flutter.log" \
      --out "$log_dir/screen-raw.mp4" --stop-file "$log_dir/demo.stop" \
      ${record_args[@]+"${record_args[@]}"} >"$log_dir/recorder.log" 2>&1 &
    recorder_pid="$!"
    # shellcheck disable=SC2064 # expand the PIDs now
    trap "rm -rf '$lock'; touch '$log_dir/demo.stop'; kill $driver_pid >/dev/null 2>&1 || true" EXIT
  fi

  local status=0 file i
  local -a files
  IFS=, read -r -a files <<<"$test_file"
  for ((i = 0; i < ${#files[@]}; i++)); do
    file="${files[$i]}"
    # `flutter test` uninstalls a phone app when it finishes, and a reinstalled
    # iOS app clears its Keychain on first launch, so later files keep the install.
    local -a keep_install=()
    if [[ -n "${BONSAI_SIMULATOR:-}" ]] && ((i + 1 < ${#files[@]})); then
      keep_install=(--no-uninstall)
    fi
    echo "running $file on $profile; logs in $log_dir"
    # The app reads the NU8 height from the NU7_1 define. These profiles activate
    # NU8 and PQ outputs at the same height.
    VIZOR_BONSAI_REGTEST=1 fvm flutter test "$file" -d "$device" \
      --dart-define=ZCASH_DEFAULT_NETWORK=regtest \
      --dart-define=ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true \
      --dart-define=ZCASH_E2E_LIGHTWALLETD_URL="$app_lightwalletd_url" \
      --dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT="$(_bonsai_field ironwood_height)" \
      --dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT="$(_bonsai_field nu7_height)" \
      --dart-define=ZCASH_REGTEST_NU7_1_ACTIVATION_HEIGHT="$(_bonsai_field bonsai_height)" \
      --dart-define=ZCASH_REGTEST_BONSAI_ACTIVATION_HEIGHT="$(_bonsai_field bonsai_height)" \
      --dart-define=ZCASH_E2E_DRIVER_URL="$driver_url" \
      --dart-define=VIZOR_E2E_HIDDEN_WINDOW="$hidden_window" \
      ${demo_defines[@]+"${demo_defines[@]}"} \
      ${device_defines[@]+"${device_defines[@]}"} \
      ${keep_install[@]+"${keep_install[@]}"} \
      "$@" 2>&1 | tee -a "$log_dir/flutter.log" || status="${PIPESTATUS[0]}"
    if [[ "$status" -ne 0 ]]; then
      # A test file may end by quitting the app at a stop point it armed
      # (rust/src/wallet/e2e_stop.rs). The next file checks where it stopped.
      local stop
      stop="$(curl -fsS "$driver_url/stash?key=appStop" 2>/dev/null |
        python3 -c 'import json,sys; print(json.load(sys.stdin)["value"] or "")' || true)"
      [[ -n "$stop" ]] || break
      echo "$file quit the app at stop point $stop, as armed"
      curl -fsS -H 'Content-Type: application/json' \
        -d '{"key": "appStop", "value": null}' "$driver_url/stash" >/dev/null
      status=0
    fi
  done
  if [[ -n "$recorder_pid" ]]; then
    touch "$log_dir/demo.stop"
    wait "$recorder_pid" || true
    python3 "$demo_script" finish --log-dir "$log_dir" --raw "$log_dir/screen-raw.mp4" \
      --results "${BONSAI_RESULTS:-$log_dir/results.jsonl}" --scenario "$scenario" \
      --profile "$profile" --platform "$platform" --exit-status "$status" ||
      echo "demo finish failed" >&2
  fi
  echo "$scenario on $profile exited $status; logs in $log_dir"
  return "$status"
}
