# Bonsai payments on Regtest

Use a disposable seed and the indexed Zakura and ztreamer from the Bonsai integration branches. The demo chain activates NU6 through NU8 at height 103, and Bonsai outputs activate with NU8. Set Vizor’s Regtest server to the local ztreamer. Indexed discovery discloses the receivers queried to that service.

Build the Flutter app with its native Bonsai feature and matching activation heights:

```sh
VIZOR_BONSAI_REGTEST=1 fvm flutter run -d macos \
  --dart-define=ZCASH_DEFAULT_NETWORK=regtest \
  --dart-define=ZCASH_E2E_LIGHTWALLETD_URL="${BONSAI_ZTREAMER_URL:-http://127.0.0.1:9067}" \
  --dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT=103 \
  --dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT=103 \
  --dart-define=ZCASH_REGTEST_NU7_1_ACTIVATION_HEIGHT=103 \
  --dart-define=ZCASH_REGTEST_BONSAI_ACTIVATION_HEIGHT=103
```

The debug build uses `BONSAI_ZTREAMER_URL` from the shell when supplied. For a shared Regtest, use its reachable gRPC endpoint and its activation heights.

### Private Testnet fork

A private fork of public Testnet activates NU8 and Bonsai together at one height, which changes whenever the fork is reset. Pass that height to a Testnet build; without it, Testnet keeps Common's schedule (NU8 at 4,726,000) and offers no Bonsai payments:

```sh
VIZOR_BONSAI_REGTEST=1 fvm flutter run -d macos \
  --dart-define=ZCASH_DEFAULT_NETWORK=test \
  --dart-define=ZCASH_E2E_LIGHTWALLETD_URL="$FORK_ZTREAMER_URL" \
  --dart-define=ZCASH_TESTNET_BONSAI_ACTIVATION_HEIGHT="$FORK_NU8_HEIGHT"
```

`ZCASH_E2E_LIGHTWALLETD_URL` applies only to debug builds. A release build needs the fork's endpoint set as a custom server in Settings. The fork's ztreamer must report `pqTransparentSupport` and Testnet's genesis as block one's parent. Use a fresh Testnet wallet for each fork generation, because a reset fork rewrites the history after its fork point.

