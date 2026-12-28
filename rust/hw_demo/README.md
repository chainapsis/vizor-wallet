# Hardware wallet key switch demo

A clickable, end-to-end run of the hardware wallet key switch: a key switch that moves the wallet's notes, old Orchard ones included, to an address tied to its Bonsai key, payments signed by one Bonsai signature on the device, a late note at an old address that needs a second key switch, and seven attacks that must fail. The proofs, verifiers, Bonsai signatures, transaction format, SigHash and note encryption are real, with working values where no spec exists yet. The chain is a labeled stand-in in the app, or [a real Zakura node](#on-a-zakura-node). The device is a virtual Keystone or a ForgeBox running the hardware wallet key switch firmware, which proves the key switch itself.

This is a developer demo. It is off in every shipped build: the `hw-demo` Cargo feature is off by default, and the app opens it only through its own entry point, `lib/hw_demo_main.dart`.

## Run it

```bash
scripts/hw-demo/run-macos.sh
```

The script builds an unsigned debug app with bundle id `dev.adamtucker.vizor.hwdemo` into `build/hw_demo/Debug/Vizor.app` and opens it. The demo has no wallet password or keychain, and uses the network only for a Zakura node. The app calls the wallet it runs in "Desktop wallet" on a Mac and "Phone" on iOS and Android. Its state lives in `~/Library/Application Support/dev.adamtucker.vizor.hwdemo/hw_demo/hw-demo-state-v16.json` and survives restarts. Start over (top right) deletes it.

Like a real wallet, the app holds one proving key at a time, because several wouldn't fit a phone. A statement compiles when a proof needs it and the last proof used another: on 8 threads of an M3 Ultra, about 0.5 s for the key switch, 0.9 s for the old Orchard notes and 0.4 s for a 2x2 payment. The Keystone and the node share the app with the wallet, so nothing of theirs stays loaded while the wallet proves: the Keystone's key compiles in about 0.05 s when it's needed, and the node checks JoinSplits with the wallet's key. The log's timing summary gives the app's peak memory up to sending the transaction. The wallet starts with 20 Ironwood notes at its old address, 19 of 1 ZEC and one of 5, and five old Orchard notes of 1 ZEC. Then:

1. **Pair.** The wallet asks the device for its viewing key, a secret `s` and its Bonsai public key. Both sides derive the viewing key of the wallet's new addresses from the old one and the Bonsai public key. `ak` and `nk` stay, and only `rivk` changes.
2. **Key switch.** The wallet spends all 20 old Ironwood notes and its five old Orchard ones to its new internal address and the Keystone panel shows it. Confirm. The device makes one key switch authorization proof for the whole transaction, the wallet makes a validity proof for each ten Ironwood notes and another proof for each ten Orchard ones, and the node verifies them together.
3. **Pay Bob 3 ZEC.** Confirm on the Keystone. It returns one Bonsai signature. The wallet proves the payment, and the block shows nothing about the signature on chain.
4. **Alice sends 2 ZEC** to the address the wallet gave out before its key switch. She's a software wallet and does what the hardware wallet does: a Bonsai key derived from her `sk`, her own key switch, then the same payment proof. The two look alike on chain. The wallet finds the note by trial decryption.
5. **Key switch again.** A payment can only spend notes at the new addresses, so the late note needs a key switch of its own, with another proof from the device. Its key commitment `C` is new, so nothing on chain links it to the first one.
6. **Pay Bob 4 ZEC**, which spends the late note's ZEC.

**Negative cases.** Each button runs one attack. The step log shows the prover refusing or the node rejecting, with the failed check. Cases 3, 4 and 6 attack a key switch, so they need the late note before step 5 moves it. Step 4 brings another one whenever there's none. Case 7 takes the proof of the old Orchard notes, so run it before step 2 moves them.

Reject on the Keystone cancels a request. The wallet then sends nothing.

## Never paying twice

The wallet saves a finished transaction before it sends it. If the app closes before the node answers, opening it sends that same transaction again. It spends the same notes, so it can only land once. A payment built again could spend other notes, and then both would land.

If the app closes earlier, while a request waits on the Keystone or its reply is being scanned, nothing was sent. Start again, and the Keystone signs again.

