# End-to-end tests

## Dual-backend regtest runner (`e2e_runner.py`)

`scripts/e2e/e2e_runner.py` runs 19 Rust, 23 macOS Flutter and 9 iOS Simulator
scenarios on both **Zakura** and **Zebra**. Zebra also runs two Sapling
migration scenarios. Seven Vault scenarios run once per invocation against a
private Testnet fixture. The runner requires Python 3.11+ and reuses prebuilt apps.

```bash
# List all 60 scenarios (21 Rust + 23 macOS + 9 iOS + 7 Vault)
python3 scripts/e2e/e2e_runner.py --list

# Run a single group or specific scenarios against both backends
python3 scripts/e2e/e2e_runner.py --backends zakura,zebra rust
python3 scripts/e2e/e2e_runner.py --backends zakura,zebra flutter.macos
python3 scripts/e2e/e2e_runner.py --backends zakura,zebra flutter.ios

# Run only the two Sapling migrations on Zebra 8
python3 scripts/e2e/e2e_runner.py --quiet --backends zebra rust.sapling

# Run 104 node cases and 7 Vault cases quietly, one at a time
python3 scripts/e2e/e2e_runner.py --quiet --backends zakura,zebra all

# Legacy mode only supports single-stage macOS cases using the default profile
# without driver, pre-mining, or extra runtime settings.
python3 scripts/e2e/e2e_runner.py --mode legacy --backends zakura flutter.macos.multi-account-send
```

The catalog shell commands and both `*-full.sh` wrappers forward arguments
to the fast runner. They default to Zakura. Set `E2E_BACKENDS=zebra` or
`E2E_BACKENDS=zakura,zebra` to change the selection. `./run-regtest-rust-tests.sh`
runs the Rust group. Choose individual Rust tests by scenario name via the
Python entrypoint. Each node case owns a disposable Compose project and writes
logs to `.regtest-logs/suite-*/`. Cleanup runs even on failure. The former
shared-stack settings `RESET_REGTEST` and `--keep` no longer apply. For Rust
tests that require Sapling parameters, provide the files under `~/.zcash-params`
or set `SAPLING_PARAMS_DIR` when using the root wrapper.

The full wrappers run the macOS or iOS group from the catalog. The separate
Ironwood migration, background restart, voting and Gift onboarding runners
have their own fixtures and are invoked separately.

### Vizor Vault

```bash
# Fast Wallet FFI and external CLI signer, no Docker
scripts/e2e/run-suite.sh vault

# Use a trusted checkout for pre-merge CLI or GUI testing
scripts/e2e/run-suite.sh --vault-mode cli --local-vault "$VAULT" vault.bonsai vault.tex
scripts/e2e/run-suite.sh --vault-mode gui --local-vault "$VAULT" vault

# Run the desktop network guard on each node and all seven signer cases once
scripts/e2e/run-suite.sh --quiet --backends zakura,zebra --vault-mode gui \
  --local-vault "$VAULT" flutter.macos.vault
```

Vault supports Testnet and Mainnet. On Regtest, `flutter.macos.vault-network`
mines a block, checks the connected tip and verifies that even a beta-enabled
Wallet hides Vault import and rejects native scan creation. This case belongs
to `flutter.macos`. Add `--vault-mode cli` or `--vault-mode gui` to that group to
include the signing cases. The `all` group includes them by default.

