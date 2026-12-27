//! The values a bump touches, in one place: the Bonsai profile, the transaction
//! format's working values and fee, and which parts of the demo are real or
//! stand-ins.

use orchard::hardware_wallet::{BonsaiProfile, BONSAI_V2, KEY_SWITCH_INPUTS};
use serde::Serialize;

/// The Bonsai signature format the device signs with and the payment circuit
/// checks.
pub const BONSAI_PROFILE: BonsaiProfile = BONSAI_V2;

/// How many notes a payment's JoinSplit can spend, which is also how many it makes.
pub const PAYMENT_SIZES: [usize; 2] = [2, 5];
/// The most old Ironwood notes one key switch takes, ten to a JoinSplit. The others take
/// another key switch.
pub const KEY_SWITCH_NOTES: usize = 2 * KEY_SWITCH_INPUTS;
/// The most proofs the wallet puts in one key switch: its JoinSplits and the ones that spend
/// ten old Orchard notes each. Nodes don't relay a transaction over 320,000 bytes, and a
/// fourth proof passes that.
pub const KEY_SWITCH_PROOFS: usize = 3;

/// ZIP 32 coin type of the demo keys: Zcash's, as the device derives them.
pub const COIN_TYPE: u32 = 133;
/// How many blocks a transaction stays valid for (ZIP 203's default).
pub const EXPIRY_DELTA: u32 = 40;
/// Zatoshis per ZEC.
pub const ZATOSHIS: u64 = 100_000_000;

/// NU9's consensus branch id, a placeholder that only test networks run.
pub const CONSENSUS_BRANCH_ID: u32 = 0x3d9f_4c21;
/// The JoinSplit bundle's v7 type and variant, as Common's `bonsai_joinsplit` has them.
/// Provisional: an Ironwood (type 4) variant after the one the spending key authorizes.
pub const JOINSPLIT_BUNDLE: (u64, u64) = (4, 4);
/// The v7 type and variant of the bundle that spends old Orchard notes in a key switch.
/// Provisional: an Orchard (type 3) variant.
pub const ORCHARD_BUNDLE: (u64, u64) = (3, 4);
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

/// The parts that differ with a Zakura node (`node`) and without one, and the ones that
/// don't: every part the UI and README list as real or stand-in.
pub fn parts(node: bool) -> Vec<Part> {
    let own = if node { ON_A_NODE } else { IN_PROCESS };
    [PARTS, own].concat()
}

/// The parts of a demo on a Zakura node.
const ON_A_NODE: &[Part] = &[
    Part {
        name: "Node",
        real: true,
        detail: "A Zakura node with the draft key switch rules, on a new Regtest chain. It verifies and mines every transaction, refuses the attacks, and keeps the rehashed note trees, whose root the wallet compares with its own after each block.",
    },
    Part {
        name: "Starting funds",
        real: false,
        detail: "Block rewards that the app mines to the wallets' old addresses stand in for funds from earlier transactions: old Orchard notes before that pool closes, then Ironwood notes until NU9 activates.",
    },
];

/// The parts of a demo with its own chain.
const IN_PROCESS: &[Part] = &[
    Part {
        name: "Node",
        real: false,
        detail: "An in-process demo chain stands in for a full node. It keeps the note commitment tree, the nullifier set and the anchors, and runs the real verifiers. HW_DEMO_NODE puts a Zakura node in its place.",
    },
    Part {
        name: "Starting funds",
        real: false,
        detail: "The demo chain mints each wallet's starting notes as encrypted outputs, standing in for funds from earlier transactions.",
    },
];

