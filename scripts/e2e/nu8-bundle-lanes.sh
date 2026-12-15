#!/usr/bin/env bash
# Runs one prebuilt Linux integration-test bundle in several lanes at once, each
# lane with its own chain, driver and desktop session.
#
#   scripts/e2e/nu8-bundle-lanes.sh BUNDLE_DIR LANE [LANE...]
#
# BUNDLE_DIR is a copy of build/linux/x64/debug/bundle from a
# `flutter test integration_test/e2e/<scenario>.dart -d linux` build. The app reads
# its driver from NU8_E2E_DRIVER_URL and reports through the driver's /record, so
# no flutter tool is attached. A lane passes when its record says "pass".
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
bundle="$(cd "$1" && pwd)"
shift
timeout_s="${E2E_LANE_TIMEOUT:-600}"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
results="$ROOT_DIR/.e2e-lanes/results/bundle-$stamp"
logs="$ROOT_DIR/.e2e-lanes/logs"
mkdir -p "$results" "$logs"
cd "$ROOT_DIR"

# Each driver and lane runs in its own process group, so cleanup stops the app,
# its D-Bus session and Xvfb together.
pids=()
cleanup() {
  local pid
  for pid in ${pids[@]+"${pids[@]}"}; do kill -- "-$pid" 2>/dev/null || true; done
}
trap cleanup EXIT

for lane in "$@"; do
  export NU8_REGTEST_LANE="$lane"
  scripts/nu8-regtest/down.sh --reset >/dev/null
  scripts/nu8-regtest/up.sh
  driver_port=$((23088 + 100 * lane))
  setsid scripts/nu8-regtest/driver.py --port "$driver_port" --results "$results/lane-$lane" \
    >"$logs/bundle-$stamp-lane$lane.driver" 2>&1 &
  pids+=("$!")
done
unset NU8_REGTEST_LANE

start=$(date +%s)
for lane in "$@"; do
  for ((attempt = 0; attempt < 50; attempt++)); do
    curl -sf "http://127.0.0.1:$((23088 + 100 * lane))/health" >/dev/null && break
    sleep 0.1
  done
  NU8_E2E_DRIVER_URL="http://127.0.0.1:$((23088 + 100 * lane))" \
    setsid scripts/e2e/linux-lane.sh "$lane" -- "$bundle/vizor" \
    >"$logs/bundle-$stamp-lane$lane.log" 2>&1 &
  pids+=("$!")
  echo "lane $lane: app pid $! log $logs/bundle-$stamp-lane$lane.log"
done

status=0
for lane in "$@"; do
  record="$results/lane-$lane/results.jsonl"
  while ! [[ -s "$record" ]] && (($(date +%s) - start < timeout_s)); do sleep 1; done
  if grep -q '"status": "pass"' "$record" 2>/dev/null; then
    echo "lane $lane: pass after $(($(date +%s) - start)) s: $(tail -n 1 "$record")"
  else
    echo "lane $lane: no pass record within $timeout_s s" >&2
    status=1
  fi
done
exit "$status"
