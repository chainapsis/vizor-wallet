#!/usr/bin/env python3
"""Verify the runtime SDK and the paired host-only signer against one Vault revision."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tomllib

from vault_lock_drift import check_lock_drift, report_peer_pin


def digest(data):
    return hashlib.sha256(data).hexdigest()


SDK_PREFIXES = ("crates/vault-core/", "crates/vault-protocol/")
SOURCE_PREFIXES = tuple(prefix + "src/" for prefix in SDK_PREFIXES)
SOURCE_FILES = {prefix + "Cargo.toml" for prefix in SDK_PREFIXES}
WRAPPERS = {"PROVENANCE.json"}
OPTIONAL_WRAPPERS = {"PAIRING.json"}


def license_path(path):
    name = PurePosixPath(path).name.upper()
    parent = PurePosixPath(path).parent.as_posix()
    return parent in {".", "crates/vault-core", "crates/vault-protocol"} and any(
        name == token or name.startswith(tuple(token + suffix for suffix in ("-", "_", ".")))
        for token in ("LICENSE", "LICENCE", "COPYING")
    )


def runtime_path(path):
    return (path.startswith(SOURCE_PREFIXES)
            or path in SOURCE_FILES or license_path(path))


def source_paths(tree):
    required = SOURCE_FILES | {prefix + "src/lib.rs" for prefix in SDK_PREFIXES}
    if not required <= set(tree):
        raise ValueError("Missing canonical runtime SDK source")
    return {path for path in tree if runtime_path(path)}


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


def package_fields(cargo):
    section = cargo.split("[workspace.package]\n", 1)[1].split("\n[", 1)[0]
    fields = {}
    for name in ("version", "edition", "rust-version", "publish", "license"):
        value = re.search(r"^" + re.escape(name) + r"\s*=\s*(.+)$", section, re.M)
        if value is None:
            raise ValueError("Missing workspace package field: " + name)
        fields[name] = json.loads(value.group(1))
    return fields


def workspace_dependencies(cargo):
    return tomllib.loads(cargo).get("workspace", {}).get("dependencies", {})


# Wallet and the packaged SDK exchange these types directly. Cargo cannot
# unify their exact prerelease requirements without a manifest adjustment.
# Only translate the known Vault pin, never an unknown future revision.
WALLET_SDK_PINS = {
    **{"zakura-" + name: ("=7.0.0", "=7.0.1-rc.3") for name in (
        "address", "halo2-poseidon", "keys", "note-encryption", "orchard",
        "pasta-curves", "primitives", "protocol", "sapling-crypto",
        "sinsemilla", "transparent",
    )},
    "zakura-one-time-ivk": ("=0.2.0-rc.3", "=0.2.0-rc.7"),
    "zakura-pczt": ("=0.2.0-rc.3", "=0.2.0-rc.9"),
    "zakura-pq-keys": ("=0.2.0-rc.3", "=0.2.0-rc.11"),
}


def inherited_dependency(name, member, shared):
    """Write one `workspace = true` entry the way Cargo resolves it."""
    if name not in shared:
        raise ValueError("Missing workspace dependency: " + name)
    spec = shared[name]
    spec = {"version": spec} if isinstance(spec, str) else dict(spec)
    # Anything else (path, git, optional) would change meaning outside the workspace.
    if (not set(spec) <= {"package", "version", "default-features", "features"}
            or not set(member) <= {"workspace", "default-features", "features"}
            or "version" not in spec):
        raise ValueError("Unsupported workspace dependency: " + name)
    pins = WALLET_SDK_PINS.get(spec.get("package", name))
    if pins and spec["version"] == pins[0]:
        spec["version"] = pins[1]
    if member.get("default-features") is True:
        spec.pop("default-features", None)
    elif member.get("default-features") is False and spec.get("default-features", True):
        raise ValueError("Member cannot disable inherited default features: " + name)
    features = list(dict.fromkeys(spec.pop("features", []) + member.get("features", [])))
    if features:
        spec["features"] = features
    if set(spec) == {"version"}:
        return name + " = " + json.dumps(spec["version"])
    order = ("package", "version", "default-features", "features")
    return name + " = { " + ", ".join(
        key + " = " + json.dumps(spec[key]) for key in order if key in spec) + " }"


def expand_manifest(data, fields, dependencies):
    text = data.decode("utf-8")
    for name, value in fields.items():
        text, count = re.subn(
            r"^" + re.escape(name) + r"\.workspace\s*=\s*true$",
            lambda _: name + " = " + json.dumps(value), text, flags=re.M,
        )
        if count != 1:
            raise ValueError("Unexpected manifest inheritance: " + name)
    text = re.sub(
        r"^([A-Za-z0-9_-]+) = (\{[^{}]*\bworkspace\s*=\s*true\b[^{}]*\})$",
        lambda match: inherited_dependency(
            match.group(1), tomllib.loads("entry = " + match.group(2))["entry"], dependencies),
        text, flags=re.M,
    )
    if re.search(r"workspace\s*=\s*true", text):
        raise ValueError("Unrecognized workspace inheritance")
    return text.encode("utf-8")


def git_files(repo, revision, paths=None):
    if re.fullmatch(r"[0-9a-f]{40}", revision) is None:
        raise ValueError("Use an immutable full Git revision")
    output = subprocess.check_output(["git", "-C", str(repo), "ls-tree", "-rz", revision])
    tree = {}
    for record in output.split(b"\0"):
        if not record:
            continue
        metadata, filename = record.split(b"\t", 1)
        mode, kind, oid = metadata.split()
        tree[filename.decode()] = (mode, kind, oid)
    if paths is None:
        return tree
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


def verify_inventory(root, source_repo=None, revision=None):
    provenance = read_json(checked_path(root, "PROVENANCE.json"))
    fields = {"schema", "source_repository", "source_revision", "source_tree",
              "declared_license", "package_fields", "files", "selection"}
    if set(provenance) != fields or provenance["schema"] != "vizor.offline-validation-snapshot.v2":
        raise ValueError("Unsupported SDK provenance schema")
    if provenance["selection"] != "runtime":
        raise ValueError("Only the runtime SDK selection is supported")
    if provenance["source_repository"] != "chainapsis/vizor-vault":
        raise ValueError("Unexpected SDK source repository")
    if provenance["declared_license"] != provenance["package_fields"]["license"]:
        raise ValueError("SDK license differs from package fields")
    for name in ("source_revision", "source_tree"):
        if re.fullmatch(r"[0-9a-f]{40}", provenance[name]) is None:
            raise ValueError("Use immutable SDK source identities")
    if revision is not None and revision != provenance["source_revision"]:
        raise ValueError("Requested Vault revision differs from recorded SDK revision")
    if source_repo is not None and revision is None:
        raise ValueError("Supply --revision with --source-repo for integration verification")
    expected = provenance["files"]
    source_paths(expected)
    for relative, record in expected.items():
        if not runtime_path(relative):
            raise ValueError("Unexpected SDK source path: " + relative)
        if set(record) != {"bytes", "sha256", "source_sha256", "transform"}:
            raise ValueError("Unsupported SDK source record: " + relative)
        for name in ("sha256", "source_sha256"):
            if re.fullmatch(r"[0-9a-f]{64}", record[name]) is None:
                raise ValueError("Invalid SDK digest: " + relative)
        data = checked_path(root, relative).read_bytes()
        if type(record["bytes"]) is not int or len(data) != record["bytes"] or digest(data) != record["sha256"]:
            raise ValueError("SDK hash/size mismatch: " + relative)
        manifest = relative in {prefix + "Cargo.toml" for prefix in SDK_PREFIXES}
        transform = "standalone-package-fields" if manifest else "identity"
        if record["transform"] != transform:
            raise ValueError("Unexpected SDK transform: " + relative)
        if transform == "identity" and record["sha256"] != record["source_sha256"]:
            raise ValueError("SDK identity hash mismatch: " + relative)
    actual = set()
    for path in root.rglob("*"):
        if path.is_symlink():
            raise ValueError("SDK symlink is not supported")
        if path.is_file():
            actual.add(path.relative_to(root).as_posix())
    allowed = set(expected) | WRAPPERS | (actual & OPTIONAL_WRAPPERS)
    if actual != allowed:
        raise ValueError("SDK inventory differs: " + repr(sorted(actual ^ allowed)))
    if source_repo is not None:
        tree = git_files(source_repo, revision)
        if source_paths(tree) != set(expected):
            raise ValueError("SDK source inventory differs")
        sources = git_files(source_repo, revision, set(expected) | {"Cargo.toml"})
        cargo = sources.pop("Cargo.toml").decode()
        if package_fields(cargo) != provenance["package_fields"]:
            raise ValueError("SDK package fields differ from source")
        dependencies = workspace_dependencies(cargo)
        for relative, record in expected.items():
            data = sources[relative]
            if digest(data) != record["source_sha256"]:
                raise ValueError("SDK source hash mismatch: " + relative)
            if record["transform"] == "standalone-package-fields":
                data = expand_manifest(data, provenance["package_fields"], dependencies)
            if data != checked_path(root, relative).read_bytes():
                raise ValueError("SDK source/transform mismatch: " + relative)
        source_tree = subprocess.check_output(["git", "-C", str(source_repo), "rev-parse",
                                              revision + "^{tree}"], text=True).strip()
        if source_tree != provenance["source_tree"]:
            raise ValueError("SDK source tree mismatch")
    return provenance


HOST_PREFIXES = ("crates/vault-store/src/",)
HOST_MANIFESTS = {"crates/vault-store/Cargo.toml"}
HOST_FIXTURES = {
    "fixtures/mobile/response-limits.json",
    "fixtures/mobile/response-schedules.json",
    "fixtures/hash-domains-v1/adapter-contracts/ordinary-send-review.json",
    "fixtures/hash-domains-v1/adapter-contracts/batch-review.json",
    "fixtures/hash-domains-v1/adapter-contracts/voting-review.json",
    "fixtures/hash-domains-v1/adapter-contracts/coin-round-review.json",
    "fixtures/hash-domains-v1/adapter-contracts/response-metadata.json",
    "fixtures/support-matrix/v1.json",
    "fixtures/signing-round-v1/testnet/base-independent-two-round/members/000-original.pczt",
    "fixtures/signing-round-v1/testnet/base-independent-two-round/members/001-original.pczt",
    "fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt",
}
PAIR_SCHEMA = "vizor.wallet.vault-source-pair.v2"


def host_paths(tree):
    required = HOST_MANIFESTS | HOST_FIXTURES | {prefix + "lib.rs" for prefix in HOST_PREFIXES}
    if not required <= set(tree):
        raise ValueError("Incomplete host signer source")
    return HOST_MANIFESTS | HOST_FIXTURES | {p for p in tree if p.startswith(HOST_PREFIXES)}


def host_files(repo, revision, fields):
    paths = host_paths(git_files(repo, revision))
    files = git_files(repo, revision, paths | {"Cargo.toml"})
    dependencies = workspace_dependencies(files.pop("Cargo.toml").decode())
    for path in HOST_MANIFESTS:
        # Use only the library sections. Upstream tests and examples are not packaged.
        manifest, marker, tail = files[path].partition(b"\n[dev-dependencies]\n")
        sections = re.findall(rb"^\[.*$", tail, re.M)
        if not marker or any(section not in (b"[lints.rust]", b"[[example]]") for section in sections):
            raise ValueError("Unexpected host manifest: " + path)
        manifest = expand_manifest(manifest, fields, dependencies)
        for crate in (b"vault-core", b"vault-protocol"):
            original = b'path = "../' + crate + b'"'
            if manifest.count(original) != 1:
                raise ValueError("Unexpected runtime SDK dependency in " + path)
            manifest = manifest.replace(original, b'path = "../../../vault/crates/' + crate + b'"')
        files[path] = manifest
    return files


def verify_recorded_pair(vendor, source_repo=None, revision=None):
    """Protect the existing files even when the next SDK has a different layout."""
    runtime = verify_inventory(vendor, source_repo, revision)
    pair = read_json(checked_path(vendor, "PAIRING.json"))
    if (set(pair) != {"schema", "source_revision", "source_repository", "wallet_base", "host_sha256"}
            or pair["schema"] != PAIR_SCHEMA or pair["source_revision"] != runtime["source_revision"]
            or pair["source_repository"] != runtime["source_repository"]
            or not re.fullmatch(r"[0-9a-f]{40}", pair["wallet_base"])):
        raise ValueError("Wallet and Vault source pairing mismatch")
    host = vendor.with_name("vault-host")
    if host.is_symlink():
        raise ValueError("Host signer symlink is not supported")
    expected = pair["host_sha256"]
    actual = set()
    for path in host.rglob("*"):
        if path.is_symlink():
            raise ValueError("Host signer symlink is not supported")
        if path.is_file() and path != host / "README.md":
            actual.add(path.relative_to(host).as_posix())
    if actual != set(expected):
        raise ValueError("Host signer inventory differs: " + repr(sorted(actual ^ set(expected))))
    for relative, checksum in expected.items():
        if digest(checked_path(host, relative).read_bytes()) != checksum:
            raise ValueError("Host signer hash mismatch: " + relative)
    return runtime, pair


def verify_pair(vendor, source_repo=None, revision=None):
    runtime, pair = verify_recorded_pair(vendor, source_repo, revision)
    actual = set(pair["host_sha256"])
    if host_paths(actual) != actual:
        raise ValueError("Unexpected host signer path")
    if source_repo is not None:
        host = vendor.with_name("vault-host")
        sources = host_files(source_repo, revision, runtime["package_fields"])
        if set(sources) != actual:
            raise ValueError("Host signer source inventory differs: " + repr(sorted(actual ^ set(sources))))
        for relative, data in sources.items():
            if data != checked_path(host, relative).read_bytes():
                raise ValueError("Host signer source mismatch: " + relative)
    return runtime, pair


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vendor", type=Path, default=Path(__file__).resolve().parents[1] / "rust/vendor/vault")
    parser.add_argument("--source-repo", type=Path, help="Also compare exact immutable Git source/manifest transforms")
    parser.add_argument("--revision", help="Expected full Vault commit SHA, required with --source-repo")
    args = parser.parse_args()
    provenance, pair = verify_pair(args.vendor, args.source_repo, args.revision)
    report_peer_pin(provenance["source_revision"], args.source_repo)
    lock_differences = None
    if args.source_repo is None:
        print("Cargo.lock comparison skipped: it needs --source-repo and --revision", file=sys.stderr)
    else:
        vault_lock = git_files(args.source_repo, args.revision, {"Cargo.lock"})["Cargo.lock"]
        # rust/vendor/vault -> rust/Cargo.lock
        lock_differences = check_lock_drift(
            vault_lock.decode(), (args.vendor.resolve().parents[1] / "Cargo.lock").read_text())
    print(json.dumps({"source_revision": provenance["source_revision"],
                      "files": len(provenance["files"]),
                      "host_files": len(pair["host_sha256"]),
                      "wallet_base": pair["wallet_base"],
                      "source_compared": args.source_repo is not None,
                      "allowlisted_lock_differences": lock_differences,
                      "source_tree": provenance["source_tree"],
                      "selection": provenance["selection"]}, indent=2))


if __name__ == "__main__":
    main()
