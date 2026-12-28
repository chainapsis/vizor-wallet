//! Immutable validation data shared with the native store owner.
//!
//! These values carry no credential, read grant, approval or signing authority.

use std::collections::BTreeSet;

use vizor_vault_protocol::{
    ReviewHash, SaplingProofKeyScope, SigningRequest, signing_round::SigningRoundRequest,
};

use crate::{
    governance::ValidatedVotingDelegation,
    signing_account::SigningAccountContext,
    signing_member::{MemberError, SigningMemberRef, ValidatedSigningMember},
    signing_round_verification::{
        PreparedRoundState, SigningMemberReview, SigningPurpose, SigningRoundLimits,
        SigningRoundPrepareError, SigningRoundProjectionError, SigningRoundResponseProjection,
        SigningRoundReview, map_member_prepare_error,
    },
    spend::{SignatureLocation, SpendPolicy, ValidatedSpend},
};

/// One validator-owned member. Construction and its concrete variant stay private.
pub struct ValidatedMember {
    pub(crate) inner: ValidatedSigningMember,
}

impl ValidatedMember {
    pub(crate) fn validate(
        context: &SigningAccountContext,
        policy: SpendPolicy,
        request: &SigningRequest,
    ) -> Result<Self, MemberError> {
        Self::validate_for(
            context,
            policy,
            request,
            crate::spend::ValidationTarget::Review,
        )
    }

    pub(crate) fn validate_for(
        context: &SigningAccountContext,
        policy: SpendPolicy,
        request: &SigningRequest,
        target: crate::spend::ValidationTarget,
    ) -> Result<Self, MemberError> {
        ValidatedSigningMember::validate(context, policy, request, target)
            .map(|inner| Self { inner })
    }

    pub fn purpose(&self) -> SigningPurpose {
        self.inner.purpose()
    }

    pub fn review(&self) -> SigningMemberReview<'_> {
        self.inner.review()
    }

    pub fn review_hash(&self) -> &ReviewHash {
        self.inner.review_hash()
    }

    pub fn required_signatures(&self) -> &[SignatureLocation] {
        self.inner.required_signatures()
    }

    pub fn canonical_review_bytes(&self) -> Result<Vec<u8>, SigningRoundProjectionError> {
        self.inner
            .canonical_review_bytes()
            .map_err(|_| SigningRoundProjectionError::Protocol)
    }

    pub(crate) fn fact_count(&self) -> Option<usize> {
        self.inner.fact_count()
    }

    pub(crate) fn resource_bytes(&self) -> Option<usize> {
        self.inner.resource_bytes()
    }

    pub fn sapling_scopes(
        &self,
    ) -> Result<BTreeSet<SaplingProofKeyScope>, SigningRoundPrepareError> {
        self.inner
            .sapling_scopes()
            .map(|scopes| scopes.into_iter().map(|scope| scope.wire_scope()).collect())
            .map_err(map_member_prepare_error)
    }

    pub fn as_payment(&self) -> Option<&ValidatedSpend> {
        match &self.inner {
            ValidatedSigningMember::Payment(value) => Some(value),
            ValidatedSigningMember::VotingDelegation(_) => None,
        }
    }

    pub fn into_payment(self) -> Result<ValidatedSpend, Self> {
        match self.inner {
            ValidatedSigningMember::Payment(value) => Ok(*value),
            inner @ ValidatedSigningMember::VotingDelegation(_) => Err(Self { inner }),
        }
    }

    pub fn into_voting_delegation(self) -> Result<ValidatedVotingDelegation, Self> {
        match self.inner {
            inner @ ValidatedSigningMember::Payment(_) => Err(Self { inner }),
            ValidatedSigningMember::VotingDelegation(value) => Ok(*value),
        }
    }

    /// Rechecks only immutable transaction and review data, never native authority.
    pub fn revalidate_exact(
        self,
        context: &SigningAccountContext,
    ) -> Result<Self, SigningRoundPrepareError> {
        let inner = match self.inner {
            ValidatedSigningMember::Payment(value) => value
                .revalidate_exact()
                .map(|fresh| ValidatedSigningMember::Payment(Box::new(fresh)))
                .map_err(MemberError::Spend),
            ValidatedSigningMember::VotingDelegation(value) => value
                .revalidate_exact(context)
                .map(|fresh| ValidatedSigningMember::VotingDelegation(Box::new(fresh)))
                .map_err(MemberError::Voting),
        }
        .map_err(map_member_prepare_error)?;
        Ok(Self { inner })
    }

    pub(crate) fn verify_sapling_proof_keys(
        &self,
        keys: &[vizor_vault_protocol::ScopedSaplingProofKey],
    ) -> Result<(), MemberError> {
        self.inner.verify_sapling_proof_keys(keys)
    }

    pub(crate) fn verify_response(
        &mut self,
        response: &vizor_vault_protocol::SigningResponse,
    ) -> Result<(), MemberError> {
        self.inner.verify_response(response)
    }
}

