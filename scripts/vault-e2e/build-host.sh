#!/bin/bash
# Private staging directory supplied by e2e_runner.py. No QR or wallet data.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
stage=${1:?stage}
vault_mode=${2:?mode}
local_tree=${3:-}
legacy=0
if [[ -n "$local_tree" ]]; then local_tree=$(cd "$local_tree" && pwd -P); fi
case "$vault_mode" in
  cli) ;;
  gui) [[ "$(uname -s)" == Darwin ]] || { echo "Vault GUI requires macOS" >&2; exit 2; } ;;
  *) exit 2 ;;
esac
unset VIZOR_VAULT_SIM VIZOR_VAULT_GUI VIZOR_VAULT_QR_PEER VIZOR_VAULT_E2E_OPTICAL VAULT_FLUTTER_SOCKET
. "$here/peer.sh"
build_ffi
build_wallet_tests
python3 - "$stage" "$vault_mode" <<'PY'
import json
import os
from pathlib import Path
import sys
peer = "VIZOR_VAULT_GUI" if sys.argv[2] == "gui" else "VIZOR_VAULT_SIM"
paths = {name: os.environ[name] for name in ("WALLET_TEST_BIN", "VIZOR_WALLET_FFI", peer)}
if not all(Path(file).is_file() for file in paths.values()):
    raise SystemExit("Missing Vault E2E artifacts")
(Path(sys.argv[1]) / "host.json").write_text(json.dumps(paths))
PY
