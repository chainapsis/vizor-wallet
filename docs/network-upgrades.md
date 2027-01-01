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
same connection. The lightwalletd block cache can trail its node after a
new block. The wallet adds up to three seconds of delay between retries
while the heights disagree. A conflicting network, branch or
activation stops the send.

After NU8, software sends and shielding can use an unfamiliar branch ID under
the installed NU8 rules. Built-in public mainnet endpoints require agreement
on that ID from two reviewed operators. Custom endpoints, testnet and regtest
use the selected server alone. RPC metadata cannot prove rule compatibility.
The selected ID stays local to the payment and its announced next upgrade
bounds expiry. The three-block relay margin counts from the later of the
wallet's target and the server's next block. Hardware requires a known ID.
A reviewed Quantum-Safe request must still match the live branch and fit
its expiry window. Vizor checks the selected server before showing a
Keystone or Vizor Vault signing QR and checks again when
the signed reply returns. If the branch changes while the QR is in flight,
Vizor refuses submission. This cannot revoke a signature held outside Vizor.

Before submitting or retrying a stored payment, Vizor checks the signed NU8
or unfamiliar ID on the connection that will send it. A mismatch leaves the
original bytes pending for retry. Vizor never rewrites a signed transaction
to follow a new ID.

For scheduled migration parts and denomination stages, the foreground wallet
records a broadcast attempt only after the route and branch checks succeed.
A failed check leaves any earlier attempt intact. A lagging server can still
report the previous branch, so the wallet checks the mismatch again before
retiring a schedule. It keeps the signed parts if the server is behind,
the mismatch clears, or the check fails. A confirmed change stops the run
for the upgrade or requires a fresh schedule. Stopping migration or
resubmission during these checks prevents the next submission, including a
retry. Once an attempt is recorded, an uncertain network response still
requires reconciliation before its inputs can be released.

The iOS background migration outbox uses compiled activation heights and skips
the live branch ID check.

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
| `A − 11` to `A − 2` | Migration parts and preparation stages are not broadcast. New Private migrations, Keystone prepares and Keystone batch signing are refused. A Private run whose first part would land here is refused earlier. |
| `A − 4` to `A − 2` | Sends, send-max, one-step migrations, shielding, swap deposits and Gift Cards are also refused: their expiry, capped at `A − 1`, is too close for nodes to accept. Swaps that send ZEC and Gift Card creation stop before they start. |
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
success. A temporary lookup failure leaves both signed transactions in the
wallet for sync to retry. If the payment expired or its branch permanently
changed, only the funding transaction is stored. Discovery runs before
the wallet reserves the SQLite writer for submission.

For Quantum-Safe TEX payments, Vizor also checks the signed second
transaction against the submitting server immediately before handing it
off to the ordinary wallet. If that check fails, the signed pair stays in
Quantum-Safe recovery. After handoff the ordinary wallet rechecks each
v5 or later payment on every submission attempt. The signed expiry must
still fit the branch and leave at least three blocks after the later of the
wallet and server targets. A held transaction remains available for mined
reconciliation even after expiry.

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
from `A − 11`. Every first broadcast judges the hold at the later of the
wallet's tip and the server's, read fresh (`live_chain_tip_height`): a desktop
that wakes near the upgrade can broadcast before sync catches up, and a cached tip can predate the sleep. While the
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

