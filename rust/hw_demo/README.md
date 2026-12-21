# Hardware wallet key switch demo

A clickable, end-to-end run of the hardware wallet key switch: a one-time key switch transaction, payments signed by one Bonsai signature on the device, a note that arrives after the switch at a pre-switch address, and six attacks that must fail. The proofs, verifiers, Bonsai signatures, transaction format, SigHash and note encryption are real, with working values where no spec exists yet. The chain is a labeled stand-in. The device is a virtual Keystone, or the Keystone simulator over QR.

This is a developer demo. It is off in every shipped build: the `hw-demo` Cargo feature is off by default, and the app opens it only through its own entry point, `lib/hw_demo_main.dart`.

## Run it

```bash
scripts/hw-demo/run-macos.sh
```

The script builds an unsigned debug app with bundle id `dev.adamtucker.vizor.hwdemo` into `build/hw_demo/Debug/Vizor.app` and opens it. The demo has no wallet password, keychain or network. Its state lives in `~/Library/Application Support/dev.adamtucker.vizor.hwdemo/hw_demo/hw-demo-state-v4.json` and survives restarts. Start over (top right) deletes it.

The first open compiles the four circuits, which takes a few seconds. Then:

1. **Pair.** The phone asks the device for its viewing key, `r` and Bonsai public key. The virtual Keystone answers at once.
2. **Key switch.** The phone builds the transaction and the Keystone panel shows it. Confirm. The device makes the key switch authorization proof, the phone makes the validity proof, and the node verifies both and appends `H_reg(C)`.
3. **Pay Bob 3 ZEC.** Confirm on the Keystone. It returns one Bonsai signature. The phone proves the payment, and the block shows nothing about the signature on chain.
4. **Alice sends 2 ZEC** to the address the wallet gave out before the switch. She's a software wallet with her own spending-key proof, and the phone finds the note by trial decryption.
5. **Pay Bob 4 ZEC.** It spends Alice's late note with no second key switch.
6. **Negative cases.** Each button runs one attack. The step log shows the prover refusing or the node rejecting, with the failed check.

Reject on the Keystone cancels a request. The phone then sends nothing.

## Real Keystone

"Use a real Keystone" (top right) starts over with the phone talking to a Keystone over animated QR. Requests and replies are the same bytes as with the virtual one, inside `zcash-pczt` URs. The Keystone side is the demo app on the `adam/hw-key-switch-demo` branch of valargroup/keystone3-firmware. It links this crate's `Profile` and `Device`, keeps the profile from unlock, checks and shows a request without the seed, and takes the seed only to answer.

That branch runs on the Keystone simulator, which has no camera link to the app. In a debug build, `VIZOR_E2E_QR_BRIDGE_DIR` stands in for the cameras on both sides:

```bash
scripts/hw-demo/run-macos.sh --dart-define=VIZOR_E2E_QR_BRIDGE_DIR=$HOME/keystone-hwdemo-bridge
```

The app writes each request's frames to `vizor_out.txt` there and reads the device's frames from `sim_out.txt`. Start the simulator with `KEYSTONE_SIMULATOR_QR_FILE=C:/bridge/vizor_out.txt` and `KEYSTONE_SIMULATOR_QR_OUT=$HOME/keystone-hwdemo-bridge/sim_out.txt`, with `ui_simulator/bridge` linked to the same folder. The branch carries the simulator-only hooks that mirror its QR codes to that file. The app picks up each reply by itself. Tap Done on the simulator once the phone has it: while the simulator shows an animated reply, it keeps rewriting `sim_out.txt`, and the app would take that as the answer to the next request. Without the bridge, "Scan reply" opens the camera. On a Mac with no camera, such as a Mac Studio, an iPhone nearby works as its Continuity Camera: `run-macos.sh` opts the app into it.

A ForgeBox links the crate without its default `std` feature: `config`, `device`, `tx` and `wire` only, on orchard's `hardware-wallet` feature, which needs no prover. That build pairs and signs payments, and refuses a key switch request. Proving the key switch on the device needs the low-memory prover (`pq_bench` on the firmware's `adam/sok-sk-bench` branch) re-exported for this statement. Until then a virtual Keystone can answer the key switch alone: the saved demo's `device_seed` also takes a wallet's 64-byte BIP 39 seed, which gives the virtual device that wallet's keys, and its `signer` picks which device answers.

## Test

```bash
cd rust && cargo test -p hw_demo --test flow -- --nocapture
```

One test drives the same actions as the UI: pairing, the key switch, both payments, the late note, a device rejection, a restart from disk, and all six negative cases. It asserts balances, that every attack is refused or rejected, and that the node accepts nothing from them. A second test pairs and switches through `QrKeystone`, with a virtual device scanning the phone's frames. Both take about a minute on an M-series Mac.

## What's real

