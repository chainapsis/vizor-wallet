//! Internal purpose union for the existing ordered signing-round owner.

use crate::{
    bounded::{self, PcztPurpose},
    governance::{
        GovernanceReview, GovernanceValidationError, ValidatedVotingDelegation, validate_delegation,
    },
    signing_account::SigningAccountContext,
    spend::{
        SignatureLocation, SpendError, SpendPolicy, SpendReview, SpendScope, ValidatedSpend,
        ValidationTarget,
    },
};
use vizor_vault_protocol::{ReviewHash, SigningRequest, SigningResponse};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningPurpose {
    Payment,
    VotingDelegation,
}

/// Public display facts only. Neither variant grants signing authority.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningMemberReview<'a> {
    Payment(&'a SpendReview),
    VotingDelegation(&'a GovernanceReview),
}

impl<'a> SigningMemberReview<'a> {
    pub fn payment(self) -> Option<&'a SpendReview> {
        match self {
            Self::Payment(review) => Some(review),
            Self::VotingDelegation(_) => None,
        }
    }
    pub fn voting_delegation(self) -> Option<&'a GovernanceReview> {
        match self {
            Self::VotingDelegation(review) => Some(review),
            Self::Payment(_) => None,
        }
    }
}

pub(crate) enum ValidatedSigningMember {
    Payment(Box<ValidatedSpend>),
    VotingDelegation(Box<ValidatedVotingDelegation>),
}

pub(crate) enum MemberError {
    Spend(SpendError),
    Voting(GovernanceValidationError),
}
impl MemberError {
    pub(crate) fn is_resource(&self) -> bool {
        match self {
            Self::Spend(error) => error.is_resource(),
            Self::Voting(error) => *error == GovernanceValidationError::Resource,
        }
    }
}

impl ValidatedSigningMember {
    pub(crate) fn sapling_scopes(
        &self,
    ) -> Result<std::collections::BTreeSet<crate::spend::SaplingKeyScope>, MemberError> {
        match self {
            Self::Payment(value) => value.sapling_key_scopes().map_err(MemberError::Spend),
            Self::VotingDelegation(_) => Ok(std::collections::BTreeSet::new()),
        }
    }
    pub(crate) fn verify_sapling_proof_keys(
        &self,
        keys: &[vizor_vault_protocol::ScopedSaplingProofKey],
    ) -> Result<(), MemberError> {
        match self {
            Self::Payment(value) => value
                .verify_sapling_proof_keys(keys)
                .map_err(MemberError::Spend),
            Self::VotingDelegation(_) if keys.is_empty() => Ok(()),
            Self::VotingDelegation(_) => {
                Err(MemberError::Voting(GovernanceValidationError::Structure))
            }
        }
    }
    pub(crate) fn validate(
        context: &SigningAccountContext,
        policy: SpendPolicy,
        request: &SigningRequest,
        target: ValidationTarget,
    ) -> Result<Self, MemberError> {
        let inspected =
            bounded::inspect(request.pczt(), policy.max_signer_pczt_bytes).map_err(|error| {
                MemberError::Voting(match error {
                    crate::Error::PcztTooLarge | crate::Error::CollectionTooLarge => {
                        GovernanceValidationError::Resource
                    }
                    _ => GovernanceValidationError::Structure,
                })
            })?;
        match inspected.purpose {
            PcztPurpose::Payment => crate::spend::validate_spend_with_transparent_context(
                policy,
                request,
                context.account_context(),
                context.transparent_context(),
                SpendScope::Single,
                target,
                Some(inspected),
            )
            .map(|value| Self::Payment(Box::new(value)))
            .map_err(MemberError::Spend),
            PcztPurpose::Governance => validate_delegation(context, policy, request)
                .map(|value| Self::VotingDelegation(Box::new(value)))
                .map_err(MemberError::Voting),
        }
    }
    pub(crate) fn purpose(&self) -> SigningPurpose {
        match self {
            Self::Payment(_) => SigningPurpose::Payment,
            Self::VotingDelegation(_) => SigningPurpose::VotingDelegation,
        }
    }
    pub(crate) fn review(&self) -> SigningMemberReview<'_> {
        match self {
            Self::Payment(value) => SigningMemberReview::Payment(value.review()),
            Self::VotingDelegation(value) => SigningMemberReview::VotingDelegation(value.review()),
        }
    }

    pub(crate) fn review_hash(&self) -> &ReviewHash {
        match self {
            Self::Payment(value) => value.review_hash(),
            Self::VotingDelegation(value) => value.review_hash(),
        }
    }

    pub(crate) fn required_signatures(&self) -> &[SignatureLocation] {
        match self {
            Self::Payment(value) => value.required_signatures(),
            Self::VotingDelegation(value) => value.required_signatures(),
        }
    }
    pub(crate) fn canonical_review_bytes(&self) -> Result<Vec<u8>, MemberError> {
        match self {
            Self::Payment(value) => value.canonical_review_bytes().map_err(MemberError::Spend),
            Self::VotingDelegation(value) => {
                value.canonical_review_bytes().map_err(MemberError::Voting)
            }
        }
    }
    pub(crate) fn fact_count(&self) -> Option<usize> {
        match self {
            Self::Payment(value) => {
                let facts = value.verified_facts();
                facts
                    .shielded_inputs()
                    .len()
                    .checked_add(facts.shielded_outputs().len())?
                    .checked_add(facts.transparent_inputs().len())?
                    .checked_add(value.review().quantum_safe_inputs.len())?
                    .checked_add(facts.transparent_outputs().len())
            }
            // Five reconstructed note pairs, the nominal spend/output and its context.
            Self::VotingDelegation(_) => Some(crate::governance::NOTE_SLOTS + 3),
        }
    }
    pub(crate) fn resource_bytes(&self) -> Option<usize> {
        let (review, additional) = match self {
            Self::Payment(value) => (
                value.review().resource_usage.review_protobuf_bytes as usize,
                value
                    .verified_facts()
                    .transparent_outputs()
                    .iter()
                    .try_fold(0usize, |total, output| {
                        total.checked_add(output.script_pubkey.len())
                    })?,
            ),
            Self::VotingDelegation(value) => (value.review_bytes(), value.context_bytes()),
        };
        review
            .checked_add(additional)?
            .checked_add(164)?
            .checked_add(self.required_signatures().len().checked_mul(5)?)
    }
    pub(crate) fn verify_response(
        &mut self,
        response: &SigningResponse,
    ) -> Result<(), MemberError> {
        match self {
            Self::Payment(value) => value.verify_response(response).map_err(MemberError::Spend),
            Self::VotingDelegation(value) => {
                value.verify_response(response).map_err(MemberError::Voting)
            }
        }
    }
    #[cfg(test)]
    pub(crate) fn invalidate_review_hash_for_test(&mut self) {
        match self {
            Self::Payment(value) => value.invalidate_review_hash_for_test(),
            Self::VotingDelegation(value) => value.invalidate_review_hash_for_test(),
        }
    }
}

#[derive(Clone, Copy)]
pub(crate) enum SigningMemberRef<'a> {
    Payment(&'a ValidatedSpend),
    VotingDelegation(&'a ValidatedVotingDelegation),
}
impl<'a> From<&'a ValidatedSigningMember> for SigningMemberRef<'a> {
    fn from(value: &'a ValidatedSigningMember) -> Self {
        match value {
            ValidatedSigningMember::Payment(value) => Self::Payment(value),
            ValidatedSigningMember::VotingDelegation(value) => Self::VotingDelegation(value),
        }
    }
}
