//! The counts that Vault's payment limits bound, and a conservative size of
//! the compact signer PCZT that carries them.
//!
//! Vault checks every payment member of a round with
//! [`SpendPolicy::check_shape`]: shielded sends, shielding, migration,
//! Sapling-funded sends, TEX steps and version 7 Quantum-Safe payments. A
//! producer that builds signing requests plans them with
//! [`CompactSignerView::fit_one_request`] and the same policy before it shows
//! one. That applies the shape check, the version 7 limits and the round's
//! limits to the members' counts and compact view bounds, so the producer
//! never offers a request Vault will refuse for its size.

use super::{SpendError, SpendPolicy};
use vizor_vault_protocol::signing_limits;

/// How a member's review lists its items.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ReviewItemRule {
    /// Version 5 and 6: an input and an output per Orchard or Ironwood
    /// action, one item per other spend, output and input.
    #[default]
    Ordinary,
    /// Version 7: as ordinary, and each Ironwood output of nonzero value is
    /// listed again with its recipient.
    Version7 { valued_ironwood_outputs: usize },
}

/// The action and item counts of one payment PCZT, as Vault counts them.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SpendShape {
    /// Orchard actions, padding included.
    pub orchard_actions: usize,
    /// Ironwood actions, padding included.
    pub ironwood_actions: usize,
    pub sapling_spends: usize,
    pub sapling_outputs: usize,
    /// Ordinary transparent inputs.
    pub transparent_inputs: usize,
    /// Ordinary transparent outputs.
    pub transparent_outputs: usize,
    /// Version 7 Quantum-Safe coins spent.
    pub quantum_safe_inputs: usize,
    /// Version 7 Quantum-Safe outputs.
    pub quantum_safe_outputs: usize,
    /// ZIP 317 transparent logical actions: the larger of the inputs and the
    /// serialized outputs divided by the standard P2PKH output size. With
    /// Quantum-Safe inputs, the larger of those inputs and all transparent
    /// and Quantum-Safe outputs.
    pub transparent_actions: usize,
    /// Signatures Vault would make: real Orchard, Ironwood and Sapling spends,
    /// transparent inputs and Quantum-Safe coins.
    pub required_signatures: usize,
    pub review_items: ReviewItemRule,
}

impl SpendShape {
    /// ZIP 317 logical actions: Sapling counts the larger of its spends and
    /// outputs.
    pub fn total_actions(&self) -> Option<usize> {
        self.orchard_actions
            .checked_add(self.ironwood_actions)?
            .checked_add(self.sapling_spends.max(self.sapling_outputs))?
            .checked_add(self.transparent_actions)
    }

    /// Review items: each Orchard or Ironwood action contributes an input and
    /// an output item, every other spend, output and input one, and a
    /// version 7 review its valued Ironwood outputs again.
    pub fn review_items(&self) -> Option<usize> {
        let again = match self.review_items {
            ReviewItemRule::Ordinary => 0,
            ReviewItemRule::Version7 {
                valued_ironwood_outputs,
            } => valued_ironwood_outputs,
        };
        self.orchard_actions
            .checked_mul(2)?
            .checked_add(self.ironwood_actions.checked_mul(2)?)?
            .checked_add(self.sapling_spends)?
            .checked_add(self.sapling_outputs)?
            .checked_add(self.transparent_inputs)?
            .checked_add(self.transparent_outputs)?
            .checked_add(self.quantum_safe_inputs)?
            .checked_add(self.quantum_safe_outputs)?
            .checked_add(again)
    }

    /// No fewer than the facts Vault keeps for this member in a round: an input
    /// and an output per Orchard or Ironwood action, and one per other spend,
    /// input and output. A version 7 review's repeated items are not facts.
    fn facts(&self) -> Option<usize> {
        SpendShape {
            review_items: ReviewItemRule::Ordinary,
            ..*self
        }
        .review_items()
    }
}

impl SpendPolicy {
    /// Refuses a shape over this policy's action, signature or review item
    /// limits, in Vault's refusal order. Byte limits are separate: see
    /// [`CompactSignerView`].
    pub fn check_shape(&self, shape: &SpendShape) -> Result<(), SpendError> {
        if [
            shape.orchard_actions,
            shape.ironwood_actions,
            shape.sapling_spends,
            shape.sapling_outputs,
        ]
        .into_iter()
        .any(|count| count > self.max_actions_per_pool)
        {
            return Err(SpendError::ResourceActions);
        }
        if shape
            .total_actions()
            .is_none_or(|total| total > self.max_total_actions)
        {
            return Err(SpendError::ResourceActions);
        }
        if shape.required_signatures > self.max_required_signatures {
            return Err(SpendError::ResourceSignatures);
        }
        if shape
            .review_items()
            .is_none_or(|items| items > self.max_review_items)
        {
            return Err(SpendError::ResourceReviewItems);
        }
        Ok(())
    }
}

/// How many bytes unsigned integers take on the PCZT wire, where each takes
/// one byte per seven bits. A producer passes the values it plans, and the
/// bound counts their bytes here, so no producer holds a size rule.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VarintBytes {
    values: usize,
    bytes: usize,
}

impl VarintBytes {
    /// The bytes of these values, zeros included.
    pub fn of(values: impl IntoIterator<Item = u64>) -> Self {
        values.into_iter().fold(Self::default(), |sum, value| Self {
            values: sum.values.saturating_add(1),
            bytes: sum.bytes.saturating_add(varint_bytes(value)),
        })
    }

    /// The bytes of `fields` values, with each value the producer left out at
    /// the widest, or `None` with more values than fields.
    fn charged(&self, fields: usize, widest: usize) -> Option<usize> {
        let left_out = fields.checked_sub(self.values)?;
        self.bytes.checked_add(left_out.checked_mul(widest)?)
    }
}

const fn varint_bytes(value: u64) -> usize {
    (u64::BITS - (value | 1).leading_zeros()).div_ceil(7) as usize
}

