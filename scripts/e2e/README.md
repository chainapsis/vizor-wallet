# End-to-end tests

## Gift Cards

Sender usage tracking and empty observer DB reuse:

```bash
scripts/e2e/flutter-macos-regtest-gift-card-tracking.sh
```

This runner resets the disposable regtest chain by default, imports the funded
sender, drives creation and receipt in the UI, and checks `Unused`, `Use detected`
at one confirmation, and `Used` plus automatic observer deletion at six. It then
restarts the process after 200 mined blocks, checks persisted usage and the same
empty DB path, and repeats the lifecycle for a new card. It uses the production
tracking timer rather than forcing refreshes. Logs and app-content PNG captures
are written to `.regtest-logs/gift-card-tracking/`. The window stays hidden by
default. Run prepare/resume together: resume requires prepare's retained wallet
and manifest.

The companion Rust scenario verifies the skipped block interval directly with
real shielded notes and a changed tree frontier, then imports an older card:

```bash
cargo test --manifest-path rust/Cargo.toml --test regtest_gift_card_tracking -- --ignored --nocapture --test-threads=1
```

Start a healthy regtest stack first. Do not run this command concurrently with
an app E2E: both mine on the same chain. It uses temporary wallet DBs and does not
inject scan queue rows. The test is excluded from ordinary Rust test runs.


The macOS regtest runners cover the Gift Card (payment-link) flows. They
share `scripts/e2e/lib-payment-link.sh`, which starts the regtest stack, funds
the sender account, and passes the regtest + payment-link defines every phase
needs:

```bash
# Create, open, and claim a card between two accounts.
scripts/e2e/flutter-macos-regtest-payment-link-round-trip.sh

# Prepare two claims, restart the process, and recover them.
scripts/e2e/flutter-macos-regtest-payment-link.sh

# Retry a failed claim broadcast and survive a reorg.
scripts/e2e/flutter-macos-regtest-payment-link-recovery.sh

# Competition, lost-response recovery, and removal after restart (three scenarios).
scripts/e2e/flutter-macos-regtest-gift-card-outcomes.sh
```

The outcomes runner uses four process phases for three scenarios: competition
leaves a real losing card, the next process removes it, and a separate
prepare/resume pair recovers a transaction whose accepted response was dropped.
It checks five versus six confirmations, winner/loser balances, a fresh
observer's spend evidence, retained secrets and claim databases, and zero
transmissions during a manual status check. A fully spent competing card resolves
to `Claimed elsewhere` and can be removed; `Claim failed` is reserved for other
settled failures.
Automatic claim recovery is gated only during the manual-check measurement,
then released to execute the production recovery path.

Run this suite serially: it uses the shared Docker regtest chain and resets it
between the competition/removal and response-loss scenarios by default. The
fault proxy and node are pinned to local ports 19068 and 18232. macOS windows
remain hidden by default. Logs are saved to `.regtest-logs/gift-card-outcomes.log`;
the chain remains available for inspection afterward. As with the other runners,
run it only when regtest execution is intended.

The runners default `VIZOR_DEEPLINK_BASE_URL` to
`https://link-dev.vizor.cash`. Override it explicitly when testing another
deployment:

```bash
VIZOR_DEEPLINK_BASE_URL=https://example.vizor.cash \
  scripts/e2e/flutter-macos-regtest-payment-link-round-trip.sh
```

The iOS simulator runs the round trip too, against the mobile Settings ›
My Gift Cards surface:

```bash
# Create, open, and claim a card between two accounts, on the simulator.
scripts/e2e/flutter-ios-regtest-mobile-payment-link-round-trip.sh

# First-wallet Gift creation/import, receipt, Home setup, and recipient removal.
scripts/e2e/flutter-ios-regtest-mobile-gift-onboarding.sh
```

