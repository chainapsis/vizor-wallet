#!/usr/bin/env python3
"""Verify the runtime SDK and the paired host-only signer against one Vault revision."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import tomllib

from vault_lock_drift import check_lock_drift


def digest(data):
    return hashlib.sha256(data).hexdigest()


def checked_path(root, relative):
    if not isinstance(relative, str) or not relative:
        raise ValueError("Unsafe SDK path")
    parts = PurePosixPath(relative)
    if parts.is_absolute() or ".." in parts.parts or "\\" in relative or str(parts) != relative:
        raise ValueError("Unsafe SDK path: " + relative)
    path = root / relative
    path.resolve().relative_to(root.resolve())
    for item in (path, *path.parents):
        if item == root.parent:
            break
        if item.is_symlink():
            raise ValueError("SDK symlink is not supported: " + relative)
    return path


def read_json(path):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("Duplicate SDK JSON key: " + key)
            result[key] = value
        return result
    return json.loads(path.read_text(), object_pairs_hook=unique)


def git_files(repo, revision, paths=None):
    if re.fullmatch(r"[0-9a-f]{40}", revision) is None:
        raise ValueError("Use an immutable full Git revision")
    git = ["git", "-C", str(repo)]
    if subprocess.check_output(git + ["cat-file", "-t", revision]).strip() != b"commit":
        raise ValueError("The SDK revision must be a commit")
    output = subprocess.check_output(git + ["ls-tree", "-rz", revision])
    tree = {}
    for record in output.split(b"\0"):
        if not record:
            continue
        metadata, filename = record.split(b"\t", 1)
        mode, kind, oid = metadata.split()
        tree[filename.decode()] = (mode, kind, oid)
    if paths is None:
        return tree
    missing = set(paths) - tree.keys()
    if missing:
        raise ValueError("Missing Vault inputs: " + ", ".join(sorted(missing)))
    result = {}
    process = subprocess.Popen(["git", "-C", str(repo), "cat-file", "--batch"],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        for path in sorted(paths):
            mode, kind, oid = tree[path]
            if mode not in (b"100644", b"100755") or kind != b"blob":
                raise ValueError("Not a regular SDK source file: " + path)
            process.stdin.write(oid + b"\n")
            process.stdin.flush()
            actual_oid, actual_kind, size = process.stdout.readline().split()
            if actual_oid != oid or actual_kind != b"blob":
                raise ValueError("Unexpected Git object for " + path)
            data = process.stdout.read(int(size))
            if len(data) != int(size) or process.stdout.read(1) != b"\n":
                raise ValueError("Truncated Git object for " + path)
            result[path] = data
    finally:
        process.stdin.close()
        process.stdout.close()
        process.wait()
    if process.returncode:
        raise ValueError("Git source extraction failed")
    return result


ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = "https://github.com/chainapsis/vizor-vault.git"
CRATES = {"vizor-vault-core": "dependencies", "vizor-vault-protocol": "dependencies",
          "vizor-vault-store": "dev-dependencies"}
HYBRID = "vizor-vault-hybrid"
PINS = ("scripts/vault-e2e/vault-peer.pin", "scripts/vault-e2e/vault-simulator.pin")
INVENTORY = "scripts/vault-sdk-files.json"
# Only files read directly by Wallet's tests, plus the upstream attribution.
FILES = {f"rust/src/wallet/vault/{path}": path for path in (
    "fixtures/mobile/response-limits.json",
    "fixtures/hash-domains-v1/adapter-contracts/ordinary-send-review.json",
    "fixtures/hash-domains-v1/adapter-contracts/batch-review.json",
    "fixtures/hash-domains-v1/adapter-contracts/voting-review.json",
    "fixtures/hash-domains-v1/adapter-contracts/coin-round-review.json",
    "fixtures/support-matrix/v1.json",
    "fixtures/signing-round-v1/testnet/base-independent-two-round/members/000-original.pczt",
    "fixtures/signing-round-v1/testnet/base-independent-two-round/members/001-original.pczt",
)}
FILES["third_party/vizor-vault/VOTING-CIRCUITS-LICENSE-MIT"] = (
    "crates/vizor-vault-core/src/governance/VOTING-CIRCUITS-LICENSE-MIT")


def inventory(revision, files):
    return {"revision": revision, "sha256": {path: digest(files[path]) for path in FILES}}


def sdk_revision(manifest, lock):
    cargo = tomllib.loads(manifest)
    packages = tomllib.loads(lock)["package"]
    for table in (cargo, *cargo.get("target", {}).values()):
        for section in ("dependencies", "build-dependencies"):
            for name, spec in table.get(section, {}).items():
                package = spec.get("package", name) if isinstance(spec, dict) else name
                if package == "vizor-vault-store":
                    raise ValueError("vizor-vault-store is dev-only")
    revisions = set()
    for name, section in CRATES.items():
        spec = cargo.get(section, {}).get(name)
        if not isinstance(spec, dict) or spec.get("git") != REPOSITORY or "path" in spec:
            raise ValueError(f"{name} must use {REPOSITORY} in [{section}]")
        if name == "vizor-vault-store" and "test-authorization" not in spec.get("features", []):
            raise ValueError("The dev signer requires test-authorization")
        rev = spec.get("rev")
        if not isinstance(rev, str) or not re.fullmatch("[0-9a-f]{40}", rev):
            raise ValueError(f"{name} requires a full commit SHA")
        sources = [p.get("source") for p in packages if p["name"] == name]
        if sources != [f"git+{REPOSITORY}?rev={rev}#{rev}"]:
            raise ValueError(f"{name} needs exactly one matching Git pin in Cargo.lock")
        revisions.add(rev)
    if len(revisions) != 1:
        raise ValueError("Vault SDK crates pin different revisions")
    revision = revisions.pop()
    # Hybrid is a transitive SDK workspace member, not a direct Wallet dependency.
    sources = [p.get("source") for p in packages if p["name"] == HYBRID]
    if sources != [f"git+{REPOSITORY}?rev={revision}#{revision}"]:
        raise ValueError(f"{HYBRID} needs exactly one matching Git pin in Cargo.lock")
    return revision


def verify(root=ROOT, source_repo=None, revision=None):
    lock = (root / "rust/Cargo.lock").read_text()
    actual = sdk_revision((root / "rust/Cargo.toml").read_text(), lock)
    if revision is not None and actual != revision:
        raise ValueError(f"Expected SDK {revision}, found {actual}")
    for name in PINS:
        pin = (root / name).read_text().splitlines()
        if [line for line in pin if line.startswith("commit=")] != ["commit=" + actual]:
            raise ValueError(f"{name} does not match SDK {actual}")
        if name == PINS[0] and [line for line in pin if line.startswith("repository=")] != ["repository=" + REPOSITORY]:
            raise ValueError(f"Unexpected peer repository in {name}")
    files = {path: checked_path(root, path).read_bytes() for path in FILES}
    recorded = read_json(root / INVENTORY)
    if recorded != inventory(actual, files):
        for path, data in files.items():
            if recorded.get("sha256", {}).get(path) != digest(data):
                raise ValueError("Vault file hash mismatch: " + path)
        raise ValueError("Vault file inventory or revision differs")
    if source_repo is not None:
        upstream = git_files(source_repo, actual, {*FILES.values(), "Cargo.lock"})
        for path, source in FILES.items():
            if files[path] != upstream[source]:
                raise ValueError("Vault source mismatch: " + path)
        check_locks(upstream["Cargo.lock"].decode(), lock, actual)
    return actual


def check_locks(vault_lock, wallet_lock, revision):
    # sdk_revision validates the SDK sources first. Cargo records these
    # exact Git packages as local workspace members in Vault's own lock.
    source = f"git+{REPOSITORY}?rev={revision}#{revision}"
    return check_lock_drift(vault_lock, wallet_lock, sdk_sources=dict.fromkeys((*CRATES, HYBRID), source))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-repo", type=Path, help="Also compare files and locks against Vault Git objects")
    parser.add_argument("--revision", help="Expected full Vault commit SHA")
    args = parser.parse_args()
    revision = verify(ROOT, args.source_repo, args.revision)
    print(f"Verified Vault SDK, E2E pins and {len(FILES)} files at {revision}")


if __name__ == "__main__":
    main()
