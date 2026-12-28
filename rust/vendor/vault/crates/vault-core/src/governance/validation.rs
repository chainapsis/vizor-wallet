//! Closed verification of the evidenced V6/V3 voting-delegation action.
//! A validated value grants no approval or signing authority.

use std::io::Write as _;

use orchard::{NoteVersion, keys::Scope, value::Sign};
use pczt::{
    Pczt,
    orchard::EncCiphertext,
    roles::{signer::Signer, verifier::Verifier},
};
use sha2::{Digest, Sha256};
use thiserror::Error;
use vault_protocol::protobuf;
use vault_protocol::{AccountCommitment, RequestDigest, RequestId, ReviewHash, SigningRequest};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkUpgrade, Parameters as _},
    constants::{V6_TX_VERSION, V6_VERSION_GROUP_ID},
};
use zeroize::Zeroizing;
use zip32::ChildIndex;

use super::{GovernanceBindings, GovernanceContext, GovernanceError, context_key};
use crate::{
    ReviewNetwork,
    bounded::{self, PcztPurpose},
    coin_type, custom, decode_global, network_params, orchard_only_address,
    signing_account::SigningAccountContext,
    spend::{ReviewPool, SignatureLocation, SpendPolicy},
    transaction_effect_hash,
};

// Both TX1 effects versions fix this signature domain because vote-chain verifiers
// reconstruct the V6 sighash from effects without a snapshot branch ID.
const TX1_BRANCH: BranchId = BranchId::Nu6_3;
static SIGNATURES: [SignatureLocation; 1] = [SignatureLocation {
    pool: ReviewPool::Ironwood,
    action_index: 0,
}];

#[derive(Clone, Copy, Debug, PartialEq, Eq, Error)]
pub enum GovernanceValidationError {
    #[error("invalid governance resource policy or bound")]
    Resource,
    #[error("invalid governance request binding")]
    Request,
    #[error("governance account does not match")]
    Account,
    #[error("invalid governance PCZT structure")]
    Structure,
    #[error("unsupported governance action shape")]
    Shape,
    #[error("governance snapshot or TX1 profile does not match")]
    Snapshot,
    #[error("invalid governance witness context")]
    Context,
    #[error("governance action verification failed")]
    Verification,
    #[error("governance action does not match the local witness")]
    Witness,
    #[error("invalid governance review encoding")]
    Review,
}

/// Verified display facts and their exact immutable request/context bindings.
/// This is not chain-eligibility evidence. It contains no note openings.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GovernanceReview {
    pub request_id: [u8; 32],
    pub request_digest: [u8; 32],
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub consensus_branch_id: u32,
    pub round_id: [u8; 32],
    pub round_name: String,
    pub snapshot_height: u32,
    pub raw_amount_zat: u64,
    pub delegated_amount_zat: u64,
    pub ballot_count: u64,
    pub hotkey_address: String,
    pub hotkey_receiver: [u8; 43],
    pub effect_hash: [u8; 32],
    pub shielded_sighash: [u8; 32],
    pub context_digest: [u8; 32],
}

/// Frozen voting facts. Construction is complete verification, never a marker
/// or a caller-supplied summary. There is deliberately no sign/authorize method.
pub struct ValidatedVotingDelegation {
    resolved: Option<Box<Pczt>>,
    request: SigningRequest,
    review: GovernanceReview,
    review_hash: ReviewHash,
    bindings: GovernanceBindings,
    policy: SpendPolicy,
    context_bytes: usize,
    review_bytes: usize,
    synthetic_commitment: [u8; 32],
    synthetic_nullifier: [u8; 32],
}

impl ValidatedVotingDelegation {
    pub fn take_revalidated_transaction(&mut self) -> Result<Pczt, GovernanceValidationError> {
        self.resolved
            .take()
            .map(|tx| *tx)
            .ok_or(GovernanceValidationError::Review)
    }

    pub fn pczt(&self) -> &[u8] {
        self.request.pczt()
    }

