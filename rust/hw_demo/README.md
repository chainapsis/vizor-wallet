# Hardware wallet key switch demo

A clickable, end-to-end run of the hardware wallet key switch: a one-time key switch transaction, payments signed by one Bonsai signature on the device, a note that arrives after the switch at a pre-switch address, and six attacks that must fail. The proofs, verifiers, Bonsai signatures, transaction format, SigHash and note encryption are real, with working values where no spec exists yet. The chain is a labeled stand-in. The device is a virtual Keystone or a ForgeBox running the hardware wallet key switch firmware, which proves the key switch itself.

This is a developer demo. It is off in every shipped build: the `hw-demo` Cargo feature is off by default, and the app opens it only through its own entry point, `lib/hw_demo_main.dart`.

## Run it

```bash
scripts/hw-demo/run-macos.sh
```

The script builds an unsigned debug app with bundle id `dev.adamtucker.vizor.hwdemo` into `build/hw_demo/Debug/Vizor.app` and opens it. The demo has no wallet password, keychain or network. The app calls the wallet it runs in "Desktop wallet" on a Mac and "Phone" on iOS and Android. Its state lives in `~/Library/Application Support/dev.adamtucker.vizor.hwdemo/hw_demo/hw-demo-state-v10.json` and survives restarts. Start over (top right) deletes it.

The first open compiles the key switch authorization statement. Each JoinSplit statement compiles the first time a JoinSplit of its size needs it. That takes about a second for a key switch and 16 for a 5x5 payment on an M3 Ultra, because a payment's compiles twice: once for the wallet, which proves with it, and once for the node, which keeps only a small verifier. The wallet starts with 20 notes at its pre-switch address, 19 of 1 ZEC and one of 10. Then:

1. **Pair.** The wallet asks the device for its viewing key, the trapdoor secret `s` and its Bonsai public key. Both derive `C`'s trapdoor `r` from `s` and that key, so a key switch to another Bonsai key would get its own `r`. The virtual Keystone answers at once.
2. **Key switch.** The wallet builds the transaction and the Keystone panel shows it. Confirm. The device makes the key switch authorization proof, the wallet makes the validity proof, and the node verifies both and adds `C` to the key switch tree.
3. **Pay Bob 3 ZEC.** Confirm on the Keystone. It returns one Bonsai signature. The wallet proves the payment, and the block shows nothing about the signature on chain.
4. **Alice sends 2 ZEC** to the address the wallet gave out before the switch. She's a software wallet. She proves her payment from her spending key with the same statement as the hardware wallet, so the two look alike on chain. The wallet finds the note by trial decryption.
5. **Pay Bob 4 ZEC.** It spends Alice's late note with no second key switch.
6. **Negative cases.** Each button runs one attack. The step log shows the prover refusing or the node rejecting, with the failed check.

Reject on the Keystone cancels a request. The wallet then sends nothing.

## On an iPhone

```bash
HW_DEMO_PROFILE=<file.mobileprovision> HW_DEMO_IDENTITY=<certificate SHA-1> HW_DEMO_DEVICE=<UDID> scripts/hw-demo/run-ios.sh
```

The script makes a release build, signs it with your development profile for the bundle id and installs it as "HW demo", next to any installed Vizor. Over SSH, run it from Terminal in the desktop session, because `codesign` needs the login keychain. A profile from a free Apple team lasts seven days.

The phone shows one panel at a time and moves to the Keystone's when a request is waiting. It stays awake while the demo is open. Its state is its own, so pair and switch on the phone before paying from it.

The whole flow with a ForgeBox ran on an iPhone on 2026-12-23, with firmware `19bcbd604`: pairing, the key switch, two 2x2 payments, one of which spent the late note, and a 5x5 payment. The key switch validity proof took 304 ms to make and 32 ms to verify, the 2x2 payment proofs 816 and 911 ms, and 233 and 216 ms, and the 5x5 one 1.03 s and 270 ms.

The payment verification times above and in the table below are too high for a node. Until 2026-12-24 the demo node verified with the wallet's proving key, which is several times slower than the verifier a node keeps. On the Mac the verifier takes 76 ms for a 5x5 payment.

The comparison with a Mac is from the run before, on 2026-12-22 with firmware `3b95bb240` and the older Hinoki. The phone proves about as fast as an M3 Ultra Mac Studio. One of its cores is about 28% faster than one of the Mac's, and the prover gains nothing past 4 to 8 threads, so the Mac's many cores don't help. Each cell gives the time to prove, then to verify:

| Step | iPhone, 1 thread | iPhone, all cores | Mac, 1 thread | Mac, 6 threads | Mac, all 28 cores |
| --- | --- | --- | --- | --- | --- |
| Key switch validity proof, 2x2 | 204 ms, 29 ms | 157 ms, 31 ms | 260 ms, 48 ms | 161 ms, 35 ms | 269 ms, 41 ms |
| Payment proof, 2x2 | 833 ms, 231 ms | 801 ms, 195 ms | 1.08 s, 329 ms | 749 ms, 197 ms | 972 ms, 177 ms |
| Payment proof, 5x5 | 1.01 s, 269 ms | 908 ms, 207 ms | 1.29 s, 382 ms | 933 ms, 236 ms | 1.09 s, 209 ms |

Every wallet makes the same payment proof, so Alice's payments take as long as the hardware wallet's. The Mac's payment times are medians of two or three runs, by both.

The phone's times are single runs, and its payment times are the hardware wallet's. Alice's 5x5 took 799 ms and 196 ms there. The one-thread times are from 2026-12-21, before the two kinds of wallet shared one proof, which added about 1% to the hardware wallet's circuit. Their key switch time to verify also leaves out the authorization proof, which the others include.

These are release builds. The Mac's times are from the headless test on the idle machine at each thread count (`RAYON_NUM_THREADS`). The app uses every core. The build isn't the reason for the gap, since the Mac test takes the same time built for the iPhone's default chip target. The times leave out compiling a statement the first time the app needs it, which the What's real dialog shows.

With a real Keystone, the log also gives the time from showing a request to the reply's first frame, and how long the reply took to scan, with the frames it read and the frames the Keystone showed meanwhile. The first includes the time to pick up the phone and open the scanner. Frames shown over the scan time is the Keystone's real frame rate, which the firmware sets to 5 a second and the 2026-12-23 run measured at 2.6, and frames read over frames shown is the share the camera caught.

## Twenty notes

**Pay Bob from 20 notes** spends the 20 smallest notes in one transaction, with one Bonsai signature. Run it right after the key switch and that's all 20 the wallet started with: the key switch pays its fee from one of them and gets change back.

The payment is four 5x5 JoinSplits. Each one pays Bob an output of his own, and only the first releases the fee. One output fed by all four would need value balances that show how much moved between them. The wallet proves them one after another, so its peak memory stays about what one 5x5 proof needs.

The log's timing summary gives the request's size, each proof, the node's checks, the transaction's size and the time from the button to the node accepting it. A key switch and every other payment the device signs log the same. With the virtual Keystone on an M3 Ultra Mac Studio, all cores, medians of three runs on 2026-12-24:

| | Key switch | 20 notes |
| --- | --- | --- |
| Request | 1,915 B, 14 QR frames | 17,612 B, 126 QR frames |
| Reply, at least | 297 frames | 46 frames |
| Each proof | 400 ms | 1.16 to 1.31 s |
| All proofs | 400 ms | 4.90 s |
| Node verification | 38 ms | 308 ms, 76 ms a proof |
| Transaction | 131 KB | 347 KB |
| Button to accepted, without compiling | 621 ms | 5.36 s |
| Compiling the statement, first use only | 1.11 s | 16.4 s |

A statement compiles once per launch. Verifying takes the same on one thread, and proving is fastest on about 8, at about 1 s a proof. A Keystone request holds at most 32 KB, so one payment can spend up to 35 notes in seven JoinSplits.

## JoinSplit sizes

A JoinSplit spends N notes and makes N, at 2x2 or 5x5. The wallet uses the smallest one that holds its notes, padding with zero-value notes. So the key switch and an ordinary payment are 2x2.

The JoinSplit sizes section runs each size once the wallet has paired:

- **Alice sends N notes of 1 ZEC.** The demo chain gives her N ZEC plus the fee, and she pays it to the wallet's second receive address as N notes in one NxN payment JoinSplit. They stay apart from the late note at the pre-switch address, and the one key switch covers every address of the wallet's viewing key.
- **Pay Bob from N notes.** After the key switch, the wallet spends its N smallest notes in one NxN payment JoinSplit, all they hold but the fee, with one Bonsai signature from the device.

The step log shows each proof's size, bytes and time, and the block shows the same on chain. The What's real dialog lists each compiled statement with its compile time.

Every transaction pays the same fee whatever its size, because how ZIP 317 counts a JoinSplit's actions isn't decided.