impl<'a> From<&'a ValidatedMember> for SigningMemberRef<'a> {
    fn from(value: &'a ValidatedMember) -> Self {
        Self::from(&value.inner)
    }
}

/// Immutable facts for one independent request; no continuation authority.
pub struct ValidatedRound {
    state: PreparedRoundState,
}
pub type RoundParts = (
    SigningRoundRequest,
    Vec<ValidatedMember>,
    SigningRoundReview,
    SigningRoundLimits,
);
impl ValidatedRound {
    pub fn review(&self) -> &SigningRoundReview {
        &self.state.review
    }
    pub fn member_reviews(&self) -> impl ExactSizeIterator<Item = (u32, SigningMemberReview<'_>)> {
        self.state.member_reviews()
    }
    pub fn member_review_hashes(&self) -> impl ExactSizeIterator<Item = (u32, ReviewHash)> + '_ {
        self.state
            .members
            .iter()
            .zip(self.state.request.children())
            .map(|(m, c)| (c.ordinal(), *m.review_hash()))
    }
    pub fn members(&self) -> impl ExactSizeIterator<Item = (u32, &ValidatedMember)> {
        self.state
            .members
            .iter()
            .zip(self.state.request.children())
            .map(|(m, c)| (c.ordinal(), m))
    }
    pub fn response_projection(
        &self,
        fragment_data_bytes: usize,
    ) -> Result<SigningRoundResponseProjection, SigningRoundProjectionError> {
        self.state.response_projection(fragment_data_bytes)
    }
    pub fn into_parts(self) -> RoundParts {
        let PreparedRoundState {
            request,
            members,
            review,
            limits,
        } = self.state;
        (request, members, review, limits)
    }
}
pub fn prepare(
    context: &SigningAccountContext,
    policy: SpendPolicy,
    request: SigningRoundRequest,
    limits: SigningRoundLimits,
) -> Result<ValidatedRound, SigningRoundPrepareError> {
    crate::signing_round_verification::prepare_round(context, policy, request, limits, false)
        .map(|state| ValidatedRound { state })
}
pub fn recompute_candidate_review(
    request: &SigningRoundRequest,
    members: &[(u32, &ValidatedMember)],
    limits: &SigningRoundLimits,
) -> Result<SigningRoundReview, SigningRoundPrepareError> {
    let (facts, signatures, bytes) = members
        .iter()
        .try_fold((0usize, 0usize, 0usize), |(f, s, b), (_, m)| {
            Some((
                f.checked_add(m.fact_count()?)?,
                s.checked_add(m.required_signatures().len())?,
                b.checked_add(m.resource_bytes()?)?,
            ))
        })
        .ok_or(SigningRoundPrepareError::Arithmetic)?;
    if facts > limits.max_facts
        || signatures > limits.max_signatures
        || signatures > vizor_vault_protocol::MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES
        || bytes > limits.max_review_bytes
    {
        return Err(SigningRoundPrepareError::ResourceLimit);
    }
    let mut refs = Vec::new();
    refs.try_reserve_exact(members.len())
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    refs.extend(
        members
            .iter()
            .map(|(i, m)| (*i, SigningMemberRef::from(*m))),
    );
    crate::signing_round_verification::compute_candidate_review(request, &refs, limits)
}

#[cfg(test)]
#[path = "round_validation_tests.rs"]
mod tests;
