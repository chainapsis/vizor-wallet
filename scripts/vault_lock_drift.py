"""Compare the Vault and Wallet Cargo.lock files and report the E2E peer pin drift."""
import json
from pathlib import Path
import re
import subprocess
import sys
import tomllib

ALLOWLIST_SCHEMA = "vizor.wallet.vault-lock-drift.v1"
CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"
SCRIPTS = Path(__file__).resolve().parent
ALLOWLIST = SCRIPTS / "vault-lock-drift.json"
PEER_PIN = SCRIPTS / "vault-e2e/vault-peer.pin"


def lock_packages(text):
    """Map each package name to every (version, source) the lock resolves."""
    packages = {}
    for package in tomllib.loads(text)["package"]:
        version, source = package["version"], package.get("source", "path")
        identity = version if source == CRATES_IO else version + " " + source
        packages.setdefault(package["name"], set()).add(identity)
    return packages


def lock_differences(vault_lock, wallet_lock):
    vault, wallet = lock_packages(vault_lock), lock_packages(wallet_lock)
    return {name: {"vault_only": sorted(vault[name] - wallet[name]),
                   "wallet_only": sorted(wallet[name] - vault[name])}
            for name in sorted(vault.keys() & wallet.keys()) if vault[name] != wallet[name]}


def read_allowlist(path):
    def unique(pairs):
        result = dict(pairs)
        if len(result) != len(pairs):
            raise ValueError("Duplicate lock drift allowlist key")
        return result
    data = json.loads(Path(path).read_text(), object_pairs_hook=unique)
    if set(data) != {"schema", "packages"} or data["schema"] != ALLOWLIST_SCHEMA:
        raise ValueError("Unsupported lock drift allowlist schema")
    for name, entry in data["packages"].items():
        if (set(entry) != {"vault_only", "wallet_only", "reason"}
                or not isinstance(entry["reason"], str) or not entry["reason"].strip()):
            raise ValueError("Lock drift allowlist entry needs versions and a reason: " + name)
    return data["packages"]


def check_lock_drift(vault_lock, wallet_lock, allowlist=ALLOWLIST):
    """Fail unless the allowlist records exactly the differences between both locks."""
    found = lock_differences(vault_lock, wallet_lock)
    recorded = {name: {side: entry[side] for side in ("vault_only", "wallet_only")}
                for name, entry in read_allowlist(allowlist).items()}
    problems = []
    for name in sorted(found.keys() | recorded.keys()):
        if name not in found:
            problems.append(name + ": listed difference no longer exists; remove the entry")
        elif found[name] != recorded.get(name):
            label = "differs from its entry" if name in recorded else "unlisted"
            problems.append(name + ": " + label + " " + json.dumps(found[name]))
    if problems:
        raise ValueError("Vault and Wallet Cargo.lock drift (" + str(allowlist) + "):\n  "
                         + "\n  ".join(problems))
    return len(found)


def peer_pin_drift(sdk_revision, source_repo=None, pin=PEER_PIN):
    """Describe how the E2E peer commit differs from the SDK commit. Never fails on drift."""
    match = re.search(r"^commit=([0-9a-f]{40})$", Path(pin).read_text(), re.M)
    if match is None:
        raise ValueError("E2E peer pin needs a full commit SHA")
    peer = match.group(1)
    head = "SDK " + sdk_revision + ", E2E peer " + peer
    if peer == sdk_revision:
        return "Vault peer pin: no drift (" + head + ")"
    message = "Vault peer pin: DRIFT (" + head + ")"
    if source_repo is None:
        return message
    counts = subprocess.run(
        ["git", "-C", str(source_repo), "rev-list", "--left-right", "--count",
         sdk_revision + "..." + peer], capture_output=True, text=True)
    if counts.returncode:
        return message + "; commit counts unavailable in " + str(source_repo)
    sdk_only, peer_only = counts.stdout.split()
    return message + "; " + sdk_only + " SDK-only and " + peer_only + " peer-only commits"


def report_peer_pin(sdk_revision, source_repo=None):
    print(peer_pin_drift(sdk_revision, source_repo), file=sys.stderr)