/// A payment PCZT as the producer sends it to Vault: the pinned SDK's compact
/// signer view of a version 5 or 6 transaction, or a version 7 ZIP 374 PCZT, each
/// with the account FVK removed.
///
/// A count states how many of a part the PCZT has. The other fields only make
/// the bound smaller: what a producer leaves out of `recoverable_outputs`,
/// `signed_spends`, `spend_key_paths_cleared`, `external_outputs`, `amounts`
/// and `coin_output_indices` counts at its largest size. `user_address_bytes`
/// and `memo_bytes` have no such default, so a producer states both.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct CompactSignerView {
    /// Orchard and Ironwood actions of a version 5 or 6 member together,
    /// padding included.
    pub actions: usize,
    /// Ironwood actions of a version 7 member, padding included. Its PCZT
    /// has no compact form.
    pub version_7_actions: usize,
    /// The outputs of `actions` whose ciphertext the compact view replaces
    /// with the memo: every Ironwood output, and in Orchard the requested
    /// outputs, the padding and the zero-value outputs of spends from the
    /// internal scope. After NU6.3 the builder gives the zero-value output of
    /// an Orchard spend from the external scope a random ciphertext, which
    /// stays whole.
    pub recoverable_outputs: usize,
    /// Orchard, Ironwood and Sapling spends that still need a signature. The
    /// others are dummies, which carry the signature their builder made.
    pub signed_spends: usize,
    /// The producer removed the ZIP 32 key path that the SDK attaches to each
    /// Orchard, Ironwood and Sapling spend of an account whose derivation it
    /// knows.
    pub spend_key_paths_cleared: bool,
    /// UTF-8 bytes of the user addresses attached to outputs of every pool.
    /// Include the full entered address of a coin-funded Ironwood payment.
    pub user_address_bytes: usize,
    /// Bytes of the memos on `recoverable_outputs`, without trailing zeros.
    /// An empty memo has none. Other outputs keep their whole ciphertext,
    /// whatever the memo.
    pub memo_bytes: usize,
    /// Sapling spends and outputs, padding included.
    pub sapling_spends: usize,
    pub sapling_outputs: usize,
    /// Ordinary transparent inputs, each with its key derivation.
    pub transparent_inputs: usize,
    /// Quantum-Safe coins spent, each with its key origin.
    pub quantum_safe_inputs: usize,
    pub transparent_outputs: usize,
    pub quantum_safe_outputs: usize,
    /// The transparent and Quantum-Safe outputs without a key derivation or
    /// origin, which only the account's own outputs carry.
    pub external_outputs: usize,
    /// The amounts in zatoshis of every spend, input and output of every
    /// pool. An Orchard or Ironwood action has two, and a dummy's is zero.
    pub amounts: VarintBytes,
    /// The output index of each transparent and Quantum-Safe coin spent.
    pub coin_output_indices: VarintBytes,
}

// The bound assumes one byte for each of these on the wire.
const _: () = assert!(vizor_vault_protocol::pq_keys::MAX_PQ_KEYS <= 128);
const _: () = assert!(signing_limits::MAX_ACTIONS_PER_POOL < 128);
const _: () = assert!(signing_limits::MAX_PQ_OUTPUTS < 128);

// Each size adds the fields of the pinned SDK's wire structure in their order
// there, an absent option or empty list at its one byte. A field that a Vault
// PCZT can hold in several widths counts at the widest, apart from the amounts
// and coin output indices, which `VarintBytes` counts. The fixture tests in
// vizor-vault-test-host compare every size with real PCZTs.
impl CompactSignerView {
    /// The widest amount within the money supply.
    const AMOUNT_BYTES: usize = varint_bytes(signing_limits::MAX_MONEY);
    /// The widest 32-bit number, as an output index or a key path step.
    const U32_BYTES: usize = varint_bytes(u32::MAX as u64);
    /// Magic and version; transaction version; version group; branch; lock
    /// time, which the SDK writes as zero; expiry; coin type; modifiable
    /// flags; proprietary fields.
    const GLOBAL_BYTES: usize = 8 + 1 + Self::U32_BYTES * 2 + 2 + Self::U32_BYTES + 2 + 1 + 1;
    /// Flags; value sum and its sign; anchor; note version; proof; binding
    /// key. The anchor stays in a version 5 or 7 member, the key in version 7.
    const ACTIONS_TAIL_BYTES: usize = 1 + (Self::AMOUNT_BYTES + 1) + 33 + 1 + 1 + 1;
    /// Global fields, four bundle tags, two transparent list heads, the
    /// Sapling list heads, value sum, anchor and binding key, and the list
    /// head and tail of Orchard and Ironwood.
    const BASE_BYTES: usize = Self::GLOBAL_BYTES
        + 4
        + 2 * 2
        + (2 * 2 + varint_bytes(2 * signing_limits::MAX_MONEY) + 33 + 1)
        + 2 * (1 + Self::ACTIONS_TAIL_BYTES);
    /// Global fields with the fee and the burned amount, four bundle tags and
    /// four transparent list heads.
    const VERSION_7_BASE_BYTES: usize = Self::GLOBAL_BYTES + (Self::AMOUNT_BYTES + 1) + 4 + 4;
    /// The Ironwood list head and tail with its binding key, in a version 7
    /// member that has Ironwood actions.
    const VERSION_7_IRONWOOD_BYTES: usize = 1 + Self::ACTIONS_TAIL_BYTES + 32;

