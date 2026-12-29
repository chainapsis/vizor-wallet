"""Compare the Vault and Wallet Cargo.lock files."""
import json
from pathlib import Path
import tomllib

ALLOWLIST_SCHEMA = "vizor.wallet.vault-lock-drift.v1"
CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"
SCRIPTS = Path(__file__).resolve().parent
ALLOWLIST = SCRIPTS / "vault-lock-drift.json"


def lock_packages(text, sdk_sources=None):
    """Map each package name to every (version, source) the lock resolves."""
    packages = {}
    for package in tomllib.loads(text)["package"]:
        version, source = package["version"], package.get("source", "path")
        if sdk_sources and source == sdk_sources.get(package["name"]):
            source = "path"
        identity = version if source == CRATES_IO else version + " " + source
        packages.setdefault(package["name"], set()).add(identity)
    return packages


def lock_differences(vault_lock, wallet_lock, sdk_sources=None):
    vault, wallet = lock_packages(vault_lock), lock_packages(wallet_lock, sdk_sources)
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


def check_lock_drift(vault_lock, wallet_lock, allowlist=ALLOWLIST, *, sdk_sources=None):
    """Fail unless the allowlist records exactly the differences between both locks."""
    found = lock_differences(vault_lock, wallet_lock, sdk_sources)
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
