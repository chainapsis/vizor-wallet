#!/usr/bin/env python3
"""Check Wallet sources, production Cargo edges and any supplied native libraries.

Run from a Git checkout with python3 scripts/verify_wallet_release.py
and pass unstripped Wallet libraries as positional arguments after building.
"""
import argparse
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
# The app, native targets, feature forwarding, opt-in environment and C exports.
BENCH = r"walletbench|vaultbench|benchLibs|main_bench|qr[-_]bench|qr[-_]signing[-_]bench"
# Files that must exist for the source scans to cover the Rust crate and the app.
PRODUCT_ANCHORS = {"rust/Cargo.toml", "pubspec.yaml"}
WALLET_PACKAGE = "rust_lib_zcash_wallet "


def check_sources(root=ROOT):
    names = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        cwd=root,
    ).decode().split("\0")
    # The scans below pass on no matches, so they must have product sources to scan.
    missing = sorted(PRODUCT_ANCHORS - set(names))
    if missing:
        raise ValueError("No product sources to check: missing " + ", ".join(missing))
    rejected = [name for name in names if re.search(r"(^|/)bench/|" + BENCH, name, re.I)]
    if rejected:
        raise ValueError("Unexpected benchmark files: " + ", ".join(rejected))

    # Check build settings and feature declarations even when disabled by default.
    result = subprocess.run(
        ["git", "grep", "--untracked", "-IlEi", BENCH + r"|(^|[^[:alnum:]_])bench/", "--",
         "rust", "rust_builder", "lib", "android", "ios", "macos", "linux",
         "windows", "fastlane", "pubspec.yaml", ".github/workflows", "scripts",
         ":!scripts/verify_wallet_release.py", ":!scripts/test_wallet_release.py",
         # This E2E guard also names the benchmark to assert its absence.
         ":!scripts/vault-e2e/authority.py"],
        cwd=root, stdout=subprocess.PIPE, text=True,
    )
    if result.returncode == 0:
        raise ValueError("Unexpected benchmark references in " + result.stdout.strip())
    if result.returncode != 1:  # git grep returns 1 for no matches.
        result.check_returncode()


def check_dependencies():
    # Dev edges deliberately restore the synthetic signer with test authorization.
    graph = subprocess.check_output(
        ["cargo", "tree", "--locked", "--manifest-path", "rust/Cargo.toml",
         "--target", "all", "--edges", "normal,build,features",
         "--prefix", "none", "--format", "{p} {f}"],
        cwd=ROOT, text=True,
    )
    check_graph(graph)


def check_graph(graph):
    # An empty or unrelated graph has no forbidden edge, so require the Wallet package.
    if not any(line.startswith(WALLET_PACKAGE) for line in graph.splitlines()):
        raise ValueError("Missing Wallet package in the dependency graph")
    for line in graph.splitlines():
        if re.search(r"^vizor-vault-store |test-authorization|qr-signing-bench", line):
            raise ValueError("Unexpected production dependency: " + line)


def check_symbols(symbols):
    # Mach-O adds an underscore to C names. Require an actual Wallet export
    # so an empty symbol list or unrelated library cannot pass.
    if not re.search(r"\bT\s+_?zcash_nu7_activation_height$", symbols, re.M):
        raise ValueError("Missing Wallet exports")
    if "vault_store" in symbols:
        raise ValueError("Unexpected host signer symbol")
    if re.search(r"(^|\s)_?qr_bench(_free)?($| in )", symbols, re.M):
        raise ValueError("Unexpected benchmark export")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("libraries", nargs="*", type=Path)
    args = parser.parse_args()
    check_sources()
    check_dependencies()
    for library in args.libraries:
        command = ["nm", "-g"]
        if library.suffix == ".a":
            command.append("--print-armap")
            if sys.platform == "darwin":
                # Inspect native Mach-O symbols and the archive index. Xcode
                # cannot always parse newer rustc embedded LLVM bitcode.
                command.append("--no-llvm-bc")
        check_symbols(subprocess.check_output([*command, str(library.resolve())], text=True))
    print(f"Wallet source and Cargo checks passed. Native libraries checked: {len(args.libraries)}")