It is part of `scripts/e2e/flutter-ios-regtest-mobile-full.sh` and follows
the mobile lane rules: `run_mobile_e2e` injects `VIZOR_FORM_FACTOR=mobile`,
`ZCASH_DEFAULT_NETWORK=regtest`, and `ZCASH_E2E_LIGHTWALLETD_URL`, and the
runner passes `VIZOR_PAYMENT_LINK_REGTEST_ENABLED=true` — without which
payment links stay gated off — plus `VIZOR_DEEPLINK_BASE_URL`. Set
`SIMULATOR_UDID` when more than one simulator is booted.

The onboarding runner uses the Ironwood regtest stack. It prepares three
independent faucet notes before activation, then funds fresh external Gift
addresses through the Rust wallet's transaction builder, driven by
`ironwood-regtest-driver.py`. Ironwood shares the Orchard receiver; the
ordinary `zcashd z_sendmany` faucet cannot fund these cards after NU6.3.
The runner supplies the same activation height to the node and app, defaults
to lightwalletd port 19067 and node RPC port 19232, and accepts
`IRONWOOD_LIGHTWALLETD_PORT`, `IRONWOOD_ZCASHD_RPC_PORT`,
`E2E_LIGHTWALLETD_URL`, and `E2E_ZCASHD_RPC_URL` overrides. Use
`IRONWOOD_COMPOSE_FILE` for an isolated Compose definition. `RESET_REGTEST=0`
reuses an already running, activated chain with its prepared Gift funder DB.

The onboarding test drives **Activate gift card → Paste card link** in a walletless
app. It verifies account/passcode persistence, real claim transactions and Home
Activity, six-confirmation bearer/temporary DB cleanup, manual setup carousel,
backup deferral/completion and birthday, education, first-wallet passphrase
import, and deletion of a waiting card with its removed recipient. The runner
passes the mobile tag/define and opts into skipped mobile tests. It does not
capture recovery words or bearer links, and skips native biometric enrollment.
Both Gift runners reset their disposable chains by default; run them
serially. `E2E_DRIVER_PORT` selects the onboarding driver's port.

The desktop and simulator round-trip runners also accept
`--dart-define=GIFT_CARD_E2E_AMOUNT_MODE=usd` or `usd-max` (the default is
`zec`). These modes fix only the USD price at $125.50 per ZEC, check both
currency switches, and use real regtest funding and claims. The `usd-max`
case checks that rounding the visible dollar amount preserves the exact
ZEC Max quote through the copied card link and recipient balance:

```bash
scripts/e2e/flutter-macos-regtest-payment-link-round-trip.sh \
  --dart-define=GIFT_CARD_E2E_AMOUNT_MODE=usd-max

SIMULATOR_UDID=<simulator-udid> \
  scripts/e2e/flutter-ios-regtest-mobile-payment-link-round-trip.sh \
  --dart-define=GIFT_CARD_E2E_AMOUNT_MODE=usd
```

Both the desktop and simulator Gift Card runs drive the app's **Redeem a
card → Paste card link** path rather than opening a universal link. macOS
does not register the mobile universal-link handler at all, and the
simulator follows one only when the associated domain's AASA is served from
a publicly reachable HTTPS origin — a local mock server is not enough,
because iOS and Android fetch the association files themselves.

For a mobile development build, keep the Dart and native values aligned:

- Pass `--dart-define=VIZOR_DEEPLINK_BASE_URL=https://link-dev.vizor.cash` to
  Flutter so generated and accepted links use the development origin. This is
  the only knob Android has: `android/app/build.gradle.kts` decodes the same
  define out of Flutter's `dart-defines` Gradle property and injects its host
  into the manifest and native allowlist, so there is no separate environment
  variable or Gradle property to set. Without the define, Android falls back to
  the production origin.
- iOS defaults `VIZOR_DEEPLINK_HOST` to `link.vizor.cash`; set the Xcode build
  setting to `link-dev.vizor.cash` for the development-signed build so its
  associated-domain entitlement and native allowlist match the Dart value.

Verify the public association files before a device run:

```bash
curl -fsS https://link-dev.vizor.cash/.well-known/apple-app-site-association
curl -fsS https://link-dev.vizor.cash/.well-known/assetlinks.json
```

## Payment URIs

