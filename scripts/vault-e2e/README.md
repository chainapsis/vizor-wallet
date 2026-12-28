# Wallet and Vault host E2E

Use a trusted Vault checkout containing the v2 simulator with network selection,
voting delegation and verify_address. Both clean and edited trees work in local
mode. Use only synthetic data. Avoid recording frames, reviews or addresses.

```sh
scripts/vault-e2e/run.sh --local-vault "$VAULT" --png
scripts/vault-e2e/run.sh --local-vault "$VAULT" -- parity::send_to_tex
scripts/vault-e2e/simulator.sh --local-vault "$VAULT"
scripts/vault-e2e/run.sh --local-vault "$VAULT" --flutter
scripts/vault-e2e/run.sh --local-vault "$VAULT" --ffi
```

The first command runs the parity and negative tests, including both networks,
through the real mobile ABI. The helper decodes native simulator PNGs and
independently checks the QR bytes rendered by the host. Without --png the
local bridge exchanges each frame as a JSON array of byte values. The optical
helper uses length-prefixed binary packets. Sapling-funded cases require the
standard proving parameters in SAPLING_PARAMS_DIR or ~/.zcash-params.

simulator.sh runs the smaller account, fixed-vector and dynamic payment suite.
--flutter renders the shared smoke set at 360 logical pixels and DPR 2 with
Wallet's production whole-pixel encoder and painter and Vault's matrix painter.
--ffi loads the Wallet Rust library from a host build and exchanges QR frames
via a temporary loopback vault-sim serve process. It checks transport completion.
The parity lane separately checks signature acceptance and mock broadcast.

Local runs print MODE=LOCAL_DEV. The simulator cache uses HEAD, the combined
tracked diff and non-ignored untracked content. Each source key gets its
own Cargo target outside the checkout. Same-key callers share an install lock.
A missing or mismatched vault-sim.sha256 triggers a rebuild. Symlinked entries
are rejected. This checksum detects corruption, not malicious replacement of
both files. Run python3 -B scripts/vault-e2e/test_cache_key.py from Wallet to
test the cache without building Vault.
Change VIZOR_VAULT_E2E_CACHE for a fresh cache (for example after toolchain
changes). No pin files are rewritten. Unflagged runs require the clean simulator
pin and build in release mode. Older pins may lack the v2 extensions. Use the
local path until a compatible pin is published. There is no automatic fallback.
--legacy explicitly selects the historical v1 case-allowlist tests using
vault-peer.pin, without the mobile-only scenarios.