The demo's own chain is part of the app, so it answers at once and is saved with the wallet. A Zakura node might not answer. The wallet then keeps the transaction, and the next button or start settles it before anything else: it looks for the transaction in the node's new blocks, and sends it again if it isn't there. A real wallet also has to keep a sent transaction's notes out of other payments until it's mined or expires.

## On a Zakura node

The same demo runs against a real node, which reads the same transactions, runs the draft key switch rules on them and mines them. Start one with a `zakurad` built from the `adam/key-switch-node` branch of zakura-core/zakura:

```bash
ZAKURAD=<zakurad> scripts/hw-demo/run-node.sh
```

Then run the app with its address:

```bash
HW_DEMO_NODE=127.0.0.1:18232 scripts/hw-demo/run-macos.sh
```

The node has a new Regtest chain, which is gone when it stops. Pairing mines its first seven blocks, whose rewards pay the wallets' starting notes to their old addresses: the Orchard ones in block 1, before Ironwood opens and that pool closes, and the Ironwood ones after it. NU9 activates at block 8, which is the first the key switch can be in. The app has the node mine a block after each transaction it takes.

The wallet reads its notes, nullifiers and proofs' roots from the node's blocks. After each sync it compares the root of its rehashed Ironwood tree with the node's, and stops if they differ. The node refuses all seven attacks. It doesn't say which check failed, so the log only has its answer.

"Start over" needs a new chain, so restart `run-node.sh` before it. `HW_DEMO_NODE` counts when a demo starts over or is new. A saved demo stays on the chain it has.

For an iPhone, set `HW_DEMO_LISTEN=0.0.0.0:18232` for the node and `HW_DEMO_NODE=<the Mac's address>:18232` for `run-ios.sh`, which builds it into the app. The node then takes calls from anyone on your network, with no password. iOS asks once whether the app may use the local network.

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

These are from before the proving keys stored each repeated circuit block once, which took a 2x2 payment's peak on a Mac from 2.3 to 1.3 GB. They haven't been measured again on a phone.

The wallet compiles a key when its last proof used another one. The peak covers everything up to sending, and the demo has no wallet database or sync running.

With a real Keystone, the log also gives the time from showing a request to the reply's first frame, and how long the reply took to scan, with the frame it started on, the frames it read and the frames the Keystone showed meanwhile. The first includes the time to pick up the phone and open the scanner. Frames shown over the scan time is the Keystone's real frame rate, and frames read over frames shown is the share the camera caught.

## Twenty notes

The key switch moves all 20 starting Ironwood notes, with the old Orchard ones, and **Pay Bob everything** right after it spends what they held. The key switch is two JoinSplits of ten inputs and two outputs, with one authorization proof from the device. Only the first JoinSplit releases the fee. They leave one note each at the new address, so the payment that follows is one 2x2 JoinSplit. The wallet proves the JoinSplits one after another, so its peak memory doesn't grow with the number of notes.

The log's timing summary gives the request's size, each proof, the node's checks, the transaction's size and the time from the button to the node accepting it. The payment's also adds up the two. With the virtual Keystone on an M3 Ultra Mac Studio, medians of four release runs of the test below on 2026-12-27, over QR frames and with `RAYON_NUM_THREADS=8`:

| | Key switch of 20 Ironwood and 5 old Orchard notes | Payment of everything |
| --- | --- | --- |
| Request | 8,027 B, 58 QR frames | 2,086 B, 15 QR frames |
| Virtual Keystone's reply, its proof or signature included | 145 ms | 58 ms |
| Reply, at least | 287 or 288 QR frames | 46 QR frames |
| Each proof by the wallet | 381 ms for the Orchard notes, 306 to 328 ms for a JoinSplit | 278 ms |
| All proofs by the wallet | 1.01 s | 278 ms |
| Node verification | 204 ms | 35 ms |
| Transaction | 304 KB | 74 KB |
| Button to accepted, without compiling | 1.46 s | 436 ms |
| Compiling the wallet's keys | 390 ms for two | 120 ms |
| Peak app memory up to sending | 0.73 to 0.93 GB | 0.77 to 0.85 GB |