    /// Revalidates the exact immutable voting request and its review bindings.
    pub fn revalidate_exact(
        self,
        context: &SigningAccountContext,
    ) -> Result<Self, GovernanceValidationError> {
        let fresh = validate_inner(context, self.policy, &self.request, true)?;
        if fresh.review != self.review
            || fresh.review_hash != self.review_hash
            || fresh.bindings != self.bindings
            || fresh.synthetic_fact() != self.synthetic_fact()
        {
            return Err(GovernanceValidationError::Review);
        }
        Ok(fresh)
    }

    pub fn review(&self) -> &GovernanceReview {
        &self.review
    }
    pub fn review_hash(&self) -> &ReviewHash {
        &self.review_hash
    }
    pub fn request_id(&self) -> &RequestId {
        &self.request.request_id
    }
    pub fn request_digest(&self) -> &RequestDigest {
        &self.request.request_digest
    }
    pub fn account_commitment(&self) -> &AccountCommitment {
        &self.request.account_commitment
    }
    pub fn effect_hash(&self) -> &[u8; 32] {
        &self.review.effect_hash
    }
    pub fn shielded_sighash(&self) -> &[u8; 32] {
        &self.review.shielded_sighash
    }
    pub fn required_signatures(&self) -> &[SignatureLocation] {
        &SIGNATURES
    }
    pub fn bindings(&self) -> &GovernanceBindings {
        &self.bindings
    }
    pub fn canonical_review_bytes(&self) -> Result<Vec<u8>, GovernanceValidationError> {
        let mut bytes = encode_review(
            &self.review,
            crate::spend::PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES,
        )?;
        Ok(std::mem::take(&mut *bytes))
    }

    pub(crate) fn verify_response(
        &self,
        response: &vault_protocol::SigningResponse,
    ) -> Result<(), GovernanceValidationError> {
        use pczt::roles::signer::SpendAuthSignature;
        if response.request_id != self.request.request_id
            || response.account_commitment != self.request.account_commitment
            || response.request_digest != self.request.request_digest
            || response.review_hash != self.review_hash
            || response.signatures.len() != 1
            || response.signatures[0].pool != vault_protocol::PoolId::Ironwood
            || response.signatures[0].action_index != 0
        {
            return Err(GovernanceValidationError::Request);
        }
        let pczt =
            Pczt::parse(self.request.pczt()).map_err(|_| GovernanceValidationError::Structure)?;
        let mut signer = Signer::new(pczt).map_err(|_| GovernanceValidationError::Verification)?;
        if signer.shielded_sighash() != *self.shielded_sighash() {
            return Err(GovernanceValidationError::Verification);
        }
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                orchard::ValuePool::Ironwood,
                0,
                response.signatures[0]
                    .compact()
                    .map_err(|_| GovernanceValidationError::Request)?,
            ))
            .map_err(|_| GovernanceValidationError::Verification)?;
        Ok(())
    }

    #[cfg(test)]
    pub(crate) fn invalidate_sighash_for_test(&mut self) {
        self.review.shielded_sighash[0] ^= 1;
    }

    #[cfg(test)]
    pub(crate) fn invalidate_review_hash_for_test(&mut self) {
        let mut hash = *self.review_hash.as_bytes();
        hash[0] ^= 1;
        self.review_hash = ReviewHash::new(hash);
    }

    pub(crate) fn context_bytes(&self) -> usize {
        self.context_bytes
    }
    pub(crate) fn review_bytes(&self) -> usize {
        self.review_bytes
    }
    pub(crate) fn synthetic_fact(&self) -> ([u8; 32], [u8; 32]) {
        (self.synthetic_commitment, self.synthetic_nullifier)
    }
}

pub fn validate_delegation(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: &SigningRequest,
) -> Result<ValidatedVotingDelegation, GovernanceValidationError> {
    validate_inner(context, policy, request, false)
}

