//! The values a bump touches, in one place: the Bonsai profile, the transaction
//! format's working values and fee, and which parts of the demo are real or
//! stand-ins.

use orchard::circuit::hardware_wallet::{BonsaiProfile, ZPQ_BLAKE2_160_V0_4_0};
use serde::Serialize;

/// The Bonsai signature format the device signs with and the payment circuit
/// checks. W375 isn't pushed yet, so this is the newest published profile.
pub const BONSAI_PROFILE: BonsaiProfile = ZPQ_BLAKE2_160_V0_4_0;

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
        detail: "KeySwitchAuthKey from valargroup/orchard PR 26 at its pinned digest. It runs on the Mac at the device profile (2^14 rows), not on Keystone hardware.",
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
        detail: "zcash/halo2 at the revision orchard pins, Recovery profile. Every acceptance and rejection comes from a real verifier or a prover that refused.",
    },
    Part {
        name: "Bonsai signature",
        real: true,
        detail: "zpq-blake2-160 0.4.0 signing and verification. Stand-in profile: W375 isn't pushed, so BONSAI_PROFILE names this one.",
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
        name: "Node",
        real: false,
        detail: "An in-process demo chain stands in for a full node. It keeps the tree, nullifiers and anchors and runs the real verifiers.",
    },
    Part {
        name: "Hardware wallet",
        real: false,
        detail: "A virtual Keystone by default. \"Use a real Keystone\" sends the same bytes over animated QR in zcash-pczt URs to the valargroup/keystone3-firmware demo app, which runs on the simulator. A ForgeBox can't prove the key switch until the low-memory prover is ported.",
    },
    Part {
        name: "Starting funds",
        real: false,
        detail: "The demo chain mints each wallet's first note, as an encrypted output, standing in for funds from earlier transactions.",
    },
];
