#!/usr/bin/env python3
"""Refresh the Vault SDK, test signer, E2E pins and Wallet fixtures together."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from verify_vault_sdk import (CRATES, FILES, INVENTORY, PINS, ROOT, checked_path, git_files,
                              inventory, verify)


PARITY_SCRIPT = "scripts/check-wallet-parity.py"


# Files the parity check reads. Only these are exported to its sandbox.
VAULT_INPUTS = (PARITY_SCRIPT, "fixtures/support-matrix/v1.json", "docs/wallet-parity.json")
WALLET_INPUTS = ("test/fixtures/signer_capabilities.json", "rust/src/wallet/signer_capability.rs",
                 "rust/src/wallet/vault/support_matrix.rs", "rust/src/wallet/sync/send.rs",
                 "rust/src/wallet/vault/fixtures/support-matrix/v1.json")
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


MANAGED = ("rust/Cargo.toml", "rust/Cargo.lock", *PINS, INVENTORY, *FILES)


def require_clean(wallet, base):
    head = subprocess.check_output(["git", "-C", wallet, "rev-parse", "HEAD"], text=True).strip()
    if head != base:
        raise ValueError("--wallet-base must be the full current Wallet HEAD")
    if subprocess.run(["git", "-C", wallet, "diff", "--quiet", "HEAD", "--", *MANAGED]).returncode:
        raise ValueError("Commit or restore local SDK, lock or fixture edits before refreshing")


def resolve_lock(wallet, staged):
    # Resolve against the existing lock without touching Wallet or building any code.
    # Cargo also needs the path dependency and a target for each package.
    for crate in ("rust", "tools/rust-bridge-guard"):
        lib = staged / crate / "src/lib.rs"
        lib.parent.mkdir(parents=True, exist_ok=True)
        lib.touch()
    guard = "tools/rust-bridge-guard/Cargo.toml"
    (staged / guard).write_bytes((wallet / guard).read_bytes())
    subprocess.run(["cargo", "tree", "--depth", "0"], cwd=staged / "rust",
                   stdout=subprocess.DEVNULL, check=True)


def replace_pins(data, keys, current, revision):
    """Edit only the inline SDK entries or commit lines, preserving comments and line endings."""
    lines = data.splitlines(keepends=True)
    for index, line in enumerate(lines):
        if line.partition(b"=")[0].strip().decode() in keys:
            lines[index] = line.replace(current.encode(), revision.encode(), 1)
    return b"".join(lines)


def update(wallet, source_repo, revision, wallet_base):
    require_clean(wallet, wallet_base)
    current = verify(wallet)
    check_wallet_parity(source_repo, revision, wallet, wallet_base)
    source = git_files(source_repo, revision, FILES.values())
    files = {path: source[remote] for path, remote in FILES.items()}
    files[INVENTORY] = (json.dumps(inventory(revision, files), indent=2, sort_keys=True) + "\n").encode()
    before = {path: checked_path(wallet, path).read_bytes() for path in MANAGED}
    files["rust/Cargo.lock"] = before["rust/Cargo.lock"]
    files["rust/Cargo.toml"] = replace_pins(before["rust/Cargo.toml"], CRATES, current, revision)
    for path in PINS:
        files[path] = replace_pins(before[path], {"commit"}, current, revision)

    with tempfile.TemporaryDirectory(prefix="vault-sdk-") as directory:
        staged = Path(directory)
        for path, data in files.items():
            target = staged / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        resolve_lock(wallet, staged)
        verify(staged, source_repo, revision)
        require_clean(wallet, wallet_base)
        written = []
        try:
            for path, old in before.items():
                data = (staged / path).read_bytes()
                if old != data:
                    target = checked_path(wallet, path)
                    written.append(path)
                    target.write_bytes(data)
        except BaseException:
            for path in reversed(written):
                (wallet / path).write_bytes(before[path])
            raise
    return revision


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-repo", required=True, type=Path)
    parser.add_argument("--revision", required=True, help="Full approved Vault commit SHA")
    parser.add_argument("--wallet-base", required=True, help="Full current Wallet commit SHA")
    args = parser.parse_args()
    update(ROOT, args.source_repo, args.revision, args.wallet_base)
    print(f"Updated Vault SDK to {args.revision}")


if __name__ == "__main__":
    main()
