# Hardware wallet key switch demo

A clickable, end-to-end run of the hardware wallet key switch: a key switch that moves the wallet's notes to an address tied to its Bonsai key, payments signed by one Bonsai signature on the device, a late note at an old address that needs a second key switch, and six attacks that must fail. The proofs, verifiers, Bonsai signatures, transaction format, SigHash and note encryption are real, with working values where no spec exists yet. The chain is a labeled stand-in. The device is a virtual Keystone or a ForgeBox running the hardware wallet key switch firmware, which proves the key switch itself.

This is a developer demo. It is off in every shipped build: the `hw-demo` Cargo feature is off by default, and the app opens it only through its own entry point, `lib/hw_demo_main.dart`.

## Run it

```bash
scripts/hw-demo/run-macos.sh
```

The script builds an unsigned debug app with bundle id `dev.adamtucker.vizor.hwdemo` into `build/hw_demo/Debug/Vizor.app` and opens it. The demo has no wallet password, keychain or network. The app calls the wallet it runs in "Desktop wallet" on a Mac and "Phone" on iOS and Android. Its state lives in `~/Library/Application Support/dev.adamtucker.vizor.hwdemo/hw_demo/hw-demo-state-v12.json` and survives restarts. Start over (top right) deletes it.

Like a real wallet, the app holds one proving key at a time, since each takes hundreds of MB. A statement compiles when a proof needs it and the last proof used another: about 4.5 s for the key switch and 7 s for a 2x2 payment on an M3 Ultra. The Keystone and the node share the app with the wallet, so nothing of theirs stays loaded while the wallet proves: the Keystone's key compiles in about 0.1 s when it's needed, and the node checks JoinSplits with the wallet's key. The log's timing summary gives the app's peak memory up to sending the transaction. The wallet starts with 20 notes at its old address, 19 of 1 ZEC and one of 10. Then:

1. **Pair.** The wallet asks the device for its viewing key, a secret `s` and its Bonsai public key. Both sides derive the viewing key of the wallet's new addresses from the old one and the Bonsai public key. `ak` and `nk` stay, and only `rivk` changes.
2. **Key switch.** The wallet spends all 20 old notes to its new internal address and the Keystone panel shows it. Confirm. The device makes one key switch authorization proof for the whole transaction, the wallet makes a validity proof for each ten notes, and the node verifies them together.
3. **Pay Bob 3 ZEC.** Confirm on the Keystone. It returns one Bonsai signature. The wallet proves the payment, and the block shows nothing about the signature on chain.
4. **Alice sends 2 ZEC** to the address the wallet gave out before its key switch. She's a software wallet and does what the hardware wallet does: a Bonsai key derived from her `sk`, her own key switch, then the same payment proof. The two look alike on chain. The wallet finds the note by trial decryption.
5. **Key switch again.** A payment can only spend notes at the new addresses, so the late note needs a key switch of its own, with another proof from the device. Its key commitment `C` is new, so nothing on chain links it to the first one.
6. **Pay Bob 4 ZEC**, which spends the late note's ZEC.

**Negative cases.** Each button runs one attack. The step log shows the prover refusing or the node rejecting, with the failed check. Cases 3, 4 and 6 attack a key switch, so they need the late note before step 5 moves it. Step 4 brings another one whenever there's none.

Reject on the Keystone cancels a request. The wallet then sends nothing.

## After a restart

The wallet saves each transaction before it shows the Keystone the request, so closing the app doesn't lose it. If one was under way, the wallet panel offers to continue it, with the same SigHash, or to cancel it.

| The app closed | What's saved | What happens next |
| --- | --- | --- |
| Before the whole reply was scanned | The request, which holds every note's randomness | Continue shows the same request. If the Keystone still shows its reply, scan that and it doesn't sign again |
| After the reply was scanned | The Keystone's reply too | Continue proves and sends, without the Keystone |
| After the wallet's proofs were made | The finished transaction, recorded before it's sent | Opening the app sends that same transaction again |

- **Reserved notes.** No other transaction can take a waiting one's notes. Cancel frees them, unless the transaction is finished, since it may have been sent. They're also freed once its expiry height has passed.
- **Anchor.** SigHash doesn't cover the anchor, so a continued transaction proves against the newest one without a new signature.
- **What doesn't survive.** A half scanned reply, a pairing request and the payment of negative case 5. The virtual Keystone closes with the app, so it asks again unless its reply was saved.
- **The node's answer.** The demo's node is part of the app, so its rejection is final and frees the notes. A real wallet would hold the notes of a transaction it sent until it's mined or expires.