One iOS-simulator regtest runner covers the ZIP-321 `zcash:` payment-URI
flow end to end, alongside the macOS runners:

```bash
# Answer a zcash: URI from the mobile payment-request card and send it.
scripts/e2e/flutter-ios-regtest-mobile-payment-uri-send.sh

# The desktop counterparts.
scripts/e2e/flutter-macos-regtest-payment-uri-send.sh
scripts/e2e/flutter-macos-regtest-payment-uri-locked-send.sh
```

The mobile scenario delivers the URI by pushing an `onUris` call over the
`com.zcash.wallet/payment_uri` MethodChannel — the same contract the
macOS/Windows/Linux/Android/iOS runners implement — so the payment-request
card is raised the way a real deep link raises it. It then answers the card
through Review and broadcasts a real regtest transaction. It needs only the
three defines `run_mobile_e2e` already injects; no payment-link or deeplink
define applies.

## Bonsai

These macOS runners test Quantum-Safe (Bonsai PQ transparent) payments on a chain
chosen by a network profile. Every run creates fresh wallets in the app, so it never
uses a shared mnemonic, and funds them from coins it claims for itself.

```bash
# A fresh wallet receives Quantum-Safe funds and discovery shows them.
BONSAI_PROFILE=devnet scripts/e2e/flutter-macos-bonsai-receive.sh

# A wallet with only Quantum-Safe funds pays another wallet's Quantum-Safe address.
BONSAI_PROFILE=local scripts/e2e/flutter-macos-bonsai-pq-send.sh

# Too large a payment is refused, and cancelling at Review releases the coins.
BONSAI_PROFILE=local scripts/e2e/flutter-macos-bonsai-cancel.sh

# Leaving Review without confirming (Back, Cancel, the sidebar, an account
# switch), then finishing the same Send, Move in or Move out.
BONSAI_PROFILE=local scripts/e2e/flutter-macos-bonsai-review-exits.sh

# PQ to legacy, legacy to PQ, and a payment spending both kinds of coin.
BONSAI_PROFILE=local scripts/e2e/flutter-macos-bonsai-legacy.sh

# A fresh install restores a seed and rediscovers its Quantum-Safe funds.
BONSAI_PROFILE=local scripts/e2e/flutter-macos-bonsai-restore.sh

# After a restart, the wallet spends a coin paid to the Quantum-Safe address it showed before.
BONSAI_PROFILE=local scripts/e2e/flutter-macos-bonsai-restart.sh

# A Quantum-Safe send keeps going when blocks land mid-send.
BONSAI_PROFILE=local scripts/e2e/flutter-macos-bonsai-block-mid-send.sh

# Send pays Shielded to Quantum-Safe and back, and Activity lists both.
BONSAI_PROFILE=local scripts/e2e/flutter-macos-bonsai-cross-pool-send.sh

# The app quits between signing and broadcasting a payment, then between saving
# and showing a new address, and recovers from each on the next start.
BONSAI_PROFILE=local scripts/e2e/flutter-macos-bonsai-interrupted.sh
```

Each run saves `driver.log` and `flutter.log` under
`.bonsai-e2e-logs/<UTC time>-<scenario>-<profile>/`. Runs on one Mac that build
the same app ID (`FLUTTER_XCODE_PRODUCT_BUNDLE_IDENTIFIER`) share its regtest wallet
storage, and each run deletes that wallet when it starts. So the runner holds a lock
per app ID in `~/.cache/vizor-bonsai-e2e/` and waits up to `BONSAI_LOCK_TIMEOUT`
seconds (default 3600) for another run of the same ID to finish. Give a run its own
app ID to run it alongside others. Runs on different machines can share a chain.

### Demo recordings

`BONSAI_DEMO=1` runs a scenario as a recorded walkthrough of the real app. It is the
same test, built with `VIZOR_E2E_DEMO`, so a demo can't drift from what CI checks.
The app window stays visible, a caption names each step, and each tap and text entry
pauses for a second. `scripts/e2e/bonsai-demo.py` records the screen once the app is
built, then writes these to the log directory:

- `<scenario>-demo.mp4`: the app window from the first step, followed by a slide per
  on-chain transaction showing its explorer page.
- `explorer/`: screenshots of each transaction and block page, taken during the run,
  since a devnet reset breaks the links.
- `summary.md` and `summary.json`: pass or fail, the steps with their time in the
  video, the explorer links, whether each one loaded and showed the transaction as
  confirmed, and the property results.

```bash
BONSAI_DEMO=1 BONSAI_PROFILE=devnet scripts/e2e/flutter-macos-bonsai-pq-send.sh
```

Recording needs `ffmpeg` and macOS Screen Recording permission for the app that runs
the script, such as Terminal. A shell over SSH can't record the screen. Explorer links
exist only on `devnet` (`https://pqnet.zecblock.com`), and `BONSAI_EXPLORER_URL`
overrides it. Scenarios mark steps with `e2eDemoStep` and transactions with
`e2eDemoProof` from `integration_test/support/e2e_demo.dart`. Every devnet scenario
has captions.

`BONSAI_SIMULATOR=<udid>` runs a scenario on that booted iOS simulator with the phone
layout. A demo then records the simulator's display with `simctl`, so it needs no
Screen Recording permission, and its summary names the `iphone` platform. The phone's
vault page always moves everything in a pool, so there `vault-in-shielded` moves all of
its Shielded funds in rather than 0.1 TAZ.

```bash
BONSAI_SIMULATOR=<udid> BONSAI_DEMO=1 BONSAI_PROFILE=devnet scripts/e2e/flutter-macos-bonsai-receive.sh
```

`scripts/e2e/bonsai-demo.py page --out DIR` builds the demo status page: the static
page in `scripts/e2e/demo-status/`, plus `status.json`, the videos from each case's
latest demo run on each platform and account type under `.bonsai-e2e-logs/`, and a
thumbnail of each video's title card. The page shows one platform (Mac, iPhone) and
account type (software, Ledger, Keystone) at a time. `integration_test/bonsai/demos.json`
lists those, the cases, the platforms or account types a case doesn't apply to (the page
leaves it out there) or can't be recorded on yet, the steps of the ones not recorded yet, the checks a planned
case will cover, and issues seen in the videos. An issue's `at` is part of a step or detail caption that is on screen when the issue shows, or a map of one per case, and the page jumps each run's video to the first caption that contains it. Each run's `summary.json` records its commit, and runs without one are left out.
A summary that names no `platform` or `account` counts as a Mac software run.

### Release config check

The demos build for the regtest devnet, but the Bonsai preview release builds from
`scripts/release-config/bonsai.json`, which targets the NU8 Testnet fork. Before cutting
a preview, run the release config itself on a booted iOS simulator:

```bash
BONSAI_SIMULATOR=<udid> scripts/e2e/flutter-ios-bonsai-release-receive.sh
```

It creates a wallet on the fork and checks that Receive shows a `tutest1` Quantum-Safe
address and that transaction links go to the fork's explorer. It needs no funds and no
driver. It runs only on a simulator, which gives each run a fresh install, since the
regtest cleanup helpers refuse to delete a Testnet wallet.

### Properties and report

`integration_test/bonsai/properties.json` lists every property the harness checks,
tested or not. Each has a stable ID, a one-line statement, its layer, the expected
outcome (accepted, or rejected with the error text a Zakura node returns), the profiles
it applies to, how it is tested, and the spec and code it comes from.

- **Chain** properties (`C-…`) are consensus and mempool rules checked straight
  against the node, with no app. Zakura's `pqnet-smoke --case NAME` builds each case's
  transactions offline; `scripts/e2e/bonsai_chain_checks.py` funds the case's coins,
  submits the transactions with `sendrawtransaction`, and compares the answer. A batch
  mines one block for all funding and one for all accepted spends.
- **Wallet** properties (`W-…`) are app scenarios. A scenario wraps each property's
  steps in `checkProperty(driver, 'W-…', …)`, which posts a pass or fail record with
  its evidence to the driver's `POST /record`.

