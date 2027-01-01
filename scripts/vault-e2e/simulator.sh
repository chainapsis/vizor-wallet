#!/usr/bin/env bash
# The simulator-only smoke tests share the same checkout, cache and gates.
set -euo pipefail
exec "$(dirname "$0")/run.sh" --simulator "$@"
