#!/usr/bin/env bash
# Builds the app with the Bonsai preview's release config
# (scripts/release-config/bonsai.json) on a booted iOS simulator, creates a
# wallet on the fork that config points at, and checks that Receive shows a
# Quantum-Safe address and transaction links use the fork's explorer. The
# Bonsai demos build for the regtest devnet instead, so run this before cutting
# a Bonsai preview release.
#
# Usage: BONSAI_SIMULATOR=<udid> scripts/e2e/flutter-ios-bonsai-release-receive.sh
# A simulator gives each run a fresh install, so the run never touches another
# Testnet wallet. Logs go to BONSAI_LOG_DIR, or .bonsai-e2e-logs/<UTC time>-release-receive.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
if [[ -z "${BONSAI_SIMULATOR:-}" ]]; then
  echo "set BONSAI_SIMULATOR to a booted iOS simulator's UDID" >&2
  exit 1
fi
log_dir="${BONSAI_LOG_DIR:-$root/.bonsai-e2e-logs/$(date -u +%Y%m%dT%H%M%SZ)-release-receive}"
mkdir -p "$log_dir"
echo "release-config Receive check; logs in $log_dir"

# The Bonsai release flavor builds the Rust bonsai-regtest feature too.
status=0
VIZOR_BONSAI_REGTEST=1 fvm flutter test integration_test/bonsai_release_receive_test.dart \
  -d "$BONSAI_SIMULATOR" \
  --dart-define-from-file=scripts/release-config/bonsai.json \
  --dart-define=VIZOR_FORM_FACTOR=mobile \
  "$@" 2>&1 | tee "$log_dir/flutter.log" || status="${PIPESTATUS[0]}"
echo "release-config Receive check exited $status; logs in $log_dir"
exit "$status"
