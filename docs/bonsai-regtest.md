# Bonsai payments on Regtest

Use a disposable seed and the indexed Zakura and ztreamer from the Bonsai integration branches. The demo chain activates NU6 through NU8 at height 103 and accepts Bonsai outputs starting at 104. Set Vizor’s Regtest server to the local ztreamer. Indexed discovery discloses the receivers queried to that service.

Build the Flutter app with its native Bonsai feature and matching activation heights:

```sh
VIZOR_BONSAI_REGTEST=1 fvm flutter run -d macos \
  --dart-define=ZCASH_DEFAULT_NETWORK=regtest \
  --dart-define=ZCASH_E2E_LIGHTWALLETD_URL="${BONSAI_ZTREAMER_URL:-http://127.0.0.1:9067}" \
  --dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT=103 \
  --dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT=103 \
  --dart-define=ZCASH_REGTEST_NU7_1_ACTIVATION_HEIGHT=103 \
  --dart-define=ZCASH_REGTEST_BONSAI_ACTIVATION_HEIGHT=104
```

The debug build uses `BONSAI_ZTREAMER_URL` from the shell when supplied. For a shared Regtest, use its reachable gRPC endpoint and its activation heights.

After sync reaches height 103, open **Receive → Transparent → Quantum-Safe** from a software account (for `pqnet`, use its height-2 schedule below). The QR and copy action use the same single-receiver `turegtest` address. The software signer provisions ten public keys at a time. Subsequent addresses can be issued from that window without loading the seed again. The wallet library also supports restoring the window from the seed. Hardware accounts cannot issue Bonsai addresses, including from previously provisioned public keys. Ledger and Keystone Bonsai signing remain blocked until their physical firmware, derivation and transport are qualified.

The wallet-library Regtest test exercises legacy funding, spending with fresh Bonsai change, a mixed-input payment, restart and seed recovery. Its Keystone adapter runs the firmware signing code on the host. Physical QR signing requires firmware and transport qualification.

## Tested revisions

| Component | Revision |
| --- | --- |
| Common | `7e8cd8abe6f29a340f36248d90f32fb1bde6b047` |
| Zakura node | `9dc9578e048303db0cf2654b0414fe78baf2cf37` |
| ztreamer | `23e38946b480affe4921872b8a34ad181c6ae3b6` |
| Wallet libraries used by Vizor and voting | `f662b20c600fa79e929bff407215c2ca6478acb6` |
| Keystone host signer | `eb22ebb29624fbc569de5a7a59180588c7181ded` |
| Voting | `659d8dae227232e9fe7095fc6a4652ace3460dda` |
| Voting circuits | `726727a54303b76a072d61bdee0a0c5a968ad231` |

The immutable wallet revision includes the experimental Ironwood-to-PQ work from wallet-libraries PR #444. Common includes PR #817's v7 shielded PCZT support. A shared development network must identify as Regtest and serve block-pinned PQ receiver history for the same protocol and activation schedule.

## Quantum-Safe Send

The existing desktop and mobile Send composer, Review, authentication and result screens
support software-account v7 payments. A selected Bonsai receiver is labeled `Quantum-Safe`.
This means post-quantum signature protection; addresses and amounts remain public. Memos
are not supported. Ledger and Keystone remain blocked.

Home's dark card shows the total balance on desktop and mobile: Shielded plus
Transparent plus Quantum-Safe for the active account, with the fiat line on the same
total. A collapsed Breakdown toggle under it reveals one row per pool inside the card:
Shielded (private), Quantum-Safe (public) and Transparent (public, with its Shield
action). Quantum-Safe funds stay excluded from the ordinary `WalletBalance.total` and
its persisted cache; Home adds them only to the displayed total, and only once an
account-scoped Quantum-Safe read exists. Until then the row shows `—` and the total
leaves them out, rather than treating an unknown balance as zero. The row shows
available funds only after sync establishes the current tip, plus funds that are not
currently spendable (confirmation waits and reservations), and its "Open vault"
action opens the Quantum vault. Hide balance masks the total, the fiat line and
every row.

## Quantum vault

