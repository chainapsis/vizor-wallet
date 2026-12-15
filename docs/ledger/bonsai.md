# Ledger Bonsai signing

Ledger signing of Quantum-Safe (Bonsai) payments is for testing only. It is
part of [hardware vault signing](../bonsai-regtest.md#hardware-vault-signing),
behind the Cargo feature `bonsai-hardware`, which is off by default, so release
builds leave it out. Without it, every Ledger Bonsai entry point returns "This
build does not sign Quantum-Safe payments with a hardware wallet" before it
reads the wallet, the app offers no Quantum-Safe receive or send for Ledger
accounts, and a Ledger pairs on mainnet only.

## Build

The feature implies `bonsai-regtest`. Turn it on for the app with
`VIZOR_BONSAI_HARDWARE=1`, plus the usual [Bonsai Regtest](../bonsai-regtest.md)
defines:

```bash
VIZOR_BONSAI_HARDWARE=1 fvm flutter run -d macos \
  --dart-define=ZCASH_DEFAULT_NETWORK=regtest ...
```

For a Bonsai Testnet fork, build for Testnet with the fork's activation height
instead (see [Private Testnet fork](../bonsai-regtest.md#private-testnet-fork)).

Rust tests:

```bash
cd rust && cargo test --features bonsai-hardware --lib -- bonsai
```

Dart reads the switch from `bonsaiHardwareEnabledProvider` and offers Ledger
Bonsai only on desktop, where a Ledger connects over USB.

## Device

- The testnet build of the Zcash app with Bonsai support. It names itself
  `Zcash Test` and derives under coin type 1, on Regtest and on a Bonsai
  Testnet fork alike. Readiness accepts that name only in a `bonsai-hardware`
  build.
- Desktop USB, or Speculos through `VIZOR_LEDGER_SPECULOS_SIGNING_API_URL` in a
  debug build (see [Speculos](speculos.md)). Bluetooth and mobile are not
  supported.
- New desktop USB imports require the Testnet app with combined account
  export (GET_VK mode 2). Older apps may report the same version. If the
  device rejects this mode, Vizor asks for an update and stops the import.

## How it works

- **Keys.** One on-device review covers the unchanged UFVK and the first
  external PQ transparent public key at index 0. Vizor checks the network,
  account, index and tree root, then saves the key with the account in one
  transaction. Flutter receives a temporary identifier. Rust retains one
  pending public key in memory until import succeeds, a new key replaces
  it or the process exits. Cancelling setup leaves the database unchanged.
  Background sync uses stored keys only. A settled payment keeps the
  discovery window at index 0, so sync can check the balance after
  disconnection. For older accounts missing this key, an explicit receive,
  send or conversion can request approval on Ledger.
  The device returns the public key, a tag and its 512 top-tree leaves, which takes
  about 11 seconds per key on a Nano S Plus. Vizor checks the leaves against
  the public key's root and keeps them in `ext_vizor_ledger_bonsai_keys`,
  because every signature needs a path through them. The SDK then provisions
  the public keys like a software account's.
- **Send.** Vizor streams the v7 payment to the device, which shows it for
  review. For each Quantum-Safe input, Vizor sends the input's top path and
  reads back a 7,812-byte signature. Common checks each signature before the
  payment is stored and broadcast, as for software sends.

## Limits

- For a Quantum-Safe recipient, choose one funding source in Send. Quantum-Safe
  is the default. Shielded spends Ironwood notes and Transparent spends legacy
  transparent coins. Each choice has its own balance, fee and Max. Vizor
  generates Ironwood proofs locally and checks each device signature before
  broadcast. These payments skip the empty PQ input command.
- Quantum-Safe coins can also pay a transparent or unified address with an
  Ironwood receiver. For shielding, choose Quantum-Safe as
  the funding source in Send. Vizor proves the output locally and streams
  the complete Ironwood bundle for review before requesting PQ signatures.
  This requires a [V7 shielded review build](https://github.com/valargroup/app-zcash/pull/32).
- At most 32 Quantum-Safe inputs and 10 outputs per payment. Max spends the 32
  largest coins. An amount that needs more is refused before review, with a
  message saying how much the account can send now.
  Spending 9–32 inputs requires a Ledger app with [32-input support](https://github.com/valargroup/app-zcash/pull/33).
  Older builds also report version `3.13.0` and reject payments above eight inputs.
- Change stays in the selected pool. For Quantum-Safe funding the device checks the change key.
- When the device can't verify a payment it shows "Transaction cannot be
  verified" and refuses it with status `0x6985`, the same status as a rejected
  review. Vizor reports both as one refusal and leaves the payment unsigned.
