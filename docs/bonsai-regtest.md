# Bonsai payments on Regtest

Use a disposable seed and the indexed Zakura and ztreamer from the Bonsai integration branches. The demo chain activates NU6 through NU7.1 at height 103 and accepts Bonsai outputs starting at 104. Set Vizor’s Regtest server to the local ztreamer. Indexed discovery discloses the receivers queried to that service.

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

After sync reaches height 103, open **Receive → Transparent → Quantum-Safe** from a software account (for `pqnet`, use its height-2 schedule below). The QR and copy action use the same single-receiver `turegtest` address. The software signer provisions four public keys at a time. Subsequent addresses can be issued from that window without loading the seed again. The wallet library also supports restoring the window from the seed. Hardware accounts cannot issue Bonsai addresses, including from previously provisioned public keys. Ledger and Keystone Bonsai signing remain blocked until their physical firmware, derivation and transport are qualified.

The wallet-library Regtest test exercises legacy funding, spending with fresh Bonsai change, a mixed-input payment, restart and seed recovery. Its Keystone adapter runs the firmware signing code on the host. Physical QR signing requires firmware and transport qualification.

## Tested revisions

| Component | Revision |
| --- | --- |
| Common | `b1904be7e9933d69cbb2a5744f5190d16bbb7fe7` |
| Zakura node | `44146b2965afe718e58d069330e9fd7036ffbef8` |
| ztreamer | `da51847c774d380bed77e8c77599a92be12b6b8e` |
| Wallet libraries used by Vizor and voting | `90bb7359cf0433d4fb0afb698b2dfab39527ce01` |
| Keystone host signer | `eb22ebb29624fbc569de5a7a59180588c7181ded` |
| Voting | `659d8dae227232e9fe7095fc6a4652ace3460dda` |
| Voting circuits | `726727a54303b76a072d61bdee0a0c5a968ad231` |

The wallet-library signing test with automatic input selection runs at `a4bfe1c293e888c52770d28c0dd43618da51f27e`. Vizor keeps the revisions above unified with voting and ports the verified coin-reader into its Regtest Send adapter. A shared development network must identify as Regtest and serve the Bonsai address index for the same protocol and activation schedule.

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
Discovery runs after foreground scan completion for provisioned accounts; entering a
Quantum-Safe recipient also completes discovery and requests missing public keys through
the unlocked software signer. Funds require six confirmations before spending.

The prototype uses the existing four-key recoverable window for receive and change.
After its paid window is exhausted, the library waits for the 1,000-block settlement
threshold before advancing it. This is an address-window rule, not a requirement to wait
1,000 confirmations before spending a received coin. Do not lower it to accelerate a
shared-chain test.

For `pqnet`, all four activation-height defines in the launch command are `2`, rather
than the local demo's `103`/`104`. Obtain its current endpoint, deployed SHAs and block-2
chain ID from the operator status output. Verify `GetLightdInfo.chainName == regtest`,
`pqTransparentSupport == true`, and the matching `fffffffe` branch before connecting.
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
