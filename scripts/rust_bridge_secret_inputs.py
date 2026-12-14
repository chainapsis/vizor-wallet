#!/usr/bin/env python3
"""Project and guard registered primitive secret APIs using syn's Rust AST.

The public Python commands remain stable; Rust parsing and boundary validation
live in the development-only tools/rust-bridge-guard crate.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
INPUTS = tuple((x['namespace'], x['name'], x['parameter'], x['rust_type'])
               for x in json.loads((ROOT / 'scripts/rust_bridge_secret_inputs.json').read_text()))
_BINARY = None


def guard_binary():
    global _BINARY
    if _BINARY is None:
        manifest = ROOT / 'tools/rust-bridge-guard/Cargo.toml'
        target = manifest.parent / 'target'
        subprocess.run([os.environ.get('VIZOR_CODEGEN_REAL_CARGO', 'cargo'), 'build',
                        '--locked', '--quiet', '--manifest-path', str(manifest),
                        '--target-dir', str(target)], check=True)
        _BINARY = target / 'debug' / ('vizor-rust-bridge-guard.exe' if os.name == 'nt' else 'vizor-rust-bridge-guard')
    return _BINARY


def _run(mode, source):
    binary = os.environ.get('VIZOR_CODEGEN_GUARD_BIN') or str(guard_binary())
    result = subprocess.run([binary, mode], input=source, capture_output=True, text=True)
    if result.returncode:
        raise ValueError(result.stderr.strip())
    return result.stdout


def project_future_factories(source):
    return _run('project', source)


def guard_generated_inputs(source):
    return _run('guard', source)


def check_generated_inputs(source):
    _run('check', source)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=('project', 'guard', 'check'))
    parser.add_argument('path', nargs='?', type=Path)
    args = parser.parse_args()
    try:
        if args.mode == 'project':
            if args.path is not None:
                raise ValueError('Projection reads stdin')
            sys.stdout.write(project_future_factories(sys.stdin.read()))
        else:
            if args.path is None:
                raise ValueError('Generated Rust path is required')
            source = args.path.read_text()
            if args.mode == 'guard':
                args.path.write_text(guard_generated_inputs(source))
            else:
                check_generated_inputs(source)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'Rust bridge secret-input validation failed: {error}\n')


if __name__ == '__main__':
    main()