## Key switch tree

Each key switch goes into a tree of its own, not the note commitment tree. A software wallet only needs that tree's root, while a second kind of leaf in the note tree would shift note positions for every wallet. Both trees are 32 levels deep. A key switch adds at least two notes, so the note tree always fills first. A shallower key switch tree would make payments a little cheaper to prove, but someone could fill it cheaply and lock out new hardware wallets.

A payment proves against the roots of both trees. The transaction names only the note root, as its anchor. The node takes the key switch root from the same block, so a wallet can't pick an old one that fewer wallets are under. On one chain that lookup has one answer, because a key switch adds notes too, so the key switch root never changes without the note root changing. The demo chain never reorganizes. A real node has to roll back both trees together.

## Real Keystone

"Use a real Keystone" (top right) starts over with the wallet talking to a Keystone over animated QR. Requests and replies are the same bytes as with the virtual one, inside `zcash-pczt` URs. The Keystone side is the hardware wallet key switch firmware on the `adam/zcash-hw-key-switch` branch of valargroup/keystone3-firmware. Its device code is its own `no_std` crate, `rust/apps/zcash_hw_key`, whose tests pin the transaction bytes and SigHash this crate's wallet builds for the same payment and key switch. Its keys come from account 0 under Zcash's coin type, and the wallet takes the viewing key, `s` and the Bonsai public key from the pairing reply.

In a debug build, `VIZOR_E2E_QR_BRIDGE_DIR` lets another camera carry the device's replies:

```bash
scripts/hw-demo/run-macos.sh --dart-define=VIZOR_E2E_QR_BRIDGE_DIR=$HOME/keystone-hwdemo-bridge
```

This build speaks `HWKS` version 6, where pairing sends the trapdoor secret `s` instead of `r`. It needs firmware from commit `19bcbd604` on. That firmware pins an older zakura-core/common commit than the app. The device key, circuit description and request format are the same at both, and its code, run on a Mac, answered this app's pairing, key switch and 20 note payment with replies the node accepted. Images with version 5 or earlier refuse its requests. `e884bde10` pairs, but its key switch proofs use the older Hinoki and don't verify. The stored key record stays as it was, but an existing pairing has to be redone.

The app writes each request's frames to `vizor_out.txt` there and reads the device's frames from `sim_out.txt`, so anything that writes a reply's UR frames there works. Without the bridge, "Scan reply" opens the camera. On a Mac with no camera, such as a Mac Studio, an iPhone nearby works as its Continuity Camera: `run-macos.sh` opts the app into it.

## ForgeBox

The firmware runs on a ForgeBox, the Keystone 3 open hardware, as a debug cypherpunk build.

- **Bonsai key.** At the first unlock after flashing, the device builds its W375 key from the seed and stores the public part in flash, MAC'd under a key from the seed. Later unlocks read the record back and check its MAC, and each payment restores the signing key from the stored top-tree hashes. A record that fails its MAC is rebuilt and never signs.
- **Key switch proof.** The device refuses a key switch that doesn't register its own key commitment `C`. It derives `C`'s opening from its own `sk`, synthesizes the statement's witness with the same circuit code the wallet runs, and proves it with Hinoki's low-memory prover from the Hinoki crate's `device-prover` feature. The firmware's `rust/apps/zcash_hw_key_prover` crate only supplies the device's side: its random number generator, memory for the image cache and two Thumb multiply routines. The wallet verifies the proof with `KeySwitchAuthKey`, so both sides use one key, pinned by its digest. Each proof's randomness comes from the device's random number generator, and the proof fails if that gives none.
- **Prover key.** The key (267 KB compressed) and its schedule frames (170 KB) ship in orchard behind its `key-switch-device` feature, so they're built into the firmware image and its signature covers them. orchard checks them against the pinned key digest, and its own test proves with them and verifies with `KeySwitchAuthKey`, so a stale key fails orchard's CI rather than a device. The same test writes both files again when it runs with `ORCHARD_CIRCUIT_TEST_GENERATE_NEW_PROOF` set.

On 2026-12-23 the whole flow ran on a ForgeBox with firmware `19bcbd604` and an iPhone: pairing, the key switch, two 2x2 payments, one of which spent the late note, and a 5x5 payment. The node accepted every transaction. Measured on the newer run, except where the table says otherwise:

