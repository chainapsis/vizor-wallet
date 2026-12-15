# Ledger Speculos E2E

Run from the repository root with Docker running. The runner builds a Zcash Nano
S+ ELF and creates one fresh, headless Speculos instance per scenario.

Read [device-app limits](limitations.md) before changing a Ledger product flow.

## Requirements

- Bash, Docker, Git, curl, jq.
- Signing smoke: Cargo and a supported desktop host.
- Flutter E2E: Cargo, `fvm`, base64, gzip; mobile also needs `FLUTTER_DEVICE`.
- Android: an unlocked emulator and Android SDK `platform-tools` (`adb`) on `PATH`.

## Run

```bash
# Build ELF, check emulator startup, then clean up.
scripts/e2e/ledger-speculos-docker.sh smoke

# Export UFVK and sign/finalize a PCZT on the same emulator, without Flutter UI.
scripts/e2e/ledger-speculos-docker.sh signing-smoke

# All default desktop scenarios; macOS windows are hidden by default.
scripts/e2e/ledger-speculos-docker.sh desktop

# One scenario.
VIZOR_LEDGER_E2E_SCENARIO='shields transparent balance with Ledger through Speculos' \
  scripts/e2e/ledger-speculos-docker.sh desktop

# Gift Card UI, four-recipient signing, and fifth-card rejection.
VIZOR_LEDGER_E2E_SCENARIO='creates four gift cards with Ledger through Speculos' \
  scripts/e2e/ledger-speculos-docker.sh desktop

# Mobile; the runner supplies the mobile design-token define.
FLUTTER_DEVICE='<simulator-device-id>' scripts/e2e/ledger-speculos-docker.sh mobile

# Reuse an existing Nano S+ ELF instead of rebuilding it.
VIZOR_LEDGER_SPECULOS_ELF='/absolute/path/zcash-nanosplus.elf' \
  scripts/e2e/ledger-speculos-docker.sh signing-smoke
```

## Environment and results

- App: Zcash 3.10.0, `LedgerHQ/app-zcash` commit
  `2db9d5a900f27074ba19b90a7217dcc4318a5f24`, the build Ledger deployed.
- Official builder and Speculos image digests are pinned in
  [`ledger-speculos-docker.sh`](../../scripts/e2e/ledger-speculos-docker.sh).
  Overrides: `VIZOR_LEDGER_BUILDER_IMAGE`, `VIZOR_LEDGER_SPECULOS_IMAGE`.
- Build: `cargo ledger build nanosplus`, with a Docker volume at `/app/target`.
  Speculos uses `--model nanosp`, headless mode, and its default test seed.
- Both `VIZOR_LEDGER_SPECULOS_UFVK_API_URL` and
  `VIZOR_LEDGER_SPECULOS_SIGNING_API_URL` point to the same dynamic loopback port.
  Existing Flutter runners also accept externally managed endpoints.
- Mobile requires an exact connected iOS simulator or Android emulator ID.
  Android uses device-scoped `adb reverse` for each scenario's loopback port;
  existing mappings are preserved, and the runner removes only its own mapping.
- The printed artifact directory retains `build.log`, scenario logs,
  `results.tsv` (exit codes), `versions.txt`, source, and ELF. Wallet fixture
  paths appear in scenario logs. The runner removes its containers and volume.
- Scenario failures do not stop remaining scenarios; any failure makes the final
  exit code nonzero. Build/startup failures stop immediately.

## Test boundaries

- Signing smoke checks the account public key before any PCZT APDU, rejects a
  mismatched expected key, and then signs/finalizes through the production API.
- Its pre-Ironwood fixture activates NU6.2 and leaves NU6.3/NU7 inactive, so a
  newly added SDK upgrade cannot silently turn this V5 smoke into an unsupported
  future-branch transaction. `VIZOR_LEDGER_SMOKE_ALL_UPGRADES=1` activates every
  upgrade, so the PCZT carries the newest branch (NU8).
- Signing smoke lets the app sign anything by default, so the device decides.
  `VIZOR_LEDGER_SMOKE_APP_POLICY=1` applies Vizor's app-version policy instead:
  with NU8 active, 3.11.3 then gets the update copy naming 3.12.0 before any
  PCZT APDU.
- UFVK export needs a four-second status-screen wait in the Rust harness and
  Flutter import/send scenario. This adds no delay to production UFVK handling.
- The synthetic DB includes a transparent UTXO and completed external/change
  discovery checkpoints (`complete=2`). Preparation checks the production
  shielding-progress API for one shieldable input; it does not run live discovery.
  Its tip sits after NU7, so shielding builds an NU7 transaction, and its trees
  are checkpointed one block below the tip, where anchors are read.
