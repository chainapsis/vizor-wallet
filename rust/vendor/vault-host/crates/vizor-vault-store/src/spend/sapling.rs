use super::*;
use sapling::zip32::DiversifiableFullViewingKey;
use vizor_vault_core::verified_facts::VerifiedShieldedInputFact;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum SaplingKeyScope {
    External,
    Internal,
}

impl SaplingKeyScope {
    pub(crate) fn wire_scope(self) -> vizor_vault_protocol::SaplingProofKeyScope {
        match self {
            Self::External => vizor_vault_protocol::SaplingProofKeyScope::External,
            Self::Internal => vizor_vault_protocol::SaplingProofKeyScope::Internal,
        }
    }
}

impl From<vizor_vault_protocol::SaplingProofKeyScope> for SaplingKeyScope {
    fn from(value: vizor_vault_protocol::SaplingProofKeyScope) -> Self {
        match value {
            vizor_vault_protocol::SaplingProofKeyScope::External => Self::External,
            vizor_vault_protocol::SaplingProofKeyScope::Internal => Self::Internal,
        }
    }
}

fn fact_scope(
    validated: &ValidatedSpend,
    fact: &VerifiedShieldedInputFact,
) -> Result<SaplingKeyScope, SpendError> {
    let address =
        sapling::PaymentAddress::from_bytes(fact.recipient()).ok_or(SpendError::ReviewBinding)?;
    match scope_for_address(validated.account_context().sapling_dfvk(), &address) {
        Some(zip32::Scope::External) => Ok(SaplingKeyScope::External),
        Some(zip32::Scope::Internal) => Ok(SaplingKeyScope::Internal),
        None => Err(SpendError::ReviewBinding),
    }
}

fn scope_for_address(
    key: &DiversifiableFullViewingKey,
    address: &sapling::PaymentAddress,
) -> Option<zip32::Scope> {
    let diversifier = *address.diversifier();
    if key.diversified_address(diversifier).as_ref() == Some(address) {
        Some(zip32::Scope::External)
    } else if key.diversified_change_address(diversifier).as_ref() == Some(address) {
        Some(zip32::Scope::Internal)
    } else {
        None
    }
}