The two together take 1.90 s. Nearly all of the payment's peak is memory the app still holds from the key switch: right after the app opens, the same payment peaked at 0.30 GB on 2026-12-26.

One key switch moves at most 20 Ironwood notes, and more take another. Nodes don't relay a transaction over 320,000 bytes, and each new note carries a 1,600-byte payload. A key switch of 20 notes is about 221 KB, which leaves room for one proof of old Orchard notes.

## Old Orchard notes

The wallet starts with five notes of 1 ZEC in the closed Orchard pool, at the same old address, and finds them by trial decryption. The first key switch moves them with the Ironwood notes. The phone makes the proof that spends them from the viewing key, ten to a proof with zero-value notes in the slots left over. It opens the same `C` and signs the same SigHash as the rest, so the device still makes one authorization proof.

The device gets every note, rebuilds what the proof reveals with `OrchardRecoveryNotes` and refuses any difference, as it does for a JoinSplit. It shows how much comes from the Orchard pool.

An Orchard proof makes no notes. The first JoinSplit takes the notes' value, so its value balance goes negative and the block shows how much moved between the pools. A wallet with only Orchard notes still makes one JoinSplit, of ten zero-value inputs.

A key switch has at most three proofs from the wallet, so 20 Ironwood notes leave room for ten Orchard ones, and ten or fewer for 20. Three proofs come to about 304 KB with the authorization proof, and a fourth would pass the 320,000 bytes that nodes relay.

## JoinSplit sizes

A key switch's JoinSplit always spends ten notes and makes two. A payment's spends N notes and makes N, at 2x2 or 5x5, and the wallet uses the smallest one that holds its notes. Zero-value notes fill the slots left over.

The JoinSplit sizes section runs each payment size once the wallet has paired:

- **Alice sends N notes of 1 ZEC.** She first pays herself one note of N ZEC plus the fee, since N outputs leave no room for change. Then she pays it to the wallet's new address as N notes in one NxN JoinSplit.
- **Pay Bob from N notes.** The wallet spends its N smallest notes at the new addresses in one NxN JoinSplit, all they hold but the fee, with one Bonsai signature from the device.

The step log shows each proof's size, bytes and time, and the block shows the same on chain. The What's real dialog lists each compiled statement with its compile time.

A transaction pays the least that Zakura nodes relay, which counts what it puts on chain: 0.00064 ZEC for a 2x2 payment, 0.0008 for a 5x5 one, 0.0012 for a key switch of ten Ironwood notes, 0.00192 for 20, and 0.00068 more for each proof of old Orchard notes. How ZIP 317 will count them isn't decided.

## Key commitment

Each key switch carries a key commitment `C`, which ties its authorization proof to the viewing key its validity proofs use. `C` commits to the old viewing key and an `extra` value, hashed from the transaction's first nullifier, under a trapdoor `r` that both sides derive from `s` and `extra`. The device computes that nullifier from the notes itself and refuses any other `C`. So every key switch has its own `C`, and an authorization proof is good for one transaction.

## Real Keystone

"Use a real Keystone" (top right) starts over with the wallet talking to a Keystone over animated QR. Requests and replies are the same bytes as with the virtual one, inside `zcash-pczt` URs. The Keystone side is the hardware wallet key switch firmware on the `adam/zcash-hw-key-orchard` branch of valargroup/keystone3-firmware. Its device code is its own `no_std` crate, `rust/apps/zcash_hw_key`, whose tests pin the transaction bytes and SigHash this crate's wallet builds for the same payment and key switch. Its keys come from account 0 under Zcash's coin type, and the wallet takes the viewing key, `s` and the Bonsai public key from the pairing reply.

This build speaks `HWKS` version 12, which moves both sides to the Bonsai Lite signer, and needs the firmware on that branch. The device encrypts each output with its memo and shows the memo in the review. It refuses a memo that its screen can't show, which is anything but printable ASCII and line feeds, and any memo on change or in a key switch. The digest of the key switch authorization key changed with version 10, so nodes refuse older firmware's proofs. Each side refuses any other version, so update both together when it changes and pair again. A request carries the 32-byte hash of each output's payload and not its 1,600 bytes, because the SigHash takes only the hash. Both sides' tests pin the same bytes and SigHash for a key switch of old Orchard notes, one without them and a 2x2 and a 5x5 payment, one with memos. With this version, the firmware's code, run on a Mac, answered this app's pairing, a key switch of 20 Ironwood and five old Orchard notes, one of a late note, and 2x2 and 5x5 payments with replies that a Zakura node accepted. It hasn't run on a Keystone yet.

