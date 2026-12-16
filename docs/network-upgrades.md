# Network upgrades

A transaction commits to the consensus branch at its target height. One signed
before an upgrade can only be mined before it activates; from the activation
block the network rejects it. Vizor's rules for the blocks around an upgrade
follow from that, and they apply to any upgrade `WalletNetwork` schedules. NU7 also
changes the block spacing, which only NU7 code handles.

## NU8 on mainnet

Common supplies the [ZIP 280](https://zips.z.cash/zip-0280) mainnet activation
height of 3,685,000. Even when the schedule is complete, Vizor checks
the selected server's `GetLightdInfo` against the tip before signing. A cached
tip is only a hint. If the heights differ, the wallet reads both again on the
same connection. A conflicting network, branch or activation stops the send.

After NU8, software sends and shielding can use an unfamiliar branch ID under
the installed NU8 rules. Built-in public mainnet endpoints require agreement
on that ID from two reviewed operators. Custom endpoints, testnet and regtest
use the selected server alone. RPC metadata cannot prove rule compatibility.
The selected ID stays local to the payment and its announced next upgrade
bounds expiry. Hardware requires a known ID. A reviewed Quantum-Safe request
must still match the live branch and fit its expiry window. Vizor checks the
selected server before showing a Keystone signing QR and checks again when
the signed reply returns. If the branch changes while the QR is in flight,
Vizor refuses submission. This cannot revoke a signature held outside Vizor.

Before submitting or retrying a stored payment, the foreground wallet decodes
the complete transaction. It refuses unsupported versions and version groups,
truncated encodings and trailing bytes. For V5 through V7 it compares the exact
signed ID with the next-block branch on the connection that will send it,
including known branches before NU8. Earlier formats have no embedded branch ID.
A mismatch leaves the original bytes pending for retry. Vizor never rewrites
a signed transaction to follow a new ID.

For scheduled migration parts and denomination stages, the foreground wallet
records a broadcast attempt only after the route and branch checks succeed.
A failed check leaves any earlier attempt intact. Stopping migration or
resubmission during these checks prevents the next submission, including a
retry. Once an attempt is recorded, an uncertain network response still
requires reconciliation before its inputs can be released.

Immediate migration (software and Keystone) also checks the transaction on
the submission connection before marking an attempt. The separate iOS background
migration outbox uses compiled activation heights and skips this live check.

The Post-quantum UI and automatic receipt discovery use the current tip.
A transaction can target the activation block one block earlier. Discovery
requires public queries and a server with a PQ index. With Private queries
enabled, the wallet skips automatic PQ discovery and continues regular sync.

## Fee policy

New transactions use 5,000 zatoshis per logical action before NU7 and 1,000
from NU7 at their target height (mainnet 3,543,405; testnet 4,465,026).
The two-action minimum is 10,000 / 2,000 zatoshis. A tip at activation minus
one already targets the activation block. There is no separate switch at
3,590,000. Networks without scheduled NU7 keep the legacy fee.

The fee rule snapshots its marginal fee when the proposal is created, so input
selection, change and building use the same rate. Signed transactions keep their
fee; the upgrade's existing branch/expiry checks still apply. Migration estimates
use the same target-height policy. Gift Card quotes snapshot their claim reserve,
persist it with the draft and compare the reviewed quote before signing. Recovery
uses the stored reserve; external cards recognize both legacy and NU7 funding.
Fee changes received during card funding/signing are deferred until an idle,
unsubmitted flow can requote; accepted funding keeps its original save/recovery
path. A direct quote-mismatch error also forces a fresh quote.

Persisted, still-valid three-action migration signatures at the prior 15,000
zatoshi fee remain supported after NU7; new parts use 3,000. When expiry recovery
requires a new signature with a different fee/value, the run requests a freshly
approved schedule. Mining and accepted-but-not-stored checks still run first.

## Where the rules live

`rust/src/wallet/network_upgrade.rs` holds the rules that do not read the
wallet:

- `BROADCAST_HOLD_BLOCKS` (10) and `TX_EXPIRING_SOON_BLOCKS` (3).
- `next_activation_after`, `crosses` and `cap_expiry_at_branch_end`, all
  derived from `BranchId::height_bounds`.
- `holds_transaction` and `ensure_migration_can_start` for migrations.
- `hold_heights`, the tips from which migrations and transactions are refused
  before the next upgrade.
- `START_HOLD_MESSAGE` and `SEND_HOLD_MESSAGE`.

Other layers read these rules rather than restating them:

- `get_network_upgrade_window` exposes `hold_heights`.
  `networkUpgradeWindowProvider` applies it to the wallet's tip so swaps and
  Gift Cards stop before side effects Rust cannot undo.
- `networkUpgradeHoldMessage` in `lib/src/core/zcash/network_upgrade_hold.dart`
  turns the Rust message into user copy.
- The iOS outbox asks `zcash_migration_broadcast_held` whether a part is
  held, and takes ZIP 318 expiry and spacing from
  `zcash_zip318_canonical_expiry_height` and
  `zcash_zip318_blocks_per_reference_block`, so it carries no window or
  modulus of its own.
- Once no old-branch block is left for an unsent part, the iOS outbox posts
  one "Migration stopped by network upgrade" alert per upgrade, when
  notifications are on, in place of its generic needs-attention alert.
- The iOS preparation tracker hands a wave to the foreground when a
  transaction it saw before the upgrade stays unknown to the server after it.
- Both find the upgrade with `zcash_next_upgrade_activation_height`, so they
  follow any upgrade `WalletNetwork` schedules.
- `upgrade_hold_heights_match_the_send_and_migration_refusals` checks
  `hold_heights` against the refusals tip by tip.

## What happens at each tip

`A` is the activation height. Tips are the chain tip the wallet has seen.

| Tip | Effect |
| --- | --- |
| up to `A − 12` | Normal. |
| `A − 11` to `A − 2` | Migration parts and preparation stages are not broadcast. New Private and Immediate migrations, Keystone prepares and Keystone batch signing are refused. A Private run whose first part would land here is refused earlier. |
| `A − 4` to `A − 2` | Sends, send-max, shielding, swap deposits and Gift Cards are also refused: their expiry, capped at `A − 1`, is too close for nodes to accept. Swaps that send ZEC and Gift Card creation stop before they start. |
| `A − 1` | New transactions target the new branch and are accepted again. Old-branch migration parts stay held, in the foreground and in the iOS outbox: a node that missed the upgrade stops here and would still accept them. |
| once `A − 1` is scanned | Runs whose transactions are still unmined on the old branch end as `stopped_by_upgrade`. |

## Sends

Send expiry follows Common's `default_tx_expiry_delta`: 40 blocks before NU7,
120 from it. `send_expiry_height_for_target` caps it at the last block of the
target's branch.

`ensure_send_outside_upgrade_edge` refuses a proposal or execution whose capped
expiry falls inside the expiring-soon window. Without it the wallet would store
a transaction that nodes refuse, and tell the user it keeps retrying. A
proposal reviewed before the window and sent inside it gets the same refusal
rather than a generic expiry error.

Shielding takes its expiry and this check from the live target. It is refused
when the live tip has already passed the proposal's branch, which happens when
the wallet trails the tip by a block at activation.

Rust refuses a hardware PCZT the same way before the device is asked to sign.
Device approval, and the authority and wallet waits before submission, can
outlast the margin. `pczt_broadcast_expiry_error` checks again after signing
and on each submission connection before sending. A capped expiry inside the
expiring-soon window returns the refusal; from `A − 1` the transaction is
plainly expired and the payment can be rebuilt on the new branch.
`networkUpgradeHoldMessage` maps the refusal to one copy on the send,
shielding, swap, Pay and Gift Card screens, including signing screens that
receive it as an `expired` result.

### Pending upgrades without a compiled height

For an allowlisted pending upgrade on a public mainnet endpoint, the wallet can
keep the compiled schedule without probing peers when the server reports the
expected current branch and the transaction stays on it with a finite expiry
strictly before activation. This does not install or persist the announcement.
An active upgrade or a transaction reaching activation still needs agreement
from two independent reviewed operators. Pinned server policy is unchanged.

Sends use the later of the live target and the proposal target. Shielding
checks the wallet and live targets before probing peers, then rechecks the
actual proposal under the wallet lock. Signed PCZTs use the actual branch and
expiry of every unmined round. Before each submission, Vizor rechecks the
remaining rounds on that connection. If the server accepts the TEX funding
transaction and the next check fails in the same batch, Vizor reports partial
success. It stores only the funding transaction, so sync cannot resubmit the
unsent payment.

## Swaps and Gift Cards

Both have side effects before Rust builds the transaction, so they check
`networkUpgradeWindowProvider` first:

- A swap that sends ZEC stops before the swap provider starts it. Its fee
  preflight does not apply the refusal, so the swap would otherwise wait for a
  deposit Rust then refuses.
- Gift Card creation, single and batch, stops before funding starts.

A refusal that still comes from Rust, because the tip moved after the check,
shows the same copy. Rust raises it before building the funding transaction,
so a Gift Card whose submission marker was already written is not locked as
possibly sent, and a held claim stays ready to claim.

## Migrations

**Unmined transactions.** The hold and the stop both look at a run's
transactions that are not mined yet:

- scheduled, `needs_resign` and broadcast parts;
- signed children not yet promoted to parts;
- stages awaiting inputs or broadcast;
- parts a later Keystone batch will sign for the run's schedule origin.

**Hold.** `network_upgrade_holds_broadcasts` keeps parts and stages unsent
from `A − 11`. Every first broadcast, Immediate ones included, judges the hold
at the later of the wallet's tip and the server's, read fresh
(`live_chain_tip_height`): a desktop that wakes near the upgrade can broadcast
before sync catches up, and a cached tip can predate the sleep. While the
server's tip cannot be read, nothing is sent. While a run is held, the
foreground does not mark its parts for new signatures, so a wallet catching up
after activation leaves them for the stop.

The iOS outbox holds each part by the height it was signed for, as the
foreground does; a part saved by an older build has none and is held by the
tip until `A`. It reports a held part to Dart, which waits rather than
treating it as a failed broadcast. From NU7's activation the expiry modulus
changes, so the outbox finds old-branch parts' expiry no longer canonical and
marks them for new signatures instead of sending them; the foreground stops
the run once it scans `A − 1`.

**Stop.** `stopped_by_upgrade` is terminal. A run stops at either of two
points:

- when a broadcast is rejected after activation
  (`stop_run_if_network_upgrade_invalidated`), judged at the later of the
  wallet's and the server's tip; while the tip cannot be read the run waits
  instead of failing;
- after a sync whose fully scanned height reaches `A − 1`
  (`network_upgrade_stops_run`). Waiting for that scan lets parts mined before
  the upgrade confirm first, so the receipt reports them as moved.

Stopping releases the run's note locks. It also expires, in the wallet, the
run's unmined transactions for the ended branch at that branch's last block:
the network can no longer mine them, so their inputs return at once instead of
at the ZIP 318 expiry, weeks later. A reorg that mines one restores it when the
wallet scans the block. Migration status keeps the run as a receipt while
Orchard funds remain, so the rest can move in a new run under the new branch.
Writers that move a run forward skip a stopped one, so a part saved during the
stop cannot undo it.

**Start.** Software starts, Keystone prepares and batch signing, draft creation
and Immediate builds call `ensure_migration_can_start`. A Private run is also
refused when its first part might not leave before the hold, counting the
longest wait for its proofs the preparation could draw
(`ensure_first_part_precedes_upgrade_hold`): it would be held and stopped after
paying for its preparation.

A new run refuses a schedule drawn before the upgrade
(`validate_new_run_schedule`): a plan reviewed before NU7 and started after it
would pass its delays in a third of the time. Each schedule entry records the
blocks per reference block it was drawn at; one saved by an earlier build
counts as drawn at one. A saved draft resumed after the upgrade takes the
schedule approved then, or a fresh draw when it is resumed without a new
review, and a Keystone run that has signed nothing redraws before its first
batch. A wallet without a scanned tip is not held: it has no target yet.

**ZIP 318 durations.** ZIP 318 states delays, the anchor bucket interval and
the expiry modulus in 75-second reference blocks. From NU7 each one spans three
blocks:

- The expiry modulus becomes 103,680 and anchor boundaries fall every 432
  blocks. Vizor takes these from Common's `zip318` helpers.
- `schedule_delays_in_blocks` reports schedule gaps in blocks at the wallet's
  next height.

A schedule drawn before activation keeps one block per reference block. Its
parts past activation are held and stopped, so ZIP 318's rule to sign them
for both branches is not implemented. The iOS outbox redraws overdue parts
with the spacing at each part's start, and Rust checks receipts the same way.

## NU7 block spacing

Block spacing drops from 75 to 25 seconds at NU7. Every estimate splits each
span at activation:

- `block_times.rs` for birthday and date conversion. The mainnet table updater
  accepts 25-second averages, so it keeps running after activation.
- `BlockSpacing` and `blockSpacingProvider` in Dart for wait-time text. They
  read `get_block_spacing_schedule`, which takes the 25-second value from
  Common's spacing ratio.
- The iOS outbox check cadence.

If the schedule cannot be read, Dart falls back to 75-second spacing, which
only affects estimates.

## NU7 announcement

Home shows the NU7 announcement once per network after the tip reaches
activation. From then on the Ironwood announcement no longer shows. Wallets
with no account born before activation skip it.

## When the next upgrade is scheduled

The hold, stop, expiry cap and copy use the activation heights from
`WalletNetwork` in `rust/src/wallet/network.rs`. Check the rest:

- **Block spacing or ZIP 318 parameters.** If they change again, update
  `block_times.rs`, Dart `BlockSpacing` and the iOS outbox cadence, which
  restates the 75- and 25-second spacing in Swift for its check estimates.
  The outbox's expiry and schedule spacing come from Rust.
- **Hardware signing.** Check
  `orchard_circuit_version_for_consensus_branch` in `pczt.rs`: it keys on the
  branch's Orchard protocol revision. Also check whether Keystone and Ledger
  firmware accept the new branch. Ledger apps before 3.10.0 reject NU7, so
  the serializer refuses an NU7 PCZT unless `LedgerAppSupport.nu7_branch`
  says the connected app accepts it; a new branch needs its own flag and
  minimum version in `ledger_capability.dart`.
- **Announcement.** `nu7AnnouncementProvider` keys on NU7; a new upgrade
  needs its own copy and seen key.
