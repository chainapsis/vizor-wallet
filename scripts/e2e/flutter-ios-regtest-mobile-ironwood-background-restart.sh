#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT_DIR/scripts/e2e/lib-mobile.sh"
require_cmd xcrun
UDID="$(pick_simulator)"
exec "$ROOT_DIR/scripts/e2e/run-suite.sh" ironwood restart --udid "$UDID" "$@"