    /// A compact spend: value commitment, nullifier, key, signature, address,
    /// value tag, rho, seed, viewing key, witness, randomizer, key path, dummy
    /// key and proprietary fields.
    const COMPACT_SPEND_BYTES: usize = 1 + 33 + 33 + 1 + 44 + 1 + 33 + 33 + 97 + 1 + 33 + 1 + 1 + 1;
    /// Real Orchard and Ironwood inputs omit the viewing key payload.
    const VIEWING_KEY_BYTES: usize = 96;
    /// A compact output: commitment, ephemeral key, empty memo, outgoing
    /// ciphertext, address, value tag, seed, outgoing key, key path, user
    /// address, proprietary fields and the action's commitment randomness.
    const COMPACT_OUTPUT_BYTES: usize = 1 + 32 + 3 + 81 + 44 + 1 + 33 + 1 + 1 + 1 + 1 + 33;
    const ACTION_BYTES: usize = Self::COMPACT_SPEND_BYTES + Self::COMPACT_OUTPUT_BYTES;
    /// A whole note ciphertext with its tag and length, in place of the empty
    /// memo.
    const SEALED_OUTPUT_BYTES: usize = (1 + 2 + 580) - 3;
    /// A version 7 action has the same fields, with the two commitments, the
    /// nullifier and the key bare, the witness (tag, position and path) and
    /// the whole ciphertext.
    const VERSION_7_ACTION_BYTES: usize =
        Self::ACTION_BYTES + 2 * 31 - 2 + (Self::U32_BYTES + 1_024) + (2 + 580 - 3);
    /// The signature a dummy spend carries.
    const DUMMY_SIGNATURE_BYTES: usize = 64;
    /// The proof generation key a dummy Sapling spend carries too.
    const DUMMY_SAPLING_KEY_BYTES: usize = 64;
    /// A seed fingerprint and the three hardened steps of a ZIP 32 account.
    const SPEND_KEY_PATH_BYTES: usize = 32 + 1 + 3 * Self::U32_BYTES;
    /// Value commitment, nullifier and key; proof; signature; address; value
    /// tag; commitment randomness; seed; value randomness; proof generation
    /// key; witness; randomizer; key path; dummy key; proprietary fields.
    const SAPLING_SPEND_BYTES: usize =
        3 * 32 + 1 + 1 + 44 + 1 + 1 + 33 + 33 + 1 + (1 + Self::U32_BYTES + 1_024) + 33 + 1 + 1 + 1;
    /// Value commitment, note commitment and ephemeral key; both ciphertexts;
    /// proof; address; value tag; seed; value randomness; outgoing key; key
    /// path; user address; proprietary fields.
    const SAPLING_OUTPUT_BYTES: usize = 3 * 32 + 582 + 81 + 1 + 44 + 1 + 33 + 33 + 1 + 1 + 1 + 1;
    /// A public key, its seed fingerprint and the five steps of a BIP 44
    /// path: three hardened, the scope in a byte and the address index.
    const KEY_DERIVATION_BYTES: usize = 33 + 32 + 1 + 3 * Self::U32_BYTES + 1 + Self::U32_BYTES;
    /// Transaction id; sequence, which the SDK omits; two lock times; script
    /// signature; P2PKH script; redeem script; signatures; hash type; the
    /// list head and key derivation; four preimage lists; proprietary fields.
    const TRANSPARENT_INPUT_BYTES: usize =
        32 + 1 + 2 + 1 + 26 + 1 + 1 + 1 + (1 + Self::KEY_DERIVATION_BYTES) + 4 + 1;
    /// Transaction id; sequence, which the SDK omits; two lock times; input
    /// script; format and scheme; commitment; script body; signatures; the
    /// list head, public key, seed fingerprint, purpose, path and scheme of
    /// the key origin; proprietary fields. The path is the coin type, account,
    /// scope and key index: an account export has at most `MAX_PQ_KEYS` keys.
    const QUANTUM_SAFE_INPUT_BYTES: usize =
        32 + 1 + 2 + 1 + 2 + 32 + 44 + 1 + (1 + 40 + 32 + 2 + (1 + 2 + 3) + 2) + 1;
    /// P2PKH script; redeem script; key derivations; user address;
    /// proprietary fields.
    const TRANSPARENT_OUTPUT_BYTES: usize = 26 + 1 + 1 + 1 + 1;
    /// Format and scheme; commitment; script body; key origins; user address;
    /// proprietary fields.
    const QUANTUM_SAFE_OUTPUT_BYTES: usize = 2 + 32 + 1 + 1 + 1 + 1;
    const MEMO_BYTES: usize = 512;

    /// An upper bound of the PCZT's serialized length, or `None` for an
    /// inconsistent shape. The vizor-vault-test-host round fixtures hold this bound
    /// for every kind of member they build.
    pub fn upper_bound_bytes(&self) -> Option<usize> {
        let sealed = self.actions.checked_sub(self.recoverable_outputs)?;
        if self.memo_bytes > self.recoverable_outputs.checked_mul(Self::MEMO_BYTES)? {
            return None;
        }
        // Only a version 7 member has any of these.
        let version_7 = self.version_7_actions > 0
            || self.quantum_safe_inputs > 0
            || self.quantum_safe_outputs > 0;
        if version_7 && (self.actions > 0 || self.sapling_spends > 0 || self.sapling_outputs > 0) {
            return None;
        }
        let base = if version_7 {
            Self::VERSION_7_BASE_BYTES
        } else {
            Self::BASE_BYTES
        };
        let actions = self.actions.checked_add(self.version_7_actions)?;
        let coins = self
            .transparent_inputs
            .checked_add(self.quantum_safe_inputs)?;
        let outputs = self
            .transparent_outputs
            .checked_add(self.quantum_safe_outputs)?;
        let dummies = actions
            .checked_add(self.sapling_spends)?
            .checked_sub(self.signed_spends)?;
        // Sapling spends never carry this FVK. Count only the minimum
        // number of signed actions guaranteed by a mixed shape.
        let redacted = self
            .signed_spends
            .saturating_sub(self.sapling_spends)
            .min(actions);
        let key_path = if self.spend_key_paths_cleared {
            0
        } else {
            Self::SPEND_KEY_PATH_BYTES
        };
        let amounts = self.amounts.charged(
            actions
                .checked_mul(2)?
                .checked_add(self.sapling_spends)?
                .checked_add(self.sapling_outputs)?
                .checked_add(coins)?
                .checked_add(outputs)?,
            Self::AMOUNT_BYTES,
        )?;
        let indices = self.coin_output_indices.charged(coins, Self::U32_BYTES)?;
        // A user address or a memo of 128 bytes takes a second length byte.
        // The first of a memo is part of an empty one.
        let addressed = self
            .recoverable_outputs
            .checked_add(self.version_7_actions)?
            .checked_add(self.sapling_outputs)?
            .checked_add(outputs)?;
        let heads = addressed
            .min(self.user_address_bytes)
            .checked_add(addressed.min(self.user_address_bytes / 128))?
            .checked_add(self.recoverable_outputs.min(self.memo_bytes / 128))?;
        [
            (self.actions, Self::ACTION_BYTES),
            (sealed, Self::SEALED_OUTPUT_BYTES),
            (self.version_7_actions, Self::VERSION_7_ACTION_BYTES),
            (
                self.version_7_actions.min(1),
                Self::VERSION_7_IRONWOOD_BYTES,
            ),
            (self.signed_spends, key_path),
            (dummies, Self::DUMMY_SIGNATURE_BYTES),
            (
                dummies.min(self.sapling_spends),
                Self::DUMMY_SAPLING_KEY_BYTES,
            ),
            (self.sapling_spends, Self::SAPLING_SPEND_BYTES),
            (self.sapling_outputs, Self::SAPLING_OUTPUT_BYTES),
            (self.transparent_inputs, Self::TRANSPARENT_INPUT_BYTES),
            (self.quantum_safe_inputs, Self::QUANTUM_SAFE_INPUT_BYTES),
            (self.transparent_outputs, Self::TRANSPARENT_OUTPUT_BYTES),
            (self.quantum_safe_outputs, Self::QUANTUM_SAFE_OUTPUT_BYTES),
            // A Quantum-Safe output's key origin is the shorter one.
            (
                outputs.checked_sub(self.external_outputs)?,
                Self::KEY_DERIVATION_BYTES,
            ),
            (amounts, 1),
            (indices, 1),
            (heads, 1),
            (self.user_address_bytes, 1),
            (self.memo_bytes, 1),
        ]
        .into_iter()
        .try_fold(base, |total, (count, bytes)| {
            total.checked_add(count.checked_mul(bytes)?)
        })?
        .checked_sub(redacted.checked_mul(Self::VIEWING_KEY_BYTES)?)
    }

