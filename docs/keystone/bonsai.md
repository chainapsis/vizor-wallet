# Keystone Post-quantum signing

A Keystone account can hold Post-quantum (Bonsai) funds and sign their
payments, on desktop and mobile. The Rust code lives in
`rust/src/wallet/sync/bonsai/keystone.rs`, behind the `bonsai-hardware`
feature (on by default).

## Device and network

- The device needs firmware with ZIP 374 shielded review.
- Requests name their network. The device signs Testnet and Mainnet requests
  and refuses Regtest, so test on Testnet.
- Requests use the firmware's `app_zcash_bonsai` postcard format inside a
  `zcash-pczt` UR. The signed reply is the PCZT itself, not the compact batch
  reply ordinary Keystone sends use.

## Receiver keys

Vizor needs public keys from the device before it can show a vault address or
find Post-quantum funds. The device shares them by QR when the user asks to
receive, deposit or send and discovery is missing a key range. Vizor stores
the keys it receives (`ext_vizor_bonsai_device_keys`) and uses them before
asking the device again.

## Funding

- **Quantum-Safe / Transparent** can combine both kinds of coins in one
  payment.
- Paying an Ironwood recipient needs at least one Quantum-Safe input.
- Vault Deposit and Withdraw are ordinary payments to the account's own
  addresses, so the device signs them like any other.

## QR limits

One payment is one request QR and one reply QR. It can't be split across
rounds.

| Limit | Size | What fits |
| --- | --- | --- |
| Request | 32 KiB | 14 Ironwood notes |
| Reply | 64 KiB | 8 Quantum-Safe inputs for a plain payment, 7 when it also has an Ironwood bundle |

Both QRs keep 256 bytes free for change, so a smaller payment over the same
inputs still fits. **Max** stays within both limits. A larger amount is
refused with a message naming the device's limit and what it can send now.

When a payment has Ironwood actions, Vizor finalizes the PCZT before showing
the request QR. The device reviews every output, including change, and signs
the remaining spends. Vizor generates the Ironwood proof after scanning the
reply.

## Signing time

Review shows how long the device will take, from rates measured on a ForgeBox:
about 4 seconds to sign each Quantum-Safe coin, and about 330 bytes a second
to scan the reply. Update `SIGN_SECONDS_PER_PQ_COIN` and
`SCAN_BYTES_PER_SECOND` when the firmware or scanner changes.

## Verification

```sh
(cd rust && cargo test --locked --lib -- bonsai::keystone keystone_payments keystone_signs)
```

The host tests check the request wire format, payments in both directions,
settlement without a second key request, and the QR limits. Physical testing still needs a device with
compatible firmware.
