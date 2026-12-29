#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
case "${1:-}" in
  ""|--*) set -- migration "$@" ;;
esac
exec "$ROOT_DIR/scripts/e2e/run-suite.sh" ironwood "$@"