In a debug build, `VIZOR_E2E_QR_BRIDGE_DIR` lets another camera carry the device's replies:

```bash
scripts/hw-demo/run-macos.sh --dart-define=VIZOR_E2E_QR_BRIDGE_DIR=$HOME/keystone-hwdemo-bridge
```

The app writes each request's frames to `vizor_out.txt` there and reads the device's frames from `sim_out.txt`, so anything that writes a reply's UR frames there works. Without the bridge, "Scan reply" opens the camera. On a Mac with no camera, such as a Mac Studio, an iPhone nearby works as its Continuity Camera: `run-macos.sh` opts the app into it.

## ForgeBox

The firmware runs on a ForgeBox, the Keystone 3 open hardware, as a debug cypherpunk build.

- **Bonsai key.** At the first unlock after flashing, the device builds its Bonsai key from the seed and stores the public part in flash, MAC'd under a key from the seed. Later unlocks read the record back and check its MAC, and each payment restores the signing key from the stored top-tree hashes. A record that fails its MAC is rebuilt and never signs.
- **New addresses.** The device derives the viewing key of the wallet's new addresses from its own Bonsai key and never takes it, or an address, from the wallet. A key switch can only spend notes at the old addresses and a payment only notes at the new ones. An output anywhere but the new addresses shows as a recipient.
- **Key switch proof.** The device derives `C` from its own keys and the first nullifier, and refuses any other. It synthesizes the statement's witness with the same circuit code the wallet runs, and proves it with Hinoki's low-memory prover from the Hinoki crate's `device-prover` feature. The firmware's `rust/apps/zcash_hw_key_prover` crate only supplies the device's side: its random number generator, memory for the image cache and two Thumb multiply routines. The wallet verifies the proof with `KeySwitchAuthKey`, so both sides use one key, pinned by its digest. Each proof's randomness comes from the device's random number generator, and the proof fails if that gives none.
- **Prover key.** The key (245 KB compressed) and its schedule frames (170 KB) ship in orchard behind its `key-switch-device` feature, so they're built into the firmware image and its signature covers them. orchard checks them against the pinned key digest, and its own test proves with them and verifies with `KeySwitchAuthKey`, so a stale key fails orchard's CI rather than a device. The same test writes both files again when it runs with `ORCHARD_CIRCUIT_TEST_GENERATE_NEW_PROOF` set.

Measured on a ForgeBox on 2026-12-23 with firmware `19bcbd604`. Its Bonsai profile and authorization proof were earlier versions, and today's haven't run on a device yet:

| Step | Time |
| --- | --- |
| First unlock with no key record: build and store it | 10.1 s, 6.6 s of it building the Bonsai key |
| Each later unlock: read the record and check its MAC | 3.1 s: 1.4 s reading the seed, 1.7 s opening the record |
| Pairing reply, restoring the key included | 1.8 s |
| Key switch authorization proof, one for each key switch | 91.8 s: 1.7 s loading the key from flash, 7.5 s witness synthesis, 82.7 s proving |

The prover used 25 KB of its 64 KB on-chip stack and witness synthesis 40 KB of its 256 KB PSRAM stack. PSRAM had 1.88 MB free at its lowest.

A whole run on 2026-12-25 with firmware `85f9c42a9` and an iPhone, which made every other proof. It was version 7, before outputs had an `outCiphertext` and a payload. The node accepted all three transactions:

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

One test drives the same actions as the UI: pairing, the key switch of both pools' notes, two payments, the late note and its key switch, five 1 ZEC notes and a 5x5 payment that spends them, a device rejection, a restart from disk, and all seven negative cases. It asserts balances, that no two key switches share a `C`, that every attack is refused or rejected, and that the node accepts nothing from them. A second test pairs, switches 25 notes and pays out all they held through `QrKeystone`, with a virtual device scanning the wallet's frames. Both take about a minute on an M-series Mac. `cargo test -p hw_demo --lib` also closes the demo between saving a payment and sending it, pays while no node answers, and switches a wallet that has only old Orchard notes.

