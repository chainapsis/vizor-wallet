# Key switch

NU9 replaces the keys that spend Orchard and Ironwood funds with a Bonsai key,
which a quantum computer cannot forge. A wallet moves its funds to the new key
with a transaction called a key switch. After the network's cutover, only the
new key can spend.

This is a draft. NU9 runs on test networks only, and its formats still change.

## What the user sees

1. **Home** shows a banner with the amount that needs the switch. The balance
   is one number over old and new keys.
2. **The switch** has the screens of the other one-step moves: an
   introduction, a review with the fee, one button, and a page that says it was
   sent. A Keystone account scans in between, see below.
3. **Activity** shows one row for it, and the balance drops by the fee.
4. **Receive** shows a new address once nothing is left at the old ones. The
   old address keeps working.
5. **Send** spends the new keys' funds only. An amount that needs funds at the
   old ones asks the user to migrate those first.
6. **A late payment to an old address** raises the balance and brings the
   banner back with that amount.

A wallet with many notes needs more than one transaction. The review shows the
total, and one button runs them all.

## One account, two viewing keys

The new keys belong to the account the user already has. Its new viewing key is
the old one with another `rivk`, which commits to the Bonsai public key. `ak`
and `nk` stay, so a note has the same nullifier under both.

The wallet library stores the new viewing key with the account and marks each
note received under it. So balances, activity, restoring and the mempool need
no special cases. A second hidden account would have needed one in every
feature that lists accounts, sums a balance or shows a transaction.

Where the new viewing key comes from:

- **A software account** derives it from the seed when the account is made. So a
  restored wallet finds its switched funds in the first sync.
- **A software account from an older version** gets it once it is unlocked and
  synced, in the step that also fetches missing Quantum-Safe keys
  (`refresh_bonsai_account`). The blocks since NU9 are then scanned again. This
  is how a second device finds funds that the first one switched. That step
  does not run with Private queries on, and the wallet then learns the key at
  its own first key switch.
- **A Keystone account** gets it from the device by QR, once, at its first key
  switch. A restored Keystone account whose funds are at new addresses shows
  "Share your Keystone's new keys" on Home. Until then its balance leaves those
  funds out.
- **A Vizor Vault account** gets its switched viewing key from field 25 of the
  account QR, independently of the public Quantum-Safe receiver. Scan a new
  export for an existing account to add the keys in place and rescan blocks
  from NU9. Vizor verifies the binding to the account and its fingerprint
  before storing the keys.

Blocks before NU9 are not tried with the new key, so scanning them costs what
it did before.

## Which notes a transaction spends

| Transaction | Spends |
| --- | --- |
| Key switch | Notes at old addresses: Ironwood, and Orchard from before that pool closed |
| Send | Notes at new addresses, at most 15. Before NU9, Ironwood notes at old addresses |
| Sapling move after NU9 | Sapling notes, see [Sapling migration](sapling-migration.md#after-nu9) |

From NU9 on, funds at old addresses count in the balance and not in what the
account can spend. The banner names them. New keys can pay only addresses with
an Ironwood receiver, so shielded funds can't go to the vault either. A Gift
Card holds its funds at an old address, so it can't be redeemed from NU9 on yet.

A key switch takes up to three groups of ten notes, one or two of them Ironwood
and the rest Orchard. The total of each Orchard group is public, so two groups
share the Orchard notes evenly. A payment takes up to 15 notes. Both stay under
the 320,000 bytes that nodes relay. The largest seen on the test network were
304,676 and 257,018 bytes.

## A Keystone account

The device signs, and the phone or computer makes the proofs. One dialog runs
the whole exchange:

1. If the wallet lacks the account's new keys, it asks for them with one QR
   code and one scan back.
2. For each transaction it shows a request, and scans the approval. A reply for
   another transaction or another account is refused.

Closing the dialog frees the notes and returns to the review.

The transaction is stored before it is sent, as for a software account, and not
sent first as other Keystone payments are. Sync sends it again if no server
took it, so an unclear answer cannot lose it.

Ledger and Vizor Vault cannot approve a key switch yet. Vault NU9 transaction
signing, including key switches and shielded payments, follows in Step 2.

## Where the code is

| Part | Place |
| --- | --- |
| Choosing notes, building, proving and storing key switches and payments, and the Keystone request | The wallet library's `pq_shielded` module |
| Reserving, broadcasting and sending them again | `key_switch` in `rust/src/wallet/sync` |
| Merkle paths in the rehashed note trees | The wallet library's `recovery` module, updated from the server |
| Banner, screens and progress | `PoolCrossing.oldKeysToNewKeys` in `lib/src/features/migration` |
| Keystone dialogs | `keystone_bonsai_keys_dialog.dart` and `keystone_approval_dialog.dart` |

## Testing

`scripts/nu9-devnet/run-macos.sh` opens the app on the NU9 test network with a
picker of funded test wallets.

The Keystone simulator can stand in for the device. With `NU9_QR_BRIDGE` set to
a folder, the app writes its QR codes to `vizor_out.txt` there and reads the
simulator's from `sim_out.txt`, so neither needs a camera. Only debug builds
have this bridge.

A Keystone only shows a Mainnet viewing key, which a Testnet wallet refuses, so
`scripts/nu9-devnet/connect-keystone.sh <wallet> <copy>` shows the app the code
that connects one of the network's Keystone wallets. The simulator, with the
same words, answers everything after that. Enter 4793853 as the wallet birthday
height, or the sync starts far before the network's own blocks.

### How Vizor recovers spend paths

Vizor still scans compact blocks to discover notes in all three pools. When
spending, it reconstructs Sapling and Orchard paths from compact data up to
the last block before NU9. On Mainnet and public Testnet, Vizor tries private
information retrieval (PIR) first for Ironwood, even with **Private queries** off.
It checks the publisher's head against the scanned block and Ztreamer's
Ironwood root before making encrypted queries. Notes in the same group can
share a query. Cached paths and notes in the unfinished group may need no
query. The service publishes a block some seconds after the chain has it, so
Vizor waits up to 30 seconds for it to catch up. If no server is selected or
the service stays unreachable, Vizor asks before downloading compact recovery
data. **Use public queries** lets the
server see the requested block ranges for this transaction. **Cancel** stops
the spend. The next transaction tries PIR again. Failed verification stops
the spend without offering public recovery.

An Orchard-only key switch and shielding only need the Ironwood destination
root. Vizor updates the Ironwood paths for them too, because the wallet library
checks the root against the last update. A Sapling withdrawal needs neither,
because it pays a transparent address. A combined
switch uses both the frozen Orchard paths and the verified Ironwood paths in the
same transaction.

On Mainnet, Vizor uses the active **PIR endpoint** in Settings. It can check
server availability even when **Private queries** is off. Public Testnet has
no published server list. Set a custom HTTPS base URL under **PIR endpoint**
to use it for Ironwood. Without one, Vizor asks before using public queries.
Vizor appends `/recovery-witness/v1` to the base.
These settings do not activate NU9 or enable other PIR services on Testnet.

The NU9 devnet with activation at 4,795,153 uses its own publisher.
For a debug build with a local publisher following this fork, set
`VIZOR_RECOVERY_WITNESS_PIR_URL=http://127.0.0.1:29874` at launch.
The default is the shared devnet's HTTPS service. The loopback override
requires direct mode. Regtest keeps compact recovery.
