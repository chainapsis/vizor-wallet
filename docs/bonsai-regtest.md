# Receiving Bonsai payments on Regtest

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

After sync reaches height 103, open **Receive → Transparent → Bonsai transparent** from a software account. The QR and copy action use the same single-receiver `turegtest` address. The software signer provisions four public keys at a time. Subsequent addresses can be issued from that window without loading the seed again. The wallet library also supports restoring the window from the seed. Hardware accounts cannot issue Bonsai addresses, including from previously provisioned public keys. Ledger and Keystone Bonsai signing remain blocked until their physical firmware, derivation and transport are qualified.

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

The wallet-library signing test with automatic input selection runs at `a4bfe1c293e888c52770d28c0dd43618da51f27e`. Vizor exposes receiving in this revision. Ordinary Send, Activity, and the balance display still need Bonsai integration. A shared development network must identify as Regtest and serve the Bonsai address index for the same protocol and activation schedule.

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
