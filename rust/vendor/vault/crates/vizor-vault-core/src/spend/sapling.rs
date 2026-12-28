//! Keyless Sapling input, change and payment facts.

use super::*;
use crate::inline_key_slot::SaplingKeySlot;
use pasta_curves::group::ff::PrimeField;
use sapling::{Node, Note};
use zcash_note_encryption::{try_note_decryption, try_output_recovery_with_ock};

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

impl ValidatedSpend {
    pub fn sapling_scopes(
        &self,
    ) -> Result<BTreeSet<vizor_vault_protocol::SaplingProofKeyScope>, SpendError> {
        self.sapling_key_scopes().map(|scopes| {
            scopes
                .into_iter()
                .map(SaplingKeyScope::wire_scope)
                .collect()
        })
    }

    pub(crate) fn verify_sapling_proof_keys(
        &self,
        keys: &[vizor_vault_protocol::ScopedSaplingProofKey],
    ) -> Result<(), SpendError> {
        for key in keys {
            let fvk = match key.scope() {
                vizor_vault_protocol::SaplingProofKeyScope::External => {
                    self.account.sapling_dfvk().fvk()
                }
                vizor_vault_protocol::SaplingProofKeyScope::Internal => {
                    &self.account.viewing.sapling_internal
                }
            };
            checked_proof_key(fvk, key.key_bytes())?;
        }
        Ok(())
    }
    pub(crate) fn sapling_key_scopes(&self) -> Result<BTreeSet<SaplingKeyScope>, SpendError> {
        self.verified_facts
            .shielded_inputs
            .iter()
            .filter(|fact| fact.pool == ReviewPool::Sapling)
            .map(|fact| fact_scope(self, fact))
            .collect()
    }
}

fn fact_scope(
    validated: &ValidatedSpend,
    fact: &VerifiedShieldedInputFact,
) -> Result<SaplingKeyScope, SpendError> {
    let address =
        sapling::PaymentAddress::from_bytes(&fact.recipient).ok_or(SpendError::ReviewBinding)?;
    match scope_for_address(&validated.account, &address) {
        Some(zip32::Scope::External) => Ok(SaplingKeyScope::External),
        Some(zip32::Scope::Internal) => Ok(SaplingKeyScope::Internal),
        None => Err(SpendError::ReviewBinding),
    }
}

fn checked_proof_key(
    expected: &sapling::keys::FullViewingKey,
    raw: &[u8; 64],
) -> Result<SaplingKeySlot, SpendError> {
    use pasta_curves::group::ff::PrimeField;
    if raw[..32] != expected.vk.ak.to_bytes() {
        return Err(SpendError::ReviewBinding);
    }
    let nsk_bytes = Zeroizing::new(
        raw[32..]
            .try_into()
            .map_err(|_| SpendError::ReviewBinding)?,
    );
    let key = SaplingKeySlot::new(sapling::ProofGenerationKey {
        ak: expected.vk.ak.clone(),
        nsk: Option::from(<_ as PrimeField>::from_repr(*nsk_bytes))
            .ok_or(SpendError::ReviewBinding)?,
    });
    if key.as_ref().to_viewing_key().nk != expected.vk.nk {
        return Err(SpendError::ReviewBinding);
    }
    Ok(key)
}

impl From<pczt::sapling::ParseError> for SpendError {
    fn from(_: pczt::sapling::ParseError) -> Self {
        SpendError::Parse("invalid Sapling signing bundle".to_owned())
    }
}

pub(super) fn scope_for_address(
    account: &AccountContext,
    address: &sapling::PaymentAddress,
) -> Option<zip32::Scope> {
    let diversifier = *address.diversifier();
    if account
        .sapling_dfvk()
        .diversified_address(diversifier)
        .as_ref()
        == Some(address)
    {
        Some(zip32::Scope::External)
    } else if account
        .viewing
        .sapling_internal
        .vk
        .to_payment_address(diversifier)
        .as_ref()
        == Some(address)
    {
        Some(zip32::Scope::Internal)
    } else {
        None
    }
}