| Part | | What runs |
| --- | --- | --- |
| Key switch authorization ZKP | Real | `KeySwitchAuthKey` from valargroup/orchard PR 26 at its pinned digest, on the Mac rather than Keystone hardware |
| Key switch validity ZKP | Real | `ValidityKey`: the Recovery JoinSplit with the viewing key in place of `sk`, opening the public `C` |
| Payment JoinSplit ZKP | Real | `PaymentKey`: note ownership, the Bonsai signature over SigHash, the `C` opening and `H_reg(C)` membership, all in circuit |
| Hinoki prover and verifier | Real | zcash/halo2 at the revision orchard pins |
| Bonsai signature | Real | The v2 profile of zpq-blake2-160 (W375), regular mode, from valargroup/bonsai's unreleased branch (pinned in `[patch.crates-io]`) |
| Notes, nullifiers, keys | Real | Orchard V3 notes and ZIP 32 keys |
| Contexts and domains | Real, working values | The `H_reg` context, transcript domains and the PRF^expand bytes that derive the Bonsai key and `r` from `sk` (`DeviceSecrets` in orchard). A ZIP fixes them once the flow works end to end |
| Transaction format and SigHash | Real, working values | v7 transactions (ZIP 248) with a fee bundle and a JoinSplit bundle, the txid and the variant 0 SigHash (`src/tx.rs`). The device computes the SigHash itself. No spec defines the JoinSplit bundle yet, so its type and variant (4, 3), encoding, digests, flags byte and the branch id are working values in `src/config.rs` |
| Note encryption | Real | Ironwood note ciphertexts on chain, found by trial decryption. No outCiphertext (sender recovery is undefined under Hinoki), empty memos, no ML-KEM payloads |
| Alice's late note | Real | A software wallet's spending-key JoinSplit (`SoftwareKey` in orchard), verified by the node |
| Node | Stand-in | The in-process demo chain (`src/chain.rs`) keeps the tree, nullifiers, anchors and outputs, and runs the real verifiers |
| Hardware wallet | Stand-in, or simulator | `VirtualKeystone` (`src/device.rs`) behind the `HardwareSigner` seam, or the firmware demo app over QR (`QrKeystone`, `src/qr.rs`) |
| Starting funds | Stand-in | The demo chain mints each wallet's first note as an encrypted output |

The app's What's real dialog shows the same list from `src/config.rs`, plus the circuit digests and the crate revisions this build links.

## Layout

- `src/wire.rs`: the QR payloads. `HardwareSigner` carries exact bytes in both directions.
- `src/device.rs`: the device. `Profile` is what it shares at pairing, and checks a request and builds its review without the seed: it rebuilds the transaction, its ciphertexts and SigHash from the full notes. `Device` derives `sk` from the seed and the Bonsai key and `r` from `sk`, and answers only what the profile checked. `VirtualKeystone` wraps them for the in-process flow, and the firmware app links the same two types.
- `src/qr.rs`: `QrKeystone`, the real Keystone over animated QR.
- `src/tx.rs`: the v7 encoding, txid, SigHash and note encryption.
- `src/phone.rs`: the wallet side. It scans by trial decryption, builds JoinSplits, asks the device, and proves.
- `src/chain.rs`: the demo node.
- `src/demo.rs` and `src/session.rs`: the actions the UI and test call, and the JSON snapshot they read.
- `src/negative.rs`: the six attacks.
- `rust/src/api/hw_demo.rs`: two bridge functions, `hw_demo_open` and `hw_demo_run`.
- `lib/src/features/hw_demo/`: the screen.

## Bump a piece

All pins live in `rust/Cargo.toml`. After any bump, run the test, then `scripts/hw-demo/run-macos.sh`.

- **Orchard circuits.** Push the change to a branch on valargroup/orchard, then set the `orchard` rev in `[patch.crates-io]` and run `cargo update -p orchard` in `rust/`. If the orchard version changes, update the `=` requirement in `hw_demo/Cargo.toml` too.
- **Hinoki (halo2).** Orchard pins halo2 by git URL and rev, so the simplest bump is in orchard's own `Cargo.toml`, followed by an orchard rev bump here. To try a fork without touching orchard, such as the valargroup/halo2 low-memory prover, patch the git source from Vizor. Cargo can't patch a git source to another rev of the same URL, so point it at the fork:

  ```toml
  [patch."https://github.com/zcash/halo2.git"]
  halo2_proofs = { git = "https://github.com/valargroup/halo2.git", rev = "<rev>" }
  halo2_gadgets = { git = "https://github.com/valargroup/halo2.git", rev = "<rev>" }
  halo2_poseidon = { git = "https://github.com/valargroup/halo2.git", rev = "<rev>" }
  ```

- **Bonsai profile.** Set `BONSAI_PROFILE` in `src/config.rs` to the new profile constant from orchard, and point the signer crate at the one that matches: `zpq-blake2-160` with its `v2` feature in `hw_demo/Cargo.toml` today, at the valargroup/bonsai rev in `[patch.crates-io]`. Keep that rev equal to the one orchard patches for its own tests. If the new signer has another API, `src/device.rs` and `src/negative.rs` are the only callers.

The circuit digests change with any circuit edit. Orchard's own tests pin the authorization key digest. The validity and payment keys are compiled at startup.