```bash
# Run chosen properties on one profile, then write report.md and report.html.
scripts/e2e/bonsai-props.py run --profile local --layer chain
scripts/e2e/bonsai-props.py run --profile devnet --only W-RECV-01,W-RECV-02

# Merge runs, for example one per profile, into one report.
scripts/e2e/bonsai-props.py report OUT_LOCAL OUT_DEVNET --md report.md --html report.html
```

Each run writes `results.jsonl` (one record per property: ID, status, profile,
evidence such as txids, heights and error text, and the log path), `chain.log`, a
log directory per wallet scenario, and `catalog.json`, each property's expectation and
test as the run saw them. A report skips, and lists, results whose property has changed
since, or whose run has no `catalog.json`, so an old pass never stands for a new check. The report lists every catalog property with its
status on each profile: `pass`, `fail`, `flaky` (passed in one merged run and failed
in another), `skip`, `not run` (has a test, not run here), `pending` (has a test, but
its network can't run it yet), `unit test` (no chain check, but covered by the Zakura or
Common tests it names), `untested` (no test yet, with the reason) or `n/a` (not for this
profile).
`C-CHAIN-01` and `C-CB-02` run only on `local`, since they need a chain nobody else
mines. Chain properties need a `pqnet-smoke` with `--case` support and PQ output values
in its output. A chain property's `test.tx` pins the size, PQ input script sizes or PQ
output values the case must build, and every accepted spend must be mined byte for byte as
built.

### Network profiles

| Profile | Chain | Funding | Blocks |
| --- | --- | --- | --- |
| `devnet` (default) | the shared devnet, `68.183.126.12` | anyone-can-spend coinbase | `generate`, at most 12 per request; it also mines every 25 s |
| `local` | `scripts/bonsai-regtest`, the same parameters on this machine | anyone-can-spend coinbase | `generate` |
| `testnet` | stub for the public Bonsai Testnet, pending until NU8 activates there | funded key (not built yet) | waits for real blocks |

The devnet is shared with other teams. Never reset it, and mine only what a test
needs. `BONSAI_DEVNET_LIGHTWALLETD` and `BONSAI_DEVNET_RPC` override its endpoints
after a move. Its lightwalletd is plaintext gRPC and the app accepts `http://`
endpoints only on localhost, so the driver relays it to a loopback port and
`GET /profile` reports that URL as `appLightwalletdUrl`.

Before a run starts, the driver checks that lightwalletd reports chain `regtest`,
PQ transparent support, and the NU8 branch `42e13092`. It
also checks that the node's tip branch, NU6.3/NU7/NU8 heights and genesis match the
heights the app is built with, and that lightwalletd and the node are at the same
tip. Any mismatch stops the run with the list of differences. Check a profile
without running a test:

```bash
scripts/e2e/bonsai-devnet-driver.py check --profile devnet
```

### Binaries

`BONSAI_FUNDER` must point at Zakura's `pqnet-smoke` with `--to` support (Zakura
`main` from `c9ec2bbcfb` on). The `local` profile also needs `zakurad` and
`ztreamerd`:

```bash
# In a Zakura checkout:
cargo build --release -p zakura-utils --features pqnet-smoke --bin pqnet-smoke
cargo build --release -p zakura --features nu8-private --bin zakurad
export BONSAI_FUNDER="$PWD/target/release/pqnet-smoke"
export BONSAI_ZAKURAD="$PWD/target/release/zakurad"

# In a ztreamer checkout at d8d1e6d or later, patched as described below:
cargo build --release -p ztreamerd --features bonsai-regtest
export BONSAI_ZTREAMERD="$PWD/target/release/ztreamerd"
```

The ztreamer build must accept Bonsai transparent addresses in
`GetTaddressTransactions` and report the node's activation heights. Builds before
`d8d1e6d` reject the wallet's 33-byte receiver with `InvalidArgument`, so
discovery never finishes and the run times out. Upstream ztreamer still serves
the default Regtest schedule on a Regtest node, so on this chain it reports the
Canopy branch `e9ff75a6` and the driver stops. Until it reads the heights from the
node, build it with a patch that does. `scripts/bonsai-regtest/up.sh`
starts both processes on ports 38232 (RPC) and 39067 (lightwalletd), or reuses
running ones, so run `scripts/bonsai-regtest/down.sh` before switching builds.
`down.sh --reset` also deletes the chain.

