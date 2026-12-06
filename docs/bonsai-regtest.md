# PQ transparent payments on Regtest

Use a disposable seed and a fresh wallet database on the NU8 development chain.
Older demo databases use an incompatible receiver schema. Keep them separate.
Indexed discovery reveals the queried receivers to the service. Use a trusted
Regtest endpoint with both PQ transparent and block-pinned receiver history support.

For the shared chain with activation at height 2, use a local tunnel to the
operator's gRPC endpoint or set `BONSAI_ZTREAMER_URL` to its HTTPS URL.
Confirm the server reports Regtest and the expected chain tip before importing.

```sh
VIZOR_BONSAI_REGTEST=1 fvm flutter run -d macos \
  --dart-define=ZCASH_DEFAULT_NETWORK=regtest \
  --dart-define=ZCASH_E2E_LIGHTWALLETD_URL="${BONSAI_ZTREAMER_URL:-http://127.0.0.1:9067}" \
  --dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT=2 \
  --dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT=2 \
  --dart-define=ZCASH_REGTEST_BONSAI_ACTIVATION_HEIGHT=2
```

The last height configures both NU8 and PQ transparent payments. For a restore,
choose a birthday at or before the first receipt and within the current chain.
Wait for the unlocked software account to finish sync and receiver discovery.
Open **Receive → Transparent → Quantum-Safe** to copy or scan the same single-receiver
`turegtest` address. Hardware accounts cannot issue or sign with these keys.

## Quantum-Safe Send

The existing desktop and mobile Send composer, Review, authentication and result screens
support software-account v7 payments. A selected Bonsai receiver is labeled `Quantum-Safe`.
This means post-quantum signature protection; addresses and amounts remain public. Memos
are not supported. Ledger and Keystone remain blocked.

Home shows Quantum-Safe holdings in a separate companion card below the existing
Shielded card on desktop and mobile. Quantum-Safe funds are excluded from the
ordinary balance total and its persisted cache. The card waits for an account-scoped
Quantum-Safe read instead of treating an unknown balance as zero, and shows available
funds only after sync establishes the current tip. Its Receive action reuses the
Bonsai address flow; Details shows funds that are not currently spendable, including
confirmation waits and reservations. Hide balance masks all of these amounts.

The adapter supports legacy transparent funds, Quantum-Safe funds, and their combination
paying a Quantum-Safe receiver. A wallet with Quantum-Safe funds and no spendable shielded
funds can also pay a legacy transparent receiver. Shielded inputs and shielded recipients
are not supported by the current v3 signing envelope; the app does not automatically
unshield funds to work around that limitation.

Fee and Max quotes do not issue keys or reserve inputs. Review reserves the exact payment;
canceling an unsigned review releases its inputs and returns an unexposed change key when
no later issuance has advanced the key pool. Signed requests and their input reservations
survive broadcast timeouts and are retried with identical bytes during indexed discovery.
After a foreground scan, the unlocked software account can supply missing public
keys. Receive and Send also complete discovery before using the account. A pending
payment stays queued until the complete receiver window has been checked against
the current block. Funds require six confirmations before spending.

The wallet library manages the recoverable window for receive and change. When
that window fills, further issuance can require settlement even if a received
coin is already spendable.

## SHA-2 acceleration

This branch includes the target-gated SHA-2 assembly change from Vizor PR #1148
(`d3f5c4ec3577f7eadcf9be4ca2c78fb154e2ef08`). It enables SHA-2 0.10's `asm`
feature on little-endian Apple AArch64 and non-Windows x86-64, retaining runtime
CPU detection and software fallback. Other targets keep their existing selection.

In the original benchmark, the pinned `zakura-pq-keys` used `zpq-sha2-160` at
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