fn validate_inner(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: &SigningRequest,
    retain_resolved: bool,
) -> Result<ValidatedVotingDelegation, GovernanceValidationError> {
    policy
        .validate()
        .map_err(|_| GovernanceValidationError::Resource)?;
    let export = context.account_export();
    if export.account_index != context.account_context().account_index().value()
        || request.network != policy.network
        || request.network != export.network
        || request.account_commitment != export.account_commitment
    {
        return Err(GovernanceValidationError::Account);
    }
    let digest = vault_protocol::compute_request_digest(
        request.request_id,
        request.network,
        request.account_commitment,
        request.pczt(),
    )
    .map_err(|_| GovernanceValidationError::Request)?;
    if digest != request.request_digest {
        return Err(GovernanceValidationError::Request);
    }
    if bounded::inspect_purpose(request.pczt(), policy.max_signer_pczt_bytes).map_err(|error| {
        match error {
            crate::Error::PcztTooLarge | crate::Error::CollectionTooLarge => {
                GovernanceValidationError::Resource
            }
            _ => GovernanceValidationError::Structure,
        }
    })? != PcztPurpose::Governance
    {
        return Err(GovernanceValidationError::Context);
    }
    let mut pczt = Pczt::parse(request.pczt()).map_err(|_| GovernanceValidationError::Structure)?;
    let value = pczt
        .global()
        .proprietary()
        .get(context_key())
        .ok_or(GovernanceValidationError::Context)?;
    let witness =
        GovernanceContext::decode(value).map_err(|_| GovernanceValidationError::Context)?;
    let context_digest = Sha256::digest(value).into();
    let context_bytes = value.len();
    let global = pczt.global();
    let wire = decode_global(global).map_err(|_| GovernanceValidationError::Structure)?;
    let branch = TX1_BRANCH;
    if !network_params(policy.network).is_nu_active(
        NetworkUpgrade::Nu6_3,
        BlockHeight::from_u32(witness.snapshot_height),
    ) || BranchId::from(policy.consensus_branch) != branch
        || *global.consensus_branch_id() != u32::from(branch)
    {
        return Err(GovernanceValidationError::Snapshot);
    }
    if *global.tx_version() != V6_TX_VERSION
        || *global.version_group_id() != V6_VERSION_GROUP_ID
        || *global.expiry_height() != 0
        || wire.fallback_lock_time != Some(0)
        || wire.coin_type != coin_type(policy.network)
        || wire.tx_modifiable != 0
    {
        return Err(GovernanceValidationError::Shape);
    }
    if !pczt.transparent().inputs().is_empty()
        || !pczt.transparent().outputs().is_empty()
        || !pczt.sapling().spends().is_empty()
        || !pczt.sapling().outputs().is_empty()
        || !pczt.orchard().actions().is_empty()
        || pczt.ironwood().actions().len() != 1
    {
        return Err(GovernanceValidationError::Shape);
    }
    let action = &pczt.ironwood().actions()[0];
    let output = action.output();
    let hotkey_receiver = *output
        .recipient()
        .as_ref()
        .ok_or(GovernanceValidationError::Witness)?;
    let recipient = Option::<orchard::Address>::from(orchard::Address::from_raw_address_bytes(
        &hotkey_receiver,
    ))
    .ok_or(GovernanceValidationError::Witness)?;
    let hotkey_address = orchard_only_address(policy.network, &recipient);
    if output.user_address().as_deref() != Some(hotkey_address.as_str()) {
        return Err(GovernanceValidationError::Witness);
    }
    let fvk = &context.account_context().orchard_fvk;
    if fvk.scope_for_address(&recipient).is_some() {
        return Err(GovernanceValidationError::Witness);
    }
    let bindings = witness
        .derive_bindings(fvk, &hotkey_receiver)
        .map_err(|_| GovernanceValidationError::Witness)?;
    for index in 0..super::NOTE_SLOTS {
        if bindings.commitments[..index].contains(&bindings.commitments[index])
            || bindings.nullifiers[..index].contains(&bindings.nullifiers[index])
        {
            return Err(GovernanceValidationError::Witness);
        }
    }
    let mut expected = Zeroizing::new([0; 512]);
    {
        let mut destination = &mut expected[..];
        write!(
                &mut destination,
                "I am authorizing this hotkey managed by my wallet to vote on {}.\nAmount: {}.{:08} ZEC.",
                witness.round_name,
                bindings.raw_value_zat / 100_000_000,
                bindings.raw_value_zat % 100_000_000
            )
            .map_err(|_| GovernanceValidationError::Witness)?;
    }
    let encrypted = matches!(output.enc_ciphertext(), EncCiphertext::Encrypted(_));
    if let EncCiphertext::MemoPlaintext(memo) = output.enc_ciphertext() {
        let actual = Zeroizing::new(memo.to_memo());
        if *actual != *expected {
            return Err(GovernanceValidationError::Witness);
        }
    }
    pczt.resolve_fields()
        .map_err(|_| GovernanceValidationError::Verification)?;
    let mut synthetic_fact = None;
    let pczt = Verifier::new(pczt)
        .with_ironwood::<String, _>(|bundle| {
            if bundle.flag_byte() != 0b111 {
                return Err(custom("governance flags"));
            }
            bundle.verify_cross_address_restriction()?;
            let action = bundle
                .actions()
                .first()
                .ok_or_else(|| custom("governance action"))?;
            let spend = action.spend();
            let output = action.output();
            if spend.dummy_sk().is_some()
                || spend.spend_auth_sig().is_some()
                || *spend.note_version() != NoteVersion::V3
                || *output.note_version() != NoteVersion::V3
                || spend.recipient().map(|r| r.to_raw_address_bytes())
                    != Some(fvk.address_at(0u32, Scope::External).to_raw_address_bytes())
                || spend.rho().map(|r| r.to_bytes()) != Some(bindings.rho)
            {
                return Err(custom("governance synthetic note"));
            }
            let path = spend
                .zip32_derivation()
                .as_ref()
                .ok_or_else(|| custom("governance derivation"))?;
            if path.seed_fingerprint() != export.seed_fingerprint.as_bytes()
                || path.derivation_path().as_slice()
                    != [
                        ChildIndex::hardened(32),
                        ChildIndex::hardened(coin_type(policy.network)),
                        ChildIndex::hardened(0),
                    ]
            {
                return Err(custom("governance derivation"));
            }
            let (magnitude, sign) = bundle.value_sum().magnitude_sign();
            let input = spend
                .value()
                .ok_or_else(|| custom("missing TX1 input value"))?;
            let output_value = output
                .value()
                .ok_or_else(|| custom("missing TX1 output value"))?;
            if super::tx1_balance(input.inner(), output_value.inner()) != Some(magnitude)
                || matches!(sign, Sign::Negative)
            {
                return Err(custom("governance balance"));
            }
            action
                .verify_cv_net()
                .map_err(|_| custom("governance value commitment"))?;
            output
                .verify_note_commitment(spend)
                .map_err(|_| custom("governance output commitment"))?;
            if encrypted {
                let memo = crate::spend::recover_output_memo(action)
                    .map_err(custom)?
                    .ok_or_else(|| custom("unrecoverable governance memo"))?;
                if *memo != *expected {
                    return Err(custom("governance memo"));
                }
            }
            spend
                .verify_nullifier(Some(fvk))
                .map_err(|_| custom("governance nullifier"))?;
            if spend
                .alpha()
                .is_some_and(|alpha| alpha.to_bytes() == [0; 32])
            {
                return Err(custom("zero spend randomizer"));
            }
            spend
                .verify_rk(Some(fvk))
                .map_err(|_| custom("governance randomized key"))?;
            let note = Option::<orchard::Note>::from(orchard::Note::from_parts(
                spend
                    .recipient()
                    .ok_or_else(|| custom("governance input recipient"))?,
                input,
                spend.rho().ok_or_else(|| custom("governance input rho"))?,
                spend
                    .rseed()
                    .ok_or_else(|| custom("governance input seed"))?,
                NoteVersion::V3,
            ))
            .ok_or_else(|| custom("governance input note"))?;
            synthetic_fact = Some((
                orchard::note::ExtractedNoteCommitment::from(note.commitment()).to_bytes(),
                spend.nullifier().to_bytes(),
            ));
            Ok(())
        })
        .map_err(|_| GovernanceValidationError::Verification)?
        .finish();
    let shielded_sighash = Signer::new(pczt.clone())
        .map_err(|_| GovernanceValidationError::Verification)?
        .shielded_sighash();
    let resolved = retain_resolved.then(|| Box::new(pczt.clone()));
    let effect_hash =
        transaction_effect_hash(pczt).map_err(|_| GovernanceValidationError::Verification)?;
    let review = GovernanceReview {
        request_id: *request.request_id.as_bytes(),
        request_digest: *request.request_digest.as_bytes(),
        network: policy.network.into(),
        account_commitment: *request.account_commitment.as_bytes(),
        consensus_branch_id: branch.into(),
        round_id: witness.round_id,
        round_name: witness.round_name.clone(),
        snapshot_height: witness.snapshot_height,
        raw_amount_zat: bindings.raw_value_zat,
        delegated_amount_zat: bindings.delegated_value_zat,
        ballot_count: bindings.ballots,
        hotkey_address,
        hotkey_receiver,
        effect_hash,
        shielded_sighash,
        context_digest,
    };
    let encoded = encode_review(&review, policy.max_review_protobuf_bytes)?;
    let mut hash = Sha256::new();
    hash.update(vault_protocol::hash_domains::VOTING_REVIEW);
    hash.update(encoded.as_slice());
    let review_hash = ReviewHash::new(hash.finalize().into());
    let (synthetic_commitment, synthetic_nullifier) =
        synthetic_fact.ok_or(GovernanceValidationError::Verification)?;
    Ok(ValidatedVotingDelegation {
        resolved,
        request: request.clone(),
        review,
        review_hash,
        bindings,
        policy,
        context_bytes,
        review_bytes: encoded.len(),
        synthetic_commitment,
        synthetic_nullifier,
    })
}

