#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
exec "$ROOT_DIR/scripts/e2e/run-suite.sh" flutter.macos.gift-card-competition flutter.macos.gift-card-response-loss "$@"