| Step | Time |
| --- | --- |
| First unlock with no key record: build and store it (`3b95bb240`) | 10.1 s, 6.6 s of it building the W375 key |
| Each later unlock: read the record and check its MAC | 3.1 s: 1.4 s reading the seed, 1.7 s opening the record |
| Pairing reply, restoring the key included | 1.8 s |
| Key switch proof | 91.8 s: 1.7 s loading the key from flash, 7.5 s witness synthesis, 82.7 s proving. `3b95bb240`, with the older Hinoki, took 93.6 s |
| Key switch, from showing the request to the reply's first frame | 2 min 11 s |
| Scanning the key switch reply, the 60 KB proof | 2 min 11 s, reading all 337 frames shown, of at least 297. Earlier runs took from 2 min 23 s to 4 min 31 s |
| Scanning a payment reply, of at least 46 frames | 23 s for 60 frames shown and 30 s for 79 at 2x2, 34 s for 89 at 5x5, where the phone missed 28 |
| Each reply frame on the Keystone's screen | 0.39 s in every scan, so 2.6 frames a second |
| Signing a payment, restoring the key included | 5.2 to 5.4 s for 2x2, 6.6 s for 5x5 |
| A payment, from showing the request to the reply scanned | 50 s for the first 2x2, 1 min 6 s for 5x5 |

The prover used 25 KB of its 64 KB on-chip stack and witness synthesis 40 KB of its 256 KB PSRAM stack. PSRAM had 1.88 MB free at its lowest.

Earlier runs, on the same device:

- **`acc6b409c`, before the prover walked its schedule once:** the proof took 113.8 s, 105 s of it proving. Opening the record took 1.0 s, the pairing reply 1.1 s and signing a 2x2 payment 4.6 s. Those three are still 0.5 to 0.8 s slower today. The cause isn't known. `zakura-pasta-curves` lacks the Cortex-M assembly that `pasta_curves` 0.6.3 has, but on an emulated Cortex-M4 that saves only about 11% of a scalar multiplication's instructions, which is too little to explain it alone.
- **`df1644394`, without `uninline-portable` on `zakura-pasta-curves`:** opening the record took 25.7 s, signing a 2x2 payment 49 s and a 5x5 one 69.8 s. The compiler had inlined the field arithmetic, which this device runs very slowly. `rust/apps/zcash_hw_key/Cargo.toml` in the firmware turns the feature on.

The wallet's proofs and the node's checks ran in the app's release build on the iPhone.

## Test

```bash
cd rust && cargo test -p hw_demo --test flow -- --nocapture
```

One test drives the same actions as the UI: pairing, the key switch, two payments, the late note, five 1 ZEC notes and a 5x5 payment that spends them, a device rejection, a restart from disk, and all six negative cases. It asserts balances, that every attack is refused or rejected, and that the node accepts nothing from them. A second test pairs, switches and pays from all 20 notes through `QrKeystone`, with a virtual device scanning the wallet's frames. Both take about a minute on an M-series Mac.

## What's real

| Part | | What runs |
| --- | --- | --- |
| Key switch authorization ZKP | Real | `KeySwitchAuthKey` from zakura-core/common's key switch stack at its pinned digest. A ForgeBox proves it itself from its own `sk`, with the same circuit code and Hinoki's low-memory prover |
| Key switch validity ZKP | Real | `KeySwitchValidityKey` from the same stack at its pinned digests: an IronwoodJoinSplit with the viewing key in place of `sk`, opening the public `C` |
| Payment JoinSplit ZKP | Real | `JoinSplitKey` from the same stack at its pinned digests, for every wallet. It accepts either the `sk` behind the notes or a Bonsai signature over SigHash from a key whose `C` is in the key switch tree, and doesn't show which |
| Hinoki prover and verifier | Real | `zakura-hinoki` and its Halo 2 gadgets from zakura-core/common, on the open key switch stack with the Keystone's low-memory prover |
| Bonsai signature | Real | The v2 profile of zpq-blake2-160 (W375), regular mode, from valargroup/bonsai's unreleased branch (pinned in `[patch.crates-io]`) |
| Notes, nullifiers, keys | Real | Orchard V3 notes and ZIP 32 keys |
| Contexts and domains | Real, working values | The key switch tree's contexts, transcript domains and the PRF^expand bytes that derive the Bonsai key and `s` from `sk` (`DeviceSecrets` in orchard), and `r` from `s` (`TrapdoorSecret`). A ZIP fixes them once the flow works end to end |
| Transaction format and SigHash | Real, working values | v7 transactions (ZIP 248) with a fee bundle and a JoinSplit bundle, the txid and the variant 0 SigHash (`src/tx.rs`). The device computes the SigHash itself. No spec defines the JoinSplit bundle yet, so its type and variant (4, 3), encoding, digests, flags byte and the branch id are working values in `src/config.rs` |
| Note encryption | Real | Ironwood note ciphertexts on chain, found by trial decryption. No outCiphertext (sender recovery is undefined under Hinoki), empty memos, no ML-KEM payloads |
| Alice's late note | Real | A software wallet's payment, proved from its `sk` with the same `JoinSplitKey` and verified the same way |
| Hardware wallet | Real | The hardware wallet key switch firmware on a ForgeBox: it derives its keys from its seed, keeps its W375 key's public part in flash under a MAC, checks and shows each request, proves the key switch and signs payments with Bonsai, all on the device |
| Node | Stand-in | The in-process demo chain (`src/chain.rs`) keeps the note commitment tree, a separate tree of key switches, the nullifier set, the anchors and the outputs, and runs the real verifiers |
| Request format | Stand-in | A request carries the unsigned v7 transaction and, for each JoinSplit, the full input notes and each output's address, value and `rseed`, in the demo's own envelope (`HWKS`, `src/wire.rs`) inside a `zcash-pczt` UR. The device parses the transaction, rebuilds each JoinSplit from the notes and refuses any difference. No PCZT format covers a JoinSplit bundle yet, so the real envelope isn't decided |
| Starting funds | Stand-in | The demo chain mints each wallet's starting notes as encrypted outputs |

