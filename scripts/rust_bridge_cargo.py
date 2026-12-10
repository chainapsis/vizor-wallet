#!/usr/bin/env python3
"""Inspection-only cargo shim. Original Rust API sources compile unchanged."""
import os
import re
import subprocess
import sys

cargo = os.environ['VIZOR_CODEGEN_REAL_CARGO']
args = sys.argv[1:]
if args and args[0] == 'expand':
    result = subprocess.run([cargo, *args], stdout=subprocess.PIPE)
    if result.returncode:
        sys.exit(result.returncode)
    # rustc's expanded `super let` is outside FRB/syn's source grammar. Only
    # normalize inspection output; never write this text back to the Rust API.
    expanded = re.sub(rb'\bsuper\s+let\b', b'let', result.stdout)
    if '-p' in args and args[args.index('-p') + 1] != 'rust_lib_zcash_wallet':
        sys.stdout.buffer.write(expanded)
    else:
        projection = subprocess.run([os.environ['VIZOR_CODEGEN_GUARD_BIN'], 'project'],
                                    input=expanded, stdout=subprocess.PIPE)
        if projection.returncode:
            sys.exit(projection.returncode)
        sys.stdout.buffer.write(projection.stdout)
    sys.exit(0)
os.execv(cargo, [cargo, *args])
