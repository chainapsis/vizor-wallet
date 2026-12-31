# Key switch

NU9 replaces the keys that spend Orchard and Ironwood funds with a Bonsai key,
which a quantum computer cannot forge. A wallet moves its funds to the new key
with a transaction called a key switch. After the network's cutover, only the
new key can spend.

This is a draft. NU9 runs on test networks only, and its formats still change.

## What the user sees

1. **Home** shows a banner for each pool that still has funds under the old
   keys, after the one for Sapling: "Migrate 3 ZEC from Orchard" and "Upgrade
   3 ZEC in Ironwood". Each moves its own pool only. The balance is one number
   over old and new keys.
2. **A switch** has the screens of the other one-step moves: an
   introduction, a review with the fee, one button, and a page that says it was
   sent. Keystone and Vizor Vault accounts approve by QR.
3. **Activity** shows one row for it, and the balance drops by the fee.
4. **Receive** shows a new address after the first switch, or once nothing is
   left at the old ones. The old address keeps working.
5. **Send** pays from the new keys when they hold enough. Otherwise it pays
   from old Ironwood funds, and that transaction is a key switch too: the
   change goes to the new keys, and the review shows that amount. An amount
   that fits neither, but would fit after an upgrade, asks for the upgrade
   first. The button opens it, and the payment is still filled in afterwards.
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
- **A Keystone account** gets it from the code that connects the device. An
  account that was connected with older firmware gets it from the reply to its
  first key switch. If neither happened and nothing is left at old addresses,
  Home shows "Scan Keystone to see full balance", which reads the connect code
  again. Until then the balance leaves out what the new addresses hold. After
  it, Home says that it is finding the funds until the blocks since NU9 are
  scanned.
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
| Orchard move | Up to 20 Orchard notes, all at old addresses |
| Ironwood upgrade | Up to 20 Ironwood notes at old addresses |
| Send | Notes at new addresses, at most 15, or up to 20 Ironwood notes at old addresses. Before NU9, only the latter |
| Sapling move after NU9 | Sapling notes, see [Sapling migration](sapling-migration.md#after-nu9) |

One transaction can't spend notes under both keys, so from NU9 on an account can
send the larger of what its new keys and its old Ironwood notes hold. A send
never takes Orchard notes, because their total is public. It takes one group of
ten old notes when those cover the payment, and a second only if they don't.

From NU9 on a send can pay only addresses with an Ironwood receiver, so shielded
funds can't go to the vault either. A Gift Card holds its funds at an old
address, so it can't be redeemed from NU9 on yet.

A key switch takes one or two groups of ten notes from one pool. The total of
each Orchard group is public, so two groups share the notes evenly. A payment
takes up to 15 notes. Both stay under the 320,000 bytes that nodes relay. The
largest seen on the test network were 304,676 and 257,018 bytes.

## A Keystone account

Every transaction takes one request and one scanned reply, a key switch that
pays someone included. So an account with funds in Orchard and in Ironwood
approves two key switches, or one and a payment. The request has the notes to
spend and what each output is: an address with its text, the account's own
change, or padding. The device fills in its new keys, builds the transaction,
shows what is sent, what moves to the new keys and the fee, and makes the proof
that approves it. This takes about three and a half minutes with the scan, which
the reviews of Send and of a migration say. A payment from new keys only needs
a signature and takes seconds.

- **The reply has the new keys.** The phone rebuilds the transaction with them
  and checks the proof before it trusts them. A swapped key changes the
  transaction, so its proof fails.
- **A phone that has the new keys** also sends the transaction's hash, and the
  device refuses before the long proof if it built another one.
- **A reply that doesn't match** changes nothing. The camera stays open and the
  user can scan again. Closing the dialog frees the notes and returns to the
  review.
- **The transaction and the new keys are stored together**, before anything is
  sent. If the wallet first has to scan the blocks that arrived meanwhile, it
  keeps the finished transaction and tries again. Sync sends it again if no
  server took it, so an unclear answer cannot lose it.

Ledger cannot approve a key switch yet.

## A Vizor Vault account

On Testnet, **Update Vault keys** on Home opens the account scanner when the
paired account lacks field 25, even if it has no visible old funds. Scan a new
export from the same account and confirm the update to return to Home.

- **Upgrade without paying** (`SelfUpgrade`) uses the key switch review. Vault
  proves the switch and returns a roughly 55 KB authorization proof.
- **Pay and upgrade at once** (`PayAndUpgrade`) uses the same Vault approval
  format. Wallet builds a `Request::KeySwitchPayment` draft that pays the
  recipient and moves the change to the account's new keys.
- **Send after upgrading** uses `PqShielded` (HWKS v15 kind 3). Vault returns
  an 8,954-byte Bonsai Lite signature.

The Vault signing page shows each request as animated QR frames, then scans
the response. Wallet checks the network, account commitment, operation ID,
round digest and authorization against the reserved transaction before it
finalizes, stores and broadcasts it. Closing the page releases the reservation.
Vault Mainnet key switches remain disabled pending the Hinoki audit.

## Where the code is

| Part | Place |
| --- | --- |
| Choosing notes, building, proving and storing key switches and payments, and the Keystone request | The wallet library's `pq_shielded` module |
| Reserving, broadcasting and sending them again | `key_switch` in `rust/src/wallet/sync` |
| Merkle paths in the rehashed note trees | The wallet library's `recovery` module, updated from the server |
| Banner, screens and progress | `PoolCrossing.orchardToNewKeys` and `PoolCrossing.ironwoodToNewKeys` in `lib/src/features/migration`, with the words for each in `PoolCrossingFunds` |
| Vault approvals | `wallet/vault/hwks.rs`, `wallet/sync/key_switch/vault.rs` and `vault_sign_dialog.dart` |
| Keystone dialogs | `keystone_approval_dialog.dart` and `keystone_new_keys.dart` |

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

An Orchard move and shielding only need the Ironwood destination root. Vizor
updates the Ironwood paths for them too, because the wallet library checks the
root against the last update. A Sapling withdrawal needs neither, because it
pays a transparent address.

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