fn invalid() -> SpendError {
    SpendError::InvalidCommitment("invalid Sapling note facts".to_owned())
}

pub(super) fn analyze(
    policy: SpendPolicy,
    pczt: Pczt,
    account: &AccountContext,
    sighash: Option<[u8; 32]>,
) -> Result<PoolAnalysis, SpendError> {
    let action_count = pczt
        .sapling()
        .spends()
        .len()
        .max(pczt.sapling().outputs().len());
    let mut result = PoolAnalysis {
        pczt,
        inputs: Vec::new(),
        outputs: Vec::new(),
        required: Vec::new(),
        input_zat: 0,
        output_zat: 0,
        action_count,
        required_input_dependencies: Vec::new(),
        verified_output_dependencies: Vec::new(),
    };
    if result.action_count == 0 {
        return Ok(result);
    }
    let sighash = sighash.ok_or(SpendError::ReviewBinding)?;
    let wire_anchor = *result.pczt.sapling().anchor();
    let dfvk = account.sapling_dfvk();
    let internal = &account.viewing.sapling_internal;
    let mut failure = None;
    let checked = Verifier::new(result.pczt).with_sapling::<(), _>(|bundle| {
        let validate = (|| -> Result<(), SpendError> {
            let mut trapdoors = ::sapling::value::TrapdoorSum::zero();
            let mut nullifiers = BTreeSet::new();
            for (index, spend) in bundle.spends().iter().enumerate() {
                if !nullifiers.insert(spend.nullifier().0) {
                    return Err(SpendError::DuplicateInput);
                }
                if spend.dummy_ask().is_some() {
                    return Err(invalid());
                }
                spend.verify_cv().map_err(|_| invalid())?;
                trapdoors += spend.rcv().as_ref().ok_or_else(invalid)?;
                let recipient = spend.recipient().ok_or_else(invalid)?;
                let value = spend.value().ok_or_else(invalid)?.inner();
                ensure_money(value)?;
                let dummy = value == 0
                    && spend.spend_auth_sig().is_some()
                    && spend.proof_generation_key().is_some();
                if !dummy
                    && spend
                        .alpha()
                        .is_some_and(|alpha| alpha.to_repr() == [0; 32])
                {
                    return Err(SpendError::InvalidCommitment(
                        "zero spend randomizer".to_owned(),
                    ));
                }
                let authorization = if dummy {
                    spend.verify_nullifier(None).map_err(|_| invalid())?;
                    spend.verify_rk(None).map_err(|_| invalid())?;
                    spend
                        .rk()
                        .verify(
                            &sighash,
                            spend.spend_auth_sig().as_ref().ok_or_else(invalid)?,
                        )
                        .map_err(|_| invalid())?;
                    InputAuthorization::PreauthorizedDummy
                } else {
                    // Do not rely on verify_nullifier's dummy exception to
                    // establish selected-account ownership, even at zero value.
                    let scope = scope_for_address(account, &recipient)
                        .ok_or(SpendError::AccountMismatch)?;
                    if spend.proof_generation_key().is_some() || spend.spend_auth_sig().is_some() {
                        return Err(invalid());
                    }
                    let fvk = match scope {
                        zip32::Scope::External => dfvk.fvk(),
                        zip32::Scope::Internal => internal,
                    };
                    spend.verify_nullifier(Some(fvk)).map_err(|_| invalid())?;
                    spend.verify_rk(Some(fvk)).map_err(|_| invalid())?;
                    result.required.push(SignatureLocation {
                        pool: ReviewPool::Sapling,
                        action_index: index as u32,
                    });
                    InputAuthorization::Required
                };
                let note = Note::from_parts(
                    recipient,
                    spend.value().ok_or_else(invalid)?,
                    spend.rseed().ok_or_else(invalid)?,
                );
                let witness = spend.witness().as_ref().ok_or_else(invalid)?;
                let anchor: sapling::Anchor = witness.root(Node::from_cmu(&note.cmu())).into();
                // V6 intentionally permits an absent preauthorization anchor.
                // A supplied anchor must match; never certify the parse-time
                // placeholder as the original transaction's anchor.
                if wire_anchor.is_some_and(|expected| anchor.to_bytes() != expected) {
                    return Err(SpendError::InvalidCommitment(
                        "Sapling witness anchor mismatch".to_owned(),
                    ));
                }
                result.input_zat = result
                    .input_zat
                    .checked_add(value)
                    .ok_or(SpendError::Overflow)?;
                if authorization == InputAuthorization::Required {
                    result
                        .required_input_dependencies
                        .push(VerifiedShieldedInputFact {
                            pool: ReviewPool::Sapling,
                            action_index: index as u32,
                            value_zat: value,
                            recipient: recipient.to_bytes(),
                            nullifier: spend.nullifier().0,
                            note_commitment: note.cmu().to_bytes(),
                        });
                }
                result.inputs.push(SpendInput {
                    pool: ReviewPool::Sapling,
                    action_index: index as u32,
                    value_zat: value,
                    nullifier: spend.nullifier().0,
                    randomized_key: (*spend.rk()).into(),
                    authorization,
                    address_source: AddressSource::Standard,
                });
            }
            if result.input_zat == 0 {
                return Err(SpendError::SaplingNewFunds);
            }
            for (index, output) in bundle.outputs().iter().enumerate() {
                output.verify_cv().map_err(|_| invalid())?;
                trapdoors -= output.rcv().as_ref().ok_or_else(invalid)?;
                output.verify_note_commitment().map_err(|_| invalid())?;
                let recipient = output.recipient().ok_or_else(invalid)?;
                let value = output.value().ok_or_else(invalid)?.inner();
                let scope = scope_for_address(account, &recipient).ok_or_else(|| {
                    if value == 0 {
                        invalid()
                    } else {
                        SpendError::SaplingExternalRecipient
                    }
                })?;
                ensure_money(value)?;
                let description = sapling::bundle::OutputDescription::from_parts(
                    output.cv().clone(),
                    *output.cmu(),
                    output.ephemeral_key().clone(),
                    *output.enc_ciphertext(),
                    *output.out_ciphertext(),
                    (),
                );
                let domain = sapling::note_encryption::SaplingDomain::new(
                    sapling::note_encryption::Zip212Enforcement::On,
                );
                let ivk = &account.viewing.sapling[usize::from(scope == Scope::Internal)];
                let (note, address, memo) =
                    try_note_decryption(&domain, ivk, &description).ok_or_else(invalid)?;
                if address != recipient
                    || note.value().inner() != value
                    || note.cmu() != *output.cmu()
                {
                    return Err(invalid());
                }
                if let Some(ock) = output.ock() {
                    let (recovered, recovered_address, recovered_memo) =
                        try_output_recovery_with_ock(
                            &domain,
                            ock,
                            &description,
                            output.out_ciphertext(),
                        )
                        .ok_or_else(invalid)?;
                    if recovered.cmu() != note.cmu()
                        || recovered.value() != note.value()
                        || recovered_address != address
                        || recovered_memo != memo
                    {
                        return Err(invalid());
                    }
                }
                let display_address = ZcashAddress::Sapling(Box::new(recipient))
                    .encode(&network_params(policy.network));
                if let Some(encoded) = output.user_address() {
                    crate::validate_review_address_input(encoded).map_err(|error| match error {
                        crate::ReviewAddressInputError::ResourceLimit => {
                            SpendError::ResourceAddress
                        }
                        crate::ReviewAddressInputError::InvalidInput => {
                            SpendError::InvalidAddress("invalid Sapling user address".to_owned())
                        }
                    })?;
                    let decoded = ZcashAddress::decode(&network_params(policy.network), encoded)
                        .ok_or_else(invalid)?;
                    let agrees = decoded.encode(&network_params(policy.network)) == *encoded
                        && match decoded {
                            ZcashAddress::Sapling(address) => *address == recipient,
                            ZcashAddress::Unified(address) => address.sapling() == Some(&recipient),
                            _ => false,
                        };
                    if !agrees {
                        return Err(SpendError::InvalidAddress(
                            "Sapling user address mismatch".to_owned(),
                        ));
                    }
                }
                let role = match scope {
                    zip32::Scope::External => OutputRole::OwnedExternalPayment,
                    zip32::Scope::Internal => OutputRole::OwnedInternal,
                };
                result.output_zat = result
                    .output_zat
                    .checked_add(value)
                    .ok_or(SpendError::Overflow)?;
                result
                    .verified_output_dependencies
                    .push(VerifiedShieldedOutputFact {
                        pool: ReviewPool::Sapling,
                        action_index: index as u32,
                        value_zat: value,
                        receiver: (value != 0).then_some(recipient.to_bytes()),
                        role: (value != 0).then_some(role),
                        note_commitment: output.cmu().to_bytes(),
                    });
                let memo_kind = match classify_memo(memo).map_err(|_| invalid())? {
                    MemoKind::Empty => SpendMemoKind::Empty,
                    MemoKind::Text => SpendMemoKind::Text,
                    MemoKind::Arbitrary => SpendMemoKind::Arbitrary,
                };
                result.outputs.push(SpendOutput {
                    pool: ReviewPool::Sapling,
                    action_index: index as u32,
                    role,
                    address_kind: AddressKind::Sapling,
                    receiver_kind: ReceiverKind::Sapling,
                    address: display_address,
                    receiver: recipient.to_bytes().to_vec(),
                    amount_zat: value,
                    memo: Some(memo.to_vec()),
                    memo_kind,
                });
            }
            if let Some(bsk) = bundle.bsk()
                && <[u8; 32]>::from(*bsk) != <[u8; 32]>::from(trapdoors.into_bsk())
            {
                return Err(SpendError::InvalidCommitment(
                    "Sapling binding key mismatch".to_owned(),
                ));
            }
            if result.output_zat > result.input_zat {
                return Err(SpendError::SaplingNewFunds);
            }
            if bundle.value_sum().to_raw()
                != i128::from(result.input_zat) - i128::from(result.output_zat)
            {
                return Err(SpendError::InvalidBalance);
            }
            Ok(())
        })();
        validate.map_err(|error| {
            failure = Some(error);
            pczt::roles::verifier::SaplingError::Custom(())
        })
    });
    result.pczt = checked
        .map_err(|_| failure.unwrap_or_else(invalid))?
        .finish();
    Ok(result)
}

