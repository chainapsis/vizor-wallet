#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"
# macOS can put the system Python 3.9 ahead of Homebrew's tomllib-capable Python.
if [[ "$(command -v python3)" == /usr/bin/python3 && -x /opt/homebrew/bin/python3 ]]; then
  export PATH="/opt/homebrew/bin:$PATH"
fi
case "$1" in
  ironwood) shift; exec python3 scripts/e2e/zebra_ironwood.py "$@" ;;
  screenshot-tour|send-screenshots) exec python3 scripts/e2e/screenshot-driver.py "$@" ;;
esac
exec python3 scripts/e2e/e2e_fast_runner.py --backends "${E2E_BACKENDS:-zakura}" "$@"
