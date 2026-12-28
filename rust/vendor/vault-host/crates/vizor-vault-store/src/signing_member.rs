use vizor_vault_core::{
    governance::GovernanceValidationError,
    round_validation::ValidatedMember,
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningPurpose, SigningRoundPrepareError},
    spend::SpendError,
};

pub(crate) enum MemberError {
    Spend(SpendError),
    Voting(GovernanceValidationError),
    Validation(SigningRoundPrepareError),
}

impl MemberError {
    pub(crate) fn is_resource(&self) -> bool {
        match self {
            Self::Spend(error) => error.is_resource(),
            Self::Voting(error) => *error == GovernanceValidationError::Resource,
            Self::Validation(error) => *error == SigningRoundPrepareError::ResourceLimit,
        }
    }
}

pub(crate) fn revalidate(
    member: ValidatedMember,
    context: &SigningAccountContext,
    signing: &crate::native_vault::FreshVaultSigningContext,
) -> Result<RevalidatedSigningMember, MemberError> {
    let validated = match member.purpose() {
        SigningPurpose::Payment => return ExactPayment::check(member, context)?.bind(signing),
        SigningPurpose::VotingDelegation => {
            if !signing.verify_signing_account(context) {
                return Err(MemberError::Voting(GovernanceValidationError::Account));
            }
            member
                .revalidate_exact(context)
                .map_err(MemberError::Validation)?
        }
    };
    Ok(RevalidatedSigningMember { validated })
}

// No signing methods. The payment validator rechecks its own immutable
// account, request and review without consulting any secret.
pub(crate) struct ExactPayment(ValidatedMember);

impl ExactPayment {
    pub(crate) fn check(
        member: ValidatedMember,
        context: &SigningAccountContext,
    ) -> Result<Self, MemberError> {
        if member.as_payment().is_none() {
            return Err(MemberError::Spend(SpendError::ReviewBinding));
        }
        member
            .revalidate_exact(context)
            .map(Self)
            .map_err(MemberError::Validation)
    }

    pub(crate) fn bind(
        self,
        signing: &crate::native_vault::FreshVaultSigningContext,
    ) -> Result<RevalidatedSigningMember, MemberError> {
        let payment = self
            .0
            .as_payment()
            .ok_or(MemberError::Spend(SpendError::ReviewBinding))?;
        if !signing.verify_account(payment.account_context())
            || payment
                .transparent_context()
                .is_some_and(|t| !signing.verify_transparent_context(t))
        {
            return Err(MemberError::Spend(SpendError::SeedMismatch));
        }
        Ok(RevalidatedSigningMember { validated: self.0 })
    }
}

// This non-Clone owner exists only after exact validation and fresh native identity.
pub(crate) struct RevalidatedSigningMember {
    validated: ValidatedMember,
}

impl RevalidatedSigningMember {
    pub(crate) fn collect_sapling_scopes(
        &self,
        scopes: &mut std::collections::BTreeSet<crate::spend::SaplingKeyScope>,
    ) -> Result<(), MemberError> {
        scopes.extend(
            self.validated
                .sapling_scopes()
                .map_err(MemberError::Validation)?
                .into_iter()
                .map(crate::spend::SaplingKeyScope::from),
        );
        Ok(())
    }

    pub(crate) fn sign(
        self,
        keys: &crate::native_vault::PreparedOperationSigningKeys,
    ) -> Result<crate::spend::SignedSpend, MemberError> {
        match self.validated.into_payment() {
            Ok(payment) => {
                #[cfg(test)]
                crate::spend::observe_bundle_sign();
                crate::spend::sign_revalidated_spend_prepared(payment, keys)
                    .map_err(MemberError::Spend)
            }
            Err(member) => {
                let voting = member
                    .into_voting_delegation()
                    .map_err(|_| MemberError::Voting(GovernanceValidationError::Structure))?;
                crate::governance::sign_revalidated(voting, keys).map_err(MemberError::Voting)
            }
        }
    }

    pub(crate) fn coin_funded(&self) -> bool {
        self.validated.as_payment().is_some_and(|p| {
            p.is_v7()
                && (!p.review().quantum_safe_inputs.is_empty()
                    || !p.review().transparent_inputs.is_empty())
        })
    }

    /// A coin-funded v7 child needs the seed. All other members use prepared keys.
    pub(crate) fn sign_coins(
        self,
        proven: Option<&vizor_vault_core::bonsai::ProvenPqOwnKeys<'_>>,
        review: &vizor_vault_core::signing_round_verification::SigningRoundReview,
        approved: vizor_vault_core::signing_round_verification::SigningRoundReviewBinding,
        ordinal: usize,
    ) -> Result<MemberSigningState, vizor_vault_core::bonsai::PqError> {
        if !self.coin_funded() {
            return Ok(MemberSigningState::Pending(self));
        }
        let payment = self
            .validated
            .into_payment()
            .map_err(|_| vizor_vault_core::bonsai::PqError::Unsupported)?;
        let approval = review.approved_payment_member(approved, ordinal)?;
        proven
            .ok_or(vizor_vault_core::bonsai::PqError::NotOwned)?
            .sign_coin_member(payment, approval)
            .map(MemberSigningState::Signed)
    }

    pub(crate) fn collect_transparent_children(
        &self,
        children: &mut std::collections::BTreeSet<crate::transparent_inputs::TransparentChildId>,
    ) {
        if self.coin_funded() {
            return;
        }
        if let Some(payment) = self.validated.as_payment() {
            for input in &payment.review().transparent_inputs {
                children.insert(crate::transparent_inputs::TransparentChildId {
                    scope: input.scope,
                    child_index: input.child_index,
                    pubkey: input.pubkey,
                });
            }
        }
    }

    /// Own Quantum-Safe keys this member's inputs and outputs claim, for proof before signing.
    pub(crate) fn collect_pq_own_key_claims(
        &self,
        claims: &mut Vec<vizor_vault_core::bonsai::PqOwnKeyClaim>,
    ) {
        if let Some(payment) = self.validated.as_payment() {
            claims.extend_from_slice(payment.pq_own_key_claims());
        }
    }

    pub(crate) fn as_ref(&self) -> &ValidatedMember {
        &self.validated
    }
}

pub(crate) enum MemberSigningState {
    Pending(RevalidatedSigningMember),
    Signed(Vec<vizor_vault_protocol::ActionSignature>),
}