Settings › Quantum vault (the code calls it Quantum-Safe storage; desktop and mobile, software accounts only, hidden
without Bonsai Regtest) is the wireframe spec's Option A vault. The page shows the
Quantum-Safe total, available and not-yet-spendable funds (`—` while unknown, masked
by Hide balance) and the rows Move funds in, Move funds out (enabled while funds are
available), Show vault address (Advanced; the existing Bonsai address dialog) and How it
works. Its copy states that the funds are public, that Send can still spend them, and
that they can move back to shielded. Move funds out opens the same-account
Quantum-Safe->Shielded conversion review that Home uses
(`reviewQuantumSafeConversion`).

Move funds in opens an Overview (confirmed transparent funds move; the Shielded row
opens Home's Shielded->Quantum-Safe conversion review for Ironwood notes, while
older notes migrate to Ironwood first; the destination is the account's own Quantum-Safe address,
and the Max fee quote) and then "Before you move", whose Continue waits for "I
understand my funds will be public". Continuing opens the ordinary Send review for a
Max payment to the own address with `SendFlowKind.quantumSafeMoveIn`; authentication,
signing, broadcast, the progress/result screens and proposal release are the Send
flow's, and its exits return to the storage page. The amount is always everything
movable; choosing an amount is not offered. The Overview stays disabled while syncing,
with no confirmed transparent funds, or when the funds do not cover the fee.

The adapter funds a payment to one of the account's own Quantum-Safe receivers from
legacy transparent coins only whenever the account has any: re-spending storage coins
into the same storage would only pay their higher fee. Shielded inputs are never
selected by the adapter, so held shielded funds do not affect a move-in.

The adapter supports legacy transparent funds, Quantum-Safe funds, and their combination
paying a Quantum-Safe receiver. A wallet with Quantum-Safe funds and no spendable shielded
funds can also pay a legacy transparent receiver. The composer also lets software accounts select Ironwood shielded notes to pay a
Quantum-Safe receiver, or public Quantum-Safe/legacy coins to pay an Ironwood
receiver in a Unified Address. Those two input families remain exclusive. The
source-specific balance, fee and Max carry through Review. Cross-pool payments
currently do not support messages. Old Orchard/Sapling notes must first follow
the ordinary Ironwood migration; they are not automatically unshielded.

Fee and Max quotes do not issue keys or reserve inputs. Review reserves the exact payment;
canceling an unsigned review releases its inputs and returns an unexposed change key when
no later issuance has advanced the key pool. Signed requests and their input reservations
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
than the local demo's `103`/`104`. Obtain its current endpoint, deployed SHAs and block-2
chain ID from the operator status output. Verify `GetLightdInfo.chainName == regtest`,
`pqTransparentSupport == true`, `pqReceiverHistorySupport == true`, and the matching `42e13092` branch before connecting.
Some Zakura/Go lightwalletd builds report Regtest as `test`; those require a server-side
identity fix rather than weakening the wallet's Testnet/Regtest separation. Use a fresh
disposable Regtest seed/database for each chain generation.

## SHA-2 acceleration

This branch includes the target-gated SHA-2 assembly change from Vizor PR #1148
(`d3f5c4ec3577f7eadcf9be4ca2c78fb154e2ef08`). It enables SHA-2 0.10's `asm`
feature on little-endian Apple AArch64 and non-Windows x86-64, retaining runtime
CPU detection and software fallback. Other targets keep their existing selection.

With `bonsai-regtest`, the pinned `zakura-pq-keys` uses `zpq-sha2-160` at
`b8e24e25e22a3353007d755ca36e3f3e7f217eb6`, which shares SHA-2 0.10.9 with the
wallet. Cargo feature unification therefore applies the assembly feature to the
Bonsai implementation too. Confirm the resolved feature set with
`cargo tree --locked --features bonsai-regtest -e features -i sha2@0.10.9`
from `rust/`.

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
signatures was identical between variants. These measure the pinned software
signature primitive, not a complete wallet payment or physical hardware signer.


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
Hardware Bonsai paths remain blocked for both Keystone and Ledger.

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

The node and indexer revisions above are experimental. The indexer includes
upstream PR #411's block-pinned receiver-history RPC and needs the node and
Common revisions in the table. For an embedded node, also apply upstream
ztreamer commits `e798419a6ff6d33d16a3bb05c91a9c4d01e35ff3` (embedded PQ queries)
and `08de1695bf69c4f98c4b3b2f580ef7d51c90d8e7` (solo Regtest startup).
Run clippy before building the binary. Do not relax the history capability,
network identity or pinned-block checks to connect an older server.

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
