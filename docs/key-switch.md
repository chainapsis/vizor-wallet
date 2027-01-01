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
   over old and new keys. If a pool's notes need several switches, its banner
   counts them instead: "Ironwood: upgrade 1 of 3", then "Ironwood: 1 of 3
   upgraded". See [One switch at a time](#one-switch-at-a-time).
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
   banner back.

## One switch at a time

A switch moves at most ten notes, so an account with 25 needs three. The user
starts each one, and can stop after any of them. The others wait at the old
keys until the user continues, or a payment spends them.

Vizor offers the next one once the last is mined, about a minute later. Two
switches made within seconds could have the same expiry height and refer to the
same recent block, which would suggest that they belong to one account. So both
pools wait for a switch of either, and for a payment that is one. Until then
Home says "Confirming your upgrade", and so does Send for a payment that needs
the next one. A payment that the notes left at the old keys can make by
themselves doesn't wait.

The count comes from the wallet's own transactions, so it survives a restore.
Payments from old notes count, and a late payment to an old address raises the
total.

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
| Orchard move | Up to 10 Orchard notes, all at old addresses |
| Ironwood upgrade | Up to 10 Ironwood notes at old addresses |
| Send | Notes at new addresses, at most 15, or up to 10 Ironwood notes at old addresses. Before NU9, only the latter |
| Shield, or a payment from the vault to a shielded address | Transparent or vault coins, see [Shielding coins](sapling-migration.md#shielding-coins-after-nu9) |
| Sapling move after NU9 | Sapling notes, see [Sapling migration](sapling-migration.md#after-nu9) |

One transaction can't spend notes under both keys, so from NU9 on an account can
send the larger of what its new keys and its ten largest old Ironwood notes
hold. A send never takes Orchard notes, because their total is public.

From NU9 on, what a send can pay depends on the notes it spends:

| Recipient | From new addresses | From old addresses |
| --- | --- | --- |
| An Ironwood receiver | Yes | Yes |
| A transparent or vault address | Yes, the change stays shielded | No, the upgrade comes first |
| A post-quantum shielded address | Yes, the change goes to one too | No, the upgrade comes first |
| Up to four Gift Cards at once | Yes, from at most five notes | No, the upgrade comes first |
| A Sapling or TEX address | No | No |

So shielded funds can go to the vault and fund a swap. The change of a swap
deposit has the memo that lets a restored wallet find the refund address, also
when nothing is left over.

A Gift Card can be redeemed before and after NU9, see [Gift Cards](#gift-cards).

A key switch takes up to ten notes from one pool, in one proof. The number of
proofs is public, so a second one would show that the account held more. An
account with more notes makes several key switches, and so does one with notes
at one-time addresses, one for each address. The total that leaves the Orchard
pool is public. A payment takes up to 15 notes, which stays under the 320,000
bytes that nodes relay. The largest seen on the test network was 257,018 bytes.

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

The same request covers every payment in the table above, and moves transparent
and vault coins to a shielded address. It then lists the coins, and the device
signs for each with the key it derives itself. A vault signature takes about
four seconds more, and one is enough for all coins at the same address. For a
post-quantum shielded address the phone sends the key that encrypts the note,
because the device has no code for that encryption. So the device shows the
address and the amount, but can't tell whether the recipient can read the note.
The sender's own viewing key still can.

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
- **Send after upgrading** uses `PqShielded` (HWKS v16 kind 3). Vault returns
  an 8,954-byte Bonsai Lite signature.

The Vault signing page shows each request as animated QR frames, then scans
the response. Wallet checks the network, account commitment, operation ID,
round digest and authorization against the reserved transaction before it
finalizes, stores and broadcasts it. Closing the page releases the reservation.
Wallet only offers Vault key switches on Testnet. A Vault payment requires one
shielded recipient. Recovered one-time notes stay in the account, but Vault
cannot sign for them. Wallet skips those batches when it plans an upgrade or
selects old notes for a payment.

## Gift Cards

A Gift Card is a link with the keys of a small wallet. A card made from NU9 on
holds its funds at that wallet's new address, so redeeming it is a payment. A
card from before NU9 holds them at the old address, so redeeming it is a key
switch that pays. The link doesn't say which it is, so a claim looks for both.
Either way, three things differ from an ordinary payment:

- **It spends the notes that the claim just checked**, after two confirmations.
  The claim skips the blocks after the funding when it looks for a card, so it
  scans them before it pays. A proof needs the note tree of a scanned block.
- **The link's keys can't read who was paid.** The library's
  `unreadable_by_sender` leaves out the copy that a sender normally keeps.
  Everyone with the link has those keys.
- **It leaves nothing on the card.** Only if someone added more than another fee
  to it does a rest stay, which moves to the new keys of the link's own wallet.
  The sender's wallet looks for it there too, whichever keys the card has.

A new card sets aside the fee to redeem it, 64,000 zatoshi. Each proof of the
funding puts its own note on the card, and one proof spends up to five notes. A
card that is funded from more than ten notes therefore gets three, which cost
80,000 to redeem. The app tells that from the funding fee, which is above 160,000
only then, and quotes again with the larger reserve. A group is always funded
with one proof.

Redeeming a card from before NU9 costs 120,000 zatoshi. It set aside 10,000 or
2,000, so it pays what the fee leaves, and the app says so before the user claims
it. A card that holds no more than the fee can't be redeemed.

One fee policy decides the keys of a card and its reserve, and the app checks it
again just before funding. An upgrade in between makes the user review again. The
card's old address names a received card in the app's records, even if its funds
are at the new one. A claim wallet that an older version made can't see funds at
the new address, so the app makes it again unless it already sent something.

Two people who open the same link can both send a claim, and only one of them is
mined. A person who comes later finds the notes spent and sends nothing.

A Keystone funds a card with the same request and reply as a payment. Its
transaction id is only known once it is sent, so a card whose funding was cut off
is found by looking at the card's own history, as for a software account.

## Where the code is

| Part | Place |
| --- | --- |
| Choosing notes, building, proving and storing key switches and payments, and the Keystone request | The wallet library's `pq_shielded` module |
| Reserving, broadcasting and sending them again | `key_switch` in `rust/src/wallet/sync` |
| Merkle paths in the rehashed note trees | The wallet library's `recovery` module, updated from the server |
| Making a Gift Card's address and following the card | `derive_new_gift_address` and `register_gift_card_observer` in `rust/src/wallet/keys.rs` |
| Redeeming a Gift Card | `propose_card_claim` and `claim_card` in `key_switch.rs`, and `gift_card_claim` in `rust/src/wallet/sync_engine` |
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

The device needs the test build of its firmware, whose connect screen has a
Testnet switch. Without it a Keystone shows a Mainnet viewing key, which a
Testnet wallet refuses. Enter 4793853 as the wallet birthday height, or the sync
starts far before the network's own blocks.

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