`vault` selects just the signing cases. The separate `vault` report records the
mode and labels those cases `testnet-fixture`. Wallet uses synthetic notes and
submits signed transactions to a capturing loopback lightwalletd. No public
network is contacted for signing or broadcast. See the [Vault host guide](../vault-e2e/README.md#simulator-modes)
for coverage, local checkout selection and the offscreen macOS app.

### Sapling migration on Zebra 8

The `rust` and `all` groups include `rust.sapling.freeze` and
`rust.sapling.open` when Zebra is selected. Both run the same Rust test
on fresh chains with different freeze policies. The runner verifies the
activation and freeze heights reported by each node before funding.
The [Sapling wrapper](../sapling-regtest/README.md) runs this pair
without changing a manually started chain. Only this pair uses
`docker/regtest/compose.sapling.yml` with Zebra 8.0.1 and lightwalletd v0.7.0.
The standard NU7 chain and funding driver keep their existing images and heights.

### Docker startup on macOS

On macOS hosts, the shared Python runner resolves the Compose project after
pinning the case's activation heights. It writes a case-local `compose.json`,
creates stopped containers, copies the selected node and Zebra lightwalletd
config files with mode `0444`, then starts the services. This avoids Docker
Desktop delays when sharing individual host files. Named state volumes and
loopback port allocation stay unchanged. Zakura still starts lightwalletd
after mining its initial blocks. Miner-only cases create only the node.

The report's `compose_up_s` includes configuration, creation, copy and start.
A failure during those last three steps records `compose_create`,
`compose_copy` (with the service name) or `compose_start` before teardown.
Other host platforms and direct invocations of the checked-in Compose files
continue to use bind mounts.

On all hosts the runner accepts only a published `127.0.0.1` endpoint with a
nonzero port. If Compose reports `invalid IP` or a loopback port of zero at
startup, it checks the same mapping up to four more times at 100 ms intervals.
Other addresses fail immediately. The runner never restarts the scenario.

### Block production during transparent deposits

In the macOS Shield, Shield retry and TEX receive flows, the shared driver
mines one block every 25 seconds while a confirmed transparent deposit is
waiting to appear on Home. Each block waits for lightwalletd to catch up.
This gives normal wallet polling a new tip if the deposit landed during a
scan. A matching balance ends the wait immediately. Mining is explicit again
before the next transaction, so pending, expiry and reorg assertions retain
control of their block heights.

For TEX payments and shielding returned funds, a pending history row can
precede broadcast. The test waits up to 30 seconds for that transaction ID
in the node mempool before mining, then checks the same ID in confirmed
history. Each history wait shares one deadline across wallet path lookup,
history reads and frame pumps.

### Reading a run in progress

Each Rust, Flutter or standalone Ironwood suite writes an atomic
`.regtest-logs/suite-<mode>-<run_id>/report.json` before starting work.
The runner prints the path. Check `planned_count`, `cases` and `not_run`
to distinguish an incomplete suite from a pass. The current case's `stage`
includes a UTC start time and, for multi-launch tests, the phase and log
name when available. A hard stop can leave the last checkpoint marked
`running`. Only a completed suite with `status: passed` counts as a pass.

`first_failure` stays with the original suite even under `--continue-on-error`.
A new invocation gets a new directory. The regular runner's optional
`--report-json PATH` remains a final export and may be overwritten by a
later invocation. Preserve the original run IDs when comparing reruns.

If Compose startup fails, look for `compose-containers.log` and
`compose-events.log` beside `chain.log`. The runner requests only the current
project's lifecycle metadata, with a three-second limit per query before teardown.
In the shared Flutter polling helpers and the TEX and slow-height checks,
`[regtest-wait]` reports a pending frame pump or transaction-history read
every 30 seconds while Dart timers can run. This does not change deadlines,
repeat the call or diagnose a blocked Dart isolate.

### Launching prebuilt Flutter apps

On macOS the runner checks the cached app's lane bundle ID and resolves the
executable from its Info.plist. Each phase starts a fresh app process, pauses
the Dart isolate at startup and connects the integration driver directly to
the authenticated loopback VM service announced by that process. The desktop
launcher has a 30-second discovery limit within the 20-minute phase timeout.
It stops the app after the driver finishes, including between restart phases.
Both processes have private process groups for cleanup on failure or interrupt.

The runner compiles `test_driver/integration_test.dart` to a temporary Dart kernel
once per desktop suite, including on `--skip-build` runs. All phases and backends
in the suite share that kernel. The report records `desktop_driver_build_s`
separately from app builds and per-case timings. The kernel is deleted on exit.
See `desktop-driver-build.log` for compilation errors and each phase's wallet
log for app and driver output. The launcher redacts URLs in those streams.

Linux can run the host-side Vault CLI suite. The prebuilt app scenarios require macOS.

### iOS Simulator prebuilds

For both iOS profiles the runner passes `ios/Flutter/E2ESimulator.xcconfig`
only to `flutter build ios --simulator --debug`. The generic simulator
destination can build two Rust libraries even with `ONLY_ACTIVE_ARCH=YES`.
The config selects the Mac's native architecture for Runner and its Pods.
The host architecture and the config are part of the iOS cache key.
An explicit `XCODE_XCCONFIG_FILE` takes precedence. The runner still uses
`flutter drive --no-pub --use-application-binary` to launch the cached app.

### Flutter step timings on macOS

The prebuilt macOS entrypoint times runtime setup. The import-sync,
multi-account-send and TEX scenarios also time wallet cleanup, app bootstrap,
first import through Home and the initial balance wait. Both send scenarios
time account selection and import, send preparation, submission and receipt.
TEX also measures return funding, refund readiness and shielding. Scenarios
using the shared desktop import helpers report their import steps as well.

Each completed interval writes a `[regtest-timing]` line to the wallet log.
After each launch the runner collects these into `cases[].flutter_steps` in
order, with a phase ID, fixed step name and `elapsed_ms`. A timeout preserves
completed steps when the runner can read the log. A missing step has no
measurement. The steps cover only instrumented work inside the app.
`timings.app_run_s` also includes Flutter driver startup and shutdown.

For prebuilt macOS launches, `cases[].flutter_drive` splits that outer time
by phase. Each row uses timestamps emitted by the app and driver on the same
host, independent of the order their output reaches the log.

| Field | Interval |
| --- | --- |
| `launch_to_driver_ms` | Runner starts the executable through driver Dart main. Includes native app launch, VM discovery and driver startup. |
| `driver_to_app_ms` | Driver Dart main through app Dart main, including resuming the paused isolate. |
| `app_ms` | App Dart main through the suite's tearDownAll callback. Includes the measured Flutter steps and test harness work. |
| `teardown_to_result_ms` | Suite teardown marker through the successful response callback after the driver closes. |
| `result_to_exit_ms` | Response data write, driver exit and app shutdown. |

For a complete launch these intervals add up to its share of `app_run_s`.
Do not add the nested `flutter_steps` durations a second time. Missing
boundaries leave their adjacent intervals absent. Duplicate or inconsistent
timestamps invalidate that launch's breakdown without changing its test result.

### Pre-activation Ironwood scenarios

Both Zakura 1.10.2 and Zebra support Orchard funding before NU6.3.
The standalone wrappers below default to Zebra. Pass `--backends zakura`
or set `E2E_BACKENDS=zakura` to select Zakura. For a sequential comparison
pass `--backends zakura,zebra`. The first failing backend stops the wrapper.
Use `--quiet` to reduce the priority of the runner and limit Cargo jobs.

Each invocation starts a private Compose project at height 2 with dynamic
loopback ports, funds the wallet with the offline Orchard signer, and
removes the project and its volumes on exit. NU6.3 activates at 500 and
NU7 at 1000. The NU7 fee regression uses 500 and 520 by default and
accepts `NU7_REGTEST_NU7_HEIGHT` above 500. The signer requires NU6.3 at 500.

The runner writes a private node config for each project and checks the
heights reported by RPC before funding. Zakura uses `generate` with the
signer's miner address in `zakura.toml`. Zebra uses `generatetoaddress`.
Both paths verify the actual coinbase outputs before signing. For direct
Compose use, `ZAKURA_REGTEST_CONFIG` can point to an alternate TOML file.
The common runner ignores inherited mount overrides and retains NU6.3 at 2.

```bash
scripts/e2e/ironwood-regtest-migration.sh
scripts/e2e/ironwood-regtest-migration.sh confirmation-timing
scripts/e2e/ironwood-regtest-migration.sh gift-card-claim
scripts/e2e/flutter-macos-ironwood-migration-nu7.sh --quiet --backends zakura,zebra
scripts/e2e/flutter-ios-regtest-mobile-ironwood-background-restart.sh
scripts/e2e/flutter-ios-regtest-mobile-gift-onboarding.sh
scripts/e2e/flutter-macos-regtest-voting.sh
```

The iOS wrappers select a booted simulator with `SIMULATOR_UDID`. The restart
test keeps the installation between phases. Set `E2E_MINE_BETWEEN_PHASES`
to mine while the app is stopped. Voting builds its pinned vote-sdk and PIR
dependencies before starting the node. Its macOS setup, snapshot export and
desktop or mobile vote all use the same chain. Run voting wrappers serially
because the auxiliary services share local ports and `.regtest-voting/`.

The iOS `screenshot-tour` and `send-screenshots` shell commands are tools
outside the suite. They start the same private chain, fund the first wallet
and capture to `.regtest-logs/screens` or `.regtest-logs/send-screens`.
Set `E2E_SCREENSHOT_DIR` or `E2E_SCREENSHOT_PORT` to override the defaults.
A two-backend run creates a subdirectory per backend.

### Isolation and build reuse

- **Fixed lane proxy (`scripts/e2e/e2e_lane_proxy.py`)**: Each lane binds fixed
  loopback ports (`19101` lightwalletd, `19102` RPC, `19103` runtime config,
  `19104` dual-backend HTTP funder/miner) and retargets them to each scenario's
  ephemeral Docker Compose Zakura/Zebra stack without changing compiled `--dart-define`s.
- **Two cached build profiles**: `default` (with `ZCASH_E2E_LIGHTWALLETD_URL`) and
  `no_lwd_override` (without it, preserving real preset/fallback/proxy tests) are
  cached under `build/{macos,ios}/e2e-cache/<profile>/<build_key>/`. The key covers
  sources (including shaders), assets, manifests, Cargo and Cargokit configuration,
  platform files, target, bundle ID and Dart defines. It also includes the host
  architecture, Flutter/Dart, Cargokit's Rust toolchain (stable unless overridden
  by `VIZOR_RUST_TOOLCHAIN`), Xcode, the target SDK and CocoaPods versions.
  Compiler flags and the platform's deployment target affect reuse. Cargo job
  counts and runtime backend ports do not. If a tool version cannot be verified,
  the runner bypasses reuse and `--skip-build` fails.
  Each key points to a complete app and stamp published together.
  `--skip-build` requires a matching stamp. A forced rebuild retains the previous
  generation for any in-flight runs.
  Cached bundles keep the exact `Vizor.app` / `Runner.app` basenames required by
  Flutter's simulator log stream predicate.
