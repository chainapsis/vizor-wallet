# NU9 shared devnet transactions

This opt-in suite runs the five wallet flows from [Vizor #1573](https://github.com/chainapsis/vizor-wallet/pull/1573)
on the team's Testnet fork, then makes an Ironwood payment from each key switch and eight hybrid payments. It uses the Rust wallet libraries with temporary
SQLite databases. The Flutter UI, hardware signers and private recovery service
are outside this check. The runner trusts the devnet Ztreamer for recovery roots
and downloads compact data. It cannot mine or reset the fork.

## Run

Use Python 3.12 or later on macOS or Linux and the repository's Rust toolchain.
From this directory, build the isolated driver and read the current generation.

```sh
cargo build --release --locked
generation=$(curl --fail --silent --show-error --max-time 15 https://nu9-devnet.valargroup.dev/api/status | python3 -c 'import json,sys; print(json.load(sys.stdin)["network"]["generation"])')
```

Reserve one **All three pools** copy on the team's NU9 dashboard. Use only
the worthless devnet fixture for this generation. Each of Sapling, Orchard and
Ironwood should hold two notes worth 0.75 TAZ in total. Use a new output directory
outside the checkout. Enter the reserved words at the hidden prompt, never in
command arguments, logs or source files. Clear the clipboard afterwards.

```sh
run=$(mktemp -d)/receipts
python3 suite.py "$run" --generation "$generation" --broadcast
```

The run spends the six original notes, shields the withdrawal coin, and spends
one of the two resulting notes to send 100,000 zatoshis to a second PQ transparent
receiver with Ironwood change. It waits for the network's own blocks. The
test account uses index zero for the original notes and both key switches, one
for the PQ transparent receivers, and two for shielding and the unshielding
change. The other shielded note stays unspent.

A key switch pays the account that made it, so the two new payments also use
index zero. The runner selects the source pool for each switch and locks unrelated
notes only in its temporary wallet when selecting payment inputs. Each
payment spends the note from one switch, sends half to a fresh account (three for
Orchard, four for Ironwood) and returns the rest as change. Separate scans check the spend identifiers, spent and untouched notes,
and the exact amounts that the recipient and the sender hold afterwards.

## Hybrid recovery

The first hybrid payment spends ordinary change from the Ironwood flow. Two
software wallets then take turns spending the last payment. Both use account
zero and the first external hybrid address. The peer uses a separate mnemonic
derived deterministically from the reserved fixture so the worker can resume
after a restart. These are linked test identities. Anyone with the fixture
can recover both. Never use real funds.

Each transfer starts in a fresh process with empty wallet databases. The scan
starts at the birthday checkpoint and requests Ironwood opaque payloads.
The sender reconstructs outgoing history by looking up transactions identified
by its own scan on the public devnet. These requests disclose transaction IDs.
The test uses the previous receipt to select a note only after recovery.

The driver checks the input nullifier, payment memo, recipient note and internal
change. The controller independently accounts for every unspent switched
Ironwood note in both wallets from the ordinary and hybrid receipts. The last
transfer exercises SQLite restart, rewind, replay, tip-first scanning and
missing payload rejection on local copies of live blocks. It never reorganizes
the network. The dashboard reports the rescan checks under the last transfer.

A node only accepts proofs made with the circuits it runs. When the devnet moves
to a Common revision that changes them, move the Common and wallet-libraries pins
in `Cargo.toml` too. An older pin fails at the first send.

Open `report.html` in the output directory. Keep `results.json` with it.
The journal contains test transaction IDs, amounts and block hashes. Keep it
local. Neither file needs a seed to read. Each expected invariant has a result.
A failed check stops the flow. Unreached checks stay marked “Not run”.
A recheck restores the initial wallet at the original scan height and repeats
the receipt checks without spending those funds again.

## Interrupted runs

Use the same directory, generation and reserved test wallet. The controller
journals a signed ID before authorizing each broadcast. It checks existing IDs
again and never automatically resends an uncertain submission.

```sh
python3 suite.py "$run" --generation "$generation" --resume --broadcast
python3 suite.py "$run" --generation "$generation" --verify-only
```

The first command continues unfinished work. The second can only check
receipts. Ztreamer must return the original signed bytes, the transaction in
the compact block and the expected wallet effects. The public node status
feed exposes only recent blocks. A recheck compares the recorded node hash
with the fresh block and both explorer pages. If the first observation fell
outside that window, the suite reports missing evidence. A reset invalidates
the run. A changed birthday checkpoint or NU9 schedule requires reviewing
the fork settings before testing again.

## Read-only restore against a local Ztreamer

With a local Ztreamer following the shared fork, set `NU9_ZTREAMER_PORT` to
its loopback port. From this directory run
`cargo test --locked nu9_devnet::restore_switched_account -- --ignored --exact`
with the reserved all-pools-9 mnemonic supplied on standard input. Use only
the public devnet fixture. The test requests full transactions and nullifiers
to check a payment and a key switch against the compact blocks. It restores
the source account in memory and checks for a positive switched note.
It never signs or broadcasts a transaction.

## Offline checks

```sh
python3 -m unittest test_suite
cargo test --release --locked
```
