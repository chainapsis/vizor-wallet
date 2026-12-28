//! Coin-funded members. Preserve consensus output indices even when padding is hidden.
use super::*;
use crate::bonsai::PqOutputKind;

pub(super) fn analyze(
    bytes: &[u8],
    account: &PqAccount,
    pczt: &mut V3Pczt,
    fee: u64,
) -> Result<MemberFacts, SpendError> {
    let coins = bonsai::round::review(bytes, account, pczt).map_err(|error| match error {
        PqError::KeyOrigin | PqError::NotOwned => SpendError::AccountMismatch,
        other => pq_error(other),
    })?;
    let bundle = pczt.ironwood_bundle().map_err(|_| invalid("bundle"))?;
    let mut outputs = vec![];
    let mut dependencies = vec![];
    let mut transparent_value = 0u64;
    let mut ironwood_value = 0u64;
    let mut padding = 0;
    let mut reviewed = coins.outputs.iter();
    for (i, fact) in coins.facts.iter().enumerate() {
        let row = reviewed.next().ok_or(SpendError::ReviewBinding)?;
        let role = match fact.classification {
            TransparentOutputClassification::External => OutputRole::ExternalPayment,
            TransparentOutputClassification::OwnedExternal { .. } => {
                OutputRole::OwnedExternalPayment
            }
            TransparentOutputClassification::VerifiedChange { .. } => OutputRole::OwnedInternal,
        };
        transparent_value = transparent_value
            .checked_add(row.value())
            .ok_or(SpendError::Overflow)?;
        outputs.push(SpendOutput {
            pool: ReviewPool::Transparent,
            action_index: i as u32,
            role,
            address_kind: if coins.tex {
                AddressKind::Tex
            } else {
                AddressKind::Transparent
            },
            receiver_kind: ReceiverKind::Transparent,
            address: row.address().to_owned(),
            receiver: fact.script_pubkey.clone(),
            amount_zat: row.value(),
            memo: None,
            memo_kind: SpendMemoKind::None,
        });
    }
    for (i, output) in pczt.pq_transparent().outputs().iter().enumerate() {
        let row = reviewed.next().ok_or(SpendError::ReviewBinding)?;
        transparent_value = transparent_value
            .checked_add(row.value())
            .ok_or(SpendError::Overflow)?;
        outputs.push(SpendOutput {
            pool: ReviewPool::Transparent,
            action_index: (coins.facts.len() + i) as u32,
            role: if row.is_claimed_own_key() {
                OutputRole::ClaimedOwnPayment
            } else {
                OutputRole::ExternalPayment
            },
            address_kind: AddressKind::QuantumSafe,
            receiver_kind: ReceiverKind::QuantumSafe,
            address: row.address().to_owned(),
            receiver: output.txout().commitment().to_vec(),
            amount_zat: row.value(),
            memo: None,
            memo_kind: SpendMemoKind::None,
        });
    }
    if let Some(bundle) = &bundle {
        for (index, action) in bundle.actions().iter().enumerate() {
            let action_index = index as u32;
            let note_commitment = action.output().cmx().to_bytes();
            let value_zat = action
                .output()
                .value()
                .ok_or(SpendError::ReviewBinding)?
                .inner();
            let (receiver, role) = if value_zat == 0 {
                padding += 1;
                (None, None)
            } else {
                let row = reviewed.next().ok_or(SpendError::ReviewBinding)?;
                if row.value() != value_zat {
                    return Err(SpendError::ReviewBinding);
                }
                let role = match row.kind() {
                    PqOutputKind::Shielded => OutputRole::OwnedInternal,
                    PqOutputKind::ShieldedReceive => OutputRole::OwnedExternalPayment,
                    PqOutputKind::ShieldedPayment => OutputRole::ExternalPayment,
                    _ => return Err(SpendError::ReviewBinding),
                };
                let receiver = action
                    .output()
                    .recipient()
                    .as_ref()
                    .ok_or(SpendError::ReviewBinding)?
                    .to_raw_address_bytes();
                ironwood_value = ironwood_value
                    .checked_add(value_zat)
                    .ok_or(SpendError::Overflow)?;
                outputs.push(SpendOutput {
                    pool: ReviewPool::Ironwood,
                    action_index,
                    role,
                    address_kind: AddressKind::Unified,
                    receiver_kind: ReceiverKind::Orchard,
                    address: row.address().to_owned(),
                    receiver: receiver.to_vec(),
                    amount_zat: value_zat,
                    // Coin shielding admits only the canonical empty memo.
                    memo: Some(zcash_protocol::memo::MemoBytes::empty().as_array().to_vec()),
                    memo_kind: SpendMemoKind::Empty,
                });
                (Some(receiver), Some(role))
            };
            dependencies.push(VerifiedShieldedOutputFact {
                pool: ReviewPool::Ironwood,
                action_index,
                value_zat,
                receiver,
                role,
                note_commitment,
            });
        }
    }
    if reviewed.next().is_some() {
        return Err(SpendError::ReviewBinding);
    }
    let mut fields = V7Fields::default();
    fields.value_deltas.transparent = ZatBalance::from_u64(
        coins
            .value
            .checked_sub(transparent_value)
            .ok_or(SpendError::InvalidBalance)?,
    )
    .map_err(|_| SpendError::InvalidBalance)?;
    fields.value_deltas.fee = -ZatBalance::from_u64(fee).map_err(|_| SpendError::InvalidBalance)?;
    let effects = TransactionData::<Effects>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        pczt.expiry_height(),
        pczt.transparent()
            .extract_effects()
            .map_err(|_| invalid("transparent effects"))?,
        None,
        None,
        bundle
            .as_ref()
            .map(|b| b.extract_effects())
            .transpose()
            .map_err(|_| invalid("Ironwood effects"))?
            .flatten(),
        fields,
        pczt.pq_transparent().extract_effects(),
    )
    .map_err(|_| invalid("effects"))?;
    effects
        .check_v7_transaction_rules()
        .map_err(|_| invalid("rules"))?;
    let effect_hash =
        *to_txid(TxVersion::V7, BranchId::Nu8, &effects.digest(TxIdDigester)).as_ref();
    let shielded_sighash = if bundle.is_some() {
        V7SignatureHashes::new(&effects, &pczt.pq_transparent().coins())
            .and_then(|h| h.shielded_sighashes(ShieldedBundleType::Ironwood))
            .map_err(|_| invalid("binding digest"))?
            .binding()
    } else {
        [0; 32]
    };
    let pool = if coins.pq.is_empty() {
        ReviewPool::Transparent
    } else {
        ReviewPool::QuantumSafe
    };
    let required = (0..coins.pq.len() + coins.ordinary.len())
        .map(|i| SignatureLocation {
            pool,
            action_index: i as u32,
        })
        .collect();
    Ok(MemberFacts {
        effect_hash,
        shielded_sighash,
        inputs: vec![],
        transparent_inputs: coins.ordinary,
        quantum_safe_inputs: coins.pq,
        outputs,
        input_dependencies: vec![],
        action_count: dependencies.len(),
        output_dependencies: dependencies,
        transparent_outputs: coins.facts,
        pq_claims: coins.claims,
        required,
        input_zat: coins.value,
        ironwood_output_zat: ironwood_value,
        pq_output_zat: transparent_value,
        opaque_zero_outputs: padding,
        change_index_unusual: coins.unusual,
    })
}