The flow tests also run against a Zakura node, each on a new chain:

```bash
cd rust && HW_DEMO_NODE=127.0.0.1:18232 cargo test -p hw_demo --test flow key_switch_payments -- --nocapture
```

## What's real

| Part | | What runs |
| --- | --- | --- |
| Key switch authorization ZKP | Real | `KeySwitchAuthKey` from zakura-core/common at its pinned digest. A key switch has one, however many notes it moves. A ForgeBox proves it itself from its own `sk`, with the same circuit code and Hinoki's low-memory prover |
| Key switch validity ZKP | Real | `KeySwitchValidityKey` from there at its pinned digest: an IronwoodJoinSplit of ten inputs and two outputs with the viewing key in place of `sk`, opening the public `C` |
| Old Orchard notes ZKP | Real | `KeySwitchOrchardKey` from there: up to ten notes of the closed Orchard pool, spent with the viewing key, opening the same public `C`. Its digest isn't pinned yet, because the spec hasn't settled its tree or its number of inputs |
| Payment JoinSplit ZKP | Real | `BonsaiJoinSplitKey` from there at its pinned digests, for every wallet. It takes a Bonsai signature over SigHash from the key that the spent notes' addresses commit to |
| Hinoki prover and verifier | Real | `zakura-hinoki` and its Halo 2 gadgets from zakura-core/common, with the Keystone's low-memory prover |
| Bonsai signature | Real | The Bonsai Lite profile, regular mode, from the 0.1.0-alpha.1 release of `zpq-blake2-144` |
| Notes, nullifiers, keys | Real | Orchard V3 notes, V2 ones in the old Orchard pool, and ZIP 32 keys |
| Contexts and domains | Real, working values | The transcript domains, the hash that ties an address to a Bonsai key (`bonsai_viewing_key` in orchard) and the PRF^expand bytes that derive the Bonsai key and `s` from `sk` (`DeviceSecrets`), and `r` from `s` (`TrapdoorSecret`). A ZIP fixes them once the flow works end to end |
| Transaction format and SigHash | Real, working values | v7 transactions (ZIP 248) with a fee bundle, a JoinSplit bundle and, for old Orchard notes, a bundle for those, the txid and the variant 0 SigHash (`src/tx.rs`). The device computes the SigHash itself. The branch id is NU9's and the fee is what Zakura nodes ask for. No spec defines the last two bundles yet, so their types and variants (4, 4) and (3, 4), encodings, digests and flags byte are working values, the ones the draft Zakura node reads |
| Note encryption | Real, working values | Ironwood note ciphertexts on chain, encrypted with ECDH and found by trial decryption. The 3 and 4 ZEC payments to Bob carry a text memo, and every other output has an empty one. The sender can recover each output from its `outCiphertext`, under a key derived from the output's `rho` because a JoinSplit has no value commitment. Every output has a 1,600-byte payload, an ML-KEM-1024 ciphertext for a key that is thrown away, so it looks like an output that is encrypted to an ML-KEM key too. Nothing is post-quantum private yet |
| Alice's wallet | Real | A software wallet that does what the hardware wallet does: a Bonsai key derived from her `sk`, her own key switch, then payments with the same proof |
| Hardware wallet | Real | The hardware wallet key switch firmware on a ForgeBox: it derives its keys from its seed, keeps its Bonsai key's public part in flash under a MAC, checks and shows each request, proves the key switch and signs payments with Bonsai, all on the device |
| Node | Stand-in, or real with `HW_DEMO_NODE` | The in-process demo chain (`src/chain.rs`) keeps the note commitment tree, the nullifier set, the anchors and the outputs, and runs the real verifiers. It checks JoinSplits with the wallet's key, which is slower than the small verifier a real node would keep. With `HW_DEMO_NODE`, a Zakura node with the draft key switch rules does all of it on a Regtest chain |
| Request format | Stand-in | A request carries the unsigned v7 transaction, for each JoinSplit the full input notes and each output's address, value, `rseed` and memo, and for each proof over old Orchard notes those notes, in the demo's own envelope (`HWKS`, `src/wire.rs`) inside a `zcash-pczt` UR. The device parses the transaction, rebuilds what it spends and makes from the notes and refuses any difference. No PCZT format covers these bundles yet, so the real envelope isn't decided |
| Closed Orchard pool | Stand-in | Six notes stand in for the whole pool. The proof uses a rehash of the pool's tree, which the wallet builds here from every note. The real pool is far too large for a wallet to do that, and how it gets its notes' paths isn't decided |
| Starting funds | Stand-in | The demo chain mints each wallet's starting notes as encrypted outputs. On a Zakura node, block rewards that the app mines pay them |

