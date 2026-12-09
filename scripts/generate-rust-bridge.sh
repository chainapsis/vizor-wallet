#!/usr/bin/env bash
# The Python runner stages, validates and transactionally publishes FRB outputs.
set -euo pipefail
exec python3 "$(dirname "$0")/rust_bridge_codegen.py" "$@"