pub(super) fn sign_prepared(
    pczt: Pczt,
    validated: &ValidatedSpend,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<(Pczt, Vec<ActionSignature>), SpendError> {
    let scopes: BTreeSet<_> = validated
        .sapling_scopes()?
        .into_iter()
        .map(SaplingKeyScope::from)
        .collect();
    if scopes.is_empty() {
        return Ok((pczt, Vec::new()));
    }
    // Reconstruct at most one dependency object per required scope per member;
    // ZIP 32 derivation happened once in the fresh round's preparation phase.
    let external = scopes
        .contains(&SaplingKeyScope::External)
        .then(|| keys.sapling_expanded_key(SaplingKeyScope::External))
        .transpose()
        .map_err(|_| SpendError::SeedMismatch)?;
    let internal = scopes
        .contains(&SaplingKeyScope::Internal)
        .then(|| keys.sapling_expanded_key(SaplingKeyScope::Internal))
        .transpose()
        .map_err(|_| SpendError::SeedMismatch)?;
    let internal_fvk = validated.account_context().sapling_dfvk().to_internal_fvk();
    let mut signatures = Vec::with_capacity(validated.required_signatures().len());
    let signed = pczt::roles::low_level_signer::Signer::new(pczt)
        .sign_sapling_with::<SpendError, _>(|_, bundle, _| {
            for fact in validated
                .verified_facts()
                .shielded_inputs()
                .iter()
                .filter(|fact| fact.pool() == ReviewPool::Sapling)
            {
                let (key, expected) = match fact_scope(validated, fact)? {
                    SaplingKeyScope::External => (
                        external.as_ref(),
                        validated.account_context().sapling_dfvk().fvk(),
                    ),
                    SaplingKeyScope::Internal => (internal.as_ref(), &internal_fvk),
                };
                let key = key.ok_or(SpendError::SeedMismatch)?.as_ref();
                if sapling::keys::FullViewingKey::from_expanded_spending_key(key) != *expected {
                    return Err(SpendError::SeedMismatch);
                }
                let spend = bundle
                    .spends_mut()
                    .get_mut(fact.action_index() as usize)
                    .ok_or(SpendError::ReviewBinding)?;
                if spend.proof_generation_key().is_some() || spend.spend_auth_sig().is_some() {
                    return Err(SpendError::ReviewBinding);
                }
                // The fresh all-member FVK validation barrier ran before keys
                // were prepared. This existing primitive checks the original
                // randomized key; it does not need PGK insertion or redaction.
                spend
                    .sign(
                        validated.review().shielded_sighash,
                        &key.ask,
                        getrandom::rand_core::UnwrapErr(getrandom::SysRng),
                    )
                    .map_err(|_| SpendError::Signing("Sapling spend signing failed".to_owned()))?;
                let signature = spend
                    .spend_auth_sig()
                    .as_ref()
                    .ok_or(SpendError::ReviewBinding)?;
                spend
                    .rk()
                    .verify(&validated.review().shielded_sighash, signature)
                    .map_err(|_| {
                        SpendError::Signing("Sapling signature verification failed".to_owned())
                    })?;
                signatures.push(ActionSignature {
                    pool: PoolId::Sapling,
                    action_index: fact.action_index(),
                    signature: <[u8; 64]>::from(*signature).into(),
                });
            }
            Ok(())
        })?
        .finish();
    Ok((signed, signatures))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::spend::{revalidate_bundle_member_with_context, validate_fixture_member};
    use pczt::roles::{signer::Signer, verifier::Verifier};
    use vizor_vault_core::{
        AccountContext, NetworkId,
        spend::{SpendPolicy, SpendScope},
    };
    use vizor_vault_protocol::{RequestId, SigningRequest};
    use zcash_primitives::transaction::txid::{TxIdDigester, to_txid};
    use zeroize::Zeroizing;

    fn transaction_effect_hash(pczt: Pczt) -> [u8; 32] {
        let effects = pczt.into_effects().unwrap();
        let parts = effects.digest(TxIdDigester);
        *to_txid(effects.version(), effects.consensus_branch_id(), &parts).as_ref()
    }

    // Public deterministic test input, never a production randomness source.
    struct FixtureRng;

    impl getrandom::rand_core::TryRng for FixtureRng {
        type Error = core::convert::Infallible;

        fn try_next_u32(&mut self) -> Result<u32, Self::Error> {
            Ok(u32::from_le_bytes([0x5a; 4]))
        }

        fn try_next_u64(&mut self) -> Result<u64, Self::Error> {
            Ok(u64::from_le_bytes([0x5a; 8]))
        }

        fn try_fill_bytes(&mut self, bytes: &mut [u8]) -> Result<(), Self::Error> {
            bytes.fill(0x5a);
            Ok(())
        }
    }

    impl getrandom::rand_core::TryCryptoRng for FixtureRng {}

    fn sign_fixture_with_key(
        pczt: Pczt,
        sighash: [u8; 32],
        ask: &sapling::keys::SpendAuthorizingKey,
    ) -> Pczt {
        pczt::roles::low_level_signer::Signer::new(pczt)
            .sign_sapling_with::<SpendError, _>(|_, bundle, _| {
                for spend in bundle.spends_mut() {
                    spend.sign(sighash, ask, FixtureRng).unwrap();
                    spend
                        .rk()
                        .verify(&sighash, spend.spend_auth_sig().as_ref().unwrap())
                        .unwrap();
                }
                Ok(())
            })
            .unwrap()
            .finish()
    }

    #[test]
    fn signing_changes_only_sapling_signatures_and_requires_the_prepared_scope() {
        use crate::native_vault::{FreshVaultSigningContext, VaultDraft};
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/sapling-owned-migration");
        let mut words = [0; 24];
        words[23] = 102;
        for (network, label) in [
            (NetworkId::Mainnet, "mainnet"),
            (NetworkId::Testnet, "testnet"),
        ] {
            for scope in ["external", "internal"] {
                let material = VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap();
                let export = material.account_export().unwrap();
                let account = AccountContext::from_account_export(&export).unwrap();
                let bytes =
                    std::fs::read(root.join(format!("{label}-{scope}/signer.pczt"))).unwrap();
                let request = SigningRequest::new(
                    RequestId::new([0x7b; 32]),
                    network,
                    export.account_commitment,
                    bytes.clone(),
                )
                .unwrap();
                let validated = validate_fixture_member(
                    SpendPolicy::provisional(network),
                    &request,
                    &account,
                    SpendScope::Single,
                )
                .unwrap();
                let mut fresh = FreshVaultSigningContext::from_material(material, None).unwrap();
                let member = revalidate_bundle_member_with_context(validated, &fresh).unwrap();
                let keys = fresh
                    .prepare_signing_keys(
                        BTreeSet::new(),
                        member
                            .validated()
                            .sapling_scopes()
                            .unwrap()
                            .into_iter()
                            .map(SaplingKeyScope::from)
                            .collect(),
                    )
                    .unwrap();
                let mut original = Pczt::parse(&bytes).unwrap();
                original.resolve_fields().unwrap();
                let exact = original.clone().serialize().unwrap();
                let seed =
                    Zeroizing::new(bip39::Mnemonic::from_entropy(&[0; 32]).unwrap().to_seed(""));
                let baseline = zcash_keys::keys::sapling::spending_key(
                    seed.as_slice(),
                    crate::coin_type(network),
                    zip32::AccountId::ZERO,
                );
                let (baseline, key_scope) = match scope {
                    "external" => (baseline.expsk, SaplingKeyScope::External),
                    "internal" => (baseline.derive_internal().expsk, SaplingKeyScope::Internal),
                    _ => unreachable!(),
                };
                let slotted = keys.sapling_expanded_key(key_scope).unwrap();
                assert_eq!(slotted.as_ref().to_bytes(), baseline.to_bytes());
                let baseline_signed = sign_fixture_with_key(
                    original.clone(),
                    member.validated().review().shielded_sighash,
                    &baseline.ask,
                );
                let slotted_signed = sign_fixture_with_key(
                    original.clone(),
                    member.validated().review().shielded_sighash,
                    &slotted.as_ref().ask,
                );
                assert_eq!(
                    baseline_signed.serialize().unwrap(),
                    slotted_signed.serialize().unwrap(),
                    "slot ownership preserves exact signatures with the same test randomness"
                );
                let (signed, signatures) =
                    sign_prepared(original, member.validated(), &keys).unwrap();
                assert_eq!(signatures.len(), 1);
                assert_eq!(
                    Signer::new(signed.clone()).unwrap().shielded_sighash(),
                    member.validated().review().shielded_sighash
                );
                assert_eq!(
                    transaction_effect_hash(signed.clone()),
                    member.validated().review().effect_hash
                );
                let checked = Verifier::new(signed)
                    .with_sapling::<(), _>(|bundle| {
                        assert!(bundle.spends()[0].proof_generation_key().is_none());
                        assert!(bundle.spends()[0].spend_auth_sig().is_some());
                        Ok(())
                    })
                    .unwrap()
                    .finish();
                let stripped = pczt::roles::redactor::Redactor::new(checked)
                    .redact_sapling_with(|mut bundle| {
                        bundle.redact_spends(|mut spend| spend.clear_spend_auth_sig());
                    })
                    .finish();
                assert_eq!(
                    stripped.serialize().unwrap(),
                    exact,
                    "no note field or proof key was inserted/redacted"
                );

                let material = VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap();
                let mut fresh = FreshVaultSigningContext::from_material(material, None).unwrap();
                let missing = fresh
                    .prepare_signing_keys(BTreeSet::new(), BTreeSet::new())
                    .unwrap();
                assert_eq!(
                    sign_prepared(Pczt::parse(&bytes).unwrap(), member.validated(), &missing)
                        .err()
                        .unwrap(),
                    SpendError::SeedMismatch
                );
            }
        }
    }
}
