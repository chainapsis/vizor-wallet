use vizor_vault_core::governance::{GovernanceValidationError, ValidatedVotingDelegation};

pub(crate) fn sign_revalidated(
    mut validated: ValidatedVotingDelegation,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<crate::spend::SignedSpend, GovernanceValidationError> {
    #[cfg(test)]
    crate::spend::observe_bundle_sign();
    let pczt = validated.take_revalidated_transaction()?;
    let signed = crate::spend::sign_shielded_actions(
        pczt,
        validated.shielded_sighash(),
        validated.required_signatures(),
        keys.authorizing_key(),
    )
    .map_err(|_| GovernanceValidationError::Verification)?;
    let signature =
        crate::spend::shielded_action_signature(&signed, &validated.required_signatures()[0])
            .map_err(|_| GovernanceValidationError::Verification)?;
    Ok(crate::spend::SignedSpend {
        #[cfg(test)]
        request_id: *validated.request_id(),
        #[cfg(test)]
        account_commitment: *validated.account_commitment(),
        #[cfg(test)]
        request_digest: *validated.request_digest(),
        #[cfg(test)]
        review_hash: *validated.review_hash(),
        signatures: vec![signature],
    })
}
