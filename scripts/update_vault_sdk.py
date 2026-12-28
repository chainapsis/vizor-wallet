#!/usr/bin/env python3
"""Bootstrap or replace the runtime SDK and test signer from an approved immutable Git commit."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from vault_lock_drift import ALLOWLIST, check_lock_drift, report_peer_pin
from verify_vault_sdk import (checked_path, digest, expand_manifest,
                              git_files, host_files, package_fields, source_paths,
                              PAIR_SCHEMA, verify_pair, verify_recorded_pair, workspace_dependencies)


ROOT = Path(__file__).resolve().parents[1]
PARITY_SCRIPT = "scripts/check-wallet-parity.py"


# Files the parity check reads. Only these are exported to its sandbox.
VAULT_INPUTS = (PARITY_SCRIPT, "fixtures/support-matrix/v1.json", "docs/wallet-parity.json")
WALLET_INPUTS = ("test/fixtures/signer_capabilities.json", "rust/src/wallet/signer_capability.rs",
                 "rust/src/wallet/vault/support_matrix.rs", "rust/src/wallet/sync/send.rs",
                 "rust/vendor/vault-host/fixtures/support-matrix/v1.json")
PARITY_TIMEOUT = 60

# Wallet's own code, run first in the sandboxed interpreter. It installs an audit
# hook that refuses writes outside the sandbox directory, reads outside it and the
# standard library, and process, network, native-library and file-system changes,
# then loads Vault's script and calls its two-commit check on the exported files.
# Audit hooks narrow what the imported script can reach; they are not a security
# boundary against code that sets out to escape them.
PARITY_SANDBOX = r"""
import inspect, json, os, re, sys, sysconfig
from pathlib import Path

HOME = os.path.realpath(os.getcwd())
READABLE = [HOME] + [os.path.realpath(sysconfig.get_path(name)) for name in ("stdlib", "platstdlib")]
DENIED = ("subprocess.", "os.system", "os.exec", "os.posix_spawn", "os.spawn", "os.fork",
          "os.forkpty", "os.kill", "pty.", "socket.", "ctypes.", "os.remove", "os.rmdir",
          "os.rename", "os.symlink", "os.link", "os.chmod", "os.chown", "os.chflags",
          "os.truncate", "os.mkdir", "os.chdir", "os.putenv", "os.unsetenv", "shutil.",
          "urllib.", "webbrowser.", "sqlite3.")
WRITE = os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_APPEND | os.O_TRUNC


def inside(path, roots):
    path = os.path.realpath(path)
    return any(path == root or path.startswith(root + os.sep) for root in roots)


def guard(event, args):
    if event.startswith(DENIED):
        raise PermissionError(event + " is not allowed in the parity sandbox")
    if event == "open" and not isinstance(args[0], int):
        path, mode, flags = args
        writes = any(c in mode for c in "wax+") if isinstance(mode, str) else bool(flags & WRITE)
        if not inside(os.fsdecode(path), [HOME] if writes else READABLE):
            raise PermissionError("parity sandbox refused to open " + os.fsdecode(path))


sys.addaudithook(guard)
vault_commit, wallet_commit = sys.argv[1:3]
commits = {"vault": vault_commit, "wallet": wallet_commit}


def read_at(repo, commit, path):
    if re.fullmatch(r"[0-9a-f]{40}", commit) is None:
        raise ValueError(f"use a full 40-hex commit, not {commit!r}")
    file = Path(str(repo)) / path
    if commits.get(str(repo)) != commit or not file.is_file():
        raise ValueError(f"cannot read {path} at {commit} in {repo}: not exported to the parity sandbox")
    return file.read_text()


script = Path("vault/scripts/check-wallet-parity.py")
vault = {"__name__": "vault_wallet_parity", "__file__": str(script)}
exec(compile(script.read_text(), vault_commit + ":scripts/check-wallet-parity.py", "exec"), vault)
check = vault.get("cross_check")
if check is None:
    result = {"missing": "two-commit"}