After sync reaches height 103, open **Receive → Transparent → Quantum-Safe** from a software account (for `pqnet`, use its height-2 schedule below). The QR and copy action use the same single-receiver `turegtest` address. The software signer provisions ten public keys at a time. Subsequent addresses can be issued from that window without loading the seed again. The wallet library also supports restoring the window from the seed. Hardware accounts cannot issue Bonsai addresses, including from previously provisioned public keys. Ledger and Keystone Bonsai signing remain blocked until their physical firmware, derivation and transport are qualified. A test build with [hardware vault signing](#hardware-vault-signing) lifts both limits for a Keystone, and for a Ledger over USB.

The wallet-library Regtest test exercises legacy funding, spending with change returned to a PQ transparent input key, a mixed-input payment, restart and seed recovery. Its Keystone adapter runs the firmware signing code on the host. Physical QR signing requires firmware and transport qualification.

## Desktop preview releases

The signed desktop tag `release/vX.Y.Z-bonsai.N` selects only the `bonsai`
flavor in the deployment repository's existing Release workflow. No Bonsai-specific
GitHub variable or secret is required. Ordinary stable, RC and internal releases
retain their normal mainnet/testnet flavors; mobile tags do not accept Bonsai.

The temporary chain settings are versioned in
`scripts/release-config/bonsai.json`: Testnet (`test`), the HTTPS endpoint
`https://nu8.valargroup.dev:443`, and NU8/Bonsai activation at height `4720144`.
This targets `Nu8PowTestnet3` (generation 3), a fork of public Testnet. It is separate
from ordinary public Testnet. The debug-only `ZCASH_E2E_LIGHTWALLETD_URL` override
is not used. Startup configures the native Testnet schedule through #1347's API;
the default Testnet preset uses the fork endpoint only in the Bonsai flavor.
Its default transaction explorer is `https://bonsai-testnet.zecblock.com`, set by
`VIZOR_BONSAI_EXPLORER_HOST` in the release configuration.
Custom server selections retain their existing behavior.

Deployment checks this file against its committed preview configuration before
creating a release and again in each desktop builder. After a fork reset, update
both configurations and build a new signed source tag; there is no runtime
manifest lookup. Ordinary local Regtest builds retain their explicit height
defines and localhost E2E presets.

For a local preview of another generation, save its published `/v1/network`
manifest, then build from that snapshot. Use a separate OS user or a clean
test device so the preview opens a fresh wallet database and keychain.

```sh
python3 scripts/bonsai_fork_config.py fork-manifest.json --network "$FORK_NAME" > fork-defines.json
VIZOR_BONSAI_REGTEST=1 fvm flutter build macos --release --dart-define-from-file=fork-defines.json
```

This sets the fork's gRPC endpoint, NU8 height, and transaction explorer
together. Before distributing a reset build, verify the wallet-library signer
against the fork with a funded PQ transparent spend.

Vizor Bonsai has a green-background desktop icon and separate package, data,
keychain and process identities. macOS uses `com.keplr.vizor.bonsai`; Windows
uses the same package ID with the `VizorBonsai` storage prefix; Linux uses
`app.keplr.vizor.bonsai` and `vizor-bonsai`. The preview does not register the
production app's `zcash:` scheme, and automatic updates are disabled.

The deployment creates a draft in `chainapsis/vizor-wallet`, requires the exact
Bonsai-only desktop asset set, then publishes a prerelease with `make_latest=false`.
macOS retains Developer ID signing and notarization. Its initial Bonsai profile
is prepared automatically with the existing Match/App Store Connect credentials;
normal releases remain read-only. Linux retains existing AppImage GPG signing.
Windows retains the existing unsigned prerelease policy and x64-only publishing.

The shared development chain may reset. Use disposable seeds and a fresh wallet
database for each chain generation. No seed or prefunded wallet is bundled.
`Quantum vault` Activity remains a fixture; use general Activity for live records.

The icon is derived from the existing native Icon Composer artwork with only its
background changed. Regenerate native PNG/ICO outputs on macOS with
`scripts/generate-bonsai-desktop-icons.sh` (Xcode Icon Composer and ImageMagick).

## Previous end-to-end test revisions

| Component | Revision |
| --- | --- |
| Common | `84530b7b9f5d14aafdb775e038dbb0d97a9a72d9` |
| Zakura node | `cdec8bf6d721bdcaaba4d2c69acee42f5bfb2efa` |
| ztreamer | `37b2f5e95d99fe1fdf20f765cbecd23c83487c19` |
| Wallet libraries used by Vizor and voting | `38955207f0d505c482272be95d296b748a24f94a` |
| Keystone host signer | `eb22ebb29624fbc569de5a7a59180588c7181ded` |
| Voting | `659d8dae227232e9fe7095fc6a4652ace3460dda` |
| Voting circuits | `726727a54303b76a072d61bdee0a0c5a968ad231` |

These revisions describe the earlier fork run. The current wallet and Common pins are recorded in `rust/Cargo.lock`.

The immutable wallet revision includes the experimental Ironwood-to-PQ work from wallet-libraries PR #444. Common includes PR #817's v7 shielded PCZT support. A shared development network must identify as Regtest, set `pqTransparentSupport`, and accept PQ addresses on `GetTaddressTransactions` for the same protocol and activation schedule.

## Quantum-Safe Send

The existing desktop and mobile Send composer, Review, authentication and result screens
support software-account v7 payments. A selected Bonsai receiver is labeled `Quantum-Safe`.
This means post-quantum signature protection; addresses and amounts remain public. Memos
are not supported. Ledger and Keystone remain blocked, except with [hardware vault signing](#hardware-vault-signing).

Home's dark card shows the total balance on desktop and mobile: Shielded plus
Transparent plus Quantum-Safe for the active account, with the fiat line on the same
total. A collapsed Breakdown toggle under it reveals one row per pool inside the card:
Shielded (private), Quantum-Safe (public) and Transparent (public, with its Shield
action). Quantum-Safe funds stay excluded from the ordinary `WalletBalance.total` and
its persisted cache; Home adds them only to the displayed total, and once an
account-scoped Quantum-Safe read or its display snapshot exists. Until then the row shows `—` and the total
leaves them out, rather than treating an unknown balance as zero. The row shows
last confirmed available funds during catch-up, plus funds that are not
currently spendable (confirmation waits and reservations), and its "Open vault"
action opens the Quantum vault. Hide balance masks the total, the fiat line and
every row.

Completed PQ reads have a separate persisted display snapshot. An incomplete or
older-tip read keeps it; a complete current zero clears the shown amount. Ordinary
caches without PQ data keep the Quantum-Safe balance unknown. Vault Move in and
Shielded-to-PQ Send use the existing Ironwood display snapshot as well. Composing
can continue during catch-up; Max, fee estimation and proposals wait for fresh
native scan/balance checks and PQ discovery. Display snapshots never authorize
spending. Address syntax validation is independent of discovery. Tip-race retries
are bounded to three attempts and do not discard cancellation/session checks.

## Quantum vault

Quantum vault is available to software accounts in activated Bonsai Regtest,
and to hardware accounts only with [hardware vault signing](#hardware-vault-signing).
Desktop uses the v2 Vault pages from the sidebar, Home notice or
Breakdown; mobile uses the storage pages from Settings or Home Breakdown.
The initial public-funds notice does not require moving funds back to Shielded
before spending: ordinary Send can still use Quantum-Safe funds.

Desktop Move in selects Shielded (Ironwood) or Transparent and an amount or Max,
then shows Before you move and a review. Move out uses the existing exclusive
Quantum-Safe-to-Shielded conversion. Mobile retains the source branch's
Transparent Max overview and separate Shielded conversion review. The named
Transparent source is explicit for quotes and proposals, so existing
Quantum-Safe coins cannot be re-spent into the same Vault by a move-in.

Authentication, signing and broadcast reuse Send. Mobile pushes use the existing
MobilePage and preserve the originating Home/Settings tab below the Vault.
Back returns one page at a time; completing a move removes only the flow above
the mounted Vault. A cancelled swipe keeps the current page and draft.

The Vault Activity view currently receives no transaction rows. Move all and
Vault-specific progress/done views remain capture fixtures, rather than new
live flows. The existing general Activity and Send status remain in use.

The adapter supports legacy transparent funds, Quantum-Safe funds, and their combination
paying a Quantum-Safe receiver. A wallet with Quantum-Safe funds and no spendable shielded
funds can also pay a legacy transparent receiver. The composer also lets software accounts select Ironwood shielded notes to pay a
Quantum-Safe receiver, or public Quantum-Safe/legacy coins to pay an Ironwood
receiver in a Unified Address. Those two input families remain exclusive. The
source-specific balance, fee and Max carry through Review. Cross-pool payments
currently do not support messages. Old Orchard/Sapling notes must first follow
the ordinary Ironwood migration; they are not automatically unshielded.

Fee and Max quotes do not issue keys or reserve inputs. Review reserves the exact payment;
canceling an unsigned review releases its inputs. Vault Cancel and Back wait for confirmed
input release and balance reconciliation before returning. Failed cleanup stays retryable
and cannot re-enable signing the abandoned proposal. If sidebar navigation removes the
review, an account-scoped cleanup owner retains the pending release; subsequent Vault
Max, Continue and Move out attempts drain in-flight proposal creators and reconcile
late results before preparing another move. Programmatic pops register cleanup before
the exit transition, and Move out cancellation also waits for its pending creator.
A Move in creation lease ends when its proposal is handed to Review; it does not
wait for the review route to pop. Completing Send or leaving through the sidebar
cannot leave later Move in or Move out attempts waiting for a removed route.
The amount and Before you move screens finish their navigation waits on either
normal Back/Cancel return or their own route removal. Removing a screen does not
short-circuit native proposal creation or input-release cleanup.
When a payment spends PQ transparent
coins, change returns to the input key with the lowest index. Only legacy-only funding
needs a fresh PQ transparent change key. Signed requests and their input reservations
survive broadcast timeouts and are retried with identical bytes during indexed discovery.
Discovery runs after foreground scan completion for provisioned accounts. An unlocked
active software account with unknown PQ holdings also provisions and discovers its
recoverable window automatically; restoring a seed does not require opening Receive
or Send first. Receive, Send and completion share concurrent discovery requests.
Incomplete coverage returns unknown holdings, including when some receipts are
already indexed; an authenticated complete zero balance remains distinct. Funds require six confirmations before spending.

The SDK uses a fixed ten-key recoverable window for receive and change.
After its paid window is exhausted, the library waits for the 1,000-block settlement
threshold before advancing it. This is an address-window rule, not a requirement to wait
1,000 confirmations before spending a received coin. Do not lower it to accelerate a
shared-chain test.

For `pqnet`, all four activation-height defines in the launch command are `2`, rather
than the local demo's `103`. Obtain its current endpoint, deployed SHAs and block-2
chain ID from the operator status output. Verify `GetLightdInfo.chainName == regtest`,
`pqTransparentSupport == true`, and the matching `42e13092` branch before connecting.
Some Zakura/Go lightwalletd builds report Regtest as `test`; those require a server-side
identity fix rather than weakening the wallet's Testnet/Regtest separation. Use a fresh
disposable Regtest seed/database for each chain generation.

## Hardware vault signing

Quantum vault signing with a hardware wallet is for testing only. It sits behind
the Cargo feature `bonsai-hardware`, which is off by default, so release builds
leave it out. Without it, hardware accounts get no Quantum-Safe receive, send,
discovery or vault, and the hardware entry points in Rust refuse before they
read the wallet. A wallet that stored a device's keys in a build with the
feature keeps them, and still syncs in a build without it.

The feature implies `bonsai-regtest`. Desktop app builds turn it on with
`VIZOR_BONSAI_HARDWARE=1`, alongside the defines above. Android and iOS builds
leave it off, because the phone app can't share a device's keys or sign with it:

```sh
VIZOR_BONSAI_HARDWARE=1 fvm flutter run -d macos \
  --dart-define=ZCASH_DEFAULT_NETWORK=regtest ...
```

Rust tests:

```sh
cd rust && cargo test --features bonsai-hardware --lib -- bonsai
```

Dart reads the switch through `bonsaiHardwareEnabledProvider`, which asks Rust's
`bonsai_hardware_enabled()`. With it on, a Keystone account shares its Bonsai
receiver keys over QR from Receive and signs Quantum-Safe payments by QR. A Ledger
account sets up its keys and signs over USB on desktop, and pairs on Regtest and
a Bonsai Testnet fork (see [Ledger Bonsai signing](ledger/bonsai.md)). Both
move funds between Shielded and Quantum-Safe through Send. Vault Move in and
Move out stay software only, because Rust refuses hardware conversions.

A Keystone signs a Quantum-Safe payment in one QR round. Its signed reply holds
64 KiB, which fits eight Quantum-Safe coins, and `plan()` checks the firmware's
reply bound before the request QR shows. Max spends the largest coins that fit.
A larger amount is refused with a message naming the device, its limit and what
it can send now. Firmware with the older 32 KiB reply fits about four coins.
Requests carry ZIP 374 PCZTs and name the network, so the firmware's Bonsai
signer must read both. Firmware from before its ZIP 374 move refuses them.

A Keystone pays a Quantum-Safe recipient from Shielded funds, and shields
Quantum-Safe or Public funds to an Ironwood receiver. Vizor finalizes the PCZT
before the request QR, so the device reviews every Ironwood output and signs
only real spends. Vizor proves the reply itself, which keeps proofs off both
QRs. The request must fit the firmware's 32 KiB scan budget, which holds 14
Ironwood notes. A shielding reply holds seven Quantum-Safe coins, one fewer
than a plain payment, because it also carries the Ironwood signatures. The
firmware needs its shielded review and signs only Testnet and Mainnet
requests, so test a Keystone on a Bonsai Testnet fork, not local Regtest.

## SHA-2 acceleration

This branch includes the target-gated SHA-2 assembly change from Vizor PR #1148
(`d3f5c4ec3577f7eadcf9be4ca2c78fb154e2ef08`). It enables SHA-2 0.10's `asm`
feature on little-endian Apple AArch64 and non-Windows x86-64, retaining runtime
CPU detection and software fallback. Other targets keep their existing selection.

The current build uses `zpq-blake2-160` 0.4.0-rc.2. The measurements below
describe the previous `zpq-sha2-160` implementation at
`b8e24e25e22a3353007d755ca36e3f3e7f217eb6`.

An isolated release-mode comparison on an Apple M5 Pro (2026-12-05) used that
same Bonsai revision with only SHA-2's `asm` feature changed. Six paired runs
alternated order; each process discarded two warm-up keys and timed ten regular
keys, signatures and verifications. Medians of the six per-process medians:

| Operation | Without `asm` | With `asm` |
| --- | ---: | ---: |
| Regular key generation | 25.39 ms | 7.06 ms |
| Signing | 22.12 ms | 7.13 ms |
| Verification | 0.0857 ms | 0.0339 ms |

Every signature verified, and the checksum over all generated public keys and
signatures was identical between variants. These measurements cover only the
earlier software signature primitive.


## Cross-pool transfers

The separate Home card exposes **Quantum-Safe->Shielded** as a provisional explicit
label. It proposes an economical batch of confirmed PQ coins to this account's
internal Ironwood receiver, shows the actual amount and fee, and uses the normal
software authentication and Send receipt. It does not consume legacy coins or
issue a PQ change address. Cancel releases the unsigned request. The main balance
continues to exclude PQ funds and increases only when the Ironwood output is
recognized by the wallet. The same card also exposes
**Shielded->Quantum-Safe** (Ironwood notes only) and
**Transparent->Quantum-Safe** (legacy transparent coins only). These actions
convert an economical maximum batch to an SDK-issued, recoverable PQ receiver
of the same account. A zero PQ balance does not disable either inbound action.
The three actions share one review/cancellation coordinator and never borrow
from another funding family. Receive addresses remain issued after cancellation;
only input reservations are released, because the address was shown in Review.


A self-shield appears once in Activity with the transferred amount and a
whole-account delta of only the fee. Cross-account payments use the outgoing
amount plus fee and the incoming amount, respectively. Fee and Max reads open
read-only wallet handles; Review owns durable SDK reservations. The SDK's first
stored signed bytes are also the first broadcast bytes. A signed request waits
for complete indexed coverage and is retried without re-signing. A new key window
can therefore defer a seedless retry until the wallet is unlocked and discovery
finishes. After seed restoration, the wallet combines indexed PQ receipts with
ordinary Ironwood effects. It recovers an external Ironwood-to-PQ recipient from
already stored transaction bytes only when this account explains all public
funding, and its recoverable key window has been provisioned and initially
searched. Mixed or unexplained effects retain ordinary incomplete history.
Restored self-shields are complete only when every PQ input is an indexed receipt
of this account and its decrypted Ironwood receipts explain the full shielded
value balance without account-owned Ironwood spends. The recovered fee is the
exact difference; the output address is derived from each note's actual scope.


Common 7 reuses an SDK migration ID while changing the earlier prototype's
`bonsai_*` schema and receiver format. Vizor refuses that incompatible prototype
DB explicitly and preserves its bytes; it never deletes it or silently reuses its
four-key state. Use a fresh disposable wallet and the matching new chain. The
legacy `ZCASH_REGTEST_NU7_1_ACTIVATION_HEIGHT` define now supplies the NU8 height.
Hardware Bonsai paths remain blocked for both Keystone and Ledger, except with [hardware vault signing](#hardware-vault-signing).

The voting compatibility snapshots and their provenance are in
`rust/vendor/README.md`.

## Disposable cross-pool acceptance lane

`integration_test/bonsai_cross_pool_test.dart` requires the isolated macOS bundle
`com.keplr.vizor.bonsai.qa08f9`, a loopback gRPC endpoint on port 19067 and an
explicit random QA password. It creates random software accounts and uses real
mined funds. Its `finally` block resets only that QA wallet. The matching driver
is `scripts/e2e/bonsai-cross-pool-driver.py`; its faucet is built with:

```sh
cargo build --manifest-path rust/Cargo.toml --features bonsai-regtest \
  --example bonsai_cross_pool_funder
```

The node and indexer revisions above are experimental. The indexer needs the
node and Common revisions in the table, and must accept PQ addresses on its
transparent address RPCs. For an embedded node, also apply upstream
ztreamer commits `e798419a6ff6d33d16a3bb05c91a9c4d01e35ff3` (embedded PQ queries)
and `08de1695bf69c4f98c4b3b2f580ef7d51c90d8e7` (solo Regtest startup).
Run clippy before building the binary. Do not relax the PQ capability or
network identity checks to connect an older server.

Keep node state, wallet data and the mode-600 define JSON under ignored QA
storage. Keep only non-secret screenshots and reports after the run; remove the
flavor override, QA keychain entries and chain/index state. Do not use the ordinary
Regtest reset scripts or a production wallet for this lane.

Before software signing, the adapter rechecks each reviewed PQ input's account,
reservation and unspent state, and independently re-derives any PQ change key
from the signing seed. An invalid request remains unsigned. Existing SDK checks
at signed storage and broadcast remain in force. The SDK/Common revisions in the
table are retained for Ironwood conversions; this change does not switch to the
separate ZIP 233 dependency branch used by Vizor commit `1912e7aee`.
