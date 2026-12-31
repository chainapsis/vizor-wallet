# Sapling migration

Sapling is an older shielded pool that is closing. Since NU8 (mainnet block
3,685,000) nothing can enter it, and pausing withdrawals from it is proposed
for January 12, 2027. The date and the block height are not settled. Funds still
in the pool then cannot be spent until the network opens a way out again.

Vizor therefore keeps Sapling funds apart from the rest of the wallet and helps
the user move them to Ironwood, or from NU9 on to the post-quantum vault.

## The rules

1. **Only the migration spends Sapling.** No send, swap, Gift Card or other
   feature picks a Sapling note.
2. **Only the migration shows Sapling.** The amount appears in the Home banner
   and on the migration screens, and in no other balance.
3. **An uncertain signal changes the wording, not the way out.** One server
   saying the pool is frozen does not hide the migration for good.

## Sends and balances

`ordinary_send_spend_pools` in `rust/src/wallet/sync/send.rs` decides which
pools a send may use: Orchard and Ironwood, or Ironwood alone while an Orchard
migration holds the Orchard notes. Max and fee estimates use the same rule.

| Feature | Pools it spends |
| --- | --- |
| Send, Max, donations, Gift Cards | Orchard and Ironwood |
| Swap deposit from a hardware account, or without a private refund address | Orchard and Ironwood |
| Other swap deposits, shielded vault deposits | Ironwood |
| Sapling migration | Sapling |

`spendable`, `locked` and `total` from `get_balance` leave Sapling out, and so
do the display fields of `SyncState`. A balance cached by an older version is
summed again without it when it is read.

A wallet that holds only Sapling shows a zero balance and the banner. It is not
a new wallet, so Home keeps its usual buttons instead of asking for a first
deposit (`PoolCrossing.holdsFunds`).

**Sending to a Sapling address.** After NU8 this cannot work, so Send refuses
the address when it is entered: "Sapling addresses can't receive new funds". A
payment request gets the same answer, and so does a unified address whose only
shielded receiver is Sapling.

## The move

The user goes from the Home banner to an introduction, a review, and one button
that starts the move. On phones a last page says it was sent; desktop returns
to Home.

A move is one or more ordinary transactions. Each one:

- spends Sapling notes only;
- pays everything but the fee to the account's own internal Ironwood address,
  as change;
- has the fee and the expiry (120 blocks, about 50 minutes) of a normal send;
- is saved in the wallet before it is broadcast, so sync sends it again if no
  server took it.

The amount that leaves the pool is public. The review says so.

**Number of transactions.** One is enough for most wallets. A wallet with many
notes needs several, because each Sapling note needs its own proof and proving
holds the wallet write lock, which keeps sync waiting. The limit is 8 notes per
transaction on phones and 24 on desktop. On an iPhone 12 mini, 1 note took 3.4
seconds and 8 notes took 16 to 17 seconds.

The largest notes go first, so a move that is interrupted has already moved the
most value. Notes worth no more than the fee they add stay behind. If nothing
is worth moving, there is no banner.

**Sapling parameters.** Proving needs files of about 50 MB. The first move on a
device asks before it downloads them.

**The approved amounts are checked.** Each transaction is proposed just before
it is sent. If it no longer matches what the user approved, Rust answers
`POOL_MIGRATION_PLAN_CHANGED`, nothing is sent, and the review shows the new
amounts.

**What ends a move early**

| What happened | What the user sees | The funds |
| --- | --- | --- |
| It failed before a transaction was made | The reason, and the same button to try again | Unchanged |
| No server took the transaction | "Not confirmed yet. Vizor will keep trying." | Held by the saved transaction until it is mined or expires |
| A node said the pool is frozen | "Sapling withdrawals look paused." | Held until the transaction expires, then back in Sapling |

Transactions that were already sent stand. The banner then offers what is left.

In the activity list, each transaction is one row with the kind `migration` and
the source pool `sapling`. This also works for a move made in another wallet,
because the wallet database is asked whether the transaction spent Sapling
notes.

## After NU9

From NU9 on, Sapling funds leave with another kind of transaction, a
withdrawal. Its proof shows that the notes come from the wallet's seed, which a
quantum computer cannot forge. The banner and the steps stay the same. What
differs:

- It can only pay a transparent address, so it pays the account's own
  Quantum-Safe address, and the move ends in the post-quantum vault. Few wallets
  still hold Sapling funds, so Vizor offers no second step to Ironwood.
