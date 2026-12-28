//! The values a bump touches, in one place: the Bonsai profile, the sizes the wallet builds
//! and the transaction format's working values.

use orchard::hardware_wallet::{BonsaiProfile, BONSAI_V2, KEY_SWITCH_INPUTS};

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

/// ZIP 32 coin type of the keys that a hardware wallet derives: Zcash's.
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
