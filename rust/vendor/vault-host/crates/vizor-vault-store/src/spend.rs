use std::collections::BTreeSet;

use orchard::keys::SpendAuthorizingKey;
use pczt::{Pczt, roles::signer::Signer};
use vizor_vault_core::spend::{ReviewPool, SignatureLocation, SpendError, ValidatedSpend};
use vizor_vault_protocol::{ActionSignature, PoolId};
#[cfg(test)]
use vizor_vault_protocol::{RequestDigest, RequestId, ReviewHash, SigningResponse};

#[cfg(test)]
use crate::inline_key_slot::InlineKeySlot;
use crate::transparent_inputs::sign_transparent_inputs_prepared;
#[cfg(test)]
use crate::{derive_matching_spending_key, transparent_inputs::sign_transparent_inputs};

#[path = "spend/sapling.rs"]
mod sapling_spend;
pub(crate) use sapling_spend::SaplingKeyScope;

#[cfg(test)]
pub(crate) fn sign_fixture_member(
    validated: ValidatedSpend,
    seed: &[u8],
) -> Result<SigningResponse, SpendError> {
    if validated
        .required_signatures()
        .iter()
        .any(|location| location.pool == ReviewPool::Sapling)
    {
        return Err(SpendError::WrongRequestProfile);
    }
    let validated = validated.revalidate_exact()?;
    let signed = sign_revalidated_spend(validated, seed)?;
    SigningResponse::new(
        signed.request_id,
        signed.account_commitment,
        signed.request_digest,
        signed.review_hash,
        signed.signatures,
    )
    .map_err(|e| SpendError::Protocol(e.to_string()))
}

pub(crate) struct SignedSpend {
    #[cfg(test)]
    pub(crate) request_id: RequestId,
    #[cfg(test)]
    pub(crate) account_commitment: vizor_vault_protocol::AccountCommitment,
    #[cfg(test)]
    pub(crate) request_digest: RequestDigest,
    #[cfg(test)]
    pub(crate) review_hash: ReviewHash,
    pub(crate) signatures: Vec<ActionSignature>,
}

