//! Versioned validation and signing for a single Vizor-produced transaction.
//!
//! This module deliberately accepts no host-authored review summary. Every review
//! field and required signature location is derived from the immutable PCZT and
//! the paired account viewing keys.

use orchard::{
    Note,
    keys::Scope,
    note::ExtractedNoteCommitment,
    pczt::VerifyError,
    value::{NoteValue, Sign},
};
use pczt::{
    Pczt,
    orchard::EncCiphertext,
    roles::{signer::Signer, verifier::Verifier},
};
#[cfg(test)]
use sha2::{Digest as _, Sha256};
use std::{borrow::Cow, collections::BTreeSet};
use thiserror::Error;
use zcash_keys::address::Address as ZcashAddress;
use zcash_primitives::transaction::fees::zip317::P2PKH_STANDARD_OUTPUT_SIZE;
use zcash_protocol::{
    constants::{V5_TX_VERSION, V5_VERSION_GROUP_ID, V6_TX_VERSION, V6_VERSION_GROUP_ID},
    value::MAX_MONEY,
};

use crate::transparent_inputs::{
    ReviewedTransparentInput, ReviewedTransparentOutput, TransparentAccountContext,
    TransparentInputError, TransparentOutputClassification, classify_transparent_outputs,
    validate_transparent_inputs, verify_transparent_input_signature,
};
use crate::verified_facts::{
    VerifiedShieldedInputFact, VerifiedShieldedOutputFact, VerifiedSpendFacts,
};
use crate::{
    AccountContext, MemoKind, ReviewNetwork, bounded, classify_memo, coin_type, custom,
    decode_global, network_params, orchard_only_address, pczt_verify,
};
use vizor_vault_protocol::{
    NetworkId, PoolId, RequestDigest, RequestId, ReviewHash, SigningRequest, SigningResponse,
    protobuf,
};
use zcash_script::script::Evaluable;
use zeroize::Zeroizing;

mod action_checks;
mod effects;
#[path = "spend/sapling.rs"]
mod sapling_spend;
pub(crate) use sapling_spend::SaplingKeyScope;
#[path = "spend/shape.rs"]
mod shape;
pub use shape::{CompactSignerView, ReviewItemRule, SpendShape, VarintBytes};
#[path = "spend/v7.rs"]
pub(crate) mod v7;

pub const SPEND_REVIEW_SCHEMA_VERSION: u8 = 1;
pub const PROVISIONAL_MAX_SIGNER_PCZT_BYTES: usize = vizor_vault_protocol::MAX_PCZT_BYTES;
pub const PROVISIONAL_MAX_ACTIONS_PER_POOL: usize =
    vizor_vault_protocol::signing_limits::MAX_ACTIONS_PER_POOL;
pub const PROVISIONAL_MAX_TOTAL_ACTIONS: usize =
    vizor_vault_protocol::signing_limits::MAX_TOTAL_ACTIONS;
pub const PROVISIONAL_MAX_REQUIRED_SIGNATURES: usize = vizor_vault_protocol::MAX_ACTION_SIGNATURES;
pub const PROVISIONAL_MAX_REVIEW_ITEMS: usize =
    vizor_vault_protocol::signing_limits::MAX_REVIEW_ITEMS;
pub const PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES: usize =
    vizor_vault_protocol::signing_limits::MAX_REVIEW_PROTOBUF_BYTES;
/// Fixed ZIP-317 revision-0 comparison baseline, not a signing fee limit.
pub const ZIP317_REV0_MARGINAL_FEE_ZAT: u64 = 5_000;
/// ZIP-317 from revision 2 on. A comparison too, not a signing fee limit.
pub const ZIP317_REV2_MARGINAL_FEE_ZAT: u64 = 1_000;

/// The marginal fee that wallets pay in the era a request names. Vault does not know the
/// chain height, and Vizor changes the rate with NU7.
const fn marginal_fee(branch: crate::SupportedConsensusBranch) -> u64 {
    match branch {
        crate::SupportedConsensusBranch::Nu6_3 => ZIP317_REV0_MARGINAL_FEE_ZAT,
        crate::SupportedConsensusBranch::Nu7 | crate::SupportedConsensusBranch::Nu8 => {
            ZIP317_REV2_MARGINAL_FEE_ZAT
        }
    }
}
const ZIP317_REV0_GRACE_ACTIONS: u32 = 2;
/// Display-only recovery warning boundary for terminal transparent change.
///
/// This is not an address admission limit. The highest non-hardened index
/// remains valid and signable; values strictly greater than this boundary are
/// surfaced to the user because an ordinary restore may not scan that far.
pub const TRANSPARENT_CHANGE_INDEX_WARNING_THRESHOLD: u32 =
    vizor_vault_protocol::TRANSPARENT_INDEX_WARNING_THRESHOLD;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SpendPolicy {
    pub network: NetworkId,
    pub consensus_branch: crate::SupportedConsensusBranch,
    pub max_signer_pczt_bytes: usize,
    pub max_actions_per_pool: usize,
    pub max_total_actions: usize,
    pub max_required_signatures: usize,
    pub max_review_items: usize,
    pub max_review_protobuf_bytes: usize,
}

impl SpendPolicy {
    /// Exact NU6.3 bounds; this helper does not choose the current chain era.
    pub fn provisional(network: NetworkId) -> Self {
        Self::provisional_exact(network, crate::SupportedConsensusBranch::Nu6_3)
    }

    pub fn provisional_exact(
        network: NetworkId,
        consensus_branch: crate::SupportedConsensusBranch,
    ) -> Self {
        Self {
            network,
            consensus_branch,
            max_signer_pczt_bytes: PROVISIONAL_MAX_SIGNER_PCZT_BYTES,
            max_actions_per_pool: PROVISIONAL_MAX_ACTIONS_PER_POOL,
            max_total_actions: PROVISIONAL_MAX_TOTAL_ACTIONS,
            max_required_signatures: PROVISIONAL_MAX_REQUIRED_SIGNATURES,
            max_review_items: PROVISIONAL_MAX_REVIEW_ITEMS,
            max_review_protobuf_bytes: PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES,
        }
    }

