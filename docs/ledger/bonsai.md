# Ledger Bonsai signing

Ledger signing of Quantum-Safe (Bonsai) payments is for testing only. It is
behind the Cargo feature `ledger-bonsai`, which is off by default, so release
builds leave it out. Without it, every Ledger Bonsai entry point returns
"Ledger Bonsai signing is unavailable for this wallet derivation" before it
reads the wallet, and the app offers no Quantum-Safe receive or send for Ledger
accounts.

## Build

The feature implies `bonsai-regtest`. Set both build switches for the app, plus
the usual [Bonsai Regtest](../bonsai-regtest.md) defines:

```bash
VIZOR_BONSAI_REGTEST=1 VIZOR_LEDGER_BONSAI=1 fvm flutter run -d macos \
  --dart-define=ZCASH_DEFAULT_NETWORK=regtest ...
```

For a Bonsai Testnet fork, build for Testnet with the fork's activation height
instead (see [Private Testnet fork](../bonsai-regtest.md#private-testnet-fork)).

Rust tests:

```bash
cd rust && cargo test --features ledger-bonsai --lib -- bonsai
```

Dart reads the gate from `ledgerBonsaiEnabled()`, which is true only for a
desktop build with the feature.

## Device

- The testnet build of the Zcash app with Bonsai support. It names itself
  `Zcash Test` and derives under coin type 1, on Regtest and on a Bonsai
  Testnet fork alike. On Regtest, readiness accepts that name only in a feature
  build.
- Desktop USB, or Speculos through `VIZOR_LEDGER_SPECULOS_SIGNING_API_URL` in a
  debug build (see [Speculos](speculos.md)). Bluetooth and mobile are not
  supported.
- Pairing works as on mainnet: the device shares the account's UFVK, now on
  Regtest and a Bonsai Testnet fork too.

## How it works

- **Keys.** Discovery asks the device to set up each Bonsai key it needs. The
  device returns the public key, a tag and its 512 top-tree leaves, which takes
  about 11 seconds per key on a Nano S Plus. Vizor checks the leaves against
  the public key's root and keeps them in `ext_vizor_ledger_bonsai_keys`,
  because every signature needs a path through them. The SDK then provisions
  the public keys like a software account's.
- **Send.** Vizor streams the v7 payment to the device, which shows it for
  review. For each Quantum-Safe input, Vizor sends the input's top path and
  reads back a 7,812-byte signature. Common checks each signature before the
  payment is stored and broadcast, as for software sends.

## Limits

- Spends Quantum-Safe coins only: no legacy transparent, Sapling, Orchard or
  Ironwood inputs. Recipients are transparent or Quantum-Safe addresses.
- At most 8 Quantum-Safe inputs and 10 outputs per payment. Vizor refuses a
  larger payment before it asks for review.
- Change goes to a Quantum-Safe key the device set up, which the device checks.
- When the device can't verify a payment it shows "Transaction cannot be
  verified" and refuses it with status `0x6985`, the same status as a rejected
  review. Vizor reports both as one refusal and leaves the payment unsigned.