- **Dedicated iOS simulator**: iOS runs boot and tear down an isolated simulator
  (`vizor-e2e-mobile-lane<N>`) rather than touching unrelated booted simulators.
- **Dual-backend compatibility**: Uses `scripts/e2e/regtest_chain.py` +
  `rust/examples/regtest_ironwood_funder.rs` so both Zakura and Zebra share one
  funding/mining driver. Node configuration, Rust environment and Dart runtime
  config agree on NU6.3 at block 2 for Zakura and NU6.3 at 500, NU7 at 1000
  for standard Zebra. The separate Zebra 8 Sapling fixture activates NU8 at 40 by default.

## Gift Cards

Sender usage tracking and empty observer DB reuse:

```bash
scripts/e2e/flutter-macos-regtest-gift-card-tracking.sh
```

This runner starts a private regtest chain, imports the funded
sender, drives creation and receipt in the UI, and checks `Unused`, `Use detected`
at one confirmation, and `Used` plus automatic observer deletion at six. It then
restarts the process after 200 mined blocks, checks persisted usage and the same
empty DB path, and repeats the lifecycle for a new card. Both launches exercise
automatic tracking with a one-second poll and a 500 ms minimum refresh interval
after a scan completes. Only this scenario overrides the two 30-second defaults.
The confirmation thresholds are unchanged. App-content PNG captures are
written to `.regtest-logs/gift-card-tracking/`. The window stays hidden by
default. Run prepare/resume together: resume requires prepare's retained wallet
and manifest.