    /// Whether a signer PCZT of this shape stays within Vault's limit for one
    /// PCZT.
    pub fn fits_signer_pczt(&self) -> bool {
        self.upper_bound_bytes()
            .is_some_and(|bytes| bytes <= vizor_vault_protocol::MAX_PCZT_BYTES)
    }

    /// Whether these transactions, each its shape and compact view, fit one
    /// signing request under `policy`, reviewed and approved once.
    ///
    /// Each member passes [`SpendPolicy::check_shape`], a version 7 member
    /// the version 7 structure too, and its PCZT stays within the policy's
    /// PCZT limit. The round has no more than the member limit, its aggregate
    /// facts, signatures and Quantum-Safe inputs within their limits, its
    /// PCZTs together within the request's PCZT budget, and the round
    /// request's framing around them within the envelope.
    ///
    /// Counts do not show a review's bytes or which inputs a member links to
    /// another's outputs, so the review byte budgets and the intermediate
    /// limit are not planned here.
    pub fn fit_one_request(
        policy: &SpendPolicy,
        children: &[(SpendShape, CompactSignerView)],
    ) -> bool {
        if policy.validate().is_err()
            || children.is_empty()
            || children.len() > vizor_vault_protocol::MAX_SIGNING_ROUND_MEMBERS
        {
            return false;
        }
        let Some(bounds) = children
            .iter()
            .map(|(shape, view)| {
                view.upper_bound_bytes().filter(|&bytes| {
                    bytes <= policy.max_signer_pczt_bytes
                        && policy.check_shape(shape).is_ok()
                        && fits_version_7(shape, view, bytes)
                })
            })
            .collect::<Option<Vec<_>>>()
        else {
            return false;
        };
        let total = |count: fn(&SpendShape) -> Option<usize>, limit: usize| {
            children
                .iter()
                .try_fold(0usize, |sum, (shape, _)| sum.checked_add(count(shape)?))
                .is_some_and(|sum| sum <= limit)
        };
        if !total(SpendShape::facts, signing_limits::FACTS)
            || !total(
                |shape| Some(shape.required_signatures),
                vizor_vault_protocol::MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
            )
            || !total(
                |shape| Some(shape.quantum_safe_inputs),
                signing_limits::MAX_PQ_INPUTS,
            )
        {
            return false;
        }
        // A longer PCZT never takes a shorter length head, so the bounds'
        // framing covers the built request's.
        bounds
            .iter()
            .try_fold(0usize, |total, &bytes| total.checked_add(bytes))
            .filter(|&total| total <= vizor_vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES)
            .and_then(|total| {
                total.checked_add(vizor_vault_protocol::signing_round_request_framing(&bounds))
            })
            .is_some_and(|envelope| envelope <= vizor_vault_protocol::MAX_SIGNING_ENVELOPE_BYTES)
    }
}

/// Whether a version 7 member of this shape, whose compact view is `view` and
/// its bound `bound` bytes, has the structure Vault's preflight requires
/// before it parses the member. Earlier versions pass.
fn fits_version_7(shape: &SpendShape, view: &CompactSignerView, bound: usize) -> bool {
    let ReviewItemRule::Version7 { .. } = shape.review_items else {
        return true;
    };
    // A view with fewer parts than the shape would bound the PCZT too low.
    if shape.orchard_actions > 0
        || shape.sapling_spends > 0
        || shape.sapling_outputs > 0
        || view.version_7_actions != shape.ironwood_actions
        || view.quantum_safe_inputs != shape.quantum_safe_inputs
        || view.transparent_inputs != shape.transparent_inputs
        || view.transparent_outputs != shape.transparent_outputs
        || view.quantum_safe_outputs != shape.quantum_safe_outputs
    {
        return false;
    }
    let Some(outputs) = shape
        .transparent_outputs
        .checked_add(shape.quantum_safe_outputs)
    else {
        return false;
    };
    if shape.transparent_inputs == 0 && shape.quantum_safe_inputs == 0 {
        // Ironwood notes pay Quantum-Safe outputs only.
        return shape.ironwood_actions > 0
            && shape.transparent_outputs == 0
            && (1..=signing_limits::MAX_PQ_OUTPUTS).contains(&outputs);
    }
    // Coins of one kind. Only Quantum-Safe coins may also be shielded, in
    // one padded Ironwood bundle that counts with the outputs.
    let coins = if shape.quantum_safe_inputs == 0 {
        shape.transparent_inputs <= signing_limits::MAX_PQ_TRANSPARENT_INPUTS
            && shape.ironwood_actions == 0
            // Ordinary coins move to Quantum-Safe outputs, except in the one
            // payment step of a TEX payment.
            && (shape.quantum_safe_outputs > 0
                || (shape.transparent_inputs, shape.transparent_outputs) == (1, 1))
    } else {
        shape.transparent_inputs == 0
            && shape.quantum_safe_inputs <= signing_limits::MAX_PQ_INPUTS
            && [0, crate::bonsai::SHIELDING_ACTIONS].contains(&shape.ironwood_actions)
    };
    coins
        && bound <= signing_limits::MAX_PQ_PCZT_BYTES
        && outputs
            .checked_add(shape.ironwood_actions)
            .is_some_and(|outputs| (1..=signing_limits::MAX_PQ_OUTPUTS).contains(&outputs))
}

#[cfg(test)]
mod tests {
    use super::*;
    use vizor_vault_protocol::NetworkId;

    fn policy() -> SpendPolicy {
        SpendPolicy::provisional(NetworkId::Testnet)
    }

    /// Whether these views fit one request, with no signatures.
    fn fits(views: &[CompactSignerView]) -> bool {
        let children: Vec<_> = views
            .iter()
            .map(|view| (SpendShape::default(), *view))
            .collect();
        CompactSignerView::fit_one_request(&policy(), &children)
    }

