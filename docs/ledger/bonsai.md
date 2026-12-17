# Ledger Bonsai signing

Vizor enables the Rust `bonsai-hardware` feature by default. Ledger PQ
transparent payments are available on Regtest and Testnet. Mainnet uses the
ordinary Ledger Zcash app and account export.

## Device and transport

- For one-approval setup use **Zcash Test** (coin type 1) with [combined viewing key and
  first receive key export](https://github.com/valargroup/app-zcash/pull/40)
  (`GET_VK` mode 2). Version alone cannot distinguish
  compatible firmware.
- On macOS, choose USB or Bluetooth for an existing account's receiving key
  or vault payment. Pairing a new Bluetooth device can require a separate
  viewing-key approval. Select the verified device again when prompted.
  Importing a new Bonsai account on desktop still requires USB.
- Windows and Linux use USB. Desktop debug builds can also use
  [Speculos](speculos.md) with a compatible **Zcash Test** build. Point both
  `VIZOR_LEDGER_SPECULOS_UFVK_API_URL` and
  `VIZOR_LEDGER_SPECULOS_SIGNING_API_URL` at the local emulator.
- On Android and iOS use a Bluetooth-capable Ledger. Rust issues the same
  commands over a callback scoped to one operation. The Bluetooth transport
  stops on cancellation, disconnection or reconnection. Only an explicit
  user action may open the device picker.
- For mobile builds pass `--dart-define=VIZOR_FORM_FACTOR=mobile`.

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

- New accounts require Zcash 3.12.0 or later. On 3.12.0, request only the
  viewing key. Mainnet and existing-account verification always use the
  viewing key flow. Existing accounts keep their signing requirements.
- On a Bonsai-enabled Testnet or Regtest build, try combined export only
  above 3.12.0. Name both keys during approval and wait for the complete
  public key before continuing to the birthday screen.
- If the initial mode 2 request returns `0x6B00`, switch the prompt to the
  viewing key and request it once. Rejection, cancellation, a malformed
  reply or a failure after approval ends the attempt.
- Without a saved key, Receive offers **Prepare address** on the Post-quantum
  tab. An explicit tap checks the connected app. On 3.12.0 or earlier,
  update the app and reconnect, then choose **Retry**. Background sync never
  asks the user to connect. A saved key waiting on sync requires no approval.

## How it works

- **Keys.** One on-device review covers the unchanged UFVK and the first
  external PQ transparent public key at index 0. Vizor checks the network,
  account, index and tree root, then saves the key with the account in one
  transaction. Flutter receives a temporary identifier. Rust retains one
  pending public key in memory until import succeeds, a new key replaces
  it or the process exits. Cancelling setup leaves the database unchanged.
  Background sync uses stored keys only. A settled payment keeps the
  discovery window at index 0, so sync can check the balance after
  disconnection. For accounts missing this key, an explicit receive,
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

- Ordinary Send pays a PQ transparent recipient from Ironwood. To spend
  PQ transparent funds, start Send in the vault. The vault can pay a PQ
  transparent or legacy transparent address, or a unified address with an
  Ironwood receiver. Each entry point keeps its funding source through review.
- Deposit moves Ironwood or legacy transparent funds into the vault. Withdraw
  moves PQ transparent funds to the account’s Ironwood receiver. Vizor proves
  the shielded output locally and streams the Ironwood bundle for review.
  This requires a [V7 shielded review build](https://github.com/valargroup/app-zcash/pull/37).
- The vault pays a TEX address through two reviews in one session. The
  first is the PQ transparent payment to one of the account's ZIP 320
  ephemeral addresses. The second is an ordinary transparent payment from
  that address to the TEX, signed with the Zcash app's usual full signing.
- At most 32 Quantum-Safe inputs and 10 outputs per payment. Ordinary Send
  Max quotes a signable amount. Vault Deposit and Withdraw fill the full
  balance after fees when it fits. If the transaction would exceed the
  device or network limit, Max fills the highest signable amount after fees
  and warns that the rest needs a separate transaction. Ties use fewer
  inputs. Vizor checks the fee before enabling Continue. Editing the
  amount or changing the deposit source clears the warning. For a manually
  entered amount or a retry after cancellation, Vizor asks before replacing
  the draft. These rules also apply to Keystone and Ironwood deposits.
  Spending 9–32 inputs requires a Ledger app with [32-input support](https://github.com/valargroup/app-zcash/pull/36).
  Older builds also report version `3.13.0` and reject payments above eight inputs.
- Change stays in the selected pool. For Quantum-Safe funding the device checks the change key.
- When the device can't verify a payment it shows "Transaction cannot be
  verified" and refuses it with status `0x6985`, the same status as a rejected
  review. Vizor reports both as one refusal and leaves the payment unsigned.
