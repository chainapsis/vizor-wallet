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

## Proxy delegation

`scripts/e2e/flutter-macos-regtest-proxy-delegation.sh` runs proxy delegation through the real desktop app on a local stack built from local checkouts: the Ironwood regtest chain, in its own Compose project and state directory, with the deterministic wallet funded through the real migration; a PIR server over its nullifiers; vote-sdk's isolated `PROXY=1` localnet (vote-sdk `docs/localnet-isolated.md`) with two delegates registered through the coordinator action and a proxy round; the voting config and a Vizor wallet list signed with a throwaway key; and `voting-regtest-gateway.py`. `integration_test/regtest_proxy_delegation_test.dart` picks one delegate from the list and finds the other by handle, gives them 25% and 50% of the wallet's ballots, votes the rest itself, has the gateway post the delegates' ballots, and checks the counted status and the chain's tally against a model of the split. The gateway's participation RPC serves the pre-proving check's registry evidence, as it serves the participation check.

```bash
E2E_PIR_SOURCE=~/Documents/vote-nullifier-pir \
  scripts/e2e/flutter-macos-regtest-proxy-delegation.sh          # up, test, down
scripts/e2e/flutter-macos-regtest-proxy-delegation.sh --keep     # up, test, leave it running

scripts/e2e/flutter-macos-regtest-proxy-delegation.sh up       # the stack, the funded wallet and a round
scripts/e2e/flutter-macos-regtest-proxy-delegation.sh app      # Vizor in a window, against the stack
scripts/e2e/flutter-macos-regtest-proxy-delegation.sh ballots  # both delegates ballot in the round
scripts/e2e/flutter-macos-regtest-proxy-delegation.sh round    # another proxy round over the same snapshot
scripts/e2e/flutter-macos-regtest-proxy-delegation.sh test     # the integration test on the running stack
scripts/e2e/flutter-macos-regtest-proxy-delegation.sh status
scripts/e2e/flutter-macos-regtest-proxy-delegation.sh down     # stop and remove everything
```

`app` runs `integration_test/support/regtest_proxy_delegation_manual_main.dart`; unlock the wallet with `Vizor123!`. After `test`, whose teardown removes the wallet, import it again from the mnemonic in `scripts/ironwood-regtest/run-flutter-test.sh`. A round's window is 15 minutes (`E2E_PROXY_VOTE_WINDOW_SECS`, read by `up` and `round`), and the test waits out the rest of it for the tally. `E2E_PROXY_SCREENSHOT_DIR` names a folder under the app's sandboxed temp directory for a PNG of each delegation screen. Logs, `stack.env` and every service's state live in the state directory (`E2E_PROXY_STATE_DIR`, default `.regtest-proxy-delegation/`), and validator 1's test keyring there holds the vote managers' and delegates' keys.

The ports, checkouts and other settings are the `E2E_*` variables at the top of the script. Every port is off vote-sdk's and the voting harness's defaults, and the harness refuses to start while any is taken. The gateway, the funding run's driver and the vote chain listen on 127.0.0.1 only. The PIR server listens on every interface, and Compose publishes zcashd's RPC and lightwalletd on every interface, so run the harness on a trusted network or behind a firewall.

### Prerequisites

- Local checkouts of vote-sdk (`E2E_VOTE_SDK_DIR`, default the sibling checkout) and vote-nullifier-pir (`E2E_PIR_DIR`, or `E2E_PIR_SOURCE` to clone one at `E2E_PIR_REV`), a warm cargo cache for the offline PIR build, and Go.
- Docker able to run `linux/amd64` images (Rosetta or QEMU on Apple Silicon): the zcashd image is amd64 only.
- A Debug macOS build that signs, as every macOS integration test needs. The harness passes the environment to every Flutter run, so wrap the whole command with your own signing.
- No unlocked screen: both Flutter runs pass `ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true` (honoured only in Debug), which stores the mnemonic as available after first unlock. A new step that writes or reads the reused wallet's mnemonic needs it too.

The older voting harness, `flutter-macos-regtest-voting.sh`, takes `E2E_VOTE_SDK_DIR` and `E2E_PIR_DIR` the same way, to build local checkouts in place instead of fetching its pinned revisions.