A continued transaction gets no timing summary in the log, since it would miss the time before the restart.

## On an iPhone

```bash
HW_DEMO_PROFILE=<file.mobileprovision> HW_DEMO_IDENTITY=<certificate SHA-1> HW_DEMO_DEVICE=<UDID> scripts/hw-demo/run-ios.sh
```

The script makes a release build, signs it with your development profile for the bundle id and installs it as "HW demo", next to any installed Vizor. Over SSH, run it from Terminal in the desktop session, because `codesign` needs the login keychain. A profile from a free Apple team lasts seven days.

The phone shows one panel at a time and moves to the Keystone's when a request is waiting. It stays awake while the demo is open. Its state is its own, so pair and switch on the phone before paying from it.

The camera closes on the reply's last frame, and the Keystone panel shows what the wallet is doing until the node has checked the transaction. On an iPhone (`iPhone19,4`) on 2026-12-25, built without `+sha3` like the real app, means of two to four proofs:

| | Key switch of 20 notes | 2x2 payment | 5x5 payment |
| --- | --- | --- | --- |
| Proofs, all 6 cores | 1.10 s for two | 624 ms | 874 ms |
| Proofs, 1 core | 2.06 s for two | 838 ms | 1.37 s |
| Compiling the wallet's key, one run for 5x5 | 3.4 s | 5.4 s | 6.8 s |
| Peak app memory | 1.4 GB | 1.4 to 1.5 GB | 1.7 to 2.0 GB |

The wallet compiles a key when its last proof used another one. The peak covers everything up to sending, and the demo has no wallet database or sync running.

With a real Keystone, the log also gives the time from showing a request to the reply's first frame, and how long the reply took to scan, with the frame it started on, the frames it read and the frames the Keystone showed meanwhile. The first includes the time to pick up the phone and open the scanner. Frames shown over the scan time is the Keystone's real frame rate, and frames read over frames shown is the share the camera caught.

## Twenty notes

The key switch moves all 20 starting notes, and **Pay Bob everything** right after it spends what they held. The key switch is two JoinSplits of ten inputs and two outputs, with one authorization proof from the device. Only the first JoinSplit releases the fee. They leave one note each at the new address, so the payment that follows is one 2x2 JoinSplit. The wallet proves the JoinSplits one after another, so its peak memory doesn't grow with the number of notes.

The log's timing summary gives the request's size, each proof, the node's checks, the transaction's size and the time from the button to the node accepting it. The payment's also adds up the two. With the virtual Keystone on an M3 Ultra Mac Studio, release build, medians of four runs on 2026-12-24 while Spotlight used a few of its 28 cores:

| | Key switch of 20 notes | Payment of everything |
| --- | --- | --- |
| Request | 6,029 B, 44 QR frames | 1,852 B, 14 QR frames |
| Virtual Keystone's reply, its proof or signature included | 175 ms | 55 ms |
| Reply, at least | 300 QR frames | 46 QR frames |
| Each proof by the wallet | 780 to 898 ms | 922 ms |
| All proofs by the wallet | 1.71 s | 922 ms |
| Node verification | 151 ms | 49 ms |
| Transaction | 230 KB | 73 KB |
| Button to accepted, without compiling | 2.06 s | 1.04 s |
| Compiling the wallet's key | 4.5 s | 7 s |

The two together take 3.11 s.

One key switch moves at most 20 notes, and more take another. Nodes don't relay a transaction over 320,000 bytes, and 30 notes would take about 324 KB once each new note carries a 1,600-byte payload.

## JoinSplit sizes

A key switch's JoinSplit always spends ten notes and makes two. A payment's spends N notes and makes N, at 2x2 or 5x5, and the wallet uses the smallest one that holds its notes. Zero-value notes fill the slots left over.

The JoinSplit sizes section runs each payment size once the wallet has paired:

- **Alice sends N notes of 1 ZEC.** The demo chain gives her N ZEC plus the fee, and she pays it to the wallet's new address as N notes in one NxN JoinSplit.
- **Pay Bob from N notes.** The wallet spends its N smallest notes at the new addresses in one NxN JoinSplit, all they hold but the fee, with one Bonsai signature from the device.

The step log shows each proof's size, bytes and time, and the block shows the same on chain. The What's real dialog lists each compiled statement with its compile time.

