# Ledger Bonsai signing

This branch enables the Rust `bonsai-hardware` feature by default. Ledger
Quantum-Safe payments are for Regtest and Bonsai Testnet. Mainnet uses the
ordinary Ledger Zcash app and account export.

## Device and transport

- Use the **Zcash Test** app (coin type 1) with combined viewing key and
  first receive key export (`GET_VK` mode 2). Version alone cannot distinguish
  compatible firmware. If the device rejects the mode, update the app.
- On desktop use USB. Debug builds can also use
  [Speculos](speculos.md) via `VIZOR_LEDGER_SPECULOS_SIGNING_API_URL`.
- On Android and iOS use a Bluetooth-capable Ledger. Rust issues the same
  commands over a callback scoped to one operation. The mobile transport
  stops on cancellation, disconnection or reconnection. Only an explicit
  user action may open the device picker.
- For mobile builds pass `--dart-define=VIZOR_FORM_FACTOR=mobile` together
  with the [network settings](../bonsai-regtest.md).

## Verification

```sh
(cd rust && cargo test --locked --lib -- bonsai ledger)
fvm flutter test test/features/ledger test/providers/quantum_safe_discovery_provider_test.dart
fvm flutter test --tags mobile --run-skipped --dart-define=VIZOR_FORM_FACTOR=mobile test/features/{ledger,send,receive,quantum_safe,onboarding}
```

The mock device checks account export, key provisioning and payment signatures.
Physical testing still needs pairing, approval, interruption and reconnect
on each OS with compatible firmware.

## Connecting a Ledger

- Mainnet and existing account verification use the viewing key flow.
- For a new Bonsai account, ask for the viewing key and Bonsai public key
  together. Both the approval prompt and the device must name both keys.
  After approval, show address preparation until the full export is verified.
- Use the reply to the first mode 2 request to detect support. Some builds
  report the same app version with different export capabilities. On
  `0x6B00`, ask the user to update Zcash Test and reconnect. Never retry
  with a viewing key alone or open the birthday screen without the public key.
  A user rejection, interrupted transfer or malformed reply is a separate
  failure and does not establish whether the app needs an update.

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
- Quantum-Safe coins pay a TEX address through two reviews in one session.
  The first is the Quantum-Safe payment to one of the account's ZIP 320
  ephemeral addresses. The second is an ordinary transparent payment from that
  address to the TEX, signed with the Zcash app's usual full signing.
- At most 32 Quantum-Safe inputs and 10 outputs per payment. Ordinary Send
  Max quotes a signable amount. Vault Deposit and Withdraw preview the full
  balance after fees. When a transfer exceeds the Ledger limit, Vizor keeps
  the draft and offers the amount the device can sign now. The user must
  apply that suggestion explicitly. This also applies to deposits exceeding
  the 32-action Ironwood limit and to new proposals after cancellation.
  Spending 9–32 inputs requires a Ledger app with [32-input support](https://github.com/valargroup/app-zcash/pull/33).
  Older builds also report version `3.13.0` and reject payments above eight inputs.
- Change stays in the selected pool. For Quantum-Safe funding the device checks the change key.
- When the device can't verify a payment it shows "Transaction cannot be
  verified" and refuses it with status `0x6985`, the same status as a rejected
  review. Vizor reports both as one refusal and leaves the payment unsigned.