    /// Whether one member of this shape and view forms a request.
    fn plans(shape: SpendShape, view: CompactSignerView) -> bool {
        CompactSignerView::fit_one_request(&policy(), &[(shape, view)])
    }

    /// 50 recipients and four change outputs from one Ironwood note.
    fn shape() -> SpendShape {
        SpendShape {
            ironwood_actions: 54,
            required_signatures: 1,
            ..SpendShape::default()
        }
    }

    #[test]
    fn each_limit_refuses_one_over_in_vault_order() {
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        assert_eq!(policy.check_shape(&shape()), Ok(()));
        let per_pool = signing_limits::MAX_ACTIONS_PER_POOL;
        for over in [
            SpendShape {
                ironwood_actions: per_pool + 1,
                ..shape()
            },
            SpendShape {
                sapling_outputs: per_pool + 1,
                ..shape()
            },
            SpendShape {
                orchard_actions: per_pool,
                ironwood_actions: per_pool,
                transparent_actions: signing_limits::MAX_TOTAL_ACTIONS + 1 - 2 * per_pool,
                ..shape()
            },
        ] {
            assert_eq!(policy.check_shape(&over), Err(SpendError::ResourceActions));
        }
        let signatures = SpendShape {
            required_signatures: vizor_vault_protocol::MAX_ACTION_SIGNATURES + 1,
            ..shape()
        };
        assert_eq!(
            policy.check_shape(&signatures),
            Err(SpendError::ResourceSignatures)
        );
        // Two items per Orchard or Ironwood action.
        let at_items = SpendShape {
            orchard_actions: signing_limits::MAX_REVIEW_ITEMS / 4,
            ironwood_actions: signing_limits::MAX_REVIEW_ITEMS / 4,
            ..shape()
        };
        assert_eq!(
            at_items.review_items(),
            Some(signing_limits::MAX_REVIEW_ITEMS)
        );
        assert_eq!(policy.check_shape(&at_items), Ok(()));
        let items = SpendShape {
            transparent_outputs: 1,
            ..at_items
        };
        assert_eq!(
            policy.check_shape(&items),
            Err(SpendError::ResourceReviewItems)
        );
        let overflow = SpendShape {
            orchard_actions: usize::MAX,
            ..shape()
        };
        let mut unbounded = policy;
        unbounded.max_actions_per_pool = usize::MAX;
        assert_eq!(
            unbounded.check_shape(&overflow),
            Err(SpendError::ResourceActions)
        );
    }

    #[test]
    fn the_compact_view_bound_plans_children_of_one_request() {
        let fifty = CompactSignerView {
            actions: 54,
            recoverable_outputs: 54,
            user_address_bytes: 5_500,
            ..CompactSignerView::default()
        };
        // Dummy spends, the widest amounts, and one or two length bytes of
        // each address.
        let action = 545 + 64 + 2 * 8;
        assert_eq!(
            fifty.upper_bound_bytes(),
            Some(178 + 54 * action + 5_500 + 54 + 5_500 / 128)
        );
        assert!(fifty.fits_signer_pczt());
        assert!(fits(&[fifty; 2]));
        // Four such transactions exceed the request's PCZT budget.
        assert!(!fits(&[fifty; 4]));
        assert!(!fits(&[]));
        let hundred = CompactSignerView {
            actions: 104,
            recoverable_outputs: 104,
            user_address_bytes: 11_000,
            ..CompactSignerView::default()
        };
        assert!(!hundred.fits_signer_pczt());
        assert!(!fits(&[hundred]));
        // 64 small transactions stay within the bytes; a 65th is one too many.
        let tiny = CompactSignerView {
            actions: 1,
            recoverable_outputs: 1,
            ..CompactSignerView::default()
        };
        let members = vizor_vault_protocol::MAX_SIGNING_ROUND_MEMBERS;
        assert!(fits(&vec![tiny; members]));
        assert!(!fits(&vec![tiny; members + 1]));
        for invalid in [
            CompactSignerView {
                recoverable_outputs: 55,
                ..fifty
            },
            CompactSignerView {
                memo_bytes: 54 * 512 + 1,
                ..fifty
            },
            CompactSignerView {
                signed_spends: 55,
                ..fifty
            },
            CompactSignerView {
                external_outputs: 1,
                ..fifty
            },
            CompactSignerView {
                amounts: VarintBytes::of([0; 109]),
                ..fifty
            },
            CompactSignerView {
                coin_output_indices: VarintBytes::of([0]),
                ..fifty
            },
            // No member has both compact and version 7 actions.
            CompactSignerView {
                version_7_actions: 1,
                ..fifty
            },
        ] {
            assert_eq!(invalid.upper_bound_bytes(), None);
            assert!(!invalid.fits_signer_pczt());
            assert!(!fits(&[invalid]));
        }
    }

