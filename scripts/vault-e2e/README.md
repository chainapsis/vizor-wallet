# Wallet and Vault host E2E

## Git SDK

Wallet's `rust/Cargo.toml` pins [Vizor Vault](https://github.com/chainapsis/vizor-vault)
by full commit SHA. The app uses `vizor-vault-core` and `vizor-vault-protocol`.
Only the dev graph links `vizor-vault-store` with `test-authorization` for
synthetic signing. Cargo fetches the public repository directly. A normal
Wallet build needs no sibling Vault checkout.

The SDK uses Apache-2.0. Wallet retains the
[voting-circuits MIT notice](../../third_party/vizor-vault/VOTING-CIRCUITS-LICENSE-MIT)
and only the upstream data read by Wallet tests. These files are listed in
[`vault-sdk-files.json`](../vault-sdk-files.json). The other Wallet fixtures
are independent of the SDK refresh.

Run these checks from Wallet's root with Python 3.11 or later.

```sh
python3 scripts/verify_vault_sdk.py
python3 -m unittest discover -s scripts -p 'test_vault_sdk.py'
python3 scripts/verify_wallet_release.py
```

The first check verifies the manifest, lock, both E2E pins and file hashes.
The release check inspects production Cargo edges across targets. Pass an
unstripped native library to check its symbols too.

For a refresh, set `VAULT` to a trusted Vault clone containing the approved
commit. Commit any Wallet capability or gap changes first. Keep the SDK
inputs clean. Cargo must be able to fetch the same revision from GitHub.

```sh
revision=$(git -C "$VAULT" rev-parse HEAD)
python3 scripts/update_vault_sdk.py --source-repo "$VAULT" --revision "$revision" --wallet-base "$(git rev-parse HEAD)"
python3 scripts/verify_vault_sdk.py --source-repo "$VAULT" --revision "$revision"
scripts/vault-e2e/run.sh
```

The updater runs the selected Vault commit's parity checker on committed
inputs in an isolated interpreter. Its audit hook is best-effort. Only use
reviewed Vault commits. Resolve capability conflicts before refreshing and
review reported support-matrix changes together with Wallet's gap list.

The updater resolves the new lock in a temporary directory and checks the
result before writing. Both source-aware commands compare upstream files and
shared package versions and sources. The three pinned SDK packages correspond
to Vault's workspace members. Other differences must match
[`vault-lock-drift.json`](../vault-lock-drift.json) exactly, with reasons.
Review any changes to this list and the lockfile before committing.

## Simulator modes

Run these from Wallet's root with FVM, Cargo and Python 3.11+. Set `VAULT` to
the root of a trusted local Vizor Vault checkout. This can be a worktree of
[Vault PR 932](https://github.com/chainapsis/vizor-vault/pull/932).

```sh
scripts/vault-e2e/run.sh --vault-mode cli
scripts/vault-e2e/run.sh --vault-mode cli --local-vault "$VAULT"
scripts/vault-e2e/run.sh --vault-mode gui --local-vault "$VAULT"
scripts/vault-e2e/run.sh --vault-mode gui --local-vault "$VAULT" -- vault.connect vault.recovery
```

The dedicated command delegates these cases to the [shared E2E runner](../e2e/README.md#vizor-vault).
`--local-vault DIR` uses that tree directly. Without it, the runner requires
the clean commit in `vault-simulator.pin`. `VIZOR_VAULT_CHECKOUT` only chooses
the clone used to resolve this pin. The current pin predates the GUI, so
provide a GUI-capable checkout for that mode.

- **CLI** runs the Rust simulator over private stdio on Linux or macOS. It
  passes individual binary QR frames and checks the mobile review binding.
- **GUI** requires macOS 14+, Xcode and the Flutter SDK in Vault's
  `app/.fvmrc`. The runner uses `scripts/vault-gui.py` to stage a temporary
  `Vizor Vault Simulator.app` with the real mobile widgets and Rust device.
  A separate background-only bundle drives local gestures, the approval
  slider and the fixture PIN. The offscreen preview draws the input PNG in
  Flutter to avoid a crash in native texture rendering. Vision decodes the
  same pixels through the camera bridge and reads account, address and
  response QRs from the rendered Vault view. This needs no global input,
  screen recording or camera.
  A missing GUI or failed decode fails the run.

Both modes run `authority.py`. Only the external simulator signs. Wallet's
production dependency graph stays free of `vizor-vault-store` and
`test-authorization`. The host test uses real Wallet Flutter bindings,
a disposable imported account and synthetic Testnet funds. The private Rust
fixture checks the reassembled request, captures loopback submissions and
verifies the resulting transactions. Keep all data synthetic. The reports
contain case names, stages and timings. QR frames stay in private pipes.

| Scenario | What the test verifies |
| --- | --- |
| `vault.connect` | Account QR import, identity and receive address ownership. Vault rotates its display address, so both receivers must match the imported external viewing key. |
| `vault.orchard`, `vault.ironwood` | Shielded spend, review, signature acceptance and captured transaction for each funding pool. |
| `vault.bonsai` | Bonsai v7 spend with the full entered multi-receiver address preserved in review. |
| `vault.tex` | One reviewed round for the linked v7 parent and v5 TEX child, including the parent outpoint. |
| `vault.gift-card` | Fresh bearer account generation, address validation and funding signature. The signing request must omit the account FVK and UFVK. Gift link publishing and redemption are outside this fixture. |
| `vault.recovery` | Wrong-network account QR, partial scan cancellation, review rejection, altered signature refusal and successful rescan. The CLI also checks a terminal network mismatch at the signer. |

## Running the peer tests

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

Local runs print MODE=LOCAL_DEV. The CLI simulator cache uses HEAD, the combined
tracked diff and non-ignored untracked content. Each source key gets its
own Cargo target outside the checkout. Same-key callers share an install lock.
A missing or mismatched vault-sim.sha256 triggers a rebuild. Symlinked entries
are rejected. This checksum detects corruption, not malicious replacement of
both files. Run python3 -B scripts/vault-e2e/test_cache_key.py from Wallet to
test the cache without building Vault.
Change VIZOR_VAULT_E2E_CACHE for a fresh cache (for example after toolchain
changes). No pin files are rewritten. Unflagged runs require the clean simulator
pin and build in release mode. There is no automatic fallback to a local checkout.
--legacy explicitly selects the historical v1 case-allowlist tests using
vault-peer.pin, without the mobile-only scenarios.
