#!/usr/bin/env bash
# FRB 2.11.1 needs inspection shims for rustc's expanded `super let` and
# synchronous owned-future factories. Rust compiles the original API sources.
# The checked generation step guards five primitive inputs before queueing;
# keep it paired with scripts/test_rust_bridge_secret_inputs.py.
set -euo pipefail
cd "$(dirname "$0")/.."
# Watch mode never reaches the checked post-generation step. Output/config
# overrides could bypass its repository-owned Rust output; reject them early.
for arg in "$@"; do
  case "$arg" in
    --watch|--config-file|--config-file=*|--rust-output|--rust-output=*|--rust-root|--rust-root=*)
      echo "This wrapper requires one-shot generation with the repository configuration." >&2
      exit 1
      ;;
  esac
done
export VIZOR_CODEGEN_REAL_CARGO VIZOR_CODEGEN_SECRET_INPUTS
VIZOR_CODEGEN_REAL_CARGO="$(command -v cargo)"
VIZOR_CODEGEN_SECRET_INPUTS="$PWD/scripts/rust_bridge_secret_inputs.py"
shim_dir="$(mktemp -d "${TMPDIR:-/tmp}/vizor-frb-expand.XXXXXX")"
cp -p rust/src/frb_generated.rs "$shim_dir/frb_generated.rs"
finish_generation() {
  generation_status=$?
  if [[ "$generation_status" -ne 0 ]]; then
    # A failed producer/check must not leave raw async captures behind.
    cp -p "$shim_dir/frb_generated.rs" rust/src/frb_generated.rs
  fi
  rm -rf "$shim_dir"
}
trap finish_generation EXIT
cat > "$shim_dir/cargo" <<'PY'
#!/usr/bin/env python3
import os
import re
import subprocess
import sys

cargo = os.environ['VIZOR_CODEGEN_REAL_CARGO']
args = sys.argv[1:]
if args and args[0] == 'expand':
    result = subprocess.run([cargo, *args], stdout=subprocess.PIPE)
    # Parsing function bodies is incidental to FRB's API/type discovery.
    expanded = re.sub(rb'\bsuper\s+let\b', b'let', result.stdout)
    # FRB also expands the voting dependency to discover its wire structs.
    # Project only this app crate; dependency inspection stays unchanged.
    if '-p' in args and args[args.index('-p') + 1] != 'rust_lib_zcash_wallet':
        sys.stdout.buffer.write(expanded)
        sys.exit(result.returncode)
    projection = subprocess.run(
        [sys.executable, os.environ['VIZOR_CODEGEN_SECRET_INPUTS'], 'project'],
        input=expanded, stdout=subprocess.PIPE,
    )
    if projection.returncode:
        sys.exit(projection.returncode)
    sys.stdout.buffer.write(projection.stdout)
    sys.exit(result.returncode)
os.execv(cargo, [cargo, *args])
PY
chmod +x "$shim_dir/cargo"
PATH="$shim_dir:$PATH" flutter_rust_bridge_codegen generate "$@"

python3 "$VIZOR_CODEGEN_SECRET_INPUTS" guard rust/src/frb_generated.rs
rustfmt --edition 2021 --config skip_children=true rust/src/frb_generated.rs
python3 "$VIZOR_CODEGEN_SECRET_INPUTS" check rust/src/frb_generated.rs
