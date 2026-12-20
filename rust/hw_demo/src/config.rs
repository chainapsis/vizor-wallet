//! The values a bump touches, in one place: the Bonsai profile, the demo
//! personalizations and fee, and which parts of the demo are real or stand-ins.

use orchard::circuit::hardware_wallet::{BonsaiProfile, ZPQ_BLAKE2_160_V0_4_0};
use serde::Serialize;

/// The Bonsai signature format the device signs with and the payment circuit
/// checks. W375 isn't pushed yet, so this is the newest published profile.
pub const BONSAI_PROFILE: BonsaiProfile = ZPQ_BLAKE2_160_V0_4_0;

/// ZIP 32 coin type of the demo keys (testnet).
pub const COIN_TYPE: u32 = 1;
/// The fee every demo transaction pays, in zatoshis.
pub const FEE: u64 = 10_000;
/// Zatoshis per ZEC.
pub const ZATOSHIS: u64 = 100_000_000;

/// Derives the 40-byte Bonsai secret from the seed. Demo value.
pub const BONSAI_SECRET_PERSONAL: &[u8; 16] = b"ZcashBonsaiSeed_";
/// Derives the 20-byte Bonsai public seed from the seed. Demo value.
pub const BONSAI_PUBLIC_SEED_PERSONAL: &[u8; 16] = b"ZcashBonsaiPkSd_";
/// Derives the key commitment trapdoor `r` from the seed. Demo value.
pub const TRAPDOOR_PERSONAL: &[u8; 16] = b"ZcashKeySwitch_r";
/// Personalizes the demo SigHash.
pub const SIGHASH_PERSONAL: &[u8; 16] = b"HwDemoTxSigHash1";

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
        real: false,
        detail: "The H_reg BLAKE3 context, the circuit transcript domains and the seed personalizations are demo placeholders, not assigned values.",
    },
    Part {
        name: "Node",
        real: false,
        detail: "An in-process demo chain stands in for a full node. It keeps the tree, nullifiers and anchors and runs the real verifiers.",
    },
    Part {
        name: "SigHash",
        real: false,
        detail: "BLAKE2b over the demo transaction encoding, standing in for a ZIP 244 digest. The device computes it itself.",
    },
    Part {
        name: "Note delivery",
        real: false,
        detail: "Output notes reach wallets as plaintext from the demo chain, standing in for in-band note encryption. They aren't shown as chain data.",
    },
    Part {
        name: "Hardware wallet",
        real: false,
        detail: "A virtual Keystone behind the HardwareSigner seam. Requests and responses are the exact QR payload bytes, passed in process.",
    },
    Part {
        name: "Alice's late note",
        real: false,
        detail: "The demo chain mints it to the pre-switch address, standing in for Alice's own shielded payment.",
    },
];