The app's What's real dialog shows the same list from `src/config.rs`, plus the circuit digests and the crate revisions this build links.

## Layout

- `src/wire.rs`: the QR payloads. `HardwareSigner` carries exact bytes in both directions.
- `src/device.rs`: the device. `Profile` is what it shares at pairing, and checks a request and builds its review without the seed: it parses the unsigned transaction and rebuilds each JoinSplit, its ciphertexts and the SigHash from the full notes. `Device` derives `sk` from the seed, the Bonsai key and `s` from `sk`, and `r` from `s` and the Bonsai public key, and answers only what the profile checked. `VirtualKeystone` wraps them for the in-process flow. The firmware's `zcash_hw_key` crate makes the same checks, and its tests pin this crate's bytes.
- `src/qr.rs`: `QrKeystone`, the real Keystone over animated QR.
- `src/tx.rs`: the v7 encoding, txid, SigHash and note encryption.
- `src/phone.rs`: the wallet side. It scans by trial decryption, builds JoinSplits, asks the device, and proves.
- `src/chain.rs`: the demo node.
- `src/circuits.rs`: the compiled statements, and the one that fits a JoinSplit's size.
- `src/demo.rs` and `src/session.rs`: the actions the UI and test call, and the JSON snapshot they read.
- `src/negative.rs`: the six attacks.
- `rust/src/api/hw_demo.rs`: two bridge functions, `hw_demo_open` and `hw_demo_run`.
- `lib/src/features/hw_demo/`: the screen.

## Bump a piece

All pins live in `rust/Cargo.toml`. After any bump, run the test, then `scripts/hw-demo/run-macos.sh`.

- **Circuits and Hinoki.** Every circuit comes from zakura-core/common's open key switch stack. The demo's `adam/hw-key-switch-demo` branch there is that stack plus two things the app needs: renamed Arm assembly symbols and a way to decrypt a JoinSplit's outputs. Push the change there, then set the rev of both `zakura-*` lines in `[patch.crates-io]` and run `cargo update -p zakura-orchard@8.0.0-alpha.4` in `rust/`. If the version changes, update the `=` requirements in `hw_demo/Cargo.toml` too. To try another Hinoki change, such as a faster verifier, merge it into that branch. The wallet's own `zakura-*` crates are separate crates.io releases, and a bump here doesn't touch them. The app links both, so the branch renames the three Arm assembly symbols in `pasta_curves`, which would otherwise clash.
- **Bonsai profile.** Set `BONSAI_PROFILE` in `src/config.rs` to the new profile constant from orchard, and point the signer crate at the one that matches: `zpq-blake2-160` with its `v2` feature in `hw_demo/Cargo.toml` today, at the valargroup/bonsai rev in `[patch.crates-io]`. If the new signer has another API, `src/device.rs` and `src/negative.rs` are the only callers.

Orchard pins the digest of every statement, so a circuit that differs from the stack's doesn't compile. Each one is compiled on first use.