Every transaction pays the same fee whatever its size, because how ZIP 317 counts a JoinSplit's actions isn't decided.

## Key commitment

Each key switch carries a key commitment `C`, which ties its authorization proof to the viewing key its validity proofs use. `C` commits to the old viewing key and an `extra` value, hashed from the transaction's first nullifier, under a trapdoor `r` that both sides derive from `s` and `extra`. The device computes that nullifier from the notes itself and refuses any other `C`. So every key switch has its own `C`, and an authorization proof is good for one transaction.

## Real Keystone

"Use a real Keystone" (top right) starts over with the wallet talking to a Keystone over animated QR. Requests and replies are the same bytes as with the virtual one, inside `zcash-pczt` URs. The Keystone side is the hardware wallet key switch firmware on the `adam/zcash-hw-key-switch` branch of valargroup/keystone3-firmware. Its device code is its own `no_std` crate, `rust/apps/zcash_hw_key`, whose tests pin the transaction bytes and SigHash this crate's wallet builds for the same payment and key switch. Its keys come from account 0 under Zcash's coin type, and the wallet takes the viewing key, `s` and the Bonsai public key from the pairing reply.

This build speaks `HWKS` version 7 and needs firmware from commit `8c868fb46` on. Each side refuses any other version. The firmware pins an older zakura-core/common commit than the app, with the same authorization circuit, key and device code. Its code, run on a Mac, answered this app's pairing, key switches and 2x2 and 5x5 payments with replies the node accepted.

In a debug build, `VIZOR_E2E_QR_BRIDGE_DIR` lets another camera carry the device's replies:

```bash
scripts/hw-demo/run-macos.sh --dart-define=VIZOR_E2E_QR_BRIDGE_DIR=$HOME/keystone-hwdemo-bridge
```

The app writes each request's frames to `vizor_out.txt` there and reads the device's frames from `sim_out.txt`, so anything that writes a reply's UR frames there works. Without the bridge, "Scan reply" opens the camera. On a Mac with no camera, such as a Mac Studio, an iPhone nearby works as its Continuity Camera: `run-macos.sh` opts the app into it.

## ForgeBox

The firmware runs on a ForgeBox, the Keystone 3 open hardware, as a debug cypherpunk build.

- **Bonsai key.** At the first unlock after flashing, the device builds its W375 key from the seed and stores the public part in flash, MAC'd under a key from the seed. Later unlocks read the record back and check its MAC, and each payment restores the signing key from the stored top-tree hashes. A record that fails its MAC is rebuilt and never signs.
- **New addresses.** The device derives the viewing key of the wallet's new addresses from its own Bonsai key and never takes it, or an address, from the wallet. A key switch can only spend notes at the old addresses and a payment only notes at the new ones. An output anywhere but the new addresses shows as a recipient.
- **Key switch proof.** The device derives `C` from its own keys and the first nullifier, and refuses any other. It synthesizes the statement's witness with the same circuit code the wallet runs, and proves it with Hinoki's low-memory prover from the Hinoki crate's `device-prover` feature. The firmware's `rust/apps/zcash_hw_key_prover` crate only supplies the device's side: its random number generator, memory for the image cache and two Thumb multiply routines. The wallet verifies the proof with `KeySwitchAuthKey`, so both sides use one key, pinned by its digest. Each proof's randomness comes from the device's random number generator, and the proof fails if that gives none.
- **Prover key.** The key (267 KB compressed) and its schedule frames (170 KB) ship in orchard behind its `key-switch-device` feature, so they're built into the firmware image and its signature covers them. orchard checks them against the pinned key digest, and its own test proves with them and verifies with `KeySwitchAuthKey`, so a stale key fails orchard's CI rather than a device. The same test writes both files again when it runs with `ORCHARD_CIRCUIT_TEST_GENERATE_NEW_PROOF` set.

Measured on a ForgeBox on 2026-12-23 with firmware `19bcbd604`, whose key record and authorization circuit are the same as today's:

| Step | Time |
| --- | --- |
| First unlock with no key record: build and store it | 10.1 s, 6.6 s of it building the W375 key |
| Each later unlock: read the record and check its MAC | 3.1 s: 1.4 s reading the seed, 1.7 s opening the record |
| Pairing reply, restoring the key included | 1.8 s |
| Key switch authorization proof, one for each key switch | 91.8 s: 1.7 s loading the key from flash, 7.5 s witness synthesis, 82.7 s proving |

