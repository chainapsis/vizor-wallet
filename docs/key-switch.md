# Key switch

NU9 replaces the keys that spend Orchard and Ironwood funds with a Bonsai key,
which a quantum computer cannot forge. A wallet moves its funds to the new key
with a transaction called a key switch. After the network's cutover, only the
new key can spend.

This is a draft. NU9 runs on test networks only, and its formats still change.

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

Blocks before NU9 are not tried with the new key, so scanning them costs what
it did before.

## Which notes a transaction spends

| Transaction | Spends |
| --- | --- |
| Orchard move | Up to 10 Orchard notes, all at old addresses |
| Ironwood upgrade | Up to 10 Ironwood notes at old addresses |

A key switch takes up to ten notes from one pool, in one proof. The number of
proofs is public, so a second one would show that the account held more. An
account with more notes makes several key switches, and so does one with notes
at one-time addresses, one for each address. The total that leaves the Orchard
pool is public.

## Hardware wallets

A hardware wallet can't approve any of these yet. The Vault signer doesn't know
NU9 at all, so it refuses every transaction from then on.

## Where the code is

| Part | Place |
| --- | --- |
| Choosing notes, and building, proving and storing key switches | The wallet library's `pq_shielded` module |
| Reserving, broadcasting and sending them again | `key_switch` in `rust/src/wallet/sync` |
| Merkle paths in the rehashed note trees | The wallet library's `recovery` module, updated from the server |

## Testing

Enter 4793853 as the wallet birthday height, or the sync starts far before the
network's own blocks.

### How Vizor recovers spend paths

Vizor still scans compact blocks to discover notes in all three pools. When
spending, it reconstructs their paths from compact data, for Sapling and
Orchard only up to the last block before NU9. The server sees the requested
block ranges.

An Orchard move only needs the Ironwood destination root. Vizor updates the
Ironwood paths for it too, because the wallet library checks the root against
the last update.