    #[test]
    fn a_version_7_review_lists_valued_ironwood_outputs_again() {
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        // Sixteen Quantum-Safe coins to a P2PKH address and a Quantum-Safe
        // change output, then the same coins shielded to two Ironwood outputs.
        let coins = SpendShape {
            quantum_safe_inputs: 16,
            transparent_outputs: 1,
            quantum_safe_outputs: 1,
            transparent_actions: 16,
            required_signatures: 16,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 0,
            },
            ..SpendShape::default()
        };
        assert_eq!(coins.review_items(), Some(18));
        assert_eq!(policy.check_shape(&coins), Ok(()));
        let shielded = SpendShape {
            ironwood_actions: 2,
            transparent_outputs: 0,
            quantum_safe_outputs: 0,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 2,
            },
            ..coins
        };
        assert_eq!(shielded.review_items(), Some(4 + 16 + 2));
        // Each valued output costs one more item than in an ordinary review.
        let at_items = SpendShape {
            ironwood_actions: 40,
            quantum_safe_inputs: 0,
            transparent_actions: 0,
            required_signatures: 1,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 40,
            },
            ..coins
        };
        assert_eq!(at_items.review_items(), Some(80 + 1 + 1 + 40));
        assert_eq!(policy.check_shape(&at_items), Ok(()));
        let ordinary = SpendShape {
            review_items: ReviewItemRule::Ordinary,
            ..at_items
        };
        assert_eq!(policy.check_shape(&ordinary), Ok(()));
        // Seven more outputs reach the limit, eight pass it.
        let over = SpendShape {
            transparent_outputs: 1 + signing_limits::MAX_REVIEW_ITEMS - 122 + 1,
            ..at_items
        };
        assert_eq!(
            policy.check_shape(&over),
            Err(SpendError::ResourceReviewItems)
        );
    }

    #[test]
    fn every_part_of_a_member_adds_to_the_compact_view_bound() {
        let one = CompactSignerView::default();
        let base = one.upper_bound_bytes().unwrap();
        assert_eq!(base, CompactSignerView::BASE_BYTES);
        // Each part at the size it has when the producer states nothing more:
        // a dummy spend, the widest amounts and index, and a key derivation.
        for (view, part) in [
            (
                CompactSignerView { actions: 1, ..one },
                545 + 580 + 64 + 2 * 8,
            ),
            (
                CompactSignerView {
                    sapling_spends: 1,
                    ..one
                },
                1_277 + 64 + 64 + 8,
            ),
            (
                CompactSignerView {
                    sapling_outputs: 1,
                    ..one
                },
                875 + 8,
            ),
            (
                CompactSignerView {
                    transparent_inputs: 1,
                    ..one
                },
                158 + 8 + 5,
            ),
            (
                CompactSignerView {
                    transparent_outputs: 1,
                    user_address_bytes: 35,
                    ..one
                },
                30 + 87 + 8 + 1 + 35,
            ),
        ] {
            assert_eq!(view.upper_bound_bytes(), Some(base + part), "{view:?}");
        }
        // A version 7 member has its own fixed fields.
        let paid = CompactSignerView {
            quantum_safe_outputs: 1,
            user_address_bytes: 128,
            ..one
        };
        assert_eq!(paid.upper_bound_bytes(), Some(47 + 38 + 87 + 8 + 2 + 128));
        let coins = CompactSignerView {
            quantum_safe_inputs: 16,
            ..one
        };
        assert_eq!(coins.upper_bound_bytes(), Some(47 + 16 * (199 + 8 + 5)));
        let shielded = CompactSignerView {
            version_7_actions: 2,
            ..coins
        };
        assert_eq!(
            shielded.upper_bound_bytes(),
            Some(47 + 16 * (199 + 8 + 5) + 79 + 2 * (2_213 + 64 + 2 * 8))
        );
        // Sixty-four shielded coins fit one PCZT and several fit one request.
        let shielding = CompactSignerView {
            actions: 2,
            recoverable_outputs: 1,
            transparent_inputs: 64,
            ..CompactSignerView::default()
        };
        assert!(shielding.fits_signer_pczt());
        assert!(fits(&[shielding; 8]));
        let overflow = CompactSignerView {
            transparent_inputs: usize::MAX,
            ..CompactSignerView::default()
        };
        assert_eq!(overflow.upper_bound_bytes(), None);
    }

    #[test]
    fn what_a_producer_leaves_out_counts_at_its_largest() {
        // A send of two notes, a shielded coin and an external output.
        let silent = CompactSignerView {
            actions: 2,
            transparent_inputs: 1,
            transparent_outputs: 1,
            ..CompactSignerView::default()
        };
        let bound = |view: CompactSignerView| view.upper_bound_bytes().unwrap();
        let money = signing_limits::MAX_MONEY;
        // The widest values change nothing, and each statement only lowers
        // the bound, by exactly the bytes it rules out.
        let widest = CompactSignerView {
            amounts: VarintBytes::of([money; 6]),
            coin_output_indices: VarintBytes::of([u64::from(u32::MAX)]),
            ..silent
        };
        assert_eq!(bound(widest), bound(silent));
        for (view, saved) in [
            (
                CompactSignerView {
                    recoverable_outputs: 2,
                    ..silent
                },
                2 * 580,
            ),
            (
                CompactSignerView {
                    signed_spends: 2,
                    ..silent
                },
                2 * (64 + 96 - 48),
            ),
            (
                CompactSignerView {
                    signed_spends: 2,
                    spend_key_paths_cleared: true,
                    ..silent
                },
                2 * (64 + 96),
            ),
            (
                CompactSignerView {
                    external_outputs: 1,
                    ..silent
                },
                87,
            ),
            (
                CompactSignerView {
                    amounts: VarintBytes::of([0, 127, 128]),
                    ..silent
                },
                3 * 8 - (1 + 1 + 2),
            ),
            (
                CompactSignerView {
                    coin_output_indices: VarintBytes::of([128]),
                    ..silent
                },
                5 - 2,
            ),
        ] {
            assert_eq!(bound(view), bound(silent) - saved, "{view:?}");
        }
    }

    #[test]
    fn a_varint_takes_one_byte_per_seven_bits() {
        for bytes in 1..=9 {
            let most = (1u64 << (7 * bytes)) - 1;
            assert_eq!(varint_bytes(most), bytes);
            assert_eq!(varint_bytes(most + 1), bytes + 1);
        }
        assert_eq!(varint_bytes(0), 1);
        assert_eq!(varint_bytes(u64::MAX), 10);
        assert_eq!(CompactSignerView::AMOUNT_BYTES, 8);
        assert_eq!(CompactSignerView::U32_BYTES, 5);
        assert_eq!(
            VarintBytes::of([0, 128, u64::MAX]),
            VarintBytes {
                values: 3,
                bytes: 1 + 2 + 10
            }
        );
    }

    /// A view whose bound is exactly `bytes`.
    fn bounded(bytes: usize) -> CompactSignerView {
        let base = CompactSignerView::default().upper_bound_bytes().unwrap();
        CompactSignerView {
            user_address_bytes: bytes - base,
            ..CompactSignerView::default()
        }
    }

    #[test]
    fn a_request_plan_counts_the_framing_at_the_envelope() {
        use vizor_vault_protocol::{
            MAX_PCZT_BYTES, MAX_SIGNING_ENVELOPE_BYTES, MAX_SIGNING_TOTAL_PCZT_BYTES,
            signing_round_request_framing,
        };
        // For two large children the aggregate PCZT budget binds before
        // the envelope. A size of 65536 still uses a three-byte varint.
        let rest = MAX_SIGNING_TOTAL_PCZT_BYTES - MAX_PCZT_BYTES;
        let framing = signing_round_request_framing(&[MAX_PCZT_BYTES, rest]);
        assert_eq!(framing, 224);
        assert!(framing + MAX_SIGNING_TOTAL_PCZT_BYTES < MAX_SIGNING_ENVELOPE_BYTES);
        assert!(fits(&[bounded(MAX_PCZT_BYTES), bounded(rest)]));
        assert!(!fits(&[bounded(MAX_PCZT_BYTES), bounded(rest + 1)]));
        // For three large children, filling the envelope leaves unused PCZT
        // budget. Crossing it by one byte must still reject the request.
        let part = MAX_SIGNING_TOTAL_PCZT_BYTES / 3;
        let fill =
            MAX_SIGNING_ENVELOPE_BYTES - 2 * part - signing_round_request_framing(&[part; 3]);
        assert!(fill + 2 * part < MAX_SIGNING_TOTAL_PCZT_BYTES);
        assert!(fits(&[bounded(part), bounded(part), bounded(fill)]));
        assert!(!fits(&[bounded(part), bounded(part), bounded(fill + 1)]));
        // Sixty-four children carry framing two children do not.
        let members = vizor_vault_protocol::MAX_SIGNING_ROUND_MEMBERS;
        let each = MAX_SIGNING_TOTAL_PCZT_BYTES / members;
        let framing = signing_round_request_framing(&vec![each; members]);
        assert!(each * members + framing > MAX_SIGNING_ENVELOPE_BYTES);
        assert!(!fits(&vec![bounded(each); members]));
        let largest = (MAX_SIGNING_ENVELOPE_BYTES - framing) / members;
        assert!(fits(&vec![bounded(largest); members]));
    }

    #[test]
    fn a_request_plan_counts_the_round_signatures_and_quantum_safe_inputs() {
        use vizor_vault_protocol::MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES;
        let view = CompactSignerView {
            actions: 2,
            recoverable_outputs: 2,
            ..CompactSignerView::default()
        };
        let signing = |signatures| {
            (
                SpendShape {
                    required_signatures: signatures,
                    ..SpendShape::default()
                },
                view,
            )
        };
        // Thirteen members of 63 signatures and one of the remainder.
        let mut children = vec![signing(63); 12];
        children.push(signing(MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES - 63 * 12));
        assert_eq!(MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, 817);
        assert!(CompactSignerView::fit_one_request(&policy(), &children));
        children.push(signing(1));
        assert!(!CompactSignerView::fit_one_request(&policy(), &children));
        let coins = |inputs| {
            (
                SpendShape {
                    quantum_safe_inputs: inputs,
                    required_signatures: inputs,
                    ..SpendShape::default()
                },
                view,
            )
        };
        let mut children = vec![coins(1); signing_limits::MAX_PQ_INPUTS];
        assert!(CompactSignerView::fit_one_request(&policy(), &children));
        children.push(coins(1));
        assert!(!CompactSignerView::fit_one_request(&policy(), &children));
    }

    #[test]
    fn a_request_plan_refuses_a_member_the_shape_check_refuses() {
        let view = CompactSignerView {
            actions: 2,
            recoverable_outputs: 2,
            ..CompactSignerView::default()
        };
        let per_pool = signing_limits::MAX_ACTIONS_PER_POOL;
        let signatures = vizor_vault_protocol::MAX_ACTION_SIGNATURES;
        assert_eq!((per_pool, signatures), (64, 64));
        let at = SpendShape {
            ironwood_actions: per_pool,
            required_signatures: signatures,
            ..SpendShape::default()
        };
        assert!(plans(at, view));
        for (over, cause) in [
            (
                SpendShape {
                    ironwood_actions: per_pool + 1,
                    ..at
                },
                SpendError::ResourceActions,
            ),
            (
                SpendShape {
                    required_signatures: signatures + 1,
                    ..at
                },
                SpendError::ResourceSignatures,
            ),
            (
                SpendShape {
                    transparent_outputs: 1,
                    ..at
                },
                SpendError::ResourceReviewItems,
            ),
        ] {
            assert!(!plans(over, view), "{cause:?}");
            assert_eq!(policy().check_shape(&over), Err(cause));
            // One refused member refuses the whole request.
            let children = [(SpendShape::default(), view), (over, view)];
            assert!(!CompactSignerView::fit_one_request(&policy(), &children));
        }
        // A narrower policy narrows the plan, and an invalid one plans nothing.
        let mut narrow = policy();
        narrow.max_required_signatures = 1;
        narrow.max_signer_pczt_bytes = view.upper_bound_bytes().unwrap();
        let one = SpendShape {
            required_signatures: 1,
            ..SpendShape::default()
        };
        assert!(CompactSignerView::fit_one_request(&narrow, &[(one, view)]));
        let two = SpendShape {
            required_signatures: 2,
            ..one
        };
        assert!(!CompactSignerView::fit_one_request(&narrow, &[(two, view)]));
        let larger = CompactSignerView {
            memo_bytes: 1,
            ..view
        };
        assert!(!CompactSignerView::fit_one_request(
            &narrow,
            &[(one, larger)]
        ));
        narrow.max_actions_per_pool = 0;
        assert!(!CompactSignerView::fit_one_request(&narrow, &[(one, view)]));
    }

    #[test]
    fn a_request_plan_counts_the_round_facts() {
        let members = vizor_vault_protocol::MAX_SIGNING_ROUND_MEMBERS;
        let each = signing_limits::FACTS / members;
        assert_eq!((members, each), (64, 80));
        let paying = |outputs| SpendShape {
            transparent_outputs: outputs,
            transparent_actions: outputs,
            ..SpendShape::default()
        };
        let view = CompactSignerView::default();
        let mut children = vec![(paying(each), view); members];
        assert!(CompactSignerView::fit_one_request(&policy(), &children));
        // One more output keeps every member and the bytes within their
        // limits and passes only the round's fact limit.
        children[0].0 = paying(each + 1);
        assert_eq!(policy().check_shape(&children[0].0), Ok(()));
        assert!(!CompactSignerView::fit_one_request(&policy(), &children));
    }

    #[test]
    fn a_request_plan_applies_the_version_7_limits() {
        let version_7 = ReviewItemRule::Version7 {
            valued_ironwood_outputs: 0,
        };
        // Quantum-Safe coins to one P2PKH recipient.
        let coins = |inputs| SpendShape {
            quantum_safe_inputs: inputs,
            transparent_outputs: 1,
            transparent_actions: inputs,
            required_signatures: inputs,
            review_items: version_7,
            ..SpendShape::default()
        };
        // Ordinary transparent coins moved to one Quantum-Safe output.
        let move_in = |inputs| SpendShape {
            transparent_inputs: inputs,
            quantum_safe_outputs: 1,
            transparent_actions: inputs,
            required_signatures: inputs,
            review_items: version_7,
            ..SpendShape::default()
        };
        // An Ironwood-funded payment to Quantum-Safe outputs.
        let ironwood = |outputs| SpendShape {
            ironwood_actions: 2,
            quantum_safe_outputs: outputs,
            transparent_actions: outputs,
            required_signatures: 1,
            review_items: version_7,
            ..SpendShape::default()
        };
        // A view with every part of the shape, at the smallest amounts.
        let view = |shape: &SpendShape| {
            let outputs = shape.transparent_outputs + shape.quantum_safe_outputs;
            let coins = shape.transparent_inputs + shape.quantum_safe_inputs;
            CompactSignerView {
                version_7_actions: shape.ironwood_actions,
                transparent_inputs: shape.transparent_inputs,
                quantum_safe_inputs: shape.quantum_safe_inputs,
                transparent_outputs: shape.transparent_outputs,
                quantum_safe_outputs: shape.quantum_safe_outputs,
                external_outputs: outputs,
                amounts: VarintBytes::of(vec![0; 2 * shape.ironwood_actions + coins + outputs]),
                coin_output_indices: VarintBytes::of(vec![0; coins]),
                ..CompactSignerView::default()
            }
        };
        let coin_limit = signing_limits::MAX_PQ_PCZT_BYTES;
        let outputs = signing_limits::MAX_PQ_OUTPUTS;
        let transparent = signing_limits::MAX_PQ_TRANSPARENT_INPUTS;
        let quantum_safe = signing_limits::MAX_PQ_INPUTS;
        assert_eq!(
            (coin_limit, outputs, transparent, quantum_safe),
            (8 * 1024 + 256, 16, 20, 16)
        );
        for (fits, over) in [
            (coins(quantum_safe), coins(quantum_safe + 1)),
            (move_in(transparent), move_in(transparent + 1)),
            (ironwood(outputs), ironwood(outputs + 1)),
            // A coin-funded member counts its Ironwood actions as outputs.
            (
                SpendShape {
                    ironwood_actions: 2,
                    transparent_outputs: outputs - 2,
                    ..coins(1)
                },
                SpendShape {
                    ironwood_actions: 2,
                    transparent_outputs: outputs - 1,
                    ..coins(1)
                },
            ),
            // One kind of funds per member, and no Orchard or Sapling.
            (
                move_in(1),
                SpendShape {
                    quantum_safe_inputs: 1,
                    ..move_in(1)
                },
            ),
            (
                move_in(1),
                SpendShape {
                    ironwood_actions: 2,
                    ..move_in(1)
                },
            ),
            (
                ironwood(1),
                SpendShape {
                    orchard_actions: 2,
                    ..ironwood(1)
                },
            ),
            (
                ironwood(1),
                SpendShape {
                    sapling_outputs: 2,
                    ..ironwood(1)
                },
            ),
            // Ironwood notes pay Quantum-Safe outputs, at least one.
            (
                ironwood(1),
                SpendShape {
                    transparent_outputs: 1,
                    ..ironwood(1)
                },
            ),
            (ironwood(1), ironwood(0)),
            // Shielding Quantum-Safe coins adds one padded Ironwood bundle.
            (
                SpendShape {
                    ironwood_actions: 2,
                    transparent_outputs: 0,
                    ..coins(1)
                },
                SpendShape {
                    ironwood_actions: 3,
                    transparent_outputs: 0,
                    ..coins(1)
                },
            ),
            // Ordinary coins leave for Quantum-Safe outputs, but for the one
            // payment step of a TEX payment.
            (
                SpendShape {
                    quantum_safe_outputs: 0,
                    transparent_outputs: 1,
                    ..move_in(1)
                },
                SpendShape {
                    quantum_safe_outputs: 0,
                    transparent_outputs: 1,
                    ..move_in(2)
                },
            ),
        ] {
            assert_eq!(policy().check_shape(&over), Ok(()), "{over:?}");
            assert!(plans(fits, view(&fits)), "{fits:?}");
            assert!(!plans(over, view(&over)), "{over:?}");
        }
        // A view that leaves out the version 7 actions or coins is refused.
        let shield = SpendShape {
            ironwood_actions: 2,
            transparent_outputs: 0,
            ..coins(1)
        };
        assert!(plans(shield, view(&shield)));
        for shape in [shield, ironwood(1)] {
            assert!(!plans(shape, CompactSignerView::default()));
            let compact = CompactSignerView {
                actions: 2,
                ..CompactSignerView::default()
            };
            assert!(!plans(shape, compact));
        }
        assert!(!plans(coins(1), CompactSignerView::default()));
        // So is one that leaves out any other part of the shape.
        for (shape, short) in [
            (
                coins(1),
                CompactSignerView {
                    transparent_outputs: 0,
                    external_outputs: 0,
                    amounts: VarintBytes::default(),
                    ..view(&coins(1))
                },
            ),
            (
                move_in(1),
                CompactSignerView {
                    quantum_safe_outputs: 0,
                    external_outputs: 0,
                    amounts: VarintBytes::default(),
                    ..view(&move_in(1))
                },
            ),
            (
                move_in(2),
                CompactSignerView {
                    transparent_inputs: 1,
                    ..view(&move_in(1))
                },
            ),
        ] {
            assert!(short.upper_bound_bytes().is_some());
            assert!(plans(shape, view(&shape)));
            assert!(!plans(shape, short));
        }
        // A coin-funded PCZT has its own byte limit; an Ironwood-funded one
        // has the ordinary limit.
        let filled = |shape: &SpendShape, bytes: usize| {
            let filled = |address: usize| CompactSignerView {
                user_address_bytes: address,
                ..view(shape)
            };
            let over = filled(bytes).upper_bound_bytes().unwrap() - bytes;
            let filled = filled(bytes - over);
            assert_eq!(filled.upper_bound_bytes(), Some(bytes));
            filled
        };
        for shape in [coins(1), move_in(1)] {
            assert!(plans(shape, filled(&shape, coin_limit)));
            assert!(!plans(shape, filled(&shape, coin_limit + 1)));
        }
        let larger = CompactSignerView {
            user_address_bytes: coin_limit,
            ..view(&ironwood(1))
        };
        assert!(larger.upper_bound_bytes().unwrap() > coin_limit);
        assert!(plans(ironwood(1), larger));
        // An earlier version has none of these limits.
        let ordinary = SpendShape {
            review_items: ReviewItemRule::Ordinary,
            ..ironwood(outputs + 1)
        };
        assert!(plans(ordinary, bounded(coin_limit + 1)));
    }
}