The prover used 25 KB of its 64 KB on-chip stack and witness synthesis 40 KB of its 256 KB PSRAM stack. PSRAM had 1.88 MB free at its lowest.

A whole run on 2026-12-25 with firmware `85f9c42a9` and an iPhone, which made every other proof. The node accepted all three transactions:

| | Key switch of 20 notes | 2x2 payment | 5x5 payment |
| --- | --- | --- | --- |
| Check the request and sign it | 101.4 s, 91.7 s of it the authorization proof | 5.3 s | 6.7 s |
| Request shown to the reply's first frame, signing included | 153.7 s | 24.4 s | 41.3 s |
| Scan the reply | 66.1 s, 329 frames | 12.0 s, 61 frames | 10.7 s, 54 frames |
| Proofs by the phone | 1.14 s for two | 622 ms | 969 ms |
| Button to accepted, without compiling | 221.2 s | 37.3 s | 53.3 s |
| Peak app memory, camera included | 1.46 GB | 1.48 GB | 1.85 GB |

The Keystone showed about 5 frames a second, and the phone read all but 7 of 444. The scans started on frames 42, 11 and 12, and the replies need at least 297, 46 and 46. The signing task had 12.6 KB of its 44 KB stack left.

## Test

```bash
cd rust && cargo test -p hw_demo --test flow -- --nocapture
```

One test drives the same actions as the UI: pairing, the key switch, two payments, the late note and its key switch, five 1 ZEC notes and a 5x5 payment that spends them, a device rejection, a restart from disk, and all six negative cases. It asserts balances, that no two key switches share a `C`, that every attack is refused or rejected, and that the node accepts nothing from them. A second test pairs, switches 20 notes and pays out all they held through `QrKeystone`, with a virtual device scanning the wallet's frames. A third closes the demo while the Keystone signs a key switch and again once its reply is scanned, and finishes with that first signature. The longest takes about a minute and a half on an M-series Mac.

`cargo test -p hw_demo --lib` covers a restart between recording a payment and sending it, a continued payment against a newer anchor, and reserved notes that a second payment can't take until a cancel or the expiry frees them.

## What's real

| Part | | What runs |
| --- | --- | --- |
| Key switch authorization ZKP | Real | `KeySwitchAuthKey` from zakura-core/common at its pinned digest. A key switch has one, however many notes it moves. A ForgeBox proves it itself from its own `sk`, with the same circuit code and Hinoki's low-memory prover |
| Key switch validity ZKP | Real | `KeySwitchValidityKey` from there at its pinned digest: an IronwoodJoinSplit of ten inputs and two outputs with the viewing key in place of `sk`, opening the public `C` |
| Payment JoinSplit ZKP | Real | `JoinSplitKey` from there at its pinned digests, for every wallet. It takes a Bonsai signature over SigHash from the key that the spent notes' addresses commit to |
| Hinoki prover and verifier | Real | `zakura-hinoki` and its Halo 2 gadgets from zakura-core/common, with the Keystone's low-memory prover |
| Bonsai signature | Real | The v2 profile of zpq-blake2-160 (W375), regular mode, from valargroup/bonsai's unreleased branch (pinned in `[patch.crates-io]`) |
| Notes, nullifiers, keys | Real | Orchard V3 notes and ZIP 32 keys |
| Contexts and domains | Real, working values | The transcript domains, the hash that ties an address to a Bonsai key (`bonsai_viewing_key` in orchard) and the PRF^expand bytes that derive the Bonsai key and `s` from `sk` (`DeviceSecrets`), and `r` from `s` (`TrapdoorSecret`). A ZIP fixes them once the flow works end to end |
| Transaction format and SigHash | Real, working values | v7 transactions (ZIP 248) with a fee bundle and a JoinSplit bundle, the txid and the variant 0 SigHash (`src/tx.rs`). The device computes the SigHash itself. No spec defines the JoinSplit bundle yet, so its type and variant (4, 3), encoding, digests, flags byte and the branch id are working values in `src/config.rs` |
| Note encryption | Real | Ironwood note ciphertexts on chain, found by trial decryption. No outCiphertext (sender recovery is undefined under Hinoki), empty memos, no ML-KEM payloads |
| Alice's wallet | Real | A software wallet that does what the hardware wallet does: a Bonsai key derived from her `sk`, her own key switch, then payments with the same proof |
| Hardware wallet | Real | The hardware wallet key switch firmware on a ForgeBox: it derives its keys from its seed, keeps its W375 key's public part in flash under a MAC, checks and shows each request, proves the key switch and signs payments with Bonsai, all on the device |
| Node | Stand-in | The in-process demo chain (`src/chain.rs`) keeps the note commitment tree, the nullifier set, the anchors and the outputs, and runs the real verifiers. It checks JoinSplits with the wallet's key, which is slower than the small verifier a real node would keep |
| Request format | Stand-in | A request carries the unsigned v7 transaction and, for each JoinSplit, the full input notes and each output's address, value and `rseed`, in the demo's own envelope (`HWKS`, `src/wire.rs`) inside a `zcash-pczt` UR. The device parses the transaction, rebuilds each JoinSplit from the notes and refuses any difference. No PCZT format covers a JoinSplit bundle yet, so the real envelope isn't decided |
| Starting funds | Stand-in | The demo chain mints each wallet's starting notes, and Alice's funds for each JoinSplit size test, as encrypted outputs |

