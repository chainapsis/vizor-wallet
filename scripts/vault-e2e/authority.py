"""The authority boundary of the external peer tests.

Usage: authority.py <wallet-root> <vault-peer-checkout>

- The simulator uses vizor-vault-mobile without test authorization. Only the
  historical v1 test host enables test-authorization.
- Wallet's product graph has neither vizor-vault-store nor test-authorization.
- Wallet's supervisor tests never call an in-process signer. Wallet's dev
  graph still links vizor-vault-store with test-authorization for its separate
  in-process tests, so this checks the supervisor sources instead.
"""
import os
import re
import subprocess as sp
import sys
from pathlib import Path

wallet, vault = Path(sys.argv[1]), Path(sys.argv[2])


def graph(folder, *args):
    return sp.check_output(
        ["cargo", "tree", "--locked", "-e", "normal,build,features", *args],
        cwd=folder,
        text=True,
    )


if not __debug__:
    raise SystemExit("authority checks require assertions")
if os.environ.get("VIZOR_VAULT_SIM"):
    peer = graph(vault, "-p", "vizor-vault-simulator")
    assert "vizor-vault-mobile" in peer and "test-authorization" not in peer and "vizor-vault-test-host" not in peer
else:
    peer = graph(vault, "-p", "vizor-vault-test-host")
    assert 'vizor-vault-store feature "test-authorization"' in peer
assert "test-authorization" not in graph(vault, "-p", "vizor-vault-mobile")
product = graph(wallet / "rust")
assert "vizor-vault-store" not in product and "test-authorization" not in product
assert not re.search(r"qr[-_]signing[-_]bench", peer + product)

peer_sources = wallet / "rust/src/wallet/vault/signing/round_plan/tests/external_peer"
assert (peer_sources / "mod.rs").is_file(), "missing Vault peer test sources"
supervisor = [
    *sorted(peer_sources.rglob("*.rs")),
    wallet / "rust/src/wallet/sync/bonsai/vault/public_funding.rs",
    wallet / "rust/src/wallet/sync/bonsai/vault/external_verify.rs",
]
signer = re.compile(
    r"vault_store|synthetic_signer|synthetic_account_qr|sign_host_request"
    r"|finish_signing_round_authorized"
)
for path in supervisor:
    hits = signer.findall(path.read_text())
    assert not hits, f"{path.name} calls an in-process signer: {hits}"
print("authority: peer signs; Wallet product graph and supervisor sources do not;",
      len(supervisor), "supervisor files")
