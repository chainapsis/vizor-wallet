# Hardware wallet key switch demo

A clickable, end-to-end run of the hardware wallet key switch: a one-time key switch transaction, payments signed by one Bonsai signature on the device, a note that arrives after the switch at a pre-switch address, and six attacks that must fail. The proofs, verifiers, Bonsai signatures, transaction format, SigHash and note encryption are real, with working values where no spec exists yet. The chain is a labeled stand-in. The device is a virtual Keystone or a ForgeBox running the hardware wallet key switch firmware, which proves the key switch itself.

This is a developer demo. It is off in every shipped build: the `hw-demo` Cargo feature is off by default, and the app opens it only through its own entry point, `lib/hw_demo_main.dart`.

## Run it

```bash
scripts/hw-demo/run-macos.sh
```

The script builds an unsigned debug app with bundle id `dev.adamtucker.vizor.hwdemo` into `build/hw_demo/Debug/Vizor.app` and opens it. The demo has no wallet password, keychain or network. The app calls the wallet it runs in "Desktop wallet" on a Mac and "Phone" on iOS and Android. Its state lives in `~/Library/Application Support/dev.adamtucker.vizor.hwdemo/hw_demo/hw-demo-state-v4.json` and survives restarts. Start over (top right) deletes it.

The first open compiles the key switch authorization statement. Each JoinSplit statement compiles the first time a JoinSplit of its size needs it, which takes a few seconds. Then:

1. **Pair.** The wallet asks the device for its viewing key, `r` and Bonsai public key. The virtual Keystone answers at once.
2. **Key switch.** The wallet builds the transaction and the Keystone panel shows it. Confirm. The device makes the key switch authorization proof, the wallet makes the validity proof, and the node verifies both and appends the key switch leaf, `H_reg(C)`.
3. **Pay Bob 3 ZEC.** Confirm on the Keystone. It returns one Bonsai signature. The wallet proves the payment, and the block shows nothing about the signature on chain.
4. **Alice sends 2 ZEC** to the address the wallet gave out before the switch. She's a software wallet with her own spending-key proof, and the wallet finds the note by trial decryption.
5. **Pay Bob 4 ZEC.** It spends Alice's late note with no second key switch.
6. **Negative cases.** Each button runs one attack. The step log shows the prover refusing or the node rejecting, with the failed check.

Reject on the Keystone cancels a request. The wallet then sends nothing.

## JoinSplit sizes

A JoinSplit spends N notes and makes N, at 1x1, 2x2 or 5x5. The wallet uses the smallest one that holds its notes, padding with zero-value notes. So the key switch, which spends one note and keeps the change, is 1x1, and a payment with change is 2x2.

The JoinSplit sizes section runs each size once the wallet has paired:

- **Alice sends N notes of 1 ZEC.** The demo chain gives her N ZEC plus the fee, and she pays it to the wallet's second receive address as N notes in one NxN spending-key JoinSplit. They stay apart from the late note at the pre-switch address, and the one key switch covers every address of the wallet's viewing key.
- **Pay Bob from N notes.** After the key switch, the wallet spends its N smallest notes in one NxN payment JoinSplit, all they hold but the fee, with one Bonsai signature from the device.

The step log shows each proof's size, bytes and time, and the block shows the same on chain. The What's real dialog lists each compiled statement with its compile time.

Every transaction pays the same fee whatever its size, because how ZIP 317 counts a JoinSplit's actions isn't decided.

## Real Keystone

"Use a real Keystone" (top right) starts over with the wallet talking to a Keystone over animated QR. Requests and replies are the same bytes as with the virtual one, inside `zcash-pczt` URs. The Keystone side is the hardware wallet key switch firmware on the `adam/zcash-hw-key-switch` branch of valargroup/keystone3-firmware. Its device code is its own `no_std` crate, `rust/apps/zcash_hw_key`, whose tests pin the transaction bytes and SigHash this crate's wallet builds for the same payment and key switch. Its keys come from account 0 under Zcash's coin type, and the wallet takes the viewing key, `r` and the Bonsai public key from the pairing reply.

In a debug build, `VIZOR_E2E_QR_BRIDGE_DIR` lets another camera carry the device's replies:

```bash
scripts/hw-demo/run-macos.sh --dart-define=VIZOR_E2E_QR_BRIDGE_DIR=$HOME/keystone-hwdemo-bridge
```

The firmware still parses the request format from before JoinSplit sizes (`HWKS` version 3, with no size before each JoinSplit), so it refuses this build's requests until its `zcash_hw_key` crate takes the size.

The app writes each request's frames to `vizor_out.txt` there and reads the device's frames from `sim_out.txt`, so anything that writes a reply's UR frames there works. Without the bridge, "Scan reply" opens the camera. On a Mac with no camera, such as a Mac Studio, an iPhone nearby works as its Continuity Camera: `run-macos.sh` opts the app into it.

## ForgeBox

The firmware runs on a ForgeBox, the Keystone 3 open hardware, as a debug cypherpunk build.

- **Bonsai key.** At the first unlock after flashing, the device builds its W375 key from the seed and stores the public part in flash, MAC'd under a key from the seed. Later unlocks read the record back and check its MAC, and each payment restores the signing key from the stored top-tree hashes. A record that fails its MAC is rebuilt and never signs.
- **Key switch proof.** The device refuses a key switch that doesn't register its own key commitment `C`. It derives `C`'s opening from its own `sk`, synthesizes the statement's witness with the same circuit code the wallet runs, and proves it with Hinoki's low-memory prover from halo2's `device-prover` feature. The firmware's `rust/apps/zcash_hw_key_prover` crate only supplies the device's side: its random number generator, memory for the image cache and two Thumb multiply routines. The wallet verifies the proof with `KeySwitchAuthKey`, so both sides use one key, pinned by its digest. Each proof's randomness comes from the device's random number generator, and the proof fails if that gives none.
- **Prover key.** The key (267 KB compressed) and its schedule frames (170 KB) ship in orchard behind its `key-switch-device` feature, so they're built into the firmware image and its signature covers them. orchard checks them against the pinned key digest, and its own test proves with them and verifies with `KeySwitchAuthKey`, so a stale key fails orchard's CI rather than a device. orchard's `key_switch_device_export` example writes the two files:

  ```bash
  cargo run --release --features hinoki-device-export --example key_switch_device_export -- <out dir>
  ```

On a ForgeBox the whole flow ran: pairing, the key switch, both payments, and the late note in between, which needs no device. Measured on that first run:

| Step | Time |
| --- | --- |
| First unlock after flashing: build and store the key record | 8.5 s, 5.9 s of it building the W375 key |
| Each later unlock: read the record and check its MAC | 2.4 s: 1.4 s reading the seed, 1.0 s opening the record |
| Pairing reply, restoring the key included | 1.1 s |
| Key switch proof | 113 s: 1.5 s loading the key from flash, 6.9 s witness synthesis, 104 s proving |
| Key switch, from showing the request to the reply's first frame | 2 min 20 s |
| Scanning the key switch reply, the 60 KB proof | 2 min 23 s |
| Signing a payment, restoring the key included | 4.5 to 4.8 s |
| A payment, from showing the request to the reply scanned | 57 s to 1 min 28 s |

The prover used 35 KB of its 64 KB on-chip stack and witness synthesis 40 KB of its 256 KB PSRAM stack.

That run's firmware carried a copy of the prover. The firmware now takes it from halo2 and orchard as dependencies, and a second run on that build matched within 1%: the proof took 113.8 s (7.2 s synthesis, 105 s proving), and both stacks moved by under 1 KB. The key switch reply took 2 min 31 s to show and 2 min 37 s to scan. The image's code is 45 KB larger, because the compiler inlines across crates differently.

Before both, a demo firmware read the key from the SD card instead: loading took 2.6 s rather than 1.5 s, proving took the same time, and the PSRAM heap peaked at 6.4 MB in use during the proof. That peak includes BitZ's row-image cache, which takes free memory down to a 2.3 MB reserve, so it isn't the prover's floor. The wallet's proofs and the node's checks ran in the demo app's debug build on a Mac Studio.

## Test

```bash
cd rust && cargo test -p hw_demo --test flow -- --nocapture
```