/// The parts that are the same with and without a node.
const PARTS: &[Part] = &[
    Part {
        name: "Key switch authorization ZKP",
        real: true,
        detail: "KeySwitchAuthKey from zakura-core/common at its pinned digest, at the device profile (2^14 rows). A key switch has one, however many notes it moves. A ForgeBox proves it itself: it synthesizes the witness from its own sk and proves with Hinoki's low-memory prover, and the wallet verifies with the same key.",
    },
    Part {
        name: "Key switch validity ZKP",
        real: true,
        detail: "KeySwitchValidityKey from zakura-core/common at its pinned digest: an IronwoodJoinSplit of ten inputs and two outputs with the viewing key in place of sk, opening the public C. A key switch has one per ten old Ironwood notes, and at least one.",
    },
    Part {
        name: "Old Orchard notes ZKP",
        real: true,
        detail: "KeySwitchOrchardKey from zakura-core/common's adam/orchard-key-switch branch: a proof that spends up to ten notes of the closed Orchard pool with the viewing key, opening the same public C. The key switch's one authorization proof covers it too. Its digest isn't pinned yet, because the spec hasn't settled its tree or its number of inputs.",
    },
    Part {
        name: "Payment JoinSplit ZKP",
        real: true,
        detail: "BonsaiJoinSplitKey from zakura-core/common at its pinned digests. Every wallet uses it. It takes a Bonsai signature over SigHash from the key that the spent notes' addresses commit to.",
    },
    Part {
        name: "Hinoki prover and verifier",
        real: true,
        detail: "zakura-hinoki and its Halo 2 gadgets from zakura-core/common, with the Keystone's low-memory prover. Recovery profile. Every acceptance and rejection comes from a real verifier or a prover that refused.",
    },
    Part {
        name: "Bonsai signature",
        real: true,
        detail: "The v2 profile of zpq-blake2-160 (W375), regular signing mode, from its 0.5.0-alpha.1 release, which calls it lite.",
    },
    Part {
        name: "Notes, nullifiers and keys",
        real: true,
        detail: "Orchard V3 notes, and V2 ones in the old Orchard pool, with their note commitments and nullifiers, from ZIP 32 keys.",
    },
    Part {
        name: "Contexts and domains",
        real: true,
        detail: "Working values for the transcript domains, the hash that ties an address to a Bonsai key and the PRF^expand bytes that derive the Bonsai key, s and r from sk. A ZIP will fix them once the flow works end to end.",
    },
    Part {
        name: "Transaction format and SigHash",
        real: true,
        detail: "v7 transactions (ZIP 248) with a fee bundle, a JoinSplit bundle and, for old Orchard notes, a bundle for those, their txid and the variant 0 SigHash, which the device computes itself. They are what the draft Zakura node reads: NU9's branch id, and the fee it asks for. No spec defines the last two bundles yet, so their types and variants (4, 4) and (3, 4), encodings, digests and flags byte are working values.",
    },
    Part {
        name: "Note encryption",
        real: true,
        detail: "Every output goes on chain as an Ironwood note ciphertext, and wallets find their notes by trial decryption. The sender can recover each output, with a key derived from its rho, a working value. Each output's 1,600-byte payload is an ML-KEM-1024 ciphertext for a key that is thrown away, so nothing is post-quantum private yet. The 3 and 4 ZEC payments to Bob carry a text memo, and every other output has an empty one.",
    },
    Part {
        name: "Alice's wallet",
        real: true,
        detail: "Alice is a software wallet, and does what the hardware wallet does: a Bonsai key derived from her sk, her own key switch, then payments with the same proof. Nothing on chain tells the two apart.",
    },
    Part {
        name: "Hardware wallet",
        real: true,
        detail: "A ForgeBox, the Keystone 3 open hardware, on the valargroup/keystone3-firmware hardware wallet key switch branch. It derives its keys from its seed, keeps its W375 key's public part in flash under a MAC keyed from the seed, checks and shows each request, proves the key switch and signs payments with Bonsai, all on the device. It talks to the wallet over animated QR.",
    },
    Part {
        name: "Request format",
        real: false,
        detail: "A request carries the unsigned v7 transaction, for each JoinSplit the full input notes and each output's address, value, rseed and memo, and for each proof over old Orchard notes those notes, in the demo's own envelope (HWKS) inside a zcash-pczt UR. The device parses the transaction, rebuilds what it spends and makes from the notes and refuses any difference. No PCZT format covers these bundles yet, so the real envelope isn't decided.",
    },
    Part {
        name: "Closed Orchard pool",
        real: false,
        detail: "Six notes stand in for the whole pool. The proof uses a rehash of the pool's tree, which the wallet builds here from every note. The real pool is far too large for a wallet to do that, and how it gets its notes' paths isn't decided.",
    },
];