    pub(crate) fn validate(self) -> Result<(), SpendError> {
        if self.max_signer_pczt_bytes == 0
            || self.max_signer_pczt_bytes > PROVISIONAL_MAX_SIGNER_PCZT_BYTES
        {
            return Err(SpendError::InvalidPolicy("max_signer_pczt_bytes"));
        }
        if self.max_actions_per_pool == 0
            || self.max_actions_per_pool > PROVISIONAL_MAX_ACTIONS_PER_POOL
        {
            return Err(SpendError::InvalidPolicy("max_actions_per_pool"));
        }
        if self.max_total_actions == 0 || self.max_total_actions > PROVISIONAL_MAX_TOTAL_ACTIONS {
            return Err(SpendError::InvalidPolicy("max_total_actions"));
        }
        if self.max_required_signatures == 0
            || self.max_required_signatures > PROVISIONAL_MAX_REQUIRED_SIGNATURES
        {
            return Err(SpendError::InvalidPolicy("max_required_signatures"));
        }
        if self.max_review_items == 0 || self.max_review_items > PROVISIONAL_MAX_REVIEW_ITEMS {
            return Err(SpendError::InvalidPolicy("max_review_items"));
        }
        if self.max_review_protobuf_bytes == 0
            || self.max_review_protobuf_bytes > PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES
        {
            return Err(SpendError::InvalidPolicy("max_review_protobuf_bytes"));
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SpendScope {
    Single,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReviewPool {
    Transparent,
    Sapling,
    Orchard,
    Ironwood,
    /// Signature coordinate only. Coin values belong to Transparent.
    QuantumSafe,
}

impl From<ReviewPool> for PoolId {
    fn from(pool: ReviewPool) -> Self {
        match pool {
            ReviewPool::Transparent => Self::Transparent,
            ReviewPool::Sapling => Self::Sapling,
            ReviewPool::Orchard => Self::Orchard,
            ReviewPool::Ironwood => Self::Ironwood,
            ReviewPool::QuantumSafe => Self::QuantumSafe,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputAuthorization {
    Required,
    PreauthorizedDummy,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OutputRole {
    ExternalPayment,
    OwnedExternalPayment,
    OwnedInternal,
    /// A Quantum-Safe output that names this account's receiving key. Review cannot
    /// prove the key, so the value counts as leaving; signing refuses a false claim.
    ClaimedOwnPayment,
}

impl OutputRole {
    /// Whether the value counts toward the debit that leaves the account.
    pub const fn leaves_account(self) -> bool {
        matches!(self, Self::ExternalPayment | Self::ClaimedOwnPayment)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AddressKind {
    Unified,
    Sapling,
    Transparent,
    Tex,
    /// The single-receiver address of a Quantum-Safe (post-quantum transparent) key.
    QuantumSafe,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiverKind {
    Transparent,
    Sapling,
    Orchard,
    /// The 32-byte key commitment of a Quantum-Safe output.
    QuantumSafe,
}

/// Verified address derivation domain; refund does not assert economic provenance.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AddressSource {
    Standard,
    OneTime,
    Refund,
}

impl AddressSource {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Standard => "standard",
            Self::OneTime => "one_time",
            Self::Refund => "refund",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpendInput {
    pub pool: ReviewPool,
    pub action_index: u32,
    pub value_zat: u64,
    pub nullifier: [u8; 32],
    pub randomized_key: [u8; 32],
    pub authorization: InputAuthorization,
    pub address_source: AddressSource,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpendOutput {
    pub pool: ReviewPool,
    pub action_index: u32,
    pub role: OutputRole,
    pub address_kind: AddressKind,
    pub receiver_kind: ReceiverKind,
    pub address: String,
    pub receiver: Vec<u8>,
    pub amount_zat: u64,
    pub memo: Option<Vec<u8>>,
    pub memo_kind: SpendMemoKind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SpendMemoKind {
    None,
    Empty,
    Text,
    Arbitrary,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PoolBalance {
    pub pool: ReviewPool,
    pub input_zat: u64,
    pub output_zat: u64,
    pub net_zat: i128,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ActionCount {
    pub pool: ReviewPool,
    pub actions: u32,
}

/// Count of admitted zero-value shielded outputs whose optional address and
/// memo facts were not both available for a truthful typed review row.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OpaqueZeroOutputCount {
    pub pool: ReviewPool,
    pub count: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ResourceUsage {
    pub signer_pczt_bytes: u32,
    pub total_actions: u32,
    pub required_signatures: u32,
    pub review_protobuf_bytes: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QuantumSafeInput {
    pub receiver_kind: ReceiverKind,
    pub action_index: u32,
    pub prevout_txid: [u8; 32],
    pub prevout_index: u32,
    pub value_zat: u64,
    pub commitment: [u8; 32],
    pub key_index: u32,
    pub digest: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SpendReview {
    pub schema_version: u8,
    pub request_id: [u8; 32],
    pub request_digest: [u8; 32],
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub transaction_version: u32,
    pub consensus_branch_id: u32,
    pub expiry_height: u32,
    pub scope: SpendScope,
    pub effect_hash: [u8; 32],
    pub shielded_sighash: [u8; 32],
    pub inputs: Vec<SpendInput>,
    /// Outpoints and per-input sighashes are distinct from shielded nullifiers.
    /// Present only in the separately authorized schema-1 operation profile.
    pub transparent_inputs: Vec<ReviewedTransparentInput>,
    pub quantum_safe_inputs: Vec<QuantumSafeInput>,
    pub outputs: Vec<SpendOutput>,
    pub opaque_zero_outputs: Vec<OpaqueZeroOutputCount>,
    pub pool_balances: Vec<PoolBalance>,
    pub fee_zat: u64,
    pub conventional_fee_zat: u64,
    pub fee_overpay_zat: u64,
    /// Local warning for a distant address in any transparent key scope.
    /// Round review excludes a verified hop spent solely on external payments.
    pub change_index_unusual: bool,
    pub external_payment_zat: u64,
    pub external_debit_zat: u64,
    pub required_signatures: Vec<SignatureLocation>,
    pub action_counts: Vec<ActionCount>,
    pub resource_usage: ResourceUsage,
}

impl SpendReview {
    pub fn fee_above_standard(&self) -> bool {
        self.fee_zat > self.conventional_fee_zat
    }
}

pub(crate) fn distant_transparent_address(
    classification: &TransparentOutputClassification,
) -> bool {
    matches!(classification,
        TransparentOutputClassification::OwnedExternal { child_index, .. }
        | TransparentOutputClassification::VerifiedChange { child_index, .. }
            if *child_index > TRANSPARENT_CHANGE_INDEX_WARNING_THRESHOLD)
}

fn transparent_change_index_unusual(output: &ReviewedTransparentOutput) -> bool {
    distant_transparent_address(&output.classification)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SignatureLocation {
    pub pool: ReviewPool,
    pub action_index: u32,
}

/// Resolved transaction produced during exact revalidation only.
pub enum RevalidatedTransaction {
    Legacy(Box<Pczt>),
    V7(Box<pczt::v3::Pczt>),
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum ValidationTarget {
    Review,
    Response,
    Revalidation,
}

pub struct ValidatedSpend {
    // Only for a custody-free single-member round. Never handed to signing.
    response_pczt: Option<Box<Pczt>>,
    resolved: Option<RevalidatedTransaction>,
    exact_pczt: Zeroizing<Vec<u8>>,
    policy: SpendPolicy,
    request_id: RequestId,
    account_commitment: vizor_vault_protocol::AccountCommitment,
    request_digest: RequestDigest,
    review_hash: ReviewHash,
    account: AccountContext,
    transparent_context: Option<TransparentAccountContext>,
    review: SpendReview,
    verified_facts: VerifiedSpendFacts,
    /// Own Quantum-Safe keys that a version 7 member claims; signing proves them.
    pq_claims: Vec<crate::bonsai::PqOwnKeyClaim>,
}

#[cfg(test)]
fn preflight_spend_bytes(policy: SpendPolicy, bytes: &[u8]) -> Result<(), SpendError> {
    preflight_spend_bytes_with_transparent(policy, bytes, false)
}

#[cfg(test)]
fn preflight_spend_bytes_with_transparent(
    policy: SpendPolicy,
    bytes: &[u8],
    allow_transparent: bool,
) -> Result<(), SpendError> {
    let pczt = bounded::preflight_spend(bytes, policy.max_signer_pczt_bytes)
        .map_err(spend_preflight_error)?;
    validate_global(policy, &pczt)?;
    validate_shape_limits(policy, &pczt, &SpendScope::Single)?;
    if !allow_transparent && !pczt.transparent().inputs().is_empty() {
        return Err(SpendError::UnsupportedInputPool);
    }
    Ok(())
}

pub(crate) fn spend_preflight_error(error: crate::Error) -> SpendError {
    match error {
        crate::Error::UnsupportedConsensusBranch => SpendError::UnsupportedConsensusBranch,
        crate::Error::ConsensusBranchExpiry => SpendError::ConsensusBranchExpiry,
        crate::Error::ExpiryOutOfRange => SpendError::ExpiryOutOfRange,
        crate::Error::PcztTooLarge => SpendError::ResourceBytes(error.to_string()),
        crate::Error::CollectionTooLarge => SpendError::ResourceCollections,
        crate::Error::Parse(message) => SpendError::Parse(message),
        _ => SpendError::Parse(error.to_string()),
    }
}

impl ValidatedSpend {
    /// Transfers the revalidated transaction once, without retaining it during review.
    pub fn take_revalidated_transaction(&mut self) -> Result<RevalidatedTransaction, SpendError> {
        self.resolved.take().ok_or(SpendError::ReviewBinding)
    }

    pub fn pczt(&self) -> &[u8] {
        &self.exact_pczt
    }

    pub fn account_context(&self) -> &AccountContext {
        &self.account
    }

    pub fn transparent_context(&self) -> Option<&TransparentAccountContext> {
        self.transparent_context.as_ref()
    }

    /// Revalidates the exact retained request and review without native authority.
    pub fn revalidate_exact(self) -> Result<Self, SpendError> {
        revalidate_validated_spend(self)
    }

    pub fn request_id(&self) -> &RequestId {
        &self.request_id
    }
    pub fn request_digest(&self) -> &RequestDigest {
        &self.request_digest
    }
    pub fn review_hash(&self) -> &ReviewHash {
        &self.review_hash
    }
    pub fn effect_hash(&self) -> &[u8; 32] {
        &self.review.effect_hash
    }
    pub fn shielded_sighash(&self) -> &[u8; 32] {
        &self.review.shielded_sighash
    }
    pub fn review(&self) -> &SpendReview {
        &self.review
    }
    pub fn required_signatures(&self) -> &[SignatureLocation] {
        &self.review.required_signatures
    }
    pub fn verified_facts(&self) -> &VerifiedSpendFacts {
        &self.verified_facts
    }
    /// Whether the exact request is a version 7 transaction (ZIP 374 PCZT version 3).
    pub fn is_v7(&self) -> bool {
        v7::is_v3(&self.exact_pczt)
    }
    /// Own Quantum-Safe keys the inputs and outputs claim. Signing must prove every one from the
    /// seed before it signs.
    pub fn pq_own_key_claims(&self) -> &[crate::bonsai::PqOwnKeyClaim] {
        v7::claims(self)
    }
    pub(crate) fn canonical_review_bytes(&self) -> Result<Vec<u8>, SpendError> {
        let mut bytes = encode_review_protobuf(&self.review)?;
        Ok(std::mem::take(&mut *bytes))
    }
    #[cfg(test)]
    pub(crate) fn invalidate_review_hash_for_test(&mut self) {
        let mut bytes = *self.review_hash.as_bytes();
        bytes[0] ^= 1;
        self.review_hash = ReviewHash::new(bytes);
    }
    pub(crate) fn account_commitment(&self) -> vizor_vault_protocol::AccountCommitment {
        self.account_commitment
    }
}

/// Verifies an exact child response against the validator-owned Compact PCZT
/// and retained facts. This grants no signing or original-PCZT application
/// authority and returns no partially verified signature set.
#[cfg(test)]
pub(crate) fn verify_spend_response(
    validated: &ValidatedSpend,
    response: &SigningResponse,
) -> Result<(), SpendError> {
    verify_response_inner(validated, response, None)
}

impl ValidatedSpend {
    pub(crate) fn verify_response(&mut self, response: &SigningResponse) -> Result<(), SpendError> {
        let resolved = self.response_pczt.take();
        verify_response_inner(self, response, resolved.map(|pczt| *pczt))
    }
}

fn verify_response_inner(
    validated: &ValidatedSpend,
    response: &SigningResponse,
    resolved: Option<Pczt>,
) -> Result<(), SpendError> {
    if response.request_id != validated.request_id
        || response.account_commitment != validated.account_commitment
        || response.request_digest != validated.request_digest
        || response.review_hash != validated.review_hash
        || response.signatures.len() != validated.review.required_signatures.len()
    {
        return Err(SpendError::ReviewBinding);
    }
    for (signature, required) in response
        .signatures
        .iter()
        .zip(&validated.review.required_signatures)
    {
        if signature.pool != PoolId::from(required.pool)
            || signature.action_index != required.action_index
        {
            return Err(SpendError::ReviewBinding);
        }
    }

    if validated.is_v7() {
        return v7::verify_response(validated, response);
    }
    let pczt = match resolved {
        Some(pczt) => pczt,
        None => Pczt::parse(&validated.exact_pczt)
            .map_err(|error| SpendError::Parse(format!("{error:?}")))?,
    };
    let pczt = if response
        .signatures
        .iter()
        .any(|signature| signature.pool == PoolId::Sapling)
    {
        Verifier::new(pczt)
            .with_sapling::<(), _>(|bundle| {
                for signature in response
                    .signatures
                    .iter()
                    .filter(|signature| signature.pool == PoolId::Sapling)
                {
                    let spend = bundle
                        .spends()
                        .get(signature.action_index as usize)
                        .ok_or(pczt::roles::verifier::SaplingError::Custom(()))?;
                    spend
                        .rk()
                        .verify(
                            &validated.review.shielded_sighash,
                            &signature
                                .compact()
                                .map_err(|_| pczt::roles::verifier::SaplingError::Custom(()))?
                                .into(),
                        )
                        .map_err(|_| pczt::roles::verifier::SaplingError::Custom(()))?;
                }
                Ok(())
            })
            .map_err(|_| SpendError::Signing("Sapling signature verification failed".to_owned()))?
            .finish()
    } else {
        pczt
    };
    let signer = Signer::new(pczt).map_err(|error| SpendError::Signing(format!("{error:?}")))?;
    if signer.shielded_sighash() != *validated.shielded_sighash() {
        return Err(SpendError::ReviewBinding);
    }
    let pczt = signer.finish();
    for (signature, required) in response
        .signatures
        .iter()
        .zip(&validated.review.required_signatures)
    {
        match required.pool {
            ReviewPool::Transparent => {
                let reviewed = validated
                    .review
                    .transparent_inputs
                    .iter()
                    .find(|input| input.action_index == required.action_index)
                    .ok_or(SpendError::MissingSignature {
                        pool: required.pool,
                        action_index: required.action_index,
                    })?;
                verify_transparent_input_signature(
                    reviewed,
                    &signature.compact().map_err(|_| SpendError::ReviewBinding)?,
                )
                .map_err(|error| SpendError::TransparentInput(error.to_string()))?;
            }
            ReviewPool::Orchard | ReviewPool::Ironwood => {
                verify_shielded_signature(
                    &pczt,
                    required,
                    validated.shielded_sighash(),
                    signature.compact().map_err(|_| SpendError::ReviewBinding)?,
                )?;
            }
            ReviewPool::QuantumSafe => return Err(SpendError::ReviewBinding),
            ReviewPool::Sapling => {} // Non-mutating original-PCZT check above.
        }
    }
    Ok(())
}

// Admission verified the randomized key against the selected account. Check
// the response on that exact action without requiring the prover's FVK.
pub(crate) fn verify_shielded_signature(
    pczt: &Pczt,
    location: &SignatureLocation,
    sighash: &[u8; 32],
    signature: [u8; 64],
) -> Result<(), SpendError> {
    use orchard::primitives::redpallas::{SpendAuth, VerificationKey};
    let bundle = match location.pool {
        ReviewPool::Orchard => pczt.orchard(),
        ReviewPool::Ironwood => pczt.ironwood(),
        _ => return Err(SpendError::ReviewBinding),
    };
    let spend = bundle
        .actions()
        .get(location.action_index as usize)
        .ok_or(SpendError::ReviewBinding)?
        .spend();
    if spend.spend_auth_sig().is_some() {
        return Err(SpendError::ReviewBinding);
    }
    VerificationKey::<SpendAuth>::try_from(*spend.rk())
        .and_then(|rk| rk.verify(sighash, &signature.into()))
        .map_err(|_| SpendError::Signing("invalid shielded signature".to_owned()))
}

impl From<pczt::roles::low_level_signer::OrchardParseError> for SpendError {
    fn from(_: pczt::roles::low_level_signer::OrchardParseError) -> Self {
        Self::Parse("invalid shielded signing bundle".to_owned())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct RevalidationBinding<'a> {
    request_digest: RequestDigest,
    effect_hash: [u8; 32],
    sighash: [u8; 32],
    review_hash: ReviewHash,
    required: &'a [SignatureLocation],
    scope: SpendScope,
}

impl<'a> From<&'a ValidatedSpend> for RevalidationBinding<'a> {
    fn from(value: &'a ValidatedSpend) -> Self {
        Self {
            request_digest: value.request_digest,
            effect_hash: value.review.effect_hash,
            sighash: value.review.shielded_sighash,
            review_hash: value.review_hash,
            required: &value.review.required_signatures,
            scope: value.review.scope.clone(),
        }
    }
}

struct PoolAnalysis {
    pczt: Pczt,
    inputs: Vec<SpendInput>,
    outputs: Vec<SpendOutput>,
    required: Vec<SignatureLocation>,
    input_zat: u64,
    output_zat: u64,
    action_count: usize,
    required_input_dependencies: Vec<VerifiedShieldedInputFact>,
    verified_output_dependencies: Vec<VerifiedShieldedOutputFact>,
}

struct PoolSummary {
    pczt: Pczt,
    input_zat: u64,
    output_zat: u64,
    opaque_zero_output_count: u32,
    unqualified_sapling_padding: bool,
    action_count: usize,
}

// Both pools append in wire order. Reserve once instead of growing five
// independent arrays again when the second bundle is joined to the first.
struct PoolRows {
    inputs: Vec<SpendInput>,
    outputs: Vec<SpendOutput>,
    required: Vec<SignatureLocation>,
    required_input_dependencies: Vec<VerifiedShieldedInputFact>,
    verified_output_dependencies: Vec<VerifiedShieldedOutputFact>,
}

struct PoolReviewContext<'a> {
    rows: PoolRows,
    digests: &'a mut effects::SpendDigests,
    has_sapling_input: bool,
}

struct TransparentOutputAnalysis {
    review: Vec<SpendOutput>,
    facts: Vec<ReviewedTransparentOutput>,
}

trait SpendRequestView {
    fn request_id(&self) -> RequestId;
    fn network(&self) -> NetworkId;
    fn account_commitment(&self) -> vizor_vault_protocol::AccountCommitment;
    fn request_digest(&self) -> RequestDigest;
    fn pczt(&self) -> &[u8];
    fn validate_digest(&self) -> Result<(), SpendError>;
}

impl SpendRequestView for SigningRequest {
    fn request_id(&self) -> RequestId {
        self.request_id
    }
    fn network(&self) -> NetworkId {
        self.network
    }
    fn account_commitment(&self) -> vizor_vault_protocol::AccountCommitment {
        self.account_commitment
    }
    fn request_digest(&self) -> RequestDigest {
        self.request_digest
    }
    fn pczt(&self) -> &[u8] {
        self.pczt()
    }
    fn validate_digest(&self) -> Result<(), SpendError> {
        let expected = vizor_vault_protocol::compute_request_digest(
            self.request_id,
            self.network,
            self.account_commitment,
            self.pczt(),
        )
        .map_err(|e| SpendError::Protocol(e.to_string()))?;
        if self.request_digest != expected {
            return Err(SpendError::RequestDigestMismatch);
        }
        Ok(())
    }
}

/// The operation owner supplies the paired transparent context explicitly.
/// Ordinary callers cannot activate this authority. A unified native owner
/// must source both contexts from its selected process viewing identity and
/// apply its generation fence separately.
pub(crate) fn validate_spend_with_transparent_context(
    policy: SpendPolicy,
    request: &SigningRequest,
    account: &AccountContext,
    transparent: &TransparentAccountContext,
    scope: SpendScope,
    target: ValidationTarget,
    inspected: Option<bounded::Inspected<'_>>,
) -> Result<ValidatedSpend, SpendError> {
    validate_spend_request_with_transparent(
        policy,
        Cow::Borrowed(request),
        account,
        scope,
        Some(transparent),
        target,
        inspected,
    )
    .map_err(|error| match error {
        // Checks stop at the first problem, and to this account the owner's change
        // looks like an external payment without its address.
        SpendError::MissingData(_)
        | SpendError::InvalidCommitment(_)
        | SpendError::TransparentInput(_)
            if spends_foreign_note(request.pczt(), account) =>
        {
            SpendError::AccountMismatch
        }
        error => error,
    })
}

/// Whether a version 5 or 6 transaction spends an Orchard or Ironwood note of another
/// account. This only explains a refusal: the pool analysis verifies every spend.
fn spends_foreign_note(bytes: &[u8], account: &AccountContext) -> bool {
    let Ok(mut pczt) = Pczt::parse(bytes) else {
        return false;
    };
    let mut hints = [None; PROVISIONAL_MAX_ACTIONS_PER_POOL];
    let one_time_inputs = crate::one_time_spend::input_hints(&pczt, &mut hints).unwrap_or_default();
    if pczt.resolve_fields().is_err() {
        return false;
    }
    let fvk = &account.orchard_fvk;
    let foreign = |spend: &orchard::pczt::Spend, hint: Option<crate::one_time_spend::InputHint>| {
        let (Some(value), Some(recipient)) = (spend.value(), spend.recipient()) else {
            return false;
        };
        value.inner() != 0
            && match hint.map(|hint| hint.derive(fvk)) {
                None => account.orchard_scope(recipient).is_none(),
                Some(Ok(derived)) => *recipient != derived.address_at(0u64, Scope::External),
                Some(Err(_)) => false,
            }
    };
    let mut found = false;
    Verifier::new(pczt)
        .with_orchard::<String, _>(|bundle| {
            found = bundle
                .actions()
                .iter()
                .any(|action| foreign(action.spend(), None));
            Ok(())
        })
        .and_then(|verifier| {
            verifier.with_ironwood::<String, _>(|bundle| {
                found |= bundle.actions().iter().enumerate().any(|(index, action)| {
                    foreign(
                        action.spend(),
                        one_time_inputs.get(index).copied().flatten(),
                    )
                });
                Ok(())
            })
        })
        .is_ok()
        && found
}

fn validate_spend_request_with_transparent(
    policy: SpendPolicy,
    request: Cow<'_, SigningRequest>,
    account: &AccountContext,
    scope: SpendScope,
    transparent_context: Option<&TransparentAccountContext>,
    target: ValidationTarget,
    inspected: Option<bounded::Inspected<'_>>,
) -> Result<ValidatedSpend, SpendError> {
    policy.validate()?;
    if request.network() != policy.network || account.network != policy.network {
        return Err(SpendError::NetworkMismatch);
    }
    if request.account_commitment() != account.account_commitment {
        return Err(SpendError::AccountMismatch);
    }
    request.validate_digest()?;
    if v7::is_v3(request.pczt()) {
        let transparent = transparent_context.ok_or(SpendError::WrongRequestProfile)?;
        if transparent.account_commitment() != account.account_commitment {
            return Err(SpendError::AccountMismatch);
        }
        let v7::V7Analysis {
            pczt,
            mut review,
            facts,
            pq_claims,
        } = v7::analyze(policy, request.as_ref(), account, transparent, scope)?;
        stabilize_review_size(&mut review, policy.max_review_protobuf_bytes)?;
        let review_hash = ReviewHash::new(hash_review(&review)?);
        return Ok(ValidatedSpend {
            response_pczt: None,
            resolved: (target == ValidationTarget::Revalidation)
                .then(|| RevalidatedTransaction::V7(Box::new(pczt))),
            policy,
            request_id: request.request_id(),
            account_commitment: request.account_commitment(),
            request_digest: request.request_digest(),
            exact_pczt: retain_pczt(request),
            review_hash,
            account: account.clone(),
            transparent_context: Some(transparent.clone()),
            review,
            verified_facts: facts,
            pq_claims,
        });
    }
    let inspected = match inspected {
        Some(checked) => checked,
        None => bounded::inspect(request.pczt(), policy.max_signer_pczt_bytes)
            .map_err(spend_preflight_error)?,
    };
    let mut pczt = inspected
        .payment(request.pczt(), policy.max_signer_pczt_bytes)
        .map_err(spend_preflight_error)?;
    validate_global(policy, &pczt)?;
    crate::validate_review_addresses(&pczt).map_err(|error| match error {
        crate::ReviewAddressInputError::ResourceLimit => SpendError::ResourceAddress,
        crate::ReviewAddressInputError::InvalidInput => {
            SpendError::InvalidAddress("invalid user address".to_owned())
        }
    })?;
    validate_shape_limits(policy, &pczt, &scope)?;
    if transparent_context.is_none() && !pczt.transparent().inputs().is_empty() {
        return Err(SpendError::UnsupportedInputPool);
    }
    let transparent_inputs = match transparent_context {
        Some(context) => {
            if context.account_commitment() != account.account_commitment {
                return Err(SpendError::AccountMismatch);
            }
            validate_transparent_inputs(
                policy.network,
                &pczt,
                context,
                policy.max_required_signatures,
            )?
        }
        None => Vec::new(),
    };

    let mut hints = [None; PROVISIONAL_MAX_ACTIONS_PER_POOL];
    let one_time_inputs = crate::one_time_spend::input_hints(&pczt, &mut hints)?;
    let orchard_memos = capture_memos(pczt.orchard());
    let ironwood_memos = capture_memos(pczt.ironwood());
    pczt.resolve_fields()
        .map_err(|e| SpendError::InvalidCommitment(format!("field resolution: {e}")))?;
    let (pczt, mut digests) = effects::SpendDigests::start(pczt)?;
    let sapling = sapling_spend::analyze(policy, pczt, account, digests.sighash())?;
    if sapling.input_zat != 0 {
        sapling_spend::require_payment_destinations(&sapling.pczt, account)?;
    }
    let capacity = sapling.pczt.orchard().actions().len() + sapling.pczt.ironwood().actions().len();
    let mut pool_context = PoolReviewContext {
        rows: PoolRows {
            inputs: Vec::with_capacity(capacity),
            outputs: Vec::with_capacity(
                capacity + sapling.outputs.len() + sapling.pczt.transparent().outputs().len(),
            ),
            required: Vec::with_capacity(
                capacity + sapling.required.len() + transparent_inputs.len(),
            ),
            required_input_dependencies: Vec::with_capacity(capacity),
            verified_output_dependencies: Vec::with_capacity(capacity),
        },
        digests: &mut digests,
        has_sapling_input: sapling.input_zat != 0,
    };

    let orchard = analyze_pool(
        policy,
        sapling.pczt,
        ReviewPool::Orchard,
        account,
        &orchard_memos,
        &[],
        &mut pool_context,
    )?;
    let ironwood = analyze_pool(
        policy,
        orchard.pczt,
        ReviewPool::Ironwood,
        account,
        &ironwood_memos,
        one_time_inputs,
        &mut pool_context,
    )?;
    let PoolRows {
        mut inputs,
        mut outputs,
        mut required,
        required_input_dependencies: mut dependency_inputs,
        verified_output_dependencies: mut dependency_outputs,
    } = pool_context.rows;
    let (effect_hash, sighash) = digests.finish()?;
    // Each Orchard Action records qualification independently. Finish both
    // pool analyses first so existing commitment/inflow refusals keep priority.
    if sapling.input_zat != 0
        && (orchard.unqualified_sapling_padding || ironwood.opaque_zero_output_count != 0)
    {
        return Err(SpendError::InvalidCommitment(
            "incomplete Sapling padding review".to_owned(),
        ));
    }
    let pczt = ironwood.pczt;

    let (pczt, transparent_output_analysis) =
        analyze_transparent_outputs(policy.network, pczt, transparent_context)?;
    let change_index_unusual = transparent_output_analysis
        .facts
        .iter()
        .any(transparent_change_index_unusual);
    if (orchard.input_zat != 0 || ironwood.input_zat != 0 || sapling.input_zat != 0)
        && transparent_output_analysis
            .review
            .iter()
            .any(|output| output.address_kind == AddressKind::Tex)
    {
        return Err(SpendError::UnsupportedShape("TEX transparent-only source"));
    }
    let transparent_actions = transparent_logical_actions(&pczt)?;

    let opaque_zero_outputs = [
        (ReviewPool::Orchard, orchard.opaque_zero_output_count),
        (ReviewPool::Ironwood, ironwood.opaque_zero_output_count),
    ]
    .into_iter()
    .filter_map(|(pool, count)| (count != 0).then_some(OpaqueZeroOutputCount { pool, count }))
    .collect();

    dependency_inputs.extend(sapling.required_input_dependencies);
    dependency_outputs.extend(sapling.verified_output_dependencies);

    inputs.extend(sapling.inputs);
    // Each pool has a small, hard-capped action count. Compare exact pairs
    // in place instead of allocating a tree for every transaction.
    if inputs.iter().enumerate().any(|(i, input)| {
        inputs[..i]
            .iter()
            .any(|prev| prev.pool == input.pool && prev.nullifier == input.nullifier)
    }) {
        return Err(SpendError::DuplicateInput);
    }
    outputs.extend(sapling.outputs);
    outputs.extend(transparent_output_analysis.review);
    required.extend(sapling.required);
    required.extend(transparent_inputs.iter().map(|input| SignatureLocation {
        pool: ReviewPool::Transparent,
        action_index: input.action_index,
    }));
    required.sort_by_key(|location| (location.pool as u8, location.action_index));
    if required.windows(2).any(|pair| pair[0] == pair[1]) {
        return Err(SpendError::DuplicateInput);
    }
    // The same counts as the structural check, now with every required
    // signature.
    let shape = raw_spend_shape(&pczt, required.len())?;
    policy.check_shape(&shape)?;
    let total_actions = shape.total_actions().ok_or(SpendError::ResourceActions)?;

    validate_sapling_sources(
        policy.consensus_branch,
        !pczt.sapling().outputs().is_empty(),
        &required,
        &inputs,
    )?;

    let transparent_output_zat = sum_outputs(&outputs, ReviewPool::Transparent)?;
    let transparent_input_zat = transparent_inputs
        .iter()
        .try_fold(0u64, |sum, input| sum.checked_add(input.value_zat))
        .ok_or(SpendError::Overflow)?;
    let total_input = orchard
        .input_zat
        .checked_add(ironwood.input_zat)
        .and_then(|value| value.checked_add(sapling.input_zat))
        .and_then(|value| value.checked_add(transparent_input_zat))
        .ok_or(SpendError::Overflow)?;
    let total_output = orchard
        .output_zat
        .checked_add(ironwood.output_zat)
        .and_then(|value| value.checked_add(sapling.output_zat))
        .and_then(|v| v.checked_add(transparent_output_zat))
        .ok_or(SpendError::Overflow)?;
    ensure_money(total_input)?;
    ensure_money(total_output)?;
    let fee_zat = total_input
        .checked_sub(total_output)
        .ok_or(SpendError::InvalidBalance)?;
    let conventional_fee_zat = conventional_fee(policy.consensus_branch, total_actions)?;
    let fee_overpay_zat = fee_zat.saturating_sub(conventional_fee_zat);

    let external_payment_zat = outputs
        .iter()
        .filter(|output| {
            matches!(
                output.role,
                OutputRole::ExternalPayment | OutputRole::OwnedExternalPayment
            )
        })
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;
    let nonowned_payment_zat = outputs
        .iter()
        .filter(|output| output.role == OutputRole::ExternalPayment)
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;
    let external_debit_zat = nonowned_payment_zat
        .checked_add(fee_zat)
        .ok_or(SpendError::Overflow)?;

    let required_signature_count = required.len() as u32;

    let global = pczt.global();
    let mut review = SpendReview {
        schema_version: SPEND_REVIEW_SCHEMA_VERSION,
        request_id: *request.request_id().as_bytes(),
        request_digest: *request.request_digest().as_bytes(),
        network: policy.network.into(),
        account_commitment: *request.account_commitment().as_bytes(),
        transaction_version: *global.tx_version(),
        consensus_branch_id: *global.consensus_branch_id(),
        expiry_height: *global.expiry_height(),
        scope,
        effect_hash,
        shielded_sighash: sighash,
        inputs,
        transparent_inputs,
        quantum_safe_inputs: Vec::new(),
        outputs,
        opaque_zero_outputs,
        pool_balances: vec![
            pool_balance(ReviewPool::Orchard, orchard.input_zat, orchard.output_zat),
            pool_balance(
                ReviewPool::Ironwood,
                ironwood.input_zat,
                ironwood.output_zat,
            ),
            pool_balance(
                ReviewPool::Transparent,
                transparent_input_zat,
                transparent_output_zat,
            ),
        ],
        fee_zat,
        conventional_fee_zat,
        fee_overpay_zat,
        change_index_unusual,
        external_payment_zat,
        external_debit_zat,
        required_signatures: required,
        action_counts: vec![
            ActionCount {
                pool: ReviewPool::Transparent,
                actions: transparent_actions as u32,
            },
            ActionCount {
                pool: ReviewPool::Orchard,
                actions: orchard.action_count as u32,
            },
            ActionCount {
                pool: ReviewPool::Ironwood,
                actions: ironwood.action_count as u32,
            },
        ],
        resource_usage: ResourceUsage {
            signer_pczt_bytes: request
                .pczt()
                .len()
                .try_into()
                .map_err(|_| SpendError::ResourceBytes("length does not fit u32".to_owned()))?,
            total_actions: total_actions as u32,
            required_signatures: required_signature_count,
            review_protobuf_bytes: 0,
        },
    };
    // Preserve every ordinary review byte when no Sapling bundle is present.
    if sapling.action_count != 0 {
        review.pool_balances.push(pool_balance(
            ReviewPool::Sapling,
            sapling.input_zat,
            sapling.output_zat,
        ));
        review.action_counts.push(ActionCount {
            pool: ReviewPool::Sapling,
            actions: sapling.action_count as u32,
        });
    }
    stabilize_review_size(&mut review, policy.max_review_protobuf_bytes)?;
    let review_hash = ReviewHash::new(hash_review(&review)?);

    let verified_facts = VerifiedSpendFacts {
        effect_hash,
        shielded_sighash: sighash,
        shielded_inputs: dependency_inputs,
        shielded_outputs: dependency_outputs,
        transparent_inputs: review.transparent_inputs.clone(),
        transparent_outputs: transparent_output_analysis.facts,
    };

    let (resolved, response_pczt) = match target {
        ValidationTarget::Review => (None, None),
        ValidationTarget::Response => (None, Some(Box::new(pczt))),
        ValidationTarget::Revalidation => {
            (Some(RevalidatedTransaction::Legacy(Box::new(pczt))), None)
        }
    };
    Ok(ValidatedSpend {
        resolved,
        response_pczt,
        policy,
        request_id: request.request_id(),
        account_commitment: request.account_commitment(),
        request_digest: request.request_digest(),
        exact_pczt: retain_pczt(request),
        review_hash,
        account: account.clone(),
        transparent_context: transparent_context.cloned(),
        review,
        verified_facts,
        pq_claims: Vec::new(),
    })
}

fn retain_pczt(request: Cow<'_, SigningRequest>) -> Zeroizing<Vec<u8>> {
    Zeroizing::new(match request {
        Cow::Borrowed(request) => request.pczt().to_vec(),
        Cow::Owned(request) => request.into_pczt(),
    })
}

fn revalidate_validated_spend(mut validated: ValidatedSpend) -> Result<ValidatedSpend, SpendError> {
    if ReviewHash::new(hash_review(&validated.review)?) != validated.review_hash {
        return Err(SpendError::ReviewBinding);
    }
    let request = SigningRequest::new(
        validated.request_id,
        validated.policy.network,
        validated.account_commitment,
        std::mem::take(&mut *validated.exact_pczt),
    )
    .map_err(|e| SpendError::Protocol(e.to_string()))?;
    let expected = RevalidationBinding::from(&validated);
    let fresh = validate_spend_request_with_transparent(
        validated.policy,
        Cow::Owned(request),
        &validated.account,
        validated.review.scope.clone(),
        validated.transparent_context.as_ref(),
        ValidationTarget::Revalidation,
        None,
    )?;
    if RevalidationBinding::from(&fresh) != expected {
        return Err(SpendError::ReviewBinding);
    }

    Ok(fresh)
}

// Mirror ZIP 219's wallet creation rule per transaction, including padded
// Sapling outputs. Every transparent input and real shielded spend requires
// authorization here. Check the analyzed inputs too: absence from the signature
// list alone is not evidence of a ZIP 318 receiving dummy.
fn validate_sapling_sources(
    branch: crate::SupportedConsensusBranch,
    has_sapling_outputs: bool,
    required: &[SignatureLocation],
    shielded_inputs: &[SpendInput],
) -> Result<(), SpendError> {
    if branch != crate::SupportedConsensusBranch::Nu8 || !has_sapling_outputs {
        return Ok(());
    }
    if required
        .iter()
        .any(|location| location.pool != ReviewPool::Sapling)
        || shielded_inputs.iter().any(|input| {
            input.pool != ReviewPool::Sapling
                && !(input.pool == ReviewPool::Ironwood
                    && input.authorization == InputAuthorization::PreauthorizedDummy
                    && input.value_zat == 0)
        })
    {
        return Err(SpendError::UnsupportedSapling);
    }
    Ok(())
}

fn validate_global(policy: SpendPolicy, pczt: &Pczt) -> Result<(), SpendError> {
    validate_global_fields(policy, pczt.global())
}

fn validate_global_fields(
    policy: SpendPolicy,
    global: &pczt::common::Global,
) -> Result<(), SpendError> {
    let version_ok = match *global.tx_version() {
        V5_TX_VERSION => *global.version_group_id() == V5_VERSION_GROUP_ID,
        V6_TX_VERSION => *global.version_group_id() == V6_VERSION_GROUP_ID,
        _ => false,
    };
    if !version_ok {
        return Err(SpendError::UnsupportedTransactionVersion);
    }
    if *global.consensus_branch_id() != u32::from(policy.consensus_branch) {
        return Err(SpendError::UnsupportedConsensusBranch);
    }
    let wire = decode_global(global).map_err(|e| SpendError::Parse(e.to_string()))?;
    if wire.coin_type != coin_type(policy.network) {
        return Err(SpendError::NetworkMismatch);
    }
    policy
        .consensus_branch
        .validate_expiry(policy.network, *global.expiry_height())
        .map_err(|error| match error {
            crate::Error::ExpiryOutOfRange => SpendError::ExpiryOutOfRange,
            _ => SpendError::ConsensusBranchExpiry,
        })?;
    if wire.fallback_lock_time != Some(0) {
        return Err(SpendError::UnsupportedShape("fallback lock time"));
    }
    if wire.tx_modifiable != 0
        || global.inputs_modifiable()
        || global.outputs_modifiable()
        || global.shielded_modifiable()
        || global.has_sighash_single()
    {
        return Err(SpendError::Modifiable);
    }
    Ok(())
}

fn validate_shape_limits(
    policy: SpendPolicy,
    pczt: &Pczt,
    _scope: &SpendScope,
) -> Result<(), SpendError> {
    // Before analysis only transparent inputs are known to need signatures;
    // the member check after analysis counts every required signature.
    let transparent_inputs = pczt.transparent().inputs().len();
    policy.check_shape(&raw_spend_shape(pczt, transparent_inputs)?)
}

/// The counts of `pczt` with `required_signatures` from the caller.
fn raw_spend_shape(pczt: &Pczt, required_signatures: usize) -> Result<SpendShape, SpendError> {
    Ok(SpendShape {
        orchard_actions: pczt.orchard().actions().len(),
        ironwood_actions: pczt.ironwood().actions().len(),
        sapling_spends: pczt.sapling().spends().len(),
        sapling_outputs: pczt.sapling().outputs().len(),
        transparent_inputs: pczt.transparent().inputs().len(),
        transparent_outputs: pczt.transparent().outputs().len(),
        transparent_actions: transparent_logical_actions(pczt)?,
        required_signatures,
        ..SpendShape::default()
    })
}

fn compact_size_len(value: usize) -> usize {
    match value {
        0..=252 => 1,
        253..=0xffff => 3,
        0x1_0000..=0xffff_ffff => 5,
        _ => 9,
    }
}

fn transparent_logical_actions(pczt: &Pczt) -> Result<usize, SpendError> {
    let serialized_output_bytes =
        pczt.transparent()
            .outputs()
            .iter()
            .try_fold(0usize, |total, output| {
                let script_len = output.script_pubkey().len();
                total
                    .checked_add(8)
                    .and_then(|value| value.checked_add(compact_size_len(script_len)))
                    .and_then(|value| value.checked_add(script_len))
                    .ok_or(SpendError::Overflow)
            })?;
    // The operation profile admits only standard P2PKH inputs. ZIP-317 takes
    // the larger transparent input/output action count, including shielding
    // transactions with no transparent outputs.
    Ok(pczt
        .transparent()
        .inputs()
        .len()
        .max(serialized_output_bytes.div_ceil(P2PKH_STANDARD_OUTPUT_SIZE)))
}

/// Derived comparison only; the caller supplies verified transaction facts.
/// A u32 action count times the fixed marginal fee always fits u64.
pub fn zip317_rev0_fee(logical_actions: u32) -> u64 {
    u64::from(logical_actions.max(ZIP317_REV0_GRACE_ACTIONS)) * ZIP317_REV0_MARGINAL_FEE_ZAT
}

/// Presentation warning only; this predicate never refuses a balanced spend.
pub fn fee_above_zip317_rev0(fee_zat: u64, logical_actions: u32) -> bool {
    fee_zat > zip317_rev0_fee(logical_actions)
}

fn conventional_fee(
    branch: crate::SupportedConsensusBranch,
    logical_actions: usize,
) -> Result<u64, SpendError> {
    marginal_fee(branch)
        .checked_mul(logical_actions.max(ZIP317_REV0_GRACE_ACTIONS as usize) as u64)
        .ok_or(SpendError::Overflow)
}

fn stabilize_review_size(
    review: &mut SpendReview,
    max_review_protobuf_bytes: usize,
) -> Result<(), SpendError> {
    for _ in 0..4 {
        // This message includes its own encoded length. Count without
        // allocating or retaining the preimage until that field stabilizes.
        let bytes = protobuf::encoded_len(|w| write_review(w, review))
            .map_err(|_| SpendError::ResourceReviewBytes)?;
        if bytes > max_review_protobuf_bytes {
            return Err(SpendError::ResourceReviewBytes);
        }
        let length = u32::try_from(bytes).map_err(|_| SpendError::ResourceReviewBytes)?;
        if review.resource_usage.review_protobuf_bytes == length {
            return Ok(());
        }
        review.resource_usage.review_protobuf_bytes = length;
    }
    Err(SpendError::ReviewEncoding(
        "review length did not stabilize".to_owned(),
    ))
}

fn capture_memos(bundle: &pczt::orchard::Bundle) -> Vec<Option<Zeroizing<[u8; 512]>>> {
    bundle
        .actions()
        .iter()
        .map(|action| match action.output().enc_ciphertext() {
            EncCiphertext::MemoPlaintext(memo) => Some(Zeroizing::new(memo.to_memo())),
            EncCiphertext::Encrypted(_) => None,
        })
        .collect()
}

/// Reads the already commitment-checked note without changing the PCZT. Mirrors
/// the pinned PCZT memo-recovery construction, using its public read-only API.
/// Structural failures are errors, never evidence of unrecoverable ciphertext.
pub(crate) fn recover_output_memo(
    action: &orchard::pczt::Action,
) -> Result<Option<Zeroizing<[u8; 512]>>, &'static str> {
    use orchard::{
        NoteVersion,
        note::Rho,
        note_encryption::{IronwoodDomain, OrchardDomain},
    };
    use zcash_note_encryption::{Domain, try_output_recovery_with_pkd_esk};

    let output = action.output();
    let rho = Rho::from_bytes(&action.spend().nullifier().to_bytes())
        .into_option()
        .ok_or("invalid counterpart nullifier")?;
    let note = Note::from_parts(
        output.recipient().ok_or("missing counterpart recipient")?,
        output.value().ok_or("missing counterpart value")?,
        rho,
        output.rseed().ok_or("missing counterpart randomness")?,
        *output.note_version(),
    )
    .into_option()
    .ok_or("invalid counterpart note")?;
    // Both pinned domains derive these from the same explicit note. The
    // version-specific domain below still checks the recovered note plaintext.
    let pk_d = OrchardDomain::get_pk_d(&note);
    let esk = OrchardDomain::derive_esk(&note).ok_or("missing counterpart ephemeral secret")?;
    let recovered = match output.note_version() {
        NoteVersion::V2 => try_output_recovery_with_pkd_esk(
            &OrchardDomain::for_pczt_action(action),
            pk_d,
            esk,
            action,
        ),
        NoteVersion::V3 => try_output_recovery_with_pkd_esk(
            &IronwoodDomain::for_pczt_action(action),
            pk_d,
            esk,
            action,
        ),
    };
    Ok(recovered.map(|(_, _, memo)| Zeroizing::new(memo)))
}

/// ZIP 2006 applies to Orchard independently of the transaction's funding pool.
/// Call only with complete commitment-checked pool totals, before approval.
fn require_no_orchard_inflow(input_zat: u64, output_zat: u64) -> Result<(), SpendError> {
    if output_zat > input_zat {
        Err(SpendError::OrchardInflow)
    } else {
        Ok(())
    }
}

fn analyze_pool(
    policy: SpendPolicy,
    pczt: Pczt,
    pool: ReviewPool,
    account: &AccountContext,
    memos: &[Option<Zeroizing<[u8; 512]>>],
    one_time_inputs: &[Option<crate::one_time_spend::InputHint>],
    context: &mut PoolReviewContext<'_>,
) -> Result<PoolSummary, SpendError> {
    let has_sapling_input = context.has_sapling_input;
    let raw_bundle = match pool {
        ReviewPool::Orchard => pczt.orchard(),
        ReviewPool::Ironwood => pczt.ironwood(),
        _ => return Err(SpendError::UnsupportedInputPool),
    };
    if pool == ReviewPool::Ironwood && one_time_inputs.len() != raw_bundle.actions().len() {
        return Err(SpendError::UnsupportedShape("one-time input count"));
    }
    let has_one_time = one_time_inputs.iter().any(Option::is_some);
    let mut has_base_internal_marker = false;
    let mut has_delegation_action = false;
    let PoolRows {
        inputs,
        outputs,
        required,
        required_input_dependencies,
        verified_output_dependencies,
    } = &mut context.rows;
    let mut input_zat = 0u64;
    let mut output_zat = 0u64;
    let mut opaque_zero_output_count = 0u32;
    let mut unqualified_sapling_padding = false;
    let mut action_count = 0usize;
    let mut declared = None;

    // The verifier's own error carries only text, so a typed refusal is kept here.
    let mut refusal = None;
    let mut refuse = |error: SpendError| {
        let text = custom(error.to_string());
        refusal = Some(error);
        text
    };
    let verify =
        |bundle: &orchard::pczt::Bundle| -> Result<_, pczt::roles::verifier::OrchardError<String>> {
            action_count = bundle.actions().len();
            if action_count > policy.max_actions_per_pool {
                return Err(custom("per-pool action limit exceeded"));
            }
            context.digests.collect(pool, bundle).map_err(&mut refuse)?;
            let expected_flags = match pool {
                ReviewPool::Orchard => 0b0000_0011,
                ReviewPool::Ironwood => 0b0000_0111,
                _ => unreachable!(),
            };
            if bundle.flag_byte() != expected_flags {
                return Err(custom("non-canonical pool flags"));
            }
            bundle.verify_cross_address_restriction()?;
            let mut checked =
                [const { Err(SpendError::ReviewBinding) }; PROVISIONAL_MAX_ACTIONS_PER_POOL];
            let slots = checked
                .get_mut(..action_count)
                .ok_or_else(|| custom("per-pool action limit exceeded"))?;
            action_checks::check(bundle.actions(), pool, account, one_time_inputs, slots);
            for (index, (action, result)) in bundle.actions().iter().zip(checked).enumerate() {
                let action_checks::CheckedAction {
                    spend_value,
                    output_value,
                    dependency,
                    input_scope,
                    output_scope: owned_scope,
                } = result.map_err(&mut refuse)?;
                let output_commitment = action.output().cmx().to_bytes();
                let hint = one_time_inputs.get(index).copied().flatten();
                input_zat = input_zat
                    .checked_add(spend_value)
                    .ok_or_else(|| custom("input overflow"))?;
                output_zat = output_zat
                    .checked_add(output_value)
                    .ok_or_else(|| custom("output overflow"))?;

                let is_preauthorized_dummy = dependency.is_none();
                let authorization = if let Some(fact) = dependency {
                    required_input_dependencies.push(fact);
                    required.push(SignatureLocation {
                        pool,
                        action_index: index as u32,
                    });
                    InputAuthorization::Required
                } else {
                    context
                        .digests
                        .verify_dummy(index, action.spend())
                        .map_err(&mut refuse)?;
                    InputAuthorization::PreauthorizedDummy
                };
                inputs.push(SpendInput {
                    pool,
                    action_index: index as u32,
                    value_zat: spend_value,
                    nullifier: action.spend().nullifier().to_bytes(),
                    randomized_key: action.spend().rk().into(),
                    authorization,
                    address_source: hint.map_or(AddressSource::Standard, |hint| hint.source()),
                });

                // Governance metadata is outside the sighash. Reserve the
                // delegation shape regardless of who controls the hotkey.
                if pool == ReviewPool::Ironwood
                    && crate::governance::tx1_balance(spend_value, output_value).is_some()
                {
                    has_delegation_action = true;
                }

                if pool == ReviewPool::Ironwood && owned_scope == Some(Scope::Internal) {
                    has_base_internal_marker = true;
                }
                if output_value == 0 {
                    let supplied_memo = memos.get(index).and_then(|memo| memo.as_deref().copied());
                    let mut recovered_memo = None;
                    let mut verified_opaque_counterpart = false;
                    if supplied_memo.is_none() {
                        // All note, input, cv_net, cmx and same-expanded-receiver
                        // checks above precede this bounded read-only attempt.
                        recovered_memo = recover_output_memo(action).map_err(custom)?;
                    }
                    if has_sapling_input && pool == ReviewPool::Orchard && supplied_memo.is_none() {
                        if let Some(memo) = recovered_memo.as_ref() {
                            if !matches!(classify_memo(**memo), Ok(MemoKind::Empty)) {
                                return Err(custom(format!(
                                    "action {index}: nonempty recovered Sapling counterpart memo"
                                )));
                            }
                        } else {
                            // Classify this Action, never a different input or
                            // an aggregate count. Ciphertext remains opaque.
                            verified_opaque_counterpart = spend_value > 0
                                && !is_preauthorized_dummy
                                && hint.is_none()
                                && action.spend().spend_auth_sig().is_none()
                                && input_scope == Some(Scope::External)
                                && owned_scope.is_some()
                                && action.output().user_address().is_none();
                        }
                    }
                    let memo = supplied_memo.or_else(|| recovered_memo.as_ref().map(|memo| **memo));
                    let nonempty = memo.is_some_and(|memo| {
                        memo.iter().any(|byte| *byte != 0)
                            && !matches!(classify_memo(memo), Ok(MemoKind::Empty))
                    });
                    if let Some(address) = action.output().user_address() {
                        let matches = action.output().recipient().is_some_and(|recipient| {
                            crate::verify_user_address(policy.network, address, &recipient).is_ok()
                        });
                        if !matches {
                            return Err(refuse(if nonempty {
                                SpendError::UnreviewableMemo
                            } else {
                                SpendError::InvalidAddress(format!(
                                    "action {index}: zero-output receiver mismatch"
                                ))
                            }));
                        }
                    }
                    let complete_review = (|| {
                        let memo = memo?;
                        let recipient = action.output().recipient().as_ref()?;
                        let (role, address) = match owned_scope {
                            Some(Scope::External) => (
                                OutputRole::OwnedExternalPayment,
                                account.owned_address(recipient),
                            ),
                            Some(Scope::Internal) => {
                                (OutputRole::OwnedInternal, account.owned_address(recipient))
                            }
                            None => {
                                let address = action.output().user_address().as_ref()?;
                                (OutputRole::ExternalPayment, address.clone())
                            }
                        };
                        let memo_kind = match classify_memo(memo).ok()? {
                            MemoKind::Empty => SpendMemoKind::Empty,
                            MemoKind::Text => SpendMemoKind::Text,
                            MemoKind::Arbitrary => SpendMemoKind::Arbitrary,
                        };
                        // Both the local encoder and verify_user_address require a UA.
                        let address_kind = AddressKind::Unified;
                        Some((role, address, memo, memo_kind, address_kind))
                    })();
                    let Some((role, address, memo, memo_kind, address_kind)) = complete_review
                    else {
                        // Known non-empty plaintext must never disappear into
                        // the padding count when display metadata is missing.
                        if nonempty {
                            return Err(refuse(SpendError::UnreviewableMemo));
                        }
                        if has_sapling_input
                            && pool == ReviewPool::Orchard
                            && !verified_opaque_counterpart
                        {
                            unqualified_sapling_padding = true;
                        }
                        opaque_zero_output_count = opaque_zero_output_count
                            .checked_add(1)
                            .ok_or_else(|| custom("opaque zero-output count overflow"))?;
                        verified_output_dependencies.push(VerifiedShieldedOutputFact {
                            pool,
                            action_index: index as u32,
                            value_zat: 0,
                            receiver: None,
                            role: None,
                            note_commitment: output_commitment,
                        });
                        continue;
                    };
                    let recipient = action
                        .output()
                        .recipient()
                        .as_ref()
                        .expect("complete zero-output review checked the recipient");
                    let receiver = recipient.to_raw_address_bytes();
                    verified_output_dependencies.push(VerifiedShieldedOutputFact {
                        pool,
                        action_index: index as u32,
                        value_zat: 0,
                        // Preserve the graph fact: zero-value outputs are not
                        // promoted into dependency edges by display metadata.
                        receiver: None,
                        role: None,
                        note_commitment: output_commitment,
                    });
                    outputs.push(SpendOutput {
                        pool,
                        action_index: index as u32,
                        role,
                        address_kind,
                        receiver_kind: ReceiverKind::Orchard,
                        address,
                        receiver: receiver.to_vec(),
                        amount_zat: 0,
                        memo: Some(memo.to_vec()),
                        memo_kind,
                    });
                    continue;
                }
                let recipient = action
                    .output()
                    .recipient()
                    .as_ref()
                    .ok_or_else(|| custom(format!("action {index}: missing recipient")))?;
                if let Some(address) = action.output().user_address() {
                    crate::verify_user_address(policy.network, address, recipient)
                        .map_err(|e| custom(format!("action {index}: {e}")))?;
                }
                let (role, address) = match owned_scope {
                    Some(Scope::External) => (
                        OutputRole::OwnedExternalPayment,
                        account.owned_address(recipient),
                    ),
                    Some(Scope::Internal) => {
                        (OutputRole::OwnedInternal, account.owned_address(recipient))
                    }
                    None => {
                        let address = action.output().user_address().as_ref().ok_or_else(|| {
                            refuse(SpendError::MissingData(MissingData::RecipientAddress))
                        })?;
                        (OutputRole::ExternalPayment, address.clone())
                    }
                };
                let memo = memos
                    .get(index)
                    .and_then(|memo| memo.as_deref().copied())
                    .ok_or_else(|| refuse(SpendError::MissingData(MissingData::Memo)))?;
                let memo_kind = match classify_memo(memo)
                    .map_err(|e| custom(format!("action {index}: {e}")))?
                {
                    MemoKind::Empty => SpendMemoKind::Empty,
                    MemoKind::Text => SpendMemoKind::Text,
                    MemoKind::Arbitrary => SpendMemoKind::Arbitrary,
                };
                let receiver = recipient.to_raw_address_bytes();
                verified_output_dependencies.push(VerifiedShieldedOutputFact {
                    pool,
                    action_index: index as u32,
                    value_zat: output_value,
                    receiver: Some(receiver),
                    role: Some(role),
                    note_commitment: output_commitment,
                });
                outputs.push(SpendOutput {
                    pool,
                    action_index: index as u32,
                    role,
                    // Local Orchard-only UA or a verified canonical UA.
                    address_kind: AddressKind::Unified,
                    // Ironwood currently uses the Orchard receiver encoding; the selected
                    // action pool remains independently visible in `pool`.
                    receiver_kind: ReceiverKind::Orchard,
                    address,
                    receiver: receiver.to_vec(),
                    amount_zat: output_value,
                    memo: Some(memo.to_vec()),
                    memo_kind,
                });
            }
            if has_one_time && !has_base_internal_marker {
                return Err(custom("one-time spend lacks base internal Ironwood marker"));
            }
            let (magnitude, sign) = bundle.value_sum().magnitude_sign();
            declared = Some((magnitude, matches!(sign, Sign::Negative)));
            Ok(())
        };

    let verifier = Verifier::new(pczt);
    let pczt = match pool {
        ReviewPool::Orchard => verifier.with_orchard::<String, _>(verify),
        ReviewPool::Ironwood => verifier.with_ironwood::<String, _>(verify),
        _ => unreachable!(),
    }
    .map_err(|e| refusal.unwrap_or_else(|| SpendError::InvalidCommitment(format!("{e:?}"))))?
    .finish();

    if has_delegation_action {
        return Err(SpendError::UnsupportedShape("delegation-shaped payment"));
    }

    let expected_net = i128::from(input_zat) - i128::from(output_zat);
    let (magnitude, negative) = declared.ok_or(SpendError::InvalidBalance)?;
    let declared_net = if negative {
        -i128::from(magnitude)
    } else {
        i128::from(magnitude)
    };
    if declared_net != expected_net {
        return Err(SpendError::InvalidBalance);
    }
    if pool == ReviewPool::Orchard {
        require_no_orchard_inflow(input_zat, output_zat)?;
    }
    Ok(PoolSummary {
        pczt,
        input_zat,
        output_zat,
        opaque_zero_output_count,
        unqualified_sapling_padding,
        action_count,
    })
}

fn analyze_transparent_outputs(
    network: NetworkId,
    pczt: Pczt,
    context: Option<&TransparentAccountContext>,
) -> Result<(Pczt, TransparentOutputAnalysis), SpendError> {
    if pczt.transparent().outputs().is_empty() {
        // into_effects already parsed and checked the entire bundle.
        return Ok((
            pczt,
            TransparentOutputAnalysis {
                review: Vec::new(),
                facts: Vec::new(),
            },
        ));
    }
    let mut result = Vec::with_capacity(pczt.transparent().outputs().len());
    let classifications = context
        .map(|context| {
            classify_transparent_outputs(network, &pczt, context, PROVISIONAL_MAX_REVIEW_ITEMS)
        })
        .transpose()?;
    let mut missing_address = false;
    let mut external = Vec::new();
    let pczt = Verifier::new(pczt)
        .with_transparent::<String, _>(|bundle| {
            if context.is_none() && !bundle.inputs().is_empty() {
                return Err(pczt::roles::verifier::TransparentError::Custom(
                    "transparent inputs are unsupported".to_owned(),
                ));
            }
            for (index, output) in bundle.outputs().iter().enumerate() {
                let classification = classifications
                    .as_ref()
                    .map(|items| &items[index].classification);
                let role = match classification {
                    Some(TransparentOutputClassification::VerifiedChange { .. }) => {
                        OutputRole::OwnedInternal
                    }
                    Some(TransparentOutputClassification::OwnedExternal { .. }) => {
                        OutputRole::OwnedExternalPayment
                    }
                    _ => OutputRole::ExternalPayment,
                };
                let derived_address = match classification {
                    Some(TransparentOutputClassification::VerifiedChange { pubkey, .. })
                    | Some(TransparentOutputClassification::OwnedExternal { pubkey, .. }) => {
                        let pubkey = secp256k1::PublicKey::from_slice(pubkey)
                            .expect("ownership validator checked compressed public key");
                        Some(
                            ZcashAddress::Transparent(
                                transparent::address::TransparentAddress::from_pubkey(&pubkey),
                            )
                            .encode(&network_params(network)),
                        )
                    }
                    // P2PKH scripts alone cannot distinguish a TEX declaration.
                    _ => None,
                };
                let address = output
                    .user_address()
                    .as_ref()
                    .or(derived_address.as_ref())
                    .ok_or_else(|| {
                        missing_address = true;
                        pczt::roles::verifier::TransparentError::Custom(format!(
                            "output {index}: missing user address"
                        ))
                    })?;
                let decoded =
                    ZcashAddress::decode(&network_params(network), address).ok_or_else(|| {
                        pczt::roles::verifier::TransparentError::Custom(format!(
                            "output {index}: invalid address"
                        ))
                    })?;
                if decoded.encode(&network_params(network)) != *address {
                    return Err(pczt::roles::verifier::TransparentError::Custom(format!(
                        "output {index}: non-canonical address"
                    )));
                }
                let (taddr, address_kind) = match decoded {
                    ZcashAddress::Transparent(address) => (address, AddressKind::Transparent),
                    ZcashAddress::Tex(hash) if context.is_some() => (
                        transparent::address::TransparentAddress::PublicKeyHash(hash),
                        AddressKind::Tex,
                    ),
                    _ => {
                        return Err(pczt::roles::verifier::TransparentError::Custom(format!(
                            "output {index}: address is not transparent"
                        )));
                    }
                };
                if taddr.script() != *output.script_pubkey() {
                    return Err(pczt::roles::verifier::TransparentError::Custom(format!(
                        "output {index}: address/script mismatch"
                    )));
                }
                let value_zat = u64::from(*output.value());
                ensure_money(value_zat).map_err(|_| {
                    pczt::roles::verifier::TransparentError::Custom(format!(
                        "output {index}: value exceeds MAX_MONEY"
                    ))
                })?;
                if classifications.is_none() {
                    external.push(ReviewedTransparentOutput {
                        action_index: index as u32,
                        value_zat,
                        script_pubkey: output.script_pubkey().to_bytes(),
                        classification: TransparentOutputClassification::External,
                    });
                }
                result.push(SpendOutput {
                    pool: ReviewPool::Transparent,
                    action_index: index as u32,
                    role,
                    address_kind,
                    receiver_kind: ReceiverKind::Transparent,
                    address: address.clone(),
                    receiver: output.script_pubkey().to_bytes(),
                    amount_zat: value_zat,
                    memo: None,
                    memo_kind: SpendMemoKind::None,
                });
            }
            Ok(())
        })
        .map_err(|e| {
            if missing_address {
                SpendError::MissingData(MissingData::RecipientAddress)
            } else {
                SpendError::InvalidAddress(format!("{e:?}"))
            }
        })?
        .finish();
    Ok((
        pczt,
        TransparentOutputAnalysis {
            review: result,
            facts: classifications.unwrap_or(external),
        },
    ))
}

fn classify_address_kind(network: NetworkId, address: &str) -> Result<AddressKind, &'static str> {
    match ZcashAddress::decode(&network_params(network), address).ok_or("invalid address")? {
        ZcashAddress::Unified(_) => Ok(AddressKind::Unified),
        ZcashAddress::Sapling(_) => Ok(AddressKind::Sapling),
        ZcashAddress::Transparent(_) => Ok(AddressKind::Transparent),
        ZcashAddress::Tex(_) => Ok(AddressKind::Tex),
    }
}

fn pool_balance(pool: ReviewPool, input_zat: u64, output_zat: u64) -> PoolBalance {
    PoolBalance {
        pool,
        input_zat,
        output_zat,
        net_zat: i128::from(input_zat) - i128::from(output_zat),
    }
}

fn ensure_money(value: u64) -> Result<(), SpendError> {
    if value <= MAX_MONEY {
        Ok(())
    } else {
        Err(SpendError::InvalidBalance)
    }
}

fn sum_outputs(outputs: &[SpendOutput], pool: ReviewPool) -> Result<u64, SpendError> {
    outputs
        .iter()
        .filter(|output| output.pool == pool)
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)
}

fn hash_review(review: &SpendReview) -> Result<[u8; 32], SpendError> {
    if review.schema_version != SPEND_REVIEW_SCHEMA_VERSION {
        return Err(SpendError::ReviewBinding);
    }
    protobuf::sha256(
        vizor_vault_protocol::hash_domains::SPEND_REVIEW,
        PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES,
        |w| write_review(w, review),
    )
    .map_err(|_| SpendError::ResourceReviewBytes)
}

/// Canonical schema-1 review encoding. The scope is explicit, including zero.
/// Display-only flags and zero-valued shielded padding are outside this hash.
fn encode_review_protobuf(review: &SpendReview) -> Result<Zeroizing<Vec<u8>>, SpendError> {
    if review.schema_version != SPEND_REVIEW_SCHEMA_VERSION {
        return Err(SpendError::ReviewBinding);
    }
    protobuf::encode(PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES, |w| {
        write_review(w, review)
    })
    .map_err(|_| SpendError::ResourceReviewBytes)
}

fn write_review(
    w: &mut protobuf::Writer<'_>,
    review: &SpendReview,
) -> Result<(), vizor_vault_protocol::Error> {
    fn pool(value: ReviewPool) -> u8 {
        match value {
            ReviewPool::Transparent => 0,
            ReviewPool::Sapling => 1,
            ReviewPool::Orchard => 2,
            ReviewPool::Ironwood => 3,
            ReviewPool::QuantumSafe => 4,
        }
    }
    fn network(value: ReviewNetwork) -> u8 {
        match value {
            ReviewNetwork::Testnet => 0,
            ReviewNetwork::Mainnet => 1,
        }
    }
    fn input_auth(value: InputAuthorization) -> u8 {
        match value {
            InputAuthorization::Required => 0,
            InputAuthorization::PreauthorizedDummy => 1,
        }
    }
    fn output_role(value: OutputRole) -> u8 {
        match value {
            OutputRole::ExternalPayment => 0,
            OutputRole::OwnedExternalPayment => 1,
            OutputRole::OwnedInternal => 2,
            OutputRole::ClaimedOwnPayment => 3,
        }
    }
    fn address_kind(value: AddressKind) -> u8 {
        match value {
            AddressKind::Unified => 0,
            AddressKind::Sapling => 1,
            AddressKind::Transparent => 2,
            AddressKind::Tex => 3,
            AddressKind::QuantumSafe => 4,
        }
    }
    fn receiver_kind(value: ReceiverKind) -> u8 {
        match value {
            ReceiverKind::Transparent => 0,
            ReceiverKind::Sapling => 1,
            ReceiverKind::Orchard => 2,
            ReceiverKind::QuantumSafe => 3,
        }
    }
    fn memo_kind(value: SpendMemoKind) -> u8 {
        match value {
            SpendMemoKind::None => 0,
            SpendMemoKind::Empty => 1,
            SpendMemoKind::Text => 2,
            SpendMemoKind::Arbitrary => 3,
        }
    }
    w.bytes(1, &review.request_id)?;
    w.bytes(2, &review.request_digest)?;
    w.uint(3, network(review.network).into())?;
    w.bytes(4, &review.account_commitment)?;
    w.uint(5, review.transaction_version.into())?;
    w.uint(6, review.consensus_branch_id.into())?;
    w.uint(7, review.expiry_height.into())?;
    w.uint(
        8,
        match review.scope {
            SpendScope::Single => 0,
        },
    )?;
    w.bytes(9, &review.effect_hash)?;
    w.bytes(10, &review.shielded_sighash)?;
    for input in &review.inputs {
        w.nested(11, |w| {
            w.uint(1, pool(input.pool).into())?;
            w.uint(2, input.action_index.into())?;
            w.uint(3, input.value_zat)?;
            w.bytes(4, &input.nullifier)?;
            w.bytes(5, &input.randomized_key)?;
            w.uint(6, input_auth(input.authorization).into())?;
            if input.address_source != AddressSource::Standard {
                w.bytes(7, input.address_source.as_str().as_bytes())?;
            }
            Ok(())
        })?;
    }
    for output in review
        .outputs
        .iter()
        .filter(|output| output.pool == ReviewPool::Transparent || output.amount_zat != 0)
    {
        w.nested(12, |w| {
            w.uint(1, pool(output.pool).into())?;
            w.uint(2, output.action_index.into())?;
            w.uint(3, output_role(output.role).into())?;
            w.uint(4, address_kind(output.address_kind).into())?;
            w.uint(5, receiver_kind(output.receiver_kind).into())?;
            w.bytes(6, output.address.as_bytes())?;
            w.bytes(7, &output.receiver)?;
            w.uint(8, output.amount_zat)?;
            if let Some(memo) = &output.memo {
                w.bytes(9, memo)?;
            }
            w.uint(10, memo_kind(output.memo_kind).into())
        })?;
    }
    for balance in &review.pool_balances {
        w.nested(13, |w| {
            w.uint(1, pool(balance.pool).into())?;
            w.uint(2, balance.input_zat)?;
            w.uint(3, balance.output_zat)?;
            let net = i64::try_from(balance.net_zat)
                .map_err(|_| vizor_vault_protocol::Error::InvalidProtobuf)?;
            // ZigZag for the sint64 wire type.
            w.uint(4, ((net << 1) ^ (net >> 63)) as u64)
        })?;
    }
    w.uint(14, review.fee_zat)?;
    w.uint(15, review.conventional_fee_zat)?;
    w.uint(16, review.fee_overpay_zat)?;
    w.uint(17, review.external_payment_zat)?;
    w.uint(18, review.external_debit_zat)?;
    for signature in &review.required_signatures {
        w.nested(19, |w| {
            w.uint(1, pool(signature.pool).into())?;
            w.uint(2, signature.action_index.into())
        })?;
    }
    for count in &review.action_counts {
        w.nested(20, |w| {
            w.uint(1, pool(count.pool).into())?;
            w.uint(2, count.actions.into())
        })?;
    }
    w.nested(21, |w| {
        w.uint(1, review.resource_usage.signer_pczt_bytes.into())?;
        w.uint(2, review.resource_usage.total_actions.into())?;
        w.uint(3, review.resource_usage.required_signatures.into())?;
        w.uint(4, review.resource_usage.review_protobuf_bytes.into())
    })?;
    for input in &review.transparent_inputs {
        use crate::transparent_inputs::TransparentInputScope;
        w.nested(22, |w| {
            w.uint(1, input.action_index.into())?;
            w.bytes(2, &input.prevout_txid)?;
            w.uint(3, input.prevout_index.into())?;
            w.uint(4, input.value_zat)?;
            w.bytes(5, &input.pubkey)?;
            w.uint(
                6,
                match input.scope {
                    TransparentInputScope::External => 0,
                    TransparentInputScope::Internal => 1,
                    TransparentInputScope::Ephemeral => 2,
                },
            )?;
            w.uint(7, input.child_index.into())?;
            w.uint(8, input.sighash_type.into())?;
            w.bytes(9, &input.sighash)
        })?;
    }
    for input in &review.quantum_safe_inputs {
        w.nested(23, |w| {
            w.uint(1, receiver_kind(input.receiver_kind).into())?;
            w.uint(2, input.action_index.into())?;
            w.bytes(3, &input.prevout_txid)?;
            w.uint(4, input.prevout_index.into())?;
            w.uint(5, input.value_zat)?;
            w.bytes(6, &input.commitment)?;
            w.uint(7, input.key_index.into())?;
            w.bytes(8, &input.digest)
        })?;
    }
    Ok(())
}

/// What a request leaves out that Vault needs to review and sign it.
#[derive(Clone, Copy, Debug, Error, PartialEq, Eq)]
pub enum MissingData {
    /// The address the user entered for a payment to someone else.
    #[error("a recipient address")]
    RecipientAddress,
    /// The readable memo of a shielded output. A PCZT that was not reduced to its
    /// signer view carries only the encrypted memo.
    #[error("a readable memo")]
    Memo,
    /// The key path of a transparent input. Exactly one is required.
    #[error("the key path of a transparent input")]
    KeyPath,
    /// A field that describes a spent note.
    #[error("spent note data")]
    NoteData,
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum SpendError {
    #[error("the request contains a memo that cannot be reviewed")]
    UnreviewableMemo,
    #[error("transparent input or ownership validation failed: {0}")]
    TransparentInput(String),
    #[error("invalid policy field: {0}")]
    InvalidPolicy(&'static str),
    #[error("signer PCZT exceeds the byte budget: {0}")]
    ResourceBytes(String),
    #[error("signer PCZT exceeds the collection allocation budget")]
    ResourceCollections,
    #[error("transaction exceeds the action budget")]
    ResourceActions,
    #[error("transaction exceeds the signature budget")]
    ResourceSignatures,
    #[error("transaction exceeds the bounded review-item budget")]
    ResourceReviewItems,
    #[error("canonical review exceeds the byte budget")]
    ResourceReviewBytes,
    #[error("review address exceeds the byte limit")]
    ResourceAddress,
    #[error("unsupported input pool")]
    UnsupportedInputPool,
    #[error("Sapling spends and outputs are not supported")]
    UnsupportedSapling,
    #[error("Sapling outputs must stay in this wallet")]
    SaplingExternalRecipient,
    #[error("Sapling transactions do not support zero transparent outputs")]
    SaplingTransparentOutput,
    #[error("new Sapling funds are not allowed")]
    SaplingNewFunds,
    #[error("Transactions cannot increase the Orchard pool")]
    OrchardInflow,
    #[error("duplicate shielded input")]
    DuplicateInput,
    #[error("unsupported transaction version")]
    UnsupportedTransactionVersion,
    #[error("unsupported consensus branch")]
    UnsupportedConsensusBranch,
    #[error("transaction expires before its network upgrade can activate")]
    ConsensusBranchExpiry,
    #[error("NU8 transaction expiry height is zero or above the node maximum")]
    ExpiryOutOfRange,
    #[error("network mismatch")]
    NetworkMismatch,
    /// The request is for another account, or uses its funds or keys.
    #[error("account mismatch")]
    AccountMismatch,
    #[error("the request leaves out {0}")]
    MissingData(MissingData),
    #[error("request digest mismatch")]
    RequestDigestMismatch,
    #[error("transaction remains modifiable")]
    Modifiable,
    #[error("unsupported transaction shape: {0}")]
    UnsupportedShape(&'static str),
    #[error("PCZT parse failed: {0}")]
    Parse(String),
    #[error("commitment verification failed: {0}")]
    InvalidCommitment(String),
    #[error("address verification failed: {0}")]
    InvalidAddress(String),
    #[error("invalid transaction balance")]
    InvalidBalance,
    #[error("integer overflow")]
    Overflow,
    #[error("review binding changed")]
    ReviewBinding,
    #[error("signing function does not match the request profile")]
    WrongRequestProfile,
    #[error("seed does not match the paired account")]
    SeedMismatch,
    #[error("signature generation failed: {0}")]
    Signing(String),
    #[error("signature missing at {pool:?} action {action_index}")]
    MissingSignature { pool: ReviewPool, action_index: u32 },
    #[error("review encoding failed: {0}")]
    ReviewEncoding(String),
    #[error("protocol error: {0}")]
    Protocol(String),
}

impl SpendError {
    pub fn is_resource(&self) -> bool {
        matches!(
            self,
            SpendError::ResourceBytes(_)
                | SpendError::ResourceCollections
                | SpendError::ResourceActions
                | SpendError::ResourceSignatures
                | SpendError::ResourceReviewItems
                | SpendError::ResourceReviewBytes
                | SpendError::ResourceAddress
        )
    }
}

impl From<TransparentInputError> for SpendError {
    fn from(error: TransparentInputError) -> Self {
        match error {
            TransparentInputError::DerivationCount(_) => Self::MissingData(MissingData::KeyPath),
            TransparentInputError::AccountMismatch
            | TransparentInputError::InvalidDerivation(_)
            | TransparentInputError::PubkeyMismatch(_)
            | TransparentInputError::ScriptMismatch(_)
            | TransparentInputError::InvalidOutputDerivation(_)
            | TransparentInputError::OutputPubkeyMismatch(_)
            | TransparentInputError::OutputScriptMismatch(_) => Self::AccountMismatch,
            TransparentInputError::SeedMismatch => Self::SeedMismatch,
            TransparentInputError::ReviewBinding => Self::ReviewBinding,
            error => Self::TransparentInput(error.to_string()),
        }
    }
}

/// Why a spend is not one this account can sign: the request leaves out part of the
/// note, or the note is not this account's.
fn unowned_spend(error: &VerifyError) -> SpendError {
    match error {
        VerifyError::MissingFullViewingKey
        | VerifyError::MissingRandomSeed
        | VerifyError::MissingRecipient
        | VerifyError::MissingRho
        | VerifyError::MissingSpendAuthRandomizer
        | VerifyError::MissingValue => SpendError::MissingData(MissingData::NoteData),
        _ => SpendError::AccountMismatch,
    }
}

#[cfg(test)]
pub(crate) fn validate_fixture_member(
    policy: SpendPolicy,
    request: &SigningRequest,
    account: &AccountContext,
    scope: SpendScope,
) -> Result<ValidatedSpend, SpendError> {
    let transparent = TransparentAccountContext::new(
        account,
        account.account_index().value(),
        account.fixture_seed_fingerprint.ok_or_else(|| {
            SpendError::TransparentInput("fixture requires a complete account export".to_owned())
        })?,
        account.transparent_account_pubkey(),
    )
    .map_err(|e| SpendError::TransparentInput(e.to_string()))?;
    validate_spend_with_transparent_context(
        policy,
        request,
        account,
        &transparent,
        scope,
        ValidationTarget::Review,
        None,
    )
}

#[cfg(test)]
mod tests {
    fn transparent_output_with_classification(
        classification: TransparentOutputClassification,
    ) -> ReviewedTransparentOutput {
        ReviewedTransparentOutput {
            action_index: 0,
            value_zat: 1,
            script_pubkey: vec![0x51],
            classification,
        }
    }

    #[test]
    fn transparent_change_warning_covers_all_own_scopes_strictly_above_threshold() {
        use crate::transparent_inputs::TransparentInputScope;

        for (child_index, expected) in [(999, false), (1_000, false), (1_001, true)] {
            let output = transparent_output_with_classification(
                TransparentOutputClassification::VerifiedChange {
                    pubkey: [0x02; 33],
                    scope: TransparentInputScope::Internal,
                    child_index,
                },
            );
            assert_eq!(transparent_change_index_unusual(&output), expected);
        }

        let maximum = transparent_output_with_classification(
            TransparentOutputClassification::VerifiedChange {
                pubkey: [0x02; 33],
                scope: TransparentInputScope::Internal,
                child_index: 0x7fff_ffff,
            },
        );
        assert!(transparent_change_index_unusual(&maximum));

        for classification in [
            TransparentOutputClassification::OwnedExternal {
                pubkey: [0x02; 33],
                child_index: 1_001,
            },
            TransparentOutputClassification::VerifiedChange {
                pubkey: [0x02; 33],
                scope: TransparentInputScope::Ephemeral,
                child_index: 1_001,
            },
        ] {
            let output = transparent_output_with_classification(classification);
            assert!(transparent_change_index_unusual(&output));
        }
        let external =
            transparent_output_with_classification(TransparentOutputClassification::External);
        assert!(!transparent_change_index_unusual(&external));
    }

    #[test]
    fn validated_spend_pczt_uses_movable_zeroizing_ownership() {
        let validated = fixture("ordinary-zero-change");
        let cloned: Zeroizing<Vec<u8>> = validated.exact_pczt.clone();
        assert_eq!(&cloned[..], &validated.exact_pczt[..]);
        let moved: Zeroizing<Vec<u8>> = validated.exact_pczt;
        assert!(!moved.is_empty());
    }

    use super::*;
    use crate::MAX_REVIEW_ADDRESS_BYTES;
    use zcash_protocol::consensus::Parameters as _;

    #[test]
    fn nu8_checks_each_real_source_only_when_sapling_outputs_exist() {
        use crate::SupportedConsensusBranch::{Nu6_3, Nu7, Nu8};
        let sapling = SignatureLocation {
            pool: ReviewPool::Sapling,
            action_index: 0,
        };
        assert!(validate_sapling_sources(Nu8, true, std::slice::from_ref(&sapling), &[]).is_ok());
        for pool in [
            ReviewPool::Transparent,
            ReviewPool::Orchard,
            ReviewPool::Ironwood,
        ] {
            let required = [
                sapling.clone(),
                SignatureLocation {
                    pool,
                    action_index: 0,
                },
            ];
            assert!(matches!(
                validate_sapling_sources(Nu8, true, &required, &[]),
                Err(SpendError::UnsupportedSapling)
            ));
            assert!(validate_sapling_sources(Nu8, false, &required, &[]).is_ok());
            for branch in [Nu6_3, Nu7] {
                assert!(validate_sapling_sources(branch, true, &required, &[]).is_ok());
            }
        }
    }

    #[test]
    fn nu8_only_exempts_verified_zero_ironwood_inputs_outside_sapling() {
        use crate::SupportedConsensusBranch::{Nu7, Nu8};
        let required = [SignatureLocation {
            pool: ReviewPool::Sapling,
            action_index: 0,
        }];
        for (pool, authorization, value_zat, allowed) in [
            (
                ReviewPool::Ironwood,
                InputAuthorization::PreauthorizedDummy,
                0,
                true,
            ),
            (
                ReviewPool::Ironwood,
                InputAuthorization::PreauthorizedDummy,
                1,
                false,
            ),
            (ReviewPool::Ironwood, InputAuthorization::Required, 0, false),
            (ReviewPool::Orchard, InputAuthorization::Required, 0, false),
            (
                ReviewPool::Orchard,
                InputAuthorization::PreauthorizedDummy,
                0,
                false,
            ),
            (ReviewPool::Sapling, InputAuthorization::Required, 1, true),
            (
                ReviewPool::Sapling,
                InputAuthorization::PreauthorizedDummy,
                0,
                true,
            ),
        ] {
            let inputs = [SpendInput {
                pool,
                action_index: 0,
                value_zat,
                nullifier: [0; 32],
                randomized_key: [0; 32],
                authorization,
                address_source: AddressSource::Standard,
            }];
            let result = validate_sapling_sources(Nu8, true, &required, &inputs);
            if allowed {
                result.unwrap();
            } else {
                assert!(matches!(result, Err(SpendError::UnsupportedSapling)));
            }
            validate_sapling_sources(Nu8, false, &required, &inputs).unwrap();
            validate_sapling_sources(Nu7, true, &required, &inputs).unwrap();
        }
    }

    #[test]
    fn bounded_preflight_distinguishes_malformed_pczt_from_resource_limits() {
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        for bytes in [b"not a PCZT".as_slice(), b"PCZT\xff\xff\xff\xff".as_slice()] {
            assert!(matches!(
                preflight_spend_bytes(policy, bytes),
                Err(SpendError::Parse(_))
            ));
        }
        let oversized = vec![0; policy.max_signer_pczt_bytes + 1];
        assert!(matches!(
            preflight_spend_bytes(policy, &oversized),
            Err(SpendError::ResourceBytes(_))
        ));
        assert_eq!(
            spend_preflight_error(crate::Error::CollectionTooLarge),
            SpendError::ResourceCollections
        );
    }

    #[test]
    fn external_transparent_output_requires_its_declaration() {
        let network = NetworkId::Testnet;
        let export = crate::public_test_contexts::export(network, "native-payment");
        let signing =
            crate::signing_account::SigningAccountContext::from_account_export(&export).unwrap();
        let pczt = Pczt::parse(include_bytes!(
            "../../../fixtures/pczt-validation/tex-payment.pczt"
        ))
        .unwrap();
        let context = Some(signing.transparent_context());
        let (pczt, declared) = analyze_transparent_outputs(network, pczt, context).unwrap();
        assert_eq!(declared.review[0].role, OutputRole::ExternalPayment);
        let stripped = pczt::roles::redactor::Redactor::new(pczt)
            .redact_transparent_with(|mut bundle| {
                bundle.redact_outputs(|mut output| output.clear_user_address())
            })
            .finish();
        assert!(matches!(
            analyze_transparent_outputs(network, stripped, context),
            Err(SpendError::MissingData(MissingData::RecipientAddress))
        ));
    }

    fn fixture_request(name: &str) -> (SigningRequest, AccountContext) {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/producer-contract")
            .join(name)
            .join("signer.pczt");
        let bytes = std::fs::read(path).unwrap();
        let account = crate::public_test_contexts::account(NetworkId::Testnet, "payment");
        let request = SigningRequest::new(
            RequestId::new([0x42; 32]),
            NetworkId::Testnet,
            account.account_commitment,
            bytes,
        )
        .unwrap();
        (request, account)
    }

    fn fixture(name: &str) -> ValidatedSpend {
        let (request, account) = fixture_request(name);
        validate_fixture_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScope::Single,
        )
        .unwrap()
    }

    fn canonical_addresses_around_review_limit(
        network: NetworkId,
        receiver: &[u8],
    ) -> (String, String) {
        use zcash_address::unified::{Address, Encoding, Receiver};

        let orchard: [u8; 43] = receiver.try_into().unwrap();
        let mut within = None;
        for unknown_bytes in 0..MAX_REVIEW_ADDRESS_BYTES {
            let address = Address::try_from_items(
                zcash_address::unified::Revision::R0,
                vec![
                    Receiver::Orchard(orchard),
                    Receiver::Unknown {
                        typecode: 16,
                        data: vec![0x42; unknown_bytes],
                    },
                ]
                .into_iter()
                .map(zcash_address::unified::Uitem::Data)
                .collect(),
            )
            .unwrap()
            .encode(&network_params(network).network_type());
            if address.len() <= MAX_REVIEW_ADDRESS_BYTES {
                within = Some(address);
            } else {
                return (within.unwrap(), address);
            }
        }
        panic!("canonical UA family did not cross the review-address limit")
    }

    fn replace_external_address(
        source: &ValidatedSpend,
        external: &SpendOutput,
        address: String,
    ) -> SigningRequest {
        let wire: pczt::v2::Pczt = postcard::from_bytes(&source.exact_pczt[8..]).unwrap();
        let mut json = serde_json::to_value(wire).unwrap();
        let pool = match external.pool {
            ReviewPool::Orchard => "orchard",
            ReviewPool::Ironwood => "ironwood",
            ReviewPool::QuantumSafe => "quantum_safe",
            _ => unreachable!(),
        };
        json[pool]["actions"][external.action_index as usize]["output"]["user_address"] =
            serde_json::json!(address);
        let wire: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
        SigningRequest::new(
            source.request_id,
            source.policy.network,
            source.account_commitment,
            wire.serialize(),
        )
        .unwrap()
    }

    #[test]
    fn validates_fixed_anchor_producer_shapes() {
        for name in [
            "maximum-no-change",
            "ordinary-zero-change",
            "ordinary-positive-change",
            "ordinary-four-change",
            "ordinary-self-payment",
            "ordinary-multi-input",
            "v5-orchard-to-transparent",
            "v6-ironwood-to-transparent",
            "v6-both-input-pools",
            "immediate-migration-1-inputs",
            "immediate-migration-16-inputs",
            "immediate-migration-17-inputs",
            "preparation-consolidation-0",
            "preparation-consolidation-1",
            "preparation-fanout-0",
            "preparation-multi-stage-0",
        ] {
            let validated = fixture(name);
            assert_eq!(validated.review.schema_version, 1, "{name}");
        }
    }

    #[test]
    fn revalidated_digests_match_the_pinned_signer_and_effects() {
        for name in [
            "v5-orchard-to-transparent",
            "v6-ironwood-to-transparent",
            "v6-both-input-pools",
            "immediate-migration-1-inputs",
            "preparation-fanout-0",
            "ordinary-positive-change",
        ] {
            let reviewed = fixture(name);
            let retained = reviewed.pczt().as_ptr();
            let mut pczt = Pczt::parse(reviewed.pczt()).unwrap();
            pczt.resolve_fields().unwrap();
            let expected = Signer::new(pczt.clone()).unwrap().shielded_sighash();
            let txid = crate::transaction_effect_hash(pczt).unwrap();
            let fresh = reviewed.revalidate_exact().unwrap();
            assert_eq!(retained, fresh.pczt().as_ptr());
            assert_eq!(fresh.shielded_sighash(), &expected, "{name}");
            assert_eq!(fresh.effect_hash(), &txid, "{name}");
        }
    }

    #[test]
    fn precomputed_scopes_match_full_viewing_key_for_both_scopes_and_rotation() {
        let (_, account) = fixture_request("ordinary-positive-change");
        for scope in [Scope::External, Scope::Internal] {
            for index in [0u64, 1, 97, u64::MAX] {
                let receiver = account.orchard_fvk.address_at(index, scope);
                assert_eq!(
                    account.orchard_scope(&receiver),
                    account.orchard_fvk.scope_for_address(&receiver)
                );
                assert!(
                    account.owned_address(&receiver)
                        == orchard_only_address(account.network(), &receiver)
                );
            }
        }
    }

    #[test]
    fn changed_orchard_padding_signature_fails_after_both_pools_are_collected() {
        let (request, account) = fixture_request("immediate-migration-1-inputs");
        let pczt = Pczt::parse(request.pczt()).unwrap();
        let signature = pczt
            .orchard()
            .actions()
            .iter()
            .find_map(|a| a.spend().spend_auth_sig().as_ref())
            .expect("Orchard padding");
        let mut bytes = Zeroizing::new(request.pczt().to_vec());
        let at = bytes
            .windows(signature.len())
            .position(|w| w == signature)
            .unwrap();
        bytes[at] ^= 1;
        let changed = SigningRequest::new(
            request.request_id,
            request.network,
            request.account_commitment,
            std::mem::take(&mut *bytes),
        )
        .unwrap();
        assert!(matches!(
            validate_fixture_member(SpendPolicy::provisional(request.network), &changed, &account, SpendScope::Single),
            Err(SpendError::InvalidCommitment(reason)) if reason.contains("invalid dummy signature")
        ));
    }

    #[test]
    fn rejects_unknown_review_schemas() {
        let validated = fixture("ordinary-positive-change");
        for schema in [0, 2, 3, 4, u8::MAX] {
            let mut review = validated.review().clone();
            review.schema_version = schema;
            assert_eq!(
                encode_review_protobuf(&review),
                Err(SpendError::ReviewBinding)
            );
            assert_eq!(hash_review(&review), Err(SpendError::ReviewBinding));
        }
    }

    #[test]
    fn spend_review_hash_has_a_golden_value() {
        let review = fixture("ordinary-positive-change");
        let encoded = encode_review_protobuf(review.review()).unwrap();
        assert_eq!(&encoded[..2], &[0x0a, 32]); // required request_id
        crate::wire_binding_vectors::assert_vector("spend-review-protobuf", &encoded);
        crate::wire_binding_vectors::assert_vector(
            "spend-review-protobuf-sha256",
            &Sha256::digest(&encoded),
        );
        crate::wire_binding_vectors::assert_vector(
            "spend-review-hash",
            review.review_hash().as_bytes(),
        );
        let domain = vizor_vault_protocol::hash_domains::SPEND_REVIEW;
        assert_eq!(domain.last(), Some(&0));
        assert_eq!(domain.iter().filter(|&&b| b == 0).count(), 1);
        assert_eq!(
            Sha256::new()
                .chain_update(domain)
                .chain_update(&encoded)
                .finalize()
                .as_slice(),
            review.review_hash().as_bytes()
        );
        let mut enriched = review.review().clone();
        let input = enriched
            .inputs
            .iter()
            .position(|input| input.authorization == InputAuthorization::Required)
            .unwrap();
        enriched.inputs[input].address_source = AddressSource::OneTime;
        let one_time = encode_review_protobuf(&enriched).unwrap();
        let one_time_hash = hash_review(&enriched).unwrap();
        assert_ne!(one_time_hash, *review.review_hash().as_bytes());
        assert_ne!(one_time, encoded);
        enriched.inputs[input].address_source = AddressSource::Refund;
        let refund = encode_review_protobuf(&enriched).unwrap();
        let refund_hash = hash_review(&enriched).unwrap();
        assert_ne!(refund_hash, one_time_hash);
        assert_ne!(refund_hash, *review.review_hash().as_bytes());
        assert_ne!(refund, encoded);
        assert_ne!(refund, one_time);
        enriched.inputs[input].address_source = AddressSource::Standard;
        assert_eq!(encode_review_protobuf(&enriched).unwrap(), encoded);

        let mut flag_only = review.review().clone();
        flag_only.change_index_unusual = !flag_only.change_index_unusual;
        assert_eq!(encode_review_protobuf(&flag_only).unwrap(), encoded);
        assert_eq!(
            hash_review(&flag_only).unwrap(),
            *review.review_hash().as_bytes()
        );

        let mut display_only = review.review().clone();
        let mut zero_output = display_only.outputs[0].clone();
        zero_output.amount_zat = 0;
        display_only.outputs.push(zero_output);
        display_only
            .opaque_zero_outputs
            .push(OpaqueZeroOutputCount {
                pool: ReviewPool::Orchard,
                count: 1,
            });
        display_only.change_index_unusual = true;
        assert_eq!(encode_review_protobuf(&display_only).unwrap(), encoded);
        assert_eq!(
            hash_review(&display_only).unwrap(),
            *review.review_hash().as_bytes()
        );

        let mut transparent_zero = display_only.outputs[0].clone();
        transparent_zero.pool = ReviewPool::Transparent;
        transparent_zero.amount_zat = 0;
        display_only.outputs.push(transparent_zero);
        assert_ne!(encode_review_protobuf(&display_only).unwrap(), encoded);
        assert_ne!(
            hash_review(&display_only).unwrap(),
            *review.review_hash().as_bytes(),
            "transparent zero-value outputs were already part of the frozen v1 preimage",
        );

        display_only.schema_version = 1;
        assert_eq!(
            &encode_review_protobuf(&display_only).unwrap()[..2],
            &[0x0a, 32]
        );
    }

    #[test]
    fn zip317_revision_zero_is_a_fixed_comparison_without_fee_admission() {
        use crate::SupportedConsensusBranch::*;
        for (branch, unit) in [(Nu6_3, 5_000), (Nu7, 1_000), (Nu8, 1_000)] {
            assert_eq!(conventional_fee(branch, 0).unwrap(), 2 * unit);
            assert_eq!(conventional_fee(branch, 18).unwrap(), 18 * unit);
            assert_eq!(
                conventional_fee(branch, usize::MAX),
                Err(SpendError::Overflow)
            );
        }
        assert_eq!(zip317_rev0_fee(0), 10_000);
        assert_eq!(zip317_rev0_fee(18), 90_000);
        for (actual, standard, surplus, warning) in [
            (0u64, 10_000u64, 0u64, false),
            (2_000, 10_000, 0, false),
            (10_000, 10_000, 0, false),
            (15_001, 10_000, 5_001, true),
        ] {
            assert_eq!(actual.saturating_sub(standard), surplus);
            assert_eq!(fee_above_zip317_rev0(actual, 2), warning);
        }
    }

    #[test]
    fn refuses_sapling_outputs_without_a_positive_owned_sapling_source() {
        let (request, account) = fixture_request("v5-orchard-to-sapling");
        assert!(matches!(
            validate_fixture_member(
                SpendPolicy::provisional(NetworkId::Testnet),
                &request,
                &account,
                SpendScope::Single,
            ),
            Err(SpendError::SaplingNewFunds)
        ));

        let mut pczt = Pczt::parse(request.pczt()).unwrap();
        pczt = pczt::roles::redactor::Redactor::new(pczt)
            .redact_sapling_with(|mut bundle| {
                bundle.redact_outputs(|mut output| output.clear_value());
            })
            .finish();
        let incomplete = SigningRequest::new(
            RequestId::new([0x43; 32]),
            NetworkId::Testnet,
            account.account_commitment(),
            pczt.serialize().unwrap(),
        )
        .unwrap();
        assert!(matches!(
            validate_fixture_member(
                SpendPolicy::provisional(NetworkId::Testnet),
                &incomplete,
                &account,
                SpendScope::Single,
            ),
            Err(SpendError::SaplingNewFunds)
        ));
    }

    #[test]
    fn review_items_and_canonical_bytes_have_independent_bounds() {
        let (request, account) = fixture_request("ordinary-positive-change");
        let mut item_policy = SpendPolicy::provisional(NetworkId::Testnet);
        item_policy.max_review_items = 1;
        assert_eq!(
            validate_fixture_member(item_policy, &request, &account, SpendScope::Single,)
                .err()
                .expect("review item bound must fail"),
            SpendError::ResourceReviewItems
        );

        let mut byte_policy = SpendPolicy::provisional(NetworkId::Testnet);
        byte_policy.max_review_protobuf_bytes = 1;
        assert_eq!(
            validate_fixture_member(byte_policy, &request, &account, SpendScope::Single,)
                .err()
                .expect("review byte bound must fail"),
            SpendError::ResourceReviewBytes
        );
    }

    #[test]
    fn distinguishes_owned_zero_spends_from_preauthorized_dummies() {
        let owned_zero = fixture("preparation-consolidation-0");
        assert!(owned_zero.review.inputs.iter().any(|input| {
            input.value_zat == 0 && input.authorization == InputAuthorization::Required
        }));
        let padded = fixture("v6-both-input-pools");
        assert!(padded.review.inputs.iter().any(|input| {
            input.value_zat == 0 && input.authorization == InputAuthorization::PreauthorizedDummy
        }));
    }

    #[test]
    fn captures_verified_shielded_fact_associations_without_padding_edges() {
        let ordinary = fixture("ordinary-positive-change");
        let facts = ordinary.verified_facts();
        assert_eq!(facts.effect_hash, *ordinary.effect_hash());
        assert_eq!(facts.shielded_sighash, *ordinary.shielded_sighash());

        for fact in &facts.shielded_inputs {
            let reviewed = ordinary
                .review()
                .inputs
                .iter()
                .find(|input| {
                    input.pool == fact.pool
                        && input.action_index == fact.action_index
                        && input.authorization == InputAuthorization::Required
                })
                .expect("every input fact is tied to one required reviewed input");
            assert_eq!(fact.value_zat, reviewed.value_zat);
            assert_eq!(fact.nullifier, reviewed.nullifier);
            assert_ne!(fact.recipient, [0; 43]);
            assert_ne!(fact.note_commitment, [0; 32]);
        }

        for output in ordinary
            .review()
            .outputs
            .iter()
            .filter(|output| output.pool != ReviewPool::Transparent)
        {
            let fact = facts
                .shielded_outputs
                .iter()
                .find(|fact| fact.pool == output.pool && fact.action_index == output.action_index)
                .expect("every positive reviewed output retains its verified commitment");
            assert_eq!(fact.value_zat, output.amount_zat);
            assert_eq!(fact.receiver.as_ref().unwrap().as_slice(), output.receiver);
            assert_eq!(fact.role, Some(output.role));
            assert_ne!(fact.note_commitment, [0; 32]);
        }

        let padded = fixture("v6-both-input-pools");
        let padding_outputs = padded
            .verified_facts()
            .shielded_outputs
            .iter()
            .filter(|output| output.value_zat == 0)
            .collect::<Vec<_>>();
        assert!(!padding_outputs.is_empty());
        assert!(
            padding_outputs
                .iter()
                .all(|output| output.receiver.is_none() && output.role.is_none())
        );
        assert!(padded.review().inputs.iter().any(|input| {
            input.authorization == InputAuthorization::PreauthorizedDummy
                && !padded
                    .verified_facts()
                    .shielded_inputs
                    .iter()
                    .any(|fact| fact.pool == input.pool && fact.action_index == input.action_index)
        }));

        let owned_zero = fixture("preparation-consolidation-0");
        assert!(
            owned_zero
                .verified_facts()
                .shielded_inputs
                .iter()
                .any(|fact| {
                    fact.value_zat == 0
                        && owned_zero.review().inputs.iter().any(|input| {
                            input.pool == fact.pool
                                && input.action_index == fact.action_index
                                && input.authorization == InputAuthorization::Required
                        })
                })
        );
    }

    #[test]
    fn reports_no_change_and_all_change_outputs_without_relabeling_self_payment() {
        let no_change = fixture("maximum-no-change");
        assert!(
            !no_change
                .review
                .outputs
                .iter()
                .any(|output| output.role == OutputRole::OwnedInternal)
        );
        let multiple = fixture("ordinary-four-change");
        assert_eq!(
            multiple
                .review
                .outputs
                .iter()
                .filter(|output| output.role == OutputRole::OwnedInternal)
                .count(),
            4
        );
        let self_payment = fixture("ordinary-self-payment");
        assert!(
            self_payment
                .review
                .outputs
                .iter()
                .any(|output| output.role == OutputRole::OwnedExternalPayment)
        );
    }

    #[test]
    fn rejects_foreign_spends_and_duplicate_actions() {
        let (original, _) = fixture_request("v6-both-input-pools");
        let foreign = crate::public_test_contexts::account(NetworkId::Testnet, "foreign-payment");
        let foreign_request = SigningRequest::new(
            original.request_id,
            NetworkId::Testnet,
            foreign.account_commitment,
            original.pczt().to_vec(),
        )
        .unwrap();
        assert!(matches!(
            validate_fixture_member(
                SpendPolicy::provisional(NetworkId::Testnet),
                &foreign_request,
                &foreign,
                SpendScope::Single,
            ),
            Err(SpendError::AccountMismatch)
        ));

        let (request, account) = fixture_request("v6-both-input-pools");
        let wire: pczt::v2::Pczt = postcard::from_bytes(&request.pczt()[8..]).unwrap();
        let mut json = serde_json::to_value(wire).unwrap();
        let actions = json["orchard"]["actions"].as_array_mut().unwrap();
        actions.push(actions[0].clone());
        let duplicated: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
        let duplicated_request = SigningRequest::new(
            request.request_id,
            request.network,
            request.account_commitment,
            duplicated.serialize(),
        )
        .unwrap();
        assert!(
            validate_fixture_member(
                SpendPolicy::provisional(NetworkId::Testnet),
                &duplicated_request,
                &account,
                SpendScope::Single,
            )
            .is_err()
        );
    }

    #[test]
    fn rejects_output_address_substitution() {
        let source = fixture("ordinary-positive-change");
        let wrong_address = fixture("ordinary-self-payment")
            .review
            .outputs
            .iter()
            .find(|output| output.role == OutputRole::OwnedExternalPayment)
            .unwrap()
            .address
            .clone();
        let external = source
            .review
            .outputs
            .iter()
            .find(|output| output.role == OutputRole::ExternalPayment)
            .unwrap();
        let pczt = Pczt::parse(&source.exact_pczt).unwrap();
        let updater = pczt::roles::updater::Updater::new(pczt);
        let updater = match external.pool {
            ReviewPool::Orchard => updater.update_orchard_with(|mut bundle| {
                bundle.update_action_with(external.action_index as usize, |mut action| {
                    action.set_output_user_address(wrong_address.clone());
                    Ok(())
                })
            }),
            ReviewPool::Ironwood => updater.update_ironwood_with(|mut bundle| {
                bundle.update_action_with(external.action_index as usize, |mut action| {
                    action.set_output_user_address(wrong_address);
                    Ok(())
                })
            }),
            _ => unreachable!(),
        }
        .unwrap();
        let mutated = updater.finish().serialize().unwrap();
        let request = SigningRequest::new(
            source.request_id,
            source.policy.network,
            source.account_commitment,
            mutated,
        )
        .unwrap();
        assert!(matches!(
            validate_fixture_member(source.policy, &request, &source.account, SpendScope::Single,),
            Err(SpendError::InvalidCommitment(_))
        ));
    }

    #[test]
    fn canonical_external_address_limit_is_typed_and_preserves_version_ordering() {
        let source = fixture("ordinary-positive-change");
        let external = source
            .review
            .outputs
            .iter()
            .find(|output| output.role == OutputRole::ExternalPayment)
            .unwrap();
        let (within, over) = canonical_addresses_around_review_limit(
            source.policy.network,
            external.receiver.as_slice(),
        );
        assert!(within.len() <= MAX_REVIEW_ADDRESS_BYTES);
        assert!(over.len() > MAX_REVIEW_ADDRESS_BYTES);

        let accepted = replace_external_address(&source, external, within);
        validate_fixture_member(
            source.policy,
            &accepted,
            &source.account,
            SpendScope::Single,
        )
        .unwrap();

        let rejected = replace_external_address(&source, external, over);
        assert!(matches!(
            validate_fixture_member(
                source.policy,
                &rejected,
                &source.account,
                SpendScope::Single,
            ),
            Err(SpendError::ResourceAddress)
        ));

        let wire: pczt::v2::Pczt = postcard::from_bytes(&rejected.pczt()[8..]).unwrap();
        let mut json = serde_json::to_value(wire).unwrap();
        json["global"]["tx_version"] = serde_json::json!(4);
        let wire: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
        let unsupported = SigningRequest::new(
            rejected.request_id,
            rejected.network,
            rejected.account_commitment,
            wire.serialize(),
        )
        .unwrap();
        assert!(matches!(
            validate_fixture_member(
                source.policy,
                &unsupported,
                &source.account,
                SpendScope::Single,
            ),
            Err(SpendError::UnsupportedTransactionVersion)
        ));
    }

    #[test]
    fn payment_response_checks_the_reviewed_sighash_before_applying_signatures() {
        let mut validated = fixture("v6-both-input-pools");
        let signatures = validated
            .required_signatures()
            .iter()
            .map(|location| vizor_vault_protocol::ActionSignature {
                pool: location.pool.into(),
                action_index: location.action_index,
                signature: [0; 64].into(),
            })
            .collect();
        let response = SigningResponse::new(
            validated.request_id,
            validated.account_commitment,
            validated.request_digest,
            validated.review_hash,
            signatures,
        )
        .unwrap();
        // The coordinates match. With intact facts the placeholder signatures
        // reach signature verification, but a changed review must fail sooner.
        assert!(matches!(
            verify_spend_response(&validated, &response),
            Err(SpendError::Signing(_))
        ));
        validated.review.shielded_sighash[0] ^= 1;
        assert_eq!(
            verify_spend_response(&validated, &response),
            Err(SpendError::ReviewBinding)
        );
    }

    #[test]
    fn revalidation_checks_keyless_notes_against_the_selected_account() {
        let (request, account) = fixture_request("ordinary-multi-input");
        let mut wire = serde_json::to_value(
            pczt::v2::Pczt::try_from(Pczt::parse(request.pczt()).unwrap()).unwrap(),
        )
        .unwrap();
        for action in wire["ironwood"]["actions"].as_array_mut().unwrap() {
            action["spend"]["fvk"] = serde_json::Value::Null;
        }
        let encode = |value| {
            serde_json::from_value::<pczt::v2::Pczt>(value)
                .unwrap()
                .serialize()
        };
        let clean = SigningRequest::new(
            request.request_id,
            request.network,
            request.account_commitment,
            encode(wire.clone()),
        )
        .unwrap();
        let validate = || {
            validate_fixture_member(
                SpendPolicy::provisional(request.network),
                &clean,
                &account,
                SpendScope::Single,
            )
            .unwrap()
        };
        validate().revalidate_exact().unwrap();
        for field in ["nullifier", "rk", "recipient", "rho", "rseed", "alpha"] {
            let mut bad = wire.clone();
            let actions = &mut bad["ironwood"]["actions"];
            actions[0]["spend"][field] = if field == "recipient" {
                serde_json::json!(
                    crate::public_test_contexts::account(request.network, "foreign-payment")
                        .orchard_fvk
                        .address_at(0u32, Scope::External)
                        .to_raw_address_bytes()
                        .to_vec()
                )
            } else {
                actions[1]["spend"][field].clone()
            };
            let mut retained = validate();
            *retained.exact_pczt = encode(bad);
            // A mismatched digest alone would fail later as ReviewBinding.
            assert!(
                matches!(
                    retained.revalidate_exact(),
                    Err(SpendError::AccountMismatch
                        | SpendError::InvalidCommitment(_)
                        | SpendError::Parse(_))
                ),
                "{field}"
            );
        }
    }

    #[test]
    fn revalidation_rejects_request_review_and_exact_set_substitution() {
        let mut request_substitution = fixture("ordinary-positive-change");
        request_substitution.exact_pczt = fixture("ordinary-zero-change").exact_pczt;
        assert_eq!(
            revalidate_validated_spend(request_substitution).err(),
            Some(SpendError::ReviewBinding)
        );

        let mut omitted_zero_spend = fixture("preparation-consolidation-0");
        let zero_position = omitted_zero_spend
            .review
            .inputs
            .iter()
            .position(|input| {
                input.value_zat == 0 && input.authorization == InputAuthorization::Required
            })
            .unwrap();
        let location = omitted_zero_spend
            .review
            .required_signatures
            .remove(zero_position);
        assert_eq!(location.action_index, zero_position as u32);
        assert_eq!(
            revalidate_validated_spend(omitted_zero_spend).err(),
            Some(SpendError::ReviewBinding)
        );

        let mut changed_review = fixture("ordinary-positive-change");
        changed_review.review.outputs[0].amount_zat += 1;
        changed_review.review.fee_zat += 1;
        changed_review.review.required_signatures[0].pool = ReviewPool::Ironwood;
        assert_eq!(
            revalidate_validated_spend(changed_review).err(),
            Some(SpendError::ReviewBinding)
        );
    }

    #[test]
    fn deferred_anchor_updates_preserve_effects_sighash_and_required_set() {
        for name in [
            "scheduled-child-consolidation-0",
            "scheduled-child-direct-canonical-0",
            "scheduled-child-fanout-0",
            "scheduled-child-multi-stage-0",
        ] {
            let before = fixture(name);
            let after = fixture(&format!("{name}-after-anchor-update"));
            assert_eq!(before.effect_hash(), after.effect_hash(), "{name}");
            assert_eq!(
                before.shielded_sighash(),
                after.shielded_sighash(),
                "{name}"
            );
            assert_eq!(
                before.required_signatures(),
                after.required_signatures(),
                "{name}"
            );
        }
    }
}