- The desktop Gift Card scenario uses a separate DB with a synthetic Ironwood
  note scanned through the SDK after NU6.3 and before NU7. The real Dart service and Rust proposal reject
  five cards before saving secrets or signing. The UI clamps the count to four,
  then uses production fee estimation, PCZT creation, proof generation, Ledger
  approval, signed-outbox broadcast, and recovery storage to create four cards
  with one transaction. Wallet-path resolution and secure storage are isolated;
  a loopback lightwalletd stub accepts the transaction without chain mining.
- The compatibility canary runs by default; `VIZOR_LEDGER_RUN_ORCHARD_TO_IRONWOOD_CANARY=false`
  skips it. It first signs a synthetic V6 transaction on the NU7 branch with the
  full signer. On 2026-10-29 Zcash 3.10.0 signed it on both NU6.3 and NU7, and
  3.9.4 rejected it on both. It then runs Immediate migration through the real
  Dart service on a separate DB, with an Orchard note scanned through the SDK
  before NU6.3. The plan, the Rust PCZT and its Ledger signer view, the compact
  signature, proofs and broadcast are production code; a loopback lightwalletd
  stub accepts the transaction.
- Voting builds two real SDK `PreparedDelegationBundle::keystone_request`
  requests from synthetic eligible Ironwood notes. It verifies the zero-value
  foreign-hotkey output, then signs the SDK-redacted bytes through the production
  desktop/mobile signer. Ledger-only SDK compatibility enables account-OVK
  recovery and printable ASCII memos; software/Keystone retain SDK defaults.
  This covers SDK setup/request generation and device signing, not snapshot
  discovery, PIR/proving, vote-session orchestration or chain submission.
- Saved signing contexts are reused unchanged; enabling output review does not
  repair an old failed PCZT. Account-OVK holders can recover the hotkey output
  and memo from published effects when Ledger output review is enabled.
- Mobile Send rejects the first review on the emulated device, retries from
  the approval step, and checks that PCZT creation and proving run only once.
- The mobile TEX proof-failure case injects a failure after the first device
  signature while the second request is in support validation. It exercises
  production cancellation and device reselection, retains the first signature,
  and completes native checkpointing and both broadcasts after one retry.
- Speculos validates device-app/APDU behavior, not physical USB/Bluetooth or
  production broadcast. Externally managed mobile endpoints need their own
  forwarding; the Docker runner keeps APIs on host loopback, not the LAN.
- Custom images/ELFs and other host architectures require separate validation.

### Desktop voting through final tally

Run `scripts/e2e/ledger-speculos-docker.sh voting-tally` with Docker and the
regtest voting prerequisites available. This lane builds Zcash 3.9.4
(`1a0f6495458ecb77abf97c8cff25b0a1a344daaa`) with `--features testnet` and
changes its install paths to `44'/1'` and `32'/1'` in a disposable checkout.
3.10.0 replaces that feature with a `variant_testnet` build named "Zcash Test",
which Vizor does not open; voting needs only NU6.3.
`VIZOR_LEDGER_SPECULOS_TESTNET_ELF` can reuse that build; the mainnet
`VIZOR_LEDGER_SPECULOS_ELF` is not used by this lane.

The distributed Zcash app uses coin type 133. Its source has a testnet feature
for coin type 1, but the install paths do not change automatically. Vizor's
production mainnet restriction remains in place. This test variant is not an
officially distributed testnet app.

The lane runs software and Ledger accounts against separate fresh local chains
using the same public disposable mnemonic, funded notes, four proposals and
decision 0. The helper exports the real device UFVK at coin type 1 and re-encodes
it from testnet to regtest without changing its keys. The Ledger case imports it
as a hardware account with no mnemonic stored in Vizor. Funding and migration
are prepared with the software fixture before this import; this lane does not
test Ledger shielding.

Only the test's Ledger signer provider is replaced: it invokes a Rust helper
that uses the production APDU transport and signature verification against the
simulator. A loopback HTTP bridge lets the sandboxed macOS app call the helper. This bypasses the product API's mainnet account gate; the existing
mainnet signing scenarios cover that wrapper separately. SDK delegation,
proof generation, vote submission, share processing and final tally stay real.
Each run waits for `FINALIZED` and checks all 64 revealed shares, one ballot for
each selected option and zero for every other option.

`E2E_LEDGER_VOTING=true` or `false` selects one account type when rerunning a
failed case; the default runs both. `E2E_VOTE_WINDOW_SECS` defaults to 300; increase it on slower hosts. Results and
device logs are retained in the printed Speculos artifact directory.