- Moved funds can go on to another vault, a transparent address or the account's
  own shielded balance. See
  [Shielding coins after NU9](#shielding-coins-after-nu9).
- The introduction and the sent page name the vault instead of Ironwood
  (`PoolCrossing.endsInVault`). The introduction also says that the vault is
  public and that funds can move on to the shielded balance.
- Vault funds are not found while Private queries is on, so moved funds only
  show once it is off. The introduction says so.
- The activity list shows it as a vault deposit from Sapling, with the source
  pool `sapling`.
- It takes one or two notes and costs 0.00056 ZEC. The two oldest go first, or
  the two largest if the oldest two don't cover the fee. Ten notes take five
  transactions.
- It needs no Sapling parameters, so nothing is downloaded.
- It is built on the wallet's newest block, and the wallet must be synced to it.
  If a block arrives first, Vizor starts again. Proving holds the wallet write
  lock. On a Mac Studio the whole move took under 2 seconds.
- It expires after 20 blocks.
- Only a software account can make it, because the proof needs the seed. A Vizor
  Vault account can't move Sapling funds from then on, and Home names the amount
  without an action.

The code is `sapling.rs` in `rust/src/wallet/sync/key_switch`, and the wallet
library picks the notes and makes the proof. NU9 runs on test networks only.

### Shielding coins after NU9

From NU9 on, nodes take coins into Ironwood only as part of a Bonsai payment, a
JoinSplit. Both a withdrawal from the vault and Shield become one. The user sees
the same steps, and before NU9 nothing changes.

- What the account shields for itself goes to its new keys. The vault can also
  pay someone else's shielded address, but not a post-quantum one
  (`FailureCode::PqShieldedNeedsShieldedFunds`).
- It costs about 0.0007 ZEC, more if it spends many coins.
- A withdrawal leaves its change in the vault. Shield takes every transparent
  coin and leaves no change. Change too small for nodes to relay is shielded
  too, so the shielded amount can be a few zatoshi above the typed one.
- A software account and a Keystone can make it. A Keystone signs for at most
  seven vault coins at different addresses at once, or 40 coins in all, and the
  wallet needs the account's new keys first
  (`FailureCode::KeystoneNewKeysMissing`). A Ledger or a Vizor Vault can't
  approve one yet and is refused before anything is signed
  (`FailureCode::HardwareShieldingAfterNu9`).

The code is `shield.rs` in the same folder.

## When the pool is frozen

Nodes that enforce a freeze refuse the transaction with this text:

```
transaction has sapling components, but the sapling pool is frozen from height N
```

`frozen_pool` in `rust/src/wallet/sync/broadcast.rs` looks for it. A Vault
result carries the same text in its message, where `send_flow.dart` looks for
it. A node that refuses Sapling only by its own mempool policy says something
else, and that is treated like any other refusal.

`poolPauseProvider` remembers the refusal per network, across launches, under
`zcash_pool_paused_at_sapling_<network>`. It is forgotten once a later Sapling
move is mined, or when the wallet is reset. Acceptance by a server is not
enough: a node that has not adopted the freeze still takes the transaction,
which then expires.

The Home banner has these states:

| State | Banner | Opens the migration |
| --- | --- | --- |
| Funds can move | "Migrate 3.067 ZEC from Sapling" | Yes |
| A refused transaction still holds the notes | "Can't move 3.067 ZEC from Sapling" | No |
| It expired, and no move was mined since | "Retry 3.067 ZEC from Sapling" | Yes |
| Keystone or Ledger account | "Can't move 3.067 ZEC from Sapling" | No |

While a refused transaction waits to expire, the activity list still shows it
as migrating.

The proposed date is not in the app, because it can change. The app does not
know the freeze height either; it learns of a freeze only from a refusal.

## Hardware accounts

A Vizor Vault account moves its funds like a software account, except that the
user scans and signs each transaction separately. Wallet uses the returned
signatures and Sapling proof keys to prove and broadcast one transaction before
it asks for the next signature. Canceling leaves earlier broadcasts in place.

Vault itself still reviews and signs payments funded by Sapling. Wallet builds
none: sends leave Sapling out for every kind of account, so the move to the
account's own Ironwood address is the only Sapling request it makes.
`SAPLING_MOVE_ROWS` in `rust/src/wallet/vault/support_matrix.rs` lists it.

Keystone and Ledger cannot sign a Sapling spend, so these accounts cannot move
the funds. Home names the amount and offers no action. They could not spend it
in earlier versions either.

## Where the code is

| Part | Place |
| --- | --- |
| Planning and proposing a move | `pool_migration` in `rust/src/wallet/sync`, called through `rust/src/api/pool_migration.rs` |
| Proving, saving and broadcasting | `execute_proposal`, or `prepare_vault_payment` for a Vault account, the same as for a send |
| What differs between pools, in Dart | `PoolCrossing` in `lib/src/features/migration/models/pool_crossing.dart` |
| Banner state and frozen-pool memory | `pool_migration_provider.dart` |
| Running a plan | `PoolMigrationRun` in `pool_migration_run.dart` |
| Screens | `pool_migration.dart` on desktop, `mobile_pool_migration_screens.dart` on phones |

Another closing pool is a new `PoolCrossing` value in Rust and in Dart, with a
picture and an introduction. The screens do not change.

The layouts are shared with the one-step Orchard migration, so a change to them
shows in both.

## Testing

No test needs mainnet funds.

- `scripts/sapling-regtest/run-rust-test.sh` moves Sapling funds on real Zebra
  chains, one that freezes the pool and one that does not. It needs Docker and
  the Sapling parameters. See its [README](../scripts/sapling-regtest/README.md).
- Sapling can only be funded before NU8 activates on the test chain.
- `pool_migration_screens_test.dart` and
  `mobile_pool_migration_screens_test.dart` cover the screens, and
  `pool_migration_provider_test.dart` covers the banner states.