The companion Rust scenario verifies the skipped block interval directly with
real shielded notes and a changed tree frontier, then imports an older card:

```bash
python3 scripts/e2e/e2e_runner.py rust.gift-card.tracking rust.gift-card.empty-db
```

The macOS Gift Card wrappers fund the sender with the shared Rust funder.
Each prepare/resume pair keeps the same private chain and app identity.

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

Competition/removal and response loss each use their own chain. Run these
scenarios serially because the in-app fault proxy listens on port 19068.
The recovery case replaces five confirmations with a longer branch of empty
blocks, checks the orphaned claims in the mempool, then mines to finality.
The mempool-expiry case uses the same isolated miner to advance beyond the
transaction expiry height without confirming it. The miner copies the common
prefix via `submitblock` and never receives the pending transactions.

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

The round trip is part of `flutter-ios-regtest-mobile-full.sh`. The suite
sets the mobile form factor, regtest network, lane endpoint, payment-link
flag and deeplink URL. It uses a dedicated simulator unless `SIMULATOR_UDID`
or `--ios-udid` selects a specific test simulator.

The onboarding runner prepares three independent Orchard notes before
activation. After activation the shared Ironwood driver uses the Rust wallet
transaction builder to fund fresh external Gift addresses. The private
funder DB is removed when the runner exits.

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
through Review and broadcasts a real regtest transaction.