The app's What's real dialog shows the same list from `src/config.rs`, plus the circuit digests and the crate revisions this build links.

## Layout

- `src/wire.rs`: the QR payloads. `HardwareSigner` carries exact bytes in both directions.
- `src/device.rs`: the device. `Profile` is what it shares at pairing, and checks a request and builds its review without the seed: it parses the unsigned transaction and rebuilds each JoinSplit, its ciphertexts and the SigHash from the full notes. It holds the old viewing key, `s` and the new viewing key it derives from the Bonsai public key. `Device` derives `sk` from the seed and the Bonsai key and `s` from `sk`, and answers only what the profile checked. `VirtualKeystone` wraps them for the in-process flow. The firmware's `zcash_hw_key` crate makes the same checks, and its tests pin this crate's bytes.
- `src/qr.rs`: `QrKeystone`, the real Keystone over animated QR.
- `src/fountain.rs`: rebuilds a reply from its frames. After one pass the Keystone shows mixes of several fragments, and this solves them together, so a scan that starts late typically needs 5 to 25 frames more than the 299 of a key switch's reply. With `ur`'s own decoder it can be 430 more.
- `src/tx.rs`: the v7 encoding, txid, SigHash and note encryption.
- `src/phone.rs`: the wallet side. It scans by trial decryption, builds JoinSplits, asks the device, and proves. It keeps the transactions that aren't on chain yet, and rebuilds one after a restart.
- `src/chain.rs`: the demo node.
- `src/circuits.rs`: the compiled statements, and the one that fits a JoinSplit's size.
- `src/demo.rs` and `src/session.rs`: the actions the UI and test call, and the JSON snapshot they read.
- `src/negative.rs`: the six attacks.
- `rust/src/api/hw_demo.rs`: two bridge functions, `hw_demo_open` and `hw_demo_run`.
- `lib/src/features/hw_demo/`: the screen.

## Bump a piece

All pins live in `rust/Cargo.toml`. After any bump, run the test, then `scripts/hw-demo/run-macos.sh`.

- **Circuits and Hinoki.** Every circuit comes from zakura-core/common. The demo's `adam/hw-key-switch-demo` branch there is its `main` plus two things the app needs: renamed Arm assembly symbols and a way to decrypt a JoinSplit's outputs. Push the change there, then set the rev of both `zakura-*` lines in `[patch.crates-io]` and run `cargo update -p zakura-orchard@8.0.0-alpha.5` in `rust/`. If the version changes, update the `=` requirements in `hw_demo/Cargo.toml` too. To try another Hinoki change, such as a faster verifier, merge it into that branch. The wallet's own `zakura-*` crates are separate crates.io releases, and a bump here doesn't touch them. The app links both, so the branch renames the three Arm assembly symbols in `pasta_curves`, which would otherwise clash.
- **Bonsai profile.** Set `BONSAI_PROFILE` in `src/config.rs` to the new profile constant from orchard, and point the signer crate at the one that matches: `zpq-blake2-160` with its `v2` feature in `hw_demo/Cargo.toml` today, at the valargroup/bonsai rev in `[patch.crates-io]`. If the new signer has another API, `src/device.rs` and `src/negative.rs` are the only callers.

Orchard pins the digest of every statement, so a circuit that differs from its pin doesn't compile. Each one is compiled when a proof needs it.