### Coin claims

The `op-true` profiles spend the anyone-can-spend coinbase address
`t2SRyAR26tXTnZHfpa3jPqeyYmxCbAZxUnh`. Under an exclusive file lock, the driver
picks a random mature output that no run on this machine has claimed, records the
claim in `~/.cache/vizor-bonsai-e2e/`, and spends it to the test's address with
`pqnet-smoke --to ADDRESS --outpoint TXID:INDEX`. If another machine spent the coin
first, it keeps that coin claimed and tries the next one. Claims are keyed by the
chain's block 1 hash, so a chain reset starts a fresh list.

### Driver API

Scenarios talk to `bonsai-devnet-driver.py` over HTTP at `ZCASH_E2E_DRIVER_URL`.
`integration_test/support/bonsai_flow.dart` wraps it as `BonsaiDriver`. This API is
stable: add endpoints rather than change these.

| Request | Body or query | Response |
| --- | --- | --- |
| `GET /health` | | `{ok}` |
| `GET /profile` | | profile fields, including `name`, `lightwalletdUrl`, `appLightwalletdUrl`, heights, `funding`, `blocks`, `max_generate` |
| `GET /identity` | | reruns the identity check; HTTP 500 with the differences on mismatch |
| `GET /status` | | `{height, branchId, lightwalletdHeight, lightwalletdBranchId}` |
| `POST /fund` | `{address, zatoshi}` | `{txid, outpoint, outpoints, fundedOutpoint, zatoshi, fee}`; the funding is in the mempool, unmined |
| `POST /mine` | `{blocks}` | `{height}` after lightwalletd serves it; waits for real blocks on `testnet` |
| `POST /confirm` | `{txid, confirmations}` | `{txid, height, confirmations, tipHeight}` after mining or waiting just enough |
| `POST /record` | `{property, status, evidence}` | appends a result record to the run's `results.jsonl` |
| `POST /stash` | `{key, value}` | keeps `value` for a later test file of the same scenario |
| `GET /stash` | `?key=` | `{key, value}` |
| `GET /address` | `?address=` | `{address, balance, utxos}` from the node's address index; PQ `turegtest` addresses work |
| `GET /tx` | `?txid=` | `{txid, known, height, confirmations, version, legacyInputs, pqInputs, legacyOutputs, pqOutputs}` |

`/fund` accepts a Quantum-Safe `turegtest1…` address or a legacy transparent
address. Errors return HTTP 500 with `{error}`. The wallet spends a received
Quantum-Safe coin once it has six confirmations (`bonsaiSpendableConfirmations`).

### Adding a scenario

1. Write `integration_test/bonsai_<name>_test.dart`. Start from
   `bonsai_receive_test.dart`: clean up, pump the app, `createBonsaiWallet`, then
   use `BonsaiDriver` and the helpers in `support/bonsai_flow.dart`
   (`addBonsaiAccount`, `readQuantumSafeAddress`, `waitForQuantumSafeBalance`,
   `sendFromHome`, `switchBonsaiAccount`). Wrap each property's steps in
   `checkProperty(driver, 'W-…', …)` and add the property to
   `integration_test/bonsai/properties.json` with `"scenario": "<name>"`. End with
   `finishBonsaiScenario`, which lets Home's Gift Card recovery settle before the app
   is torn down.
2. Add `scripts/e2e/flutter-macos-bonsai-<name>.sh` calling
   `run_bonsai_macos_e2e <name> integration_test/bonsai_<name>_test.dart`. A scenario
   that spans an app restart lists several files, comma-separated; they run in order
   against one driver and share values through `/stash`.
3. Use only the driver API for chain access, so the scenario runs unchanged on
   every profile. Never assume a block height or that nobody else mines.
4. Run it on `local`, then on `devnet`, and keep both logs.