elif "refresh" not in inspect.signature(check).parameters:
    result = {"missing": "refresh"}
else:
    vault["read_at"] = read_at
    try:
        found, summary = check("vault", vault_commit, "wallet", wallet_commit, refresh=True)
        readable = isinstance(found, (list, tuple)) and isinstance(summary, str)
        result = {"found": [str(line) for line in found], "summary": summary} if readable else {}
    except ValueError as error:
        result = {"error": str(error)}
sys.stdout.write(json.dumps(result))
"""


def export(repo, revision, paths, destination):
    tree = git_files(repo, revision)
    present = [path for path in paths if path in tree]
    for path, data in git_files(repo, revision, set(present)).items():
        target = checked_path(destination, path)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)


def check_wallet_parity(source_repo, revision, wallet_repo, wallet_commit):
    """Run Vault's two-commit parity check, as written at the revision being imported, in a sandbox.

    The script runs in its own isolated interpreter with an empty environment, a
    timeout and a fresh directory holding only its inputs, exported from Git
    objects. Anything but a well-formed result refuses the refresh.
    """
    if PARITY_SCRIPT not in git_files(source_repo, revision):
        raise ValueError("Vault " + revision + " has no " + PARITY_SCRIPT)
    name = "Vault " + revision + " " + PARITY_SCRIPT
    with tempfile.TemporaryDirectory(prefix="vault-parity-") as sandbox:
        sandbox = Path(sandbox)
        export(source_repo, revision, VAULT_INPUTS, sandbox / "vault")
        export(wallet_repo, wallet_commit, WALLET_INPUTS, sandbox / "wallet")
        try:
            run = subprocess.run([sys.executable, "-I", "-B", "-X", "utf8", "-c", PARITY_SANDBOX,
                                  revision, wallet_commit],
                                 cwd=sandbox, env={}, stdin=subprocess.DEVNULL,
                                 capture_output=True, text=True, timeout=PARITY_TIMEOUT)
        except subprocess.TimeoutExpired:
            raise ValueError(name + " did not finish within " + str(PARITY_TIMEOUT) + " s") from None
    if run.returncode:
        detail = run.stderr.strip().splitlines()[-1:] or ["no output"]
        raise ValueError(name + " failed in its sandbox (exit " + str(run.returncode) + "): " + detail[0])
    try:
        result = json.loads(run.stdout)
    except json.JSONDecodeError:
        result = None
    if not isinstance(result, dict):
        raise ValueError(name + " returned no readable result")
    if result.get("missing") == "two-commit":
        raise ValueError("Vault " + revision + " has no two-commit mode in " + PARITY_SCRIPT)
    if result.get("missing") == "refresh":
        raise ValueError("Vault " + revision + " has no refresh mode in " + PARITY_SCRIPT)
    if "error" in result:
        raise ValueError(str(result["error"]))
    found, summary = result.get("found"), result.get("summary")
    if not isinstance(found, list) or not isinstance(summary, str):
        raise ValueError(name + " returned no readable result")
    # Refresh mode: row differences are what this import brings in, so they are only listed.
    print(summary, file=sys.stderr)
    if found:
        raise ValueError("Vault and Wallet capability parity differs:\n  " + "\n  ".join(found))


def update(vendor, source_repo, revision, scratch, wallet_base, allowlist=ALLOWLIST,
           *, wallet_repo=ROOT, wallet_commit=None):
    vendor = Path(vendor)
    if vendor.is_symlink():
        raise ValueError("SDK symlink is not supported")
    # Swap only the dedicated two-snapshot directory, never unrelated vendor files.
    if vendor.exists() and set(vendor.iterdir()) != {vendor / "vault", vendor / "vault-host"}:
        raise ValueError("Unexpected vendor directory contents")
    exists = vendor.exists()
    if exists:
        verify_recorded_pair(vendor / "vault")
    paths = source_paths(git_files(source_repo, revision))
    source = git_files(source_repo, revision, paths | {"Cargo.toml", "Cargo.lock"})
    report_peer_pin(revision, source_repo)
    # Gate before anything is staged or swapped.
    check_lock_drift(source.pop("Cargo.lock").decode(),
                     (vendor.parent / "Cargo.lock").read_text(), allowlist)
    if wallet_commit is None:
        wallet_commit = subprocess.check_output(
            ["git", "-C", str(wallet_repo), "rev-parse", "HEAD"], text=True).strip()
    check_wallet_parity(source_repo, revision, wallet_repo, wallet_commit)
    cargo = source.pop("Cargo.toml").decode()
    fields, dependencies = package_fields(cargo), workspace_dependencies(cargo)
    planned, records = {}, {}
    for path in sorted(paths):
        raw = source[path]
        manifest = path in ("crates/vizor-vault-core/Cargo.toml", "crates/vizor-vault-protocol/Cargo.toml")
        data = expand_manifest(raw, fields, dependencies) if manifest else raw
        planned[path] = data
        records[path] = {"bytes": len(data), "sha256": digest(data),
                         "source_sha256": digest(raw),
                         "transform": "standalone-package-fields" if manifest else "identity"}
    provenance = {"schema": "vizor.offline-validation-snapshot.v2",
                  "selection": "runtime",
                  "source_repository": "chainapsis/vizor-vault",
                  "source_revision": revision,
                  "source_tree": subprocess.check_output(
                      ["git", "-C", str(source_repo), "rev-parse", revision + "^{tree}"], text=True).strip(),
                  "declared_license": fields["license"], "package_fields": fields, "files": records}
    host = host_files(source_repo, revision, fields)
    pair = {"schema": PAIR_SCHEMA, "wallet_base": wallet_base,
            "source_repository": provenance["source_repository"], "source_revision": revision,
            "host_sha256": {path: digest(data) for path, data in sorted(host.items())}}
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="vault-sdk-update-", dir=scratch) as temporary:
        temporary = Path(temporary)
        staged = temporary / "next"
        for name, files in (("vault", planned), ("vault-host", host)):
            for path, data in files.items():
                destination = checked_path(staged / name, path)
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes(data)
        for name, record in (("PROVENANCE.json", provenance), ("PAIRING.json", pair)):
            (staged / "vault" / name).write_text(json.dumps(record, indent=2, sort_keys=True) + "\n")
        if exists:
            readme = vendor / "vault-host/README.md"
            if readme.is_file():
                (staged / "vault-host/README.md").write_bytes(readme.read_bytes())
        verify_pair(staged / "vault", source_repo, revision)
        vendor.parent.mkdir(parents=True, exist_ok=True)
        previous = temporary / "previous"
        if exists:
            os.replace(vendor, previous)
        try:
            os.replace(staged, vendor)
        except BaseException:
            if exists:
                os.replace(previous, vendor)
            raise
    return provenance, pair


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-repo", required=True, type=Path)
    parser.add_argument("--revision", required=True, help="Full approved commit SHA; never a branch")
    parser.add_argument("--wallet-base", required=True, help="Full Wallet commit used for the pairing")
    args = parser.parse_args()
    base = subprocess.check_output(
        ["git", "-C", str(ROOT), "rev-parse", "--verify", "--end-of-options",
         args.wallet_base + "^{commit}"], text=True).strip()
    if base != args.wallet_base:
        parser.error("--wallet-base must be a full Wallet commit SHA")
    provenance, pair = update(ROOT / "rust/vendor", args.source_repo, args.revision,
                              ROOT / "artifacts/vault-sdk-update", args.wallet_base)
    print(json.dumps({"source_revision": provenance["source_revision"],
                      "host_files": len(pair["host_sha256"]),
                      "files": len(provenance["files"])}, indent=2))


if __name__ == "__main__":
    main()