One test drives the same actions as the UI: pairing, the key switch, both payments, the late note, five 1 ZEC notes and a 5x5 payment that spends them, a device rejection, a restart from disk, and all six negative cases. It asserts balances, that every attack is refused or rejected, and that the node accepts nothing from them. A second test pairs and switches through `QrKeystone`, with a virtual device scanning the wallet's frames. Both take about a minute on an M-series Mac.

## What's real

| Part | | What runs |
| --- | --- | --- |
| Key switch authorization ZKP | Real | `KeySwitchAuthKey` from valargroup/orchard PR 26 at its pinned digest. A ForgeBox proves it itself from its own `sk`, with the same circuit code and Hinoki's low-memory prover |
| Key switch validity ZKP | Real | `ValidityKey`: the Recovery JoinSplit with the viewing key in place of `sk`, opening the public `C` |
| Payment JoinSplit ZKP | Real | `PaymentKey`: note ownership, the Bonsai signature over SigHash, the `C` opening and `H_reg(C)` membership, all in circuit |
| Hinoki prover and verifier | Real | valargroup/halo2 `adam/hinoki-lowmem-prover`, the Hinoki branch with the Keystone's low-memory prover, whose BLAKE2b gadget derives each XOR-rotated word. The demo's orchard pins that rev |
| Bonsai signature | Real | The v2 profile of zpq-blake2-160 (W375), regular mode, from valargroup/bonsai's unreleased branch (pinned in `[patch.crates-io]`) |
| Notes, nullifiers, keys | Real | Orchard V3 notes and ZIP 32 keys |
| Contexts and domains | Real, working values | The `H_reg` context, transcript domains and the PRF^expand bytes that derive the Bonsai key and `r` from `sk` (`DeviceSecrets` in orchard). A ZIP fixes them once the flow works end to end |
| Transaction format and SigHash | Real, working values | v7 transactions (ZIP 248) with a fee bundle and a JoinSplit bundle, the txid and the variant 0 SigHash (`src/tx.rs`). The device computes the SigHash itself. No spec defines the JoinSplit bundle yet, so its type and variant (4, 3), encoding, digests, flags byte and the branch id are working values in `src/config.rs` |
| Note encryption | Real | Ironwood note ciphertexts on chain, found by trial decryption. No outCiphertext (sender recovery is undefined under Hinoki), empty memos, no ML-KEM payloads |
| Alice's late note | Real | A software wallet's spending-key JoinSplit (`SoftwareKey` in orchard), verified by the node |
| Hardware wallet | Real | The hardware wallet key switch firmware on a ForgeBox: it derives its keys from its seed, keeps its W375 key's public part in flash under a MAC, checks and shows each request, proves the key switch and signs payments with Bonsai, all on the device |
| Node | Stand-in | The in-process demo chain (`src/chain.rs`) keeps the note commitment tree, whose leaves are notes and key switch registrations, the nullifier set, the anchors and the outputs, and runs the real verifiers |
| Request format | Stand-in | A request carries the unsigned v7 transaction and, for each JoinSplit, the full input notes and each output's address, value and `rseed`, in the demo's own envelope (`HWKS`, `src/wire.rs`) inside a `zcash-pczt` UR. The device parses the transaction, rebuilds each JoinSplit from the notes and refuses any difference. No PCZT format covers a JoinSplit bundle yet, so the real envelope isn't decided |
| Starting funds | Stand-in | The demo chain mints each wallet's first note as an encrypted output |

The app's What's real dialog shows the same list from `src/config.rs`, plus the circuit digests and the crate revisions this build links.

## Layout

- `src/wire.rs`: the QR payloads. `HardwareSigner` carries exact bytes in both directions.
- `src/device.rs`: the device. `Profile` is what it shares at pairing, and checks a request and builds its review without the seed: it parses the unsigned transaction and rebuilds each JoinSplit, its ciphertexts and the SigHash from the full notes. `Device` derives `sk` from the seed and the Bonsai key and `r` from `sk`, and answers only what the profile checked. `VirtualKeystone` wraps them for the in-process flow. The firmware's `zcash_hw_key` crate makes the same checks, and its tests pin this crate's bytes.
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
