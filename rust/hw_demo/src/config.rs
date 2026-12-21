//! The values a bump touches, in one place: the Bonsai profile, the transaction
//! format's working values and fee, and which parts of the demo are real or
//! stand-ins.

use orchard::hardware_wallet::{BonsaiProfile, BONSAI_V2};
use serde::Serialize;

/// The Bonsai signature format the device signs with and the payment circuit
/// checks.
pub const BONSAI_PROFILE: BonsaiProfile = BONSAI_V2;

/// ZIP 32 coin type of the demo keys (testnet).
pub const COIN_TYPE: u32 = 1;
/// The fee every demo transaction pays, in zatoshis: ZIP 317's minimum of two
/// logical actions, counting a JoinSplit as two.
pub const FEE: u64 = 10_000;
/// How many blocks a transaction stays valid for (ZIP 203's default).
pub const EXPIRY_DELTA: u32 = 40;
/// Zatoshis per ZEC.
pub const ZATOSHIS: u64 = 100_000_000;

/// The consensus branch id the demo chain runs. Provisional: no network upgrade
/// carries the JoinSplit yet, so none has a branch id for it.
pub const CONSENSUS_BRANCH_ID: u32 = 0x4a53_0001;
/// The JoinSplit bundle's v7 type and variant. Provisional: an Ironwood (type 4)
/// variant after the opaque payload draft's variant 2.
pub const JOINSPLIT_BUNDLE: (u64, u64) = (4, 3);
/// ZIP 248's fee bundle.
pub const FEE_BUNDLE: (u64, u64) = (5, 0);

/// One part of the demo, and whether it is the real thing.
#[derive(Clone, Copy, Debug, Serialize)]
pub struct Part {
    /// What it is.
    pub name: &'static str,
    /// True when the demo runs the real code, false for a labeled stand-in.
    pub real: bool,
    /// What runs, and for a stand-in, what it stands in for.
    pub detail: &'static str,
}

/// Every part the UI and README list as real or stand-in.
pub const PARTS: &[Part] = &[
    Part {
        name: "Key switch authorization ZKP",
        real: true,
        detail: "KeySwitchAuthKey from valargroup/orchard PR 26 at its pinned digest, at the device profile (2^14 rows). A ForgeBox proves it itself: it synthesizes the witness from its own sk and proves with Hinoki's low-memory prover, and the phone verifies with the same key. The virtual Keystone and the simulator prove it on the Mac with orchard's prover.",
    },
    Part {
        name: "Key switch validity ZKP",
        real: true,
        detail: "ValidityKey on the demo orchard branch: the Recovery JoinSplit with the viewing key in place of sk, opening the public C.",
    },
    Part {
        name: "Payment JoinSplit ZKP",
        real: true,
        detail: "PaymentKey on the demo orchard branch: checks note ownership, the Bonsai signature over SigHash, the C opening and H_reg(C) membership, all in circuit.",
    },
    Part {
        name: "Hinoki prover and verifier",
        real: true,
        detail: "valargroup/halo2 adam/hinoki-lowmem-prover, the Hinoki branch with the Keystone's low-memory prover, whose BLAKE2b gadget derives each XOR-rotated word. Recovery profile. Every acceptance and rejection comes from a real verifier or a prover that refused.",
    },
    Part {
        name: "Bonsai signature",
        real: true,
        detail: "The v2 profile of zpq-blake2-160 (W375), regular signing mode, from the unreleased valargroup/bonsai branch that adds it.",
    },
    Part {
        name: "Notes, nullifiers and keys",
        real: true,
        detail: "Orchard V3 notes, note commitments and nullifiers from ZIP 32 keys.",
    },
    Part {
        name: "Contexts and domains",
        real: true,
        detail: "Working values for the H_reg context, the transcript domains and the PRF^expand bytes that derive the Bonsai key and r from sk, named like the recovery tree's. A ZIP will fix them once the flow works end to end.",
    },
    Part {
        name: "Transaction format and SigHash",
        real: true,
        detail: "v7 transactions (ZIP 248) with a fee bundle and a JoinSplit bundle, their txid and the variant 0 SigHash, which the device computes itself. No spec defines the JoinSplit bundle yet: its type and variant (4, 3), its encoding and digests, the flags byte and the branch id are working values in config.rs.",
    },
    Part {
        name: "Note encryption",
        real: true,
        detail: "Every output goes on chain as an Ironwood note ciphertext, and wallets find their notes by trial decryption. Not yet: outCiphertext (sender recovery is undefined under Hinoki), memos (all empty) and ML-KEM payloads.",
    },
    Part {
        name: "Alice's late note",
        real: true,
        detail: "Alice is a software wallet. She pays the pre-switch address with the spending-key JoinSplit, the pinned Recovery key, and the node verifies it.",
    },
    Part {
        name: "Hardware wallet (ForgeBox)",
        real: true,
        detail: "A ForgeBox, the Keystone 3 open hardware, on the valargroup/keystone3-firmware demo app. It derives its keys from its seed, checks and shows each request, proves the key switch and signs payments with Bonsai, all on the device. Requests and replies are the same bytes as with the virtual one, as animated QR in zcash-pczt URs.",
    },
    Part {
        name: "Node",
        real: false,
        detail: "An in-process demo chain stands in for a full node. It keeps the tree, nullifiers and anchors and runs the real verifiers.",
    },
    Part {
        name: "Hardware wallet (default)",
        real: false,
        detail: "A virtual Keystone runs the same device code in the app, so the demo works with no device. The Keystone simulator runs the firmware demo app on the Mac. Both prove the key switch with orchard's prover rather than the device's.",
    },
    Part {
        name: "Prover key on the SD card",
        real: false,
        detail: "The ForgeBox reads the key switch authorization key (267 KB compressed) and its schedule frames (170 KB) from its SD card and checks both against digests its firmware pins, as the Keystone prover benchmark read them. A shipping firmware would carry the key itself.",
    },
    Part {
        name: "Bonsai key on the device",
        real: false,
        detail: "The ForgeBox derives the whole W375 key from its seed at unlock, about 6 s, keeps only the public profile, and derives the key again for every payment. A shipping device builds it once at setup, keeps the public key, k and the public top-tree hashes in flash under a MAC keyed from the seed, and derives only the part of the tree each signature needs. The demo's device code keeps no stored state, so it has nowhere to keep that record.",
    },
    Part {
        name: "Request format",
        real: false,
        detail: "Requests use the demo's own encoding (HWKS) inside a zcash-pczt UR. For each JoinSplit it carries the anchor, the full input notes and each output's address, value and rseed, and the device builds the transaction from them. No PCZT format covers a JoinSplit bundle yet, so the real request's layout isn't decided.",
    },
    Part {
        name: "ForgeBox firmware build",
        real: false,
        detail: "A debug cypherpunk build signed with a ForgeBox developer key. A production build would replace the ForgeBox's own bootloader. The prover's halo2 and orchard code is copied into the firmware by a script (tools/port.py), since neither builds without std.",
    },
    Part {
        name: "Phone and camera link",
        real: false,
        detail: "The phone is this macOS app. The ForgeBox scans its request QR from the screen. On a Mac with no camera, another camera, such as an iPhone on another Mac, reads the device's reply QR and a script copies the frames into the app's debug-only bridge folder (VIZOR_E2E_QR_BRIDGE_DIR).",
    },
    Part {
        name: "Starting funds",
        real: false,
        detail: "The demo chain mints each wallet's first note, as an encrypted output, standing in for funds from earlier transactions.",
    },
];