fn encode_review(
    r: &GovernanceReview,
    bound: usize,
) -> Result<Zeroizing<Vec<u8>>, GovernanceValidationError> {
    protobuf::encode(bound, |w| {
        w.bytes(1, b"voting_delegation")?;
        w.bytes(2, &r.request_id)?;
        w.bytes(3, &r.request_digest)?;
        w.uint(
            4,
            match r.network {
                ReviewNetwork::Mainnet => 1,
                ReviewNetwork::Testnet => 2,
            },
        )?;
        w.bytes(5, &r.account_commitment)?;
        w.uint(6, r.consensus_branch_id.into())?;
        w.bytes(7, &r.round_id)?;
        w.bytes(8, r.round_name.as_bytes())?;
        w.uint(9, r.snapshot_height.into())?;
        w.uint(10, r.raw_amount_zat)?;
        w.uint(11, r.delegated_amount_zat)?;
        w.uint(12, r.ballot_count)?;
        w.bytes(13, r.hotkey_address.as_bytes())?;
        w.bytes(14, &r.hotkey_receiver)?;
        w.bytes(15, &r.effect_hash)?;
        w.bytes(16, &r.shielded_sighash)?;
        w.bytes(17, &r.context_digest)?;
        w.bytes(18, b"all_proposals")?;
        w.uint(19, vault_protocol::PoolId::Ironwood as u64)?;
        w.uint(20, 0)
    })
    .map_err(|_| GovernanceValidationError::Resource)
}

impl From<GovernanceError> for GovernanceValidationError {
    fn from(_: GovernanceError) -> Self {
        Self::Context
    }
}

#[cfg(test)]
#[path = "validation_cleanup_tests.rs"]
mod cleanup_tests;