pub(crate) fn sign_revalidated_spend_prepared(
    mut validated: ValidatedSpend,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<SignedSpend, SpendError> {
    use vizor_vault_core::spend::RevalidatedTransaction;
    let ask = keys.authorizing_key();
    let pczt = match validated.take_revalidated_transaction()? {
        RevalidatedTransaction::Legacy(pczt) => *pczt,
        RevalidatedTransaction::V7(pczt) => return sign_v7_spend(validated, ask, *pczt),
    };
    let transparent_signatures = match validated.transparent_context() {
        Some(context) => sign_transparent_inputs_prepared(
            validated.account_context().network(),
            &pczt,
            context,
            validated.account_context(),
            &validated.review().transparent_inputs,
            keys,
        )?,
        None => Vec::new(),
    };
    let (pczt, sapling_signatures) = sapling_spend::sign_prepared(pczt, &validated, keys)?;
    finish_revalidated_spend(
        validated,
        pczt,
        ask,
        transparent_signatures,
        sapling_signatures,
    )
}

#[cfg(test)]
pub(crate) fn observe_bundle_sign() {
    BUNDLE_SIGN_OBSERVER.with(|count| count.set(count.get() + 1));
}

#[cfg(test)]
std::thread_local! {
    static BUNDLE_SIGN_OBSERVER: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
pub(crate) fn reset_bundle_sign_observer() {
    BUNDLE_SIGN_OBSERVER.with(|count| count.set(0));
}

#[cfg(test)]
pub(crate) fn bundle_sign_observer() -> usize {
    BUNDLE_SIGN_OBSERVER.with(std::cell::Cell::get)
}

#[cfg(test)]
fn sign_revalidated_spend(
    validated: ValidatedSpend,
    seed: &[u8],
) -> Result<SignedSpend, SpendError> {
    let ask = {
        let sk = derive_matching_spending_key(validated.account_context(), seed)
            .map_err(|_| SpendError::SeedMismatch)?;
        InlineKeySlot::new(SpendAuthorizingKey::from(sk.as_ref()))
    };
    let mut pczt =
        Pczt::parse(validated.pczt()).map_err(|e| SpendError::Parse(format!("{e:?}")))?;
    pczt.resolve_fields()
        .map_err(|e| SpendError::InvalidCommitment(format!("field resolution: {e}")))?;
    let transparent_signatures = match validated.transparent_context() {
        Some(context) => sign_transparent_inputs(
            validated.account_context().network(),
            &pczt,
            context,
            validated.account_context(),
            &validated.review().transparent_inputs,
            seed,
        )?,
        None => Vec::new(),
    };
    finish_revalidated_spend(
        validated,
        pczt,
        ask.as_ref(),
        transparent_signatures,
        Vec::new(),
    )
}

/// Signs each required Ironwood action of a revalidated version 7 member over its own
/// digest, and verifies every signature against the original request before any
/// leaves. The caller proved each claimed own Quantum-Safe key beforehand.
fn sign_v7_spend(
    validated: ValidatedSpend,
    ask: &SpendAuthorizingKey,
    mut pczt: pczt::v3::Pczt,
) -> Result<SignedSpend, SpendError> {
    let mut bundle = pczt
        .ironwood_bundle()
        .map_err(|error| SpendError::Parse(format!("{error:?}")))?
        .ok_or(SpendError::UnsupportedInputPool)?;
    let mut signatures = Vec::with_capacity(validated.required_signatures().len());
    for location in validated.required_signatures() {
        if location.pool != ReviewPool::Ironwood {
            return Err(SpendError::UnsupportedInputPool);
        }
        let index = location.action_index as usize;
        let digest = pczt
            .ironwood_sighash(index)
            .map_err(|error| SpendError::Signing(format!("{error:?}")))?;
        let action = bundle
            .actions_mut()
            .get_mut(index)
            .ok_or(SpendError::MissingSignature {
                pool: location.pool,
                action_index: location.action_index,
            })?;
        action
            .sign(
                digest,
                ask,
                getrandom::rand_core::UnwrapErr(getrandom::SysRng),
            )
            .map_err(|error| SpendError::Signing(format!("{error:?}")))?;
        let signature: [u8; 64] = action
            .spend()
            .spend_auth_sig()
            .as_ref()
            .map(Into::into)
            .ok_or(SpendError::MissingSignature {
                pool: location.pool,
                action_index: location.action_index,
            })?;
        // Upstream rechecks the signature against the original request's digest.
        pczt.apply_ironwood_signature(index, signature)
            .map_err(|error| SpendError::Signing(format!("{error:?}")))?;
        signatures.push(ActionSignature {
            pool: PoolId::Ironwood,
            action_index: location.action_index,
            signature: signature.into(),
        });
    }
    Ok(SignedSpend {
        #[cfg(test)]
        request_id: *validated.request_id(),
        #[cfg(test)]
        account_commitment: validated.account_context().account_commitment(),
        #[cfg(test)]
        request_digest: *validated.request_digest(),
        #[cfg(test)]
        review_hash: *validated.review_hash(),
        signatures,
    })
}

fn finish_revalidated_spend(
    validated: ValidatedSpend,
    pczt: Pczt,
    ask: &SpendAuthorizingKey,
    transparent_signatures: Vec<vizor_vault_core::transparent_inputs::TransparentInputSignature>,
    sapling_signatures: Vec<ActionSignature>,
) -> Result<SignedSpend, SpendError> {
    let other_required: Vec<_> = validated
        .review()
        .required_signatures
        .iter()
        .filter(|location| location.pool != ReviewPool::Sapling)
        .cloned()
        .collect();
    let expected_sapling = validated.review().required_signatures.len() - other_required.len();
    if sapling_signatures.len() != expected_sapling {
        return Err(SpendError::WrongRequestProfile);
    }
    let signed = sign_shielded_actions(pczt, validated.shielded_sighash(), &other_required, ask)?;
    let mut signatures = Vec::with_capacity(validated.review().required_signatures.len());
    for location in &validated.review().required_signatures {
        let signature = if location.pool == ReviewPool::Transparent {
            let signature = transparent_signatures
                .iter()
                .find(|signature| signature.action_index == location.action_index)
                .ok_or(SpendError::MissingSignature {
                    pool: location.pool,
                    action_index: location.action_index,
                })?;
            ActionSignature {
                pool: PoolId::Transparent,
                action_index: location.action_index,
                signature: signature.signature.into(),
            }
        } else if location.pool == ReviewPool::Sapling {
            sapling_signatures
                .iter()
                .find(|signature| signature.action_index == location.action_index)
                .ok_or(SpendError::MissingSignature {
                    pool: location.pool,
                    action_index: location.action_index,
                })?
                .clone()
        } else {
            shielded_action_signature(&signed, location)?
        };
        signatures.push(signature);
    }

    Ok(SignedSpend {
        #[cfg(test)]
        request_id: *validated.request_id(),
        #[cfg(test)]
        account_commitment: validated.account_context().account_commitment(),
        #[cfg(test)]
        request_digest: *validated.request_digest(),
        #[cfg(test)]
        review_hash: *validated.review_hash(),
        signatures,
    })
}

/// Shared signing primitive for already fully revalidated member purposes.
/// Admission and fresh selected-account verification remain with the owner.
pub(crate) fn sign_shielded_actions(
    pczt: Pczt,
    reviewed_sighash: &[u8; 32],
    required: &[SignatureLocation],
    ask: &SpendAuthorizingKey,
) -> Result<Pczt, SpendError> {
    let signer = Signer::new(pczt).map_err(|e| SpendError::Signing(format!("{e:?}")))?;
    if signer.shielded_sighash() != *reviewed_sighash {
        return Err(SpendError::ReviewBinding);
    }
    if required
        .iter()
        .any(|location| matches!(location.pool, ReviewPool::Sapling | ReviewPool::QuantumSafe))
    {
        return Err(SpendError::UnsupportedInputPool);
    }
    // Fresh account validation already checked the note, nullifier and rk.
    // Keep padding signatures intact and sign only the reviewed locations.
    let sign = |pool: ReviewPool, bundle: &mut orchard::pczt::Bundle| {
        for location in required.iter().filter(|location| location.pool == pool) {
            let action = bundle
                .actions_mut()
                .get_mut(location.action_index as usize)
                .ok_or(SpendError::ReviewBinding)?;
            if action.spend().spend_auth_sig().is_some() {
                return Err(SpendError::ReviewBinding);
            }
            action
                .sign(
                    *reviewed_sighash,
                    ask,
                    getrandom::rand_core::UnwrapErr(getrandom::SysRng),
                )
                .map_err(|_| SpendError::Signing("shielded signing failed".to_owned()))?;
        }
        Ok::<_, SpendError>(())
    };
    let mut signer = pczt::roles::low_level_signer::Signer::new(signer.finish());
    if required.iter().any(|l| l.pool == ReviewPool::Orchard) {
        signer = signer.sign_orchard_with(|_, bundle, _| sign(ReviewPool::Orchard, bundle))?;
    }
    if required.iter().any(|l| l.pool == ReviewPool::Ironwood) {
        signer = signer.sign_ironwood_with(|_, bundle, _| sign(ReviewPool::Ironwood, bundle))?;
    }
    Ok(signer.finish())
}

pub(crate) fn shielded_action_signature(
    signed: &Pczt,
    location: &SignatureLocation,
) -> Result<ActionSignature, SpendError> {
    let bundle = match location.pool {
        ReviewPool::Orchard => signed.orchard(),
        ReviewPool::Ironwood => signed.ironwood(),
        _ => return Err(SpendError::UnsupportedInputPool),
    };
    let signature = bundle
        .actions()
        .get(location.action_index as usize)
        .and_then(|action| *action.spend().spend_auth_sig())
        .ok_or(SpendError::MissingSignature {
            pool: location.pool,
            action_index: location.action_index,
        })?;
    Ok(ActionSignature {
        pool: location.pool.into(),
        action_index: location.action_index,
        signature: signature.into(),
    })
}

#[cfg(test)]
mod tests;

#[cfg(test)]
pub(crate) fn validate_fixture_member(
    policy: vizor_vault_core::spend::SpendPolicy,
    request: &vizor_vault_protocol::SigningRequest,
    account: &vizor_vault_core::AccountContext,
    scope: vizor_vault_core::spend::SpendScope,
) -> Result<ValidatedSpend, SpendError> {
    for label in [
        "payment",
        "foreign-payment",
        "address",
        "foreign-address",
        "passphrase-base",
        "passphrase-hidden",
        "native-payment",
    ] {
        let export = crate::public_test_contexts::export(account.network(), label);
        if export.account_commitment == account.account_commitment() {
            return vizor_vault_core::signing_account::SigningAccountContext::from_account_export(
                &export,
            )
            .map_err(|error| SpendError::TransparentInput(error.to_string()))?
            .validate_member(policy, request, scope);
        }
    }
    Err(SpendError::TransparentInput(
        "fixture requires a complete account export".to_owned(),
    ))
}

#[cfg(test)]
pub(crate) struct RevalidatedBundleMember {
    validated: ValidatedSpend,
}
#[cfg(test)]
impl RevalidatedBundleMember {
    pub(crate) fn validated(&self) -> &ValidatedSpend {
        &self.validated
    }
}
#[cfg(test)]
pub(crate) fn revalidate_bundle_member_with_context(
    validated: ValidatedSpend,
    context: &crate::native_vault::FreshVaultSigningContext,
) -> Result<RevalidatedBundleMember, SpendError> {
    let fresh = validated.revalidate_exact()?;
    if !context.verify_account(fresh.account_context()) {
        return Err(SpendError::SeedMismatch);
    }
    if let Some(transparent) = fresh.transparent_context()
        && !context.verify_transparent_context(transparent)
    {
        return Err(SpendError::SeedMismatch);
    }
    Ok(RevalidatedBundleMember { validated: fresh })
}

#[cfg(test)]
pub(crate) fn sign_revalidated_bundle_member_with_keys(
    member: RevalidatedBundleMember,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<SignedSpend, SpendError> {
    observe_bundle_sign();
    sign_revalidated_spend_prepared(member.validated, keys)
}