The app's What's real dialog shows the same list from `src/config.rs`, plus the circuit digests and the crate revisions this build links.

## Layout

- `src/wire.rs`: the QR payloads. `HardwareSigner` carries exact bytes in both directions.
- `src/device.rs`: the device. `Profile` is what it shares at pairing, and checks a request and builds its review without the seed: it parses the unsigned transaction and rebuilds each JoinSplit, its ciphertexts and the SigHash from the full notes. It holds the old viewing key, `s` and the new viewing key it derives from the Bonsai public key. `Device` derives `sk` from the seed and the Bonsai key and `s` from `sk`, and answers only what the profile checked. `VirtualKeystone` wraps them for the in-process flow. The firmware's `zcash_hw_key` crate makes the same checks, and its tests pin this crate's bytes.
- `src/qr.rs`: `QrKeystone`, the real Keystone over animated QR.
- `src/fountain.rs`: rebuilds a reply from its frames and checks it against its checksum, as the wallet's own scanner does. After one pass the Keystone shows mixes of several fragments, and this solves them together, so a scan that starts late typically needs 5 to 25 frames more than the 280 or so of a key switch's reply. With `ur`'s own decoder it can be 430 more.
- `src/tx.rs`: the v7 encoding, txid, SigHash and note encryption.
- `src/phone.rs`: the wallet side. It scans by trial decryption, builds JoinSplits, asks the device, and proves.
- `src/chain.rs`: the demo chain, with its closed Orchard pool.
- `src/node.rs`: a Zakura node behind that chain: its RPC, the block rewards that pay the starting notes, and reading its blocks.
- `src/circuits.rs`: the compiled statements, and the one that fits a JoinSplit's size.
- `src/demo.rs` and `src/session.rs`: the actions the UI and test call, and the JSON snapshot they read.
- `src/negative.rs`: the seven attacks.
- `rust/src/api/hw_demo.rs`: two bridge functions, `hw_demo_open` and `hw_demo_run`.
- `lib/src/features/hw_demo/`: the screen.

## Bump a piece

All pins live in `rust/Cargo.toml`. After any bump, run the test, then `scripts/hw-demo/run-macos.sh`.

- **Circuits, Hinoki and the transaction format.** All come from zakura-core/common. The demo's `adam/hw-key-switch-demo` branch there is the 8.0.0-alpha.9 release commit, which the Zakura node pins, and one thing the app needs: voting still links an older Common, so the branch renames the three Arm assembly symbols in `pasta_curves`, which would otherwise clash. The demo's own tests don't link voting and pass without the rename, so build the app after a bump. Take the commit that the node pins, because a node with another version of a circuit refuses the wallet's proofs. Merge it there, then set the rev of every line in `[patch.crates-io]` and run `cargo update -p zakura-orchard@8.0.0-alpha.9` in `rust/`. The rest of Vizor uses the same crates, through the wallet-libraries revision in `rust/Cargo.toml`, so a new version needs the `=` requirements in both `Cargo.toml` files changed, a wallet-libraries revision on that version, and Vizor's own Rust tests run.
- **Bonsai profile.** Set `BONSAI_PROFILE` in `src/config.rs` to the new profile constant from orchard, and point the signer crate at the one that matches: `zpq-blake2-144` in `hw_demo/Cargo.toml` today. If the new signer has another API, `src/device.rs` and `src/negative.rs` are the only callers.