pub(super) fn require_payment_destinations(
    pczt: &Pczt,
    account: &AccountContext,
) -> Result<(), SpendError> {
    if pczt
        .transparent()
        .outputs()
        .iter()
        .any(|output| *output.value() == 0)
    {
        return Err(SpendError::SaplingTransparentOutput);
    }
    // Positive Ironwood payments are reviewed normally below. Sapling change,
    // all Orchard outputs and zero-valued shielded padding remain owned.
    for (pool, bundle) in [
        (ReviewPool::Orchard, pczt.orchard()),
        (ReviewPool::Ironwood, pczt.ironwood()),
    ] {
        for action in bundle.actions() {
            let value = action.output().value().ok_or_else(invalid)?;
            if pool == ReviewPool::Ironwood && value > 0 {
                continue;
            }
            let bytes = action.output().recipient().ok_or_else(invalid)?;
            let recipient = Option::from(orchard::Address::from_raw_address_bytes(&bytes))
                .ok_or_else(invalid)?;
            if account.orchard_scope(&recipient).is_none() {
                return Err(invalid());
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod orchard_balance_tests {
    use super::*;

    #[test]
    fn orchard_padding_spends_and_funded_self_change_are_not_inflow() {
        for (input, output) in [
            (0, 0),
            (1_000_000, 0),
            (1_000_000, 990_000),
            (1_000_000, 1_000_000),
            (u64::MAX, u64::MAX),
        ] {
            assert!(require_no_orchard_inflow(input, output).is_ok());
        }
        for (input, output) in [(0, 1), (1_000_000, 1_000_001), (u64::MAX - 1, u64::MAX)] {
            assert!(matches!(
                require_no_orchard_inflow(input, output),
                Err(SpendError::OrchardInflow)
            ));
        }
    }
}