**Start.** Software starts, Keystone prepares and batch signing and draft
creation call `ensure_migration_can_start`. A one-step migration is a send and
follows [its rules](#sends). A Private run is also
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

## Home upgrade announcements

No upgrade announcement is currently configured. The migration CTA, progress,
and completion screens follow wallet state independently of announcements.

Register announcements in `configuredHomeAnnouncementsProvider` in
`lib/src/providers/home_announcement_provider.dart`. Each has an activation
provider and a unique positive sequence number. Give each new announcement
a higher number than every previous one. Keep numbers stable across releases,
including when removing old entries. List order does not matter.

The app root starts eligibility tracking before onboarding. A successful
startup without a wallet excludes every registered sequence through the
highest one, even before activation. Creating or restoring a wallet later
does not change that cutoff. A full wallet reset applies the same rule.
Blocked startup and failed password rotation recovery defer the decision.

Each activation provider exposes `AsyncValue<bool>`. Home subscribes to all
eligible checks together and evaluates the results from newest to oldest.
Only a confirmed `false` advances to the next candidate. A `true` wins immediately
even if older checks are pending. Loading, refreshing or failed checks block
older notices without blocking Home. Each condition owns its timeout and error
policy. Return `false` only when falling back to an older notice is appropriate.
Remove superseded notices from the registry.

When adding UI, have both form factors watch `homeAnnouncementProvider`.
When Home is visible and ready, call
`takeForPresentation()` on the history notifier and show only its non-null
return value. This consumes the single presentation allowed per app launch.
Call `dismiss()` when closed to skip that sequence and all earlier ones on
that network across all accounts on subsequent launches. An interrupted
presentation can be retried on the next launch.

## Optional note consolidation before NU9

During NU8, Home can offer Keystone, Ledger and Vizor Vault accounts a review
of same-pool consolidation transactions. A software account gets it only if the
plan combines one-time notes, the payouts and refunds of swaps made with Enhance
swap privacy on. Software accounts without any still make the public tip request, so
asking doesn't tell the server which ones hold them. Hiding the card does pause
the request. This is independent of announcement history.
Hiding the card saves a 72-hour deadline scoped to the network and account.
The card disappears silently. On expiry the wallet checks eligibility again.
Cancel closes the review without hiding the card. Home is the only entry
point for this optional flow. A key switch will still be necessary after NU9.

The wallet checks the current branch reported by the selected server against
the scanned tip and suppresses the card near the next upgrade. A local preview
excludes dust and waits for pending change and migrations. A hardware account's
unmovable Sapling balance alone does not block this offer. No device signs for
one-time addresses, so a hardware account's preview and execution leave out any
notes there.
Ordinary Send, including its own consolidation, is unchanged. No note
identifiers, values or counts are sent to a server to decide whether to show
the card. Simultaneous upgrade checks share an in-flight public query.
A matching report of active NU9 suppresses further preparation polling for
that server while Home is watching, unless the tip rewinds below activation.

The planner in `rust/src/wallet/sync/consolidation/nu9_preparation.rs` models
[separate key switches](https://github.com/zakura-core/wallet-libraries/blob/528cad4b60afe81fa783f420da7d5c0a5cd66dc3/librustzcash/zcash_client_backend/src/pq_shielded.rs)
for Orchard and Ironwood. Each switch takes up to ten notes from one pool,
since more proofs would show that one account holds more notes. These are
planning assumptions for NU9. Today's NU8 consolidation transactions take up
to 15 Orchard or 16 Ironwood inputs.

Notes at a one-time address share a switch only with others at that address. So
the planner counts at least one switch for each address, and combines those
notes first. Say a software account holds 5 ordinary notes and 5 one-time notes,
each at its own address. That is six switches. Combining the one-time notes
makes one ordinary note, and the 6 notes left take one switch. A one-time note
that isn't worth a switch counts too, since it would stay behind otherwise.

The initial target minimizes the sum of the two pools' switch counts, then
the number of consolidation transactions, then proof count and input costs.
It reserves an original note in each affected pool and caps a review at 32
transactions. With 9 Orchard and 25 Ironwood notes, the initial target is
9 and 10. Consolidating Orchard would still leave one Orchard switch.

Before offering the plan, `nu9_preparation/estimate.rs` simulates switching
each pool's old notes largest first, then repeats with the untouched notes
and actual NU8 outputs after fees. Each group of ten must cover the fee of
its own switch. An Orchard switch has an Ironwood output JoinSplit funded by
the Orchard withdrawal. Neither pool can use the other's balance.

The [SDK Regtest weights](https://github.com/zakura-core/common/blob/58530c030c9015c6c52200d1ded110993e3af246/crates/zcash_primitives/src/transaction/v7/pq_shielded/fees.rs#L71-L102)
use 400 zatoshis per logical action. A conservative model budgets 0.003 ZEC
for an Ironwood switch and 0.005 ZEC for an Orchard one, which has a second
proof for its Ironwood output JoinSplit. Under both fee models, **each pool
being consolidated** must independently retain a positive switch count, reduce
that count and increase its net switched value. Savings in one pool cannot
justify spending in the other.

If the initial plan fails, the wallet keeps any valid side and searches
the other pool in order of increasing input count, reusing full batches.
It checks actual amounts even for reductions that leave the same number of
groups. For example, take 126 Orchard notes of 10,000 zatoshis and 11 of
600,000. The initial target of 20 notes combines only small ones, so the
large ones still need two switches. Combining nine of those as well leaves
11 notes, and only the largest ten can pay for a switch. The wallet combines
eligible plans if they fit the original transaction budget. Otherwise it
prefers fewer transactions, then fewer inputs and lower fees. It rechecks the
resulting plan with the actual notes and outputs.

The wallet may include up to three extra inputs **in total** in the selected
pools' final batches. It ranks candidates by the sum of independent switch
counts over every split of one to three future notes between the pools. Ties
favor fewer extra inputs. For example, 15 Ironwood notes become 7 instead of
10, which leaves room for three more before a second switch.

Both fee checks still apply. Compared with the original plan, each pool
must avoid adding a switch and may lose at most its own additional NU8
fees. No extra consolidation transaction is allowed. For Keystone, the
expanded plan must also fit one estimated QR signing round. If no candidate
improves the count estimates within these limits, the original plan stands.
Signing uses only the reviewed plan and never searches for a replacement.

Small tails may remain unswitched. The review shows only the actual NU8
consolidation fees. Revisit the estimates, selection and device limits when
NU9 and hardware support are final.

The review shows the original plan totals throughout signing. Each remaining
batch is checked locally against the reviewed inputs and fees. If an earlier
output becomes spendable between approvals, the wallet checks the transaction's
recorded inputs, pool and output value against the earlier reviewed batches.
Matching internal change stays out of selection and counts once toward the
target. Other newly spendable deposits or change invalidate the plan. This
uses only the wallet database and the in-memory approval tokens. Software signs
sequentially, Keystone can sign several transactions per QR request, and
Ledger and Vizor Vault approve one transaction at a time. The normal Send
flow retains its separate payment-based trigger and target.

Before the first submission, a changed plan requires a fresh review. After
any submission, the wallet stops if the remaining plan changes. Home reports
how many transactions were submitted, or the review itself for a software
account. Activity tracks each transaction
separately, including its fee and the wait for spendable change. Only an
explicitly uncertain submission with a transaction ID triggers the retry
warning. This evidence lasts for the session and clears on observation.
An unmined transaction alone does not imply a submission error.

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
  firmware accept the new branch. Ledger apps before 3.10.0 reject NU7 and
  apps before 3.12.0 reject NU8, so the serializer refuses such a PCZT unless
  `LedgerAppSupport.nu7_branch` or `nu8_branch` says the connected app
  accepts it. A new branch needs its own flag and minimum version in
  `ledger_capability.dart`.
- **Announcement.** Retire outdated content and decide whether to add a new
  [Home upgrade announcement](#home-upgrade-announcements).