Orchard pins the digest of every statement but the one for old Orchard notes, so a circuit that differs from its pin doesn't compile. Each one is compiled when a proof needs it.

## PQ shielded transactions on Regtest

The separate `pq-shielded-demo` feature enables a software wallet in the demo
entry point. It uses public Regtest accounts. The [wallet backend](https://github.com/zakura-core/wallet-libraries/pull/679)
selects coins or notes and quotes the destination amounts and fee. After confirmation,
it checks the proposal against the live wallet, calls Common for proofs and
saves the signed transaction in SQLite. Vizor reads it back by ID to submit
through Ztreamer. The databases and receipts live only in memory.
Start a fresh chain for every session. The normal wallet and the Keystone
workflow do not share accounts or storage with this screen.

Use a Regtest mining build of [Zakura #3174](https://github.com/zakura-core/zakura/pull/3174),
[Ztreamer with NU9 key-switch scanning](https://github.com/zcashlabs/ztreamer/pull/486) and the historical
funder from [wallet-libraries #676](https://github.com/zakura-core/wallet-libraries/pull/676).
Install grpcurl and use the repository Flutter SDK through FVM.
Build the funder from the wallet-libraries checkout in its own workspace.

```sh
FUNDING=zakura/pir-client/tests/pq_shielded/regtest/funder
cargo build --release --locked --manifest-path "$FUNDING/Cargo.toml"
export PQ_SHIELDED_FUNDER="$PWD/$FUNDING/target/release/regtest-funder"
```

From the Vizor root, with absolute binary paths, run

```sh
export ZAKURAD=/path/to/zakurad
export ZTREAMERD=/path/to/ztreamerd
scripts/e2e/flutter-macos-pq-shielded.sh
```

The default runs the packaged macOS app with Xcode. Set
`VIZOR_E2E_HIDDEN_WINDOW=false` to watch it. With only Command Line Tools,
use `scripts/e2e/flutter-macos-pq-shielded.sh --headless` to exercise the
same Flutter controls and Rust library in the Flutter test engine.

For manual testing, run the following on the machine hosting the chain
with the same three binary paths. This mode needs no Flutter installation.

```sh
scripts/e2e/flutter-macos-pq-shielded.sh --serve 19667
```

Wait for "PQ shielded Regtest ready". If the Mac is separate, forward its
loopback port 19667 to the server's loopback port 19667 over SSH. Keep the
node RPC private. From the Vizor checkout on the Mac with Xcode, run

```sh
VIZOR_RUST_FEATURES=pq-shielded-demo fvm flutter run -d macos \
  -t lib/hw_demo_main.dart --dart-define=ZCASH_DEFAULT_NETWORK=regtest \
  --dart-define=VIZOR_PQ_SHIELDED_PORT=19667
```

Choose Withdraw for Sapling or Switch keys for Orchard or Ironwood and confirm. The server mines when a transaction
arrives. Once the block is indexed, click Refresh before choosing another
pool. After those three transactions confirm, choose Shield to spend the
withdrawal coin into two notes in a fresh Ironwood account. Refresh after
mining, then choose Unshield to send 100,000 zatoshis to a second PQ
transparent receiver. The remaining value stays in Ironwood after fees.
This last transfer reveals the public amount and receiver commitment.
Keep the app open through all five transactions. Quit the app and stop the server
with Ctrl-C to discard the chain. Start both again for a fresh session.

The driver mines Sapling and Orchard deposits at 104, two Ironwood rewards at
110 and 111, and activates NU9 at 120. The software wallet trusts the
loopback Ztreamer endpoint for roots and submits through that same channel.
The driver alone uses node RPC to fund, mine and read the transactions.
The Sapling withdrawal pays one PQ transparent receiver. The amount and
receiver commitment are public. Both key switches create two Ironwood notes
for the recipient’s payment account. If submission is uncertain, refreshing
checks the transaction without signing a replacement.

The automated test opens empty sender and recipient databases. It checks the
original spent notes and the net proceeds against the mined transactions.
It checks the PQ transparent commitment directly and restores both pairs
of Ironwood notes from compact blocks. It also checks that the shield spends
the withdrawal coin and that the unshield spends the newly restored notes.
