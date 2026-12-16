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

# Check whole UA display, output classification, refusal, and unchanged-PCZT retry.
VIZOR_LEDGER_SPECULOS_ELF='/absolute/path/zcash-nanosplus.elf' \
  scripts/e2e/ledger-speculos-docker.sh address-smoke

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

- Desktop and mobile import scenarios use Zcash 3.12.0, `LedgerHQ/app-zcash`
  commit `3cabb65494fa76b496f0886828a092c7883c1737`. New accounts require at
  least this version. The standalone smoke lanes retain 3.10.0,
  `2db9d5a900f27074ba19b90a7217dcc4318a5f24`.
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
- Its pre-Ironwood fixture activates NU6.2 and leaves NU6.3/NU7/NU8 inactive, so a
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
- The fixture records the actual device app version. Flutter runners pass it to
  the integration test instead of assuming 3.10.0; review-refusal copy assertions
  follow that version. `versions.txt` labels the automatic build's source as
  `default_app_commit`, which is not the provenance of an externally supplied ELF.

### Address-extension compatibility checks

Keep the existing 3.10.0 build as the old-packet regression. For 3.11.0 and 3.11.2,
use a Nano S+ ELF built from the corresponding official release source with the
existing `VIZOR_LEDGER_SPECULOS_ELF` override. The automatic builder above remains
pinned to 3.10.0; its toolchain and target-output path do not prove a 3.11.2 build.

Run the same signing scenarios once per firmware, recording the actual firmware
version and the ELF's source commit/hash beside the results. Include:

- an Orchard-only UA and a multi-receiver UA: 3.11.0+ shows the entered whole UA
  with no missing-user-address warning; 3.10.0 receives the original packets;
- a transparent receiver selected from a UA, and a legacy transparent/TEX payment;
- internal change, shielding and four Gift Card recipients, including dummy outputs;
- approval, refusal at review, and retry without recreating the PCZT or its proofs;
- USB production signing and mobile signing on Android and iOS.

Compare the displayed address with the original complete UA, not just a prefix or
suffix. A valid UA the firmware cannot reproduce must retain its existing display
and warning. A 3.11.1+ `Transaction cannot be verified` rejection must use the neutral
review-refusal guidance. Physical USB/Bluetooth behavior still requires real devices.

The broader checklist above includes journeys beyond the focused `address-smoke`
lane. Run E2E only when requested, and retain container/device-forwarding cleanup.

### Address-extension results, 2026-12-10

The Nano S+ Speculos lane passed six signing cases on each app below. The ELFs
were reused from clean local checkouts at these official release commits; this
run did not rebuild firmware. The actual app version was queried from each ELF.

| App | Source commit | Signing cases | Address extension |
| --- | --- | --- | --- |
| 3.10.0 | `2db9d5a900f27074ba19b90a7217dcc4318a5f24` | 6 passed | Absent; original packets |
| 3.11.0 | `e2f212f493fcf49fb83bf34149c9cea505f74174` | 6 passed | Whole original UA displayed |
| 3.11.1 | `631cbec7bcbca23e9266e3909127b5321424643b` | 6 passed | Whole original UA displayed |
| 3.11.2 | `c2d4ac37486298d57c732c363bbabaaa0e6246a2` | 6 passed | Whole original UA displayed |

Cases use synthetic Ironwood spends and a transparent input: an Orchard-only UA,
a multi-receiver UA, a transparent receiver selected from a UA, a valid UA with an
unknown receiver, internal change, and four external recipients plus change.
Known UAs are compared in full across the device's paginated address text.
Unsupported UAs keep the missing-address warning on 3.11.x. Internal change and
zero-valued padding are not displayed as payments. Each signature is verified by
the production mobile finalizer. This does not test historical Orchard output
construction, chain broadcast, or physical transports.

Each app also passed review refusal followed by approval of the exact same PCZT.
3.11.1 and 3.11.2 additionally displayed `Transaction cannot be verified` and
returned review Deny for an intentionally invalid recovery ciphertext. Public
commitment metadata was left intact, so this exercises deferred output refusal
rather than an immediate malformed-packet rejection.

The APDU counts were identical with and without address extensions: 23 for each
two-action Ironwood case, 11 for the transparent case, and 47 for four recipients
plus change. Desktop production-transport signing smoke also passed on 3.10.0 and
3.11.2. The Flutter macOS `imports and sends with Ledger through Speculos` journey
also passed on 3.11.2: account import, actual device refusal, neutral failure
guidance, approval retry, native checkpointing, and one loopback broadcast. Its
assertions confirm one PCZT creation across retry and no checkpoint or broadcast
before approval. It uses a transparent fixture without proof generation.

The follow-up 3.11.2 Flutter macOS Gift Card journey uses the real SDK proposal,
PCZT creation, Ironwood proof generation, and production Ledger signer. It creates
four recipients plus change, refuses the first review on the device, retries, and
broadcasts once to the loopback service. A counting wrapper calls the real funding
service: PCZT creation, proof generation, and successful proof completion each
remain at one across the refusal and retry. No checkpoint or broadcast happens
before approval; checkpoint, broadcast, and acknowledgement each happen once after.
The shared review helper compares all four complete original UAs across the
device's address pages and fails if an address-verification warning appears.

The common Flutter review helper now handles the pre-review address warning and
its Continue/Reject choices. Its six HTTP-backed regression cases also ensure
that refusal-description text is not mistaken for a button, a verification failure
cannot report approval, and missing address pages prevent approval. The updated
Rust path passed the six 3.10.0 device regression cases after disabling additional
key lookup and output decryption on older apps. Native Android/iOS E2E and historical
Orchard output construction remain outside these runs.
`address-smoke/results.json`, per-case screen text, device logs, source
commits, and ELF SHA-256 hashes are retained in the printed run directories.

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
