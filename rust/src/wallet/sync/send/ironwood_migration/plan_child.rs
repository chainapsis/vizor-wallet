pub(crate) fn get_orchard_migration_private_plan(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
) -> Result<Option<OrchardMigrationPrivatePlan>, String> {
    get_orchard_migration_private_plan_for_targets(
        db_path,
        network,
        account_uuid,
        preparation_timing_policy,
        None,
    )
}

fn get_orchard_migration_private_plan_for_targets(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
    target_values_zatoshi: Option<&[u64]>,
) -> Result<Option<OrchardMigrationPrivatePlan>, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let account = db
        .get_account(account_id)
        .map_err(|e| format!("{e}"))?
        .ok_or("Account not found")?;
    let ufvk = account.ufvk().ok_or("Account cannot create PCZTs")?;
    let orchard_fvk = ufvk.orchard().ok_or("Orchard viewing key not available")?;

    let (target_height, anchor_height) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read anchor height: {e}"))?
        .ok_or("Wallet must sync before estimating migration plan")?;
    let fee_rule = ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target_height));
    let mut orchard_notes =
        select_spendable_orchard_v2_notes(&db, account_id, anchor_height)?;
    orchard_notes.sort_by_key(|note| (format!("{}", note.txid()), note.output_index()));
    if orchard_notes.is_empty() {
        return Ok(None);
    }

    let input_values = orchard_notes
        .iter()
        .map(|note| note.note_value().map(u64::from).map_err(|e| format!("{e}")))
        .collect::<Result<Vec<_>, String>>()?;
    // Touch the FVK-derived nullifiers in the read-only estimate path so the
    // note-version/value assumptions match the mutating PCZT builder path.
    for received in &orchard_notes {
        let _ = received.note().nullifier(orchard_fvk);
    }

    let migration_fee_estimate = fee_rule
        .fee_required(
            &network,
            BlockHeight::from(target_height),
            std::iter::empty::<TransparentInputSize>(),
            std::iter::empty::<usize>(),
            0,
            0,
            MIGRATION_ORCHARD_ACTION_COUNT,
            zcash_primitives::transaction::fees::IronwoodFeeInputs::without_payloads(
                MIGRATION_IRONWOOD_ACTION_COUNT,
            ),
        )
        .map_err(|e| format!("Failed to estimate migration fee: {e}"))?;
    let split_fee = fee_rule
        .fee_required(
            &network,
            BlockHeight::from(target_height),
            std::iter::empty::<TransparentInputSize>(),
            std::iter::empty::<usize>(),
            0,
            0,
            super::migration::DENOMINATION_SPLIT_ACTIONS,
            zcash_primitives::transaction::fees::IronwoodFeeInputs::default(),
        )
        .map_err(|e| format!("Failed to estimate padded denomination fee: {e}"))?;
    let padded_plan = match target_values_zatoshi {
        Some(target_values) => super::migration::plan_padded_denominations_for_targets(
            &input_values,
            target_values,
            u64::from(split_fee),
            u64::from(migration_fee_estimate),
            MIN_IRONWOOD_MIGRATION_OUTPUT_ZATOSHI,
        )?,
        None => super::migration::plan_padded_denominations(
            &input_values,
            u64::from(split_fee),
            u64::from(migration_fee_estimate),
            MIN_IRONWOOD_MIGRATION_OUTPUT_ZATOSHI,
        )?,
    };
    let Some(padded_plan) = padded_plan else {
        return Ok(None);
    };

    let planned_batch_count = u32::try_from(padded_plan.denominations.migration_outputs.len())
        .map_err(|_| "Migration batch count exceeds u32".to_string())?;
    let denomination_split_stage_count = u32::try_from(padded_plan.stages.len())
        .map_err(|_| "Denomination split stage count exceeds u32".to_string())?;
    let denomination_split_layer_count = u32::try_from(padded_plan.layer_count)
        .map_err(|_| "Denomination split layer count exceeds u32".to_string())?;
    let direct_note_mined_heights = padded_plan
        .direct_migration_inputs
        .iter()
        .map(|direct| {
            orchard_notes
                .get(direct.input_index)
                .ok_or("Direct migration input index is out of range")?
                .mined_height()
                .map(u32::from)
                .ok_or_else(|| "Direct migration input mined height is unavailable".to_string())
        })
        .collect::<Result<Vec<_>, String>>()?;
    let (proof_readiness_delay_blocks, estimated_proof_ready_height) =
        private_plan_proof_timing(
            network,
            preparation_timing_policy,
            u32::from(target_height),
            u32::from(anchor_height),
            denomination_split_stage_count,
            denomination_split_layer_count,
            &direct_note_mined_heights,
        )?;
    let (_, latest_proof_ready_height) = plan_proof_timing_for_spacing(
        network,
        u32::from(target_height),
        u32::from(anchor_height),
        denomination_split_layer_count,
        &direct_note_mined_heights,
        super::migration::latest_preparation_spacing_delay_blocks(
            network,
            preparation_timing_policy,
            denomination_split_stage_count,
        )?,
    )?;
    let migration_fee_zatoshi = u64::from(migration_fee_estimate)
        .checked_mul(u64::from(planned_batch_count))
        .ok_or("Migration fee estimate overflow")?;
    let estimated_total_fee_zatoshi = padded_plan
        .denominations
        .split_fee_zatoshi
        .checked_add(migration_fee_zatoshi)
        .ok_or("Migration total fee estimate overflow")?;
    let (schedule_mean_delay_blocks, schedule_max_delay_blocks) =
        super::migration::schedule_delays_in_blocks(
            network,
            super::migration::configured_timing_policy(network),
            planned_batch_count as usize,
            u32::from(target_height),
        );
    let scheduled_transfers = super::migration::planned_transfer_schedule(
        padded_plan.denominations.migration_outputs.iter().copied(),
        network,
        u32::from(target_height),
        &mut OsRng,
    );

    Ok(Some(OrchardMigrationPrivatePlan {
        target_values_zatoshi: padded_plan.denominations.migration_outputs,
        total_input_zatoshi: padded_plan.denominations.total_input_zatoshi,
        total_migratable_zatoshi: padded_plan.denominations.total_migratable_zatoshi,
        orchard_change_zatoshi: padded_plan.denominations.orchard_change,
        denomination_split_fee_zatoshi: padded_plan.denominations.split_fee_zatoshi,
        migration_fee_zatoshi,
        estimated_total_fee_zatoshi,
        planned_batch_count,
        denomination_split_stage_count,
        denomination_split_layer_count,
        signing_batch_limit: super::migration::MIGRATION_KEYSTONE_BATCH_MAX_PARTS,
        schedule_mean_delay_blocks,
        schedule_max_delay_blocks,
        proof_readiness_delay_blocks,
        estimated_proof_ready_height,
        latest_proof_ready_height,
        scheduled_transfers,
        target_height: u32::from(target_height),
    }))
}

impl OrchardMigrationPrivatePlan {
    /// Refuses `schedule` when its first part could not leave before the next
    /// upgrade's hold: signed for the current branch, the run would be held and
    /// stopped after paying for its preparation.
    pub(crate) fn ensure_first_part_precedes_upgrade_hold(
        &self,
        network: WalletNetwork,
        schedule: &[super::migration::MigrationScheduleEntry],
    ) -> Result<(), String> {
        let Some(first_offset) = schedule.iter().map(|entry| entry.block_offset).min() else {
            return Ok(());
        };
        // A part leaves once the tip reaches its scheduled height and its
        // proofs are ready, at the latest the preparation could draw.
        let first_broadcast_tip = self
            .target_height
            .saturating_sub(1)
            .saturating_add(first_offset)
            .max(self.latest_proof_ready_height.unwrap_or(0));
        if network_upgrade::holds_transaction(&network, self.target_height, first_broadcast_tip) {
            return Err(network_upgrade::START_HOLD_MESSAGE.to_string());
        }
        Ok(())
    }
}

/// [`OrchardMigrationPrivatePlan::ensure_first_part_precedes_upgrade_hold`]
/// for a run about to start from `schedule`.
fn ensure_first_part_precedes_upgrade_hold(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
    schedule: &[super::migration::MigrationScheduleEntry],
) -> Result<(), String> {
    if schedule.is_empty() {
        return Ok(());
    }
    let target_values = super::migration::target_values_from_schedule(schedule)?;
    match get_orchard_migration_private_plan_for_targets(
        db_path,
        network,
        account_uuid,
        preparation_timing_policy,
        Some(&target_values),
    )? {
        Some(plan) => plan.ensure_first_part_precedes_upgrade_hold(network, schedule),
        None => Ok(()),
    }
}

fn private_plan_proof_timing(
    network: WalletNetwork,
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
    target_height: u32,
    trusted_height: u32,
    stage_count: u32,
    layer_count: u32,
    direct_note_mined_heights: &[u32],
) -> Result<(u32, Option<u32>), String> {
    plan_proof_timing_for_spacing(
        network,
        target_height,
        trusted_height,
        layer_count,
        direct_note_mined_heights,
        super::migration::estimated_preparation_spacing_delay_blocks(
            network,
            preparation_timing_policy,
            stage_count,
        )?,
    )
}

/// Proof readiness when the preparation transactions span
/// `spacing_reference_blocks`.
fn plan_proof_timing_for_spacing(
    network: WalletNetwork,
    target_height: u32,
    trusted_height: u32,
    layer_count: u32,
    direct_note_mined_heights: &[u32],
    spacing_reference_blocks: u32,
) -> Result<(u32, Option<u32>), String> {
    // Account for layer confirmations before advancing the reference-block
    // span. This also keeps the maximum estimate conservative if those
    // confirmations themselves cross the spacing change.
    let spacing_start_height = target_height
        .checked_add(
            layer_count
                .saturating_sub(1)
                .checked_mul(super::migration::denomination_confirmations_required())
                .ok_or("Migration preparation height overflow")?,
        )
        .ok_or("Migration preparation height overflow")?;
    let final_mined_height =
        super::migration::zip318_advance(network, spacing_start_height, spacing_reference_blocks)?;
    let spacing_delay = final_mined_height - spacing_start_height;
    let confirmation_lag =
        super::migration::denomination_confirmations_required().saturating_sub(1);

    let mut final_ready_height = direct_note_mined_heights
        .iter()
        .map(|height| super::migration::estimated_proof_ready_height(network, *height))
        .collect::<Result<Vec<_>, _>>()?
        .into_iter()
        .max();
    let readiness_baseline = if layer_count == 0 {
        trusted_height
    } else {
        let generated_ready_height =
            super::migration::estimated_proof_ready_height(network, final_mined_height)?;
        final_ready_height = Some(final_ready_height.map_or(generated_ready_height, |height| {
            height.max(generated_ready_height)
        }));
        final_mined_height
            .checked_add(confirmation_lag)
            .ok_or("Migration preparation trusted height overflow")?
    };

    let Some(final_ready_height) = final_ready_height else {
        return Ok((0, None));
    };
    let anchor_wait = final_ready_height.saturating_sub(readiness_baseline);
    Ok((
        spacing_delay
            .checked_add(anchor_wait)
            .ok_or("Migration proof readiness delay overflow")?,
        Some(final_ready_height),
    ))
}

fn immediate_migration_plan_for_values(
    network: WalletNetwork,
    target_height: BlockHeight,
    input_values: impl IntoIterator<Item = u64>,
) -> Result<Option<OrchardMigrationImmediatePlan>, String> {
    let positive_values = input_values
        .into_iter()
        .filter(|value| *value > 0)
        .collect::<Vec<_>>();
    if positive_values.is_empty() {
        return Ok(None);
    }
    let total_input_zatoshi = positive_values.iter().try_fold(0u64, |total, value| {
        total
            .checked_add(*value)
            .ok_or_else(|| "Immediate migration input overflow".to_string())
    })?;
    let fee_zatoshi = u64::from(
        ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target_height))
            .fee_required(
                &network,
                target_height,
                std::iter::empty::<TransparentInputSize>(),
                std::iter::empty::<usize>(),
                0,
                0,
                positive_values.len().max(MIGRATION_ORCHARD_ACTION_COUNT),
                zcash_primitives::transaction::fees::IronwoodFeeInputs::without_payloads(1),
            )
            .map_err(|e| format!("Estimate Immediate migration fee failed: {e}"))?,
    );
    let Some(migrated_zatoshi) = total_input_zatoshi.checked_sub(fee_zatoshi) else {
        return Ok(None);
    };
    if migrated_zatoshi < MIN_IRONWOOD_MIGRATION_OUTPUT_ZATOSHI {
        return Ok(None);
    }
    Ok(Some(OrchardMigrationImmediatePlan {
        total_input_zatoshi,
        fee_zatoshi,
        migrated_zatoshi,
        input_note_count: u32::try_from(positive_values.len())
            .map_err(|_| "Immediate migration note count exceeds u32".to_string())?,
    }))
}

pub(crate) fn get_orchard_migration_immediate_plan(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<Option<OrchardMigrationImmediatePlan>, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let (target_height, anchor_height) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read anchor height: {e}"))?
        .ok_or("Wallet must sync before estimating Immediate migration")?;
    Ok(
        immediate_migration_batch(&db, network, account_id, target_height, anchor_height)?
            .map(|(plan, _)| plan),
    )
}

/// Review and construction select the same next batch. Never reserve later
/// batches: each needs its own review and can resume after a partial move.
fn immediate_migration_batch(
    db: &WalletDatabase,
    network: WalletNetwork,
    account_id: AccountUuid,
    target_height: TargetHeight,
    anchor_height: BlockHeight,
) -> Result<Option<(OrchardMigrationImmediatePlan, Vec<OrchardReceivedNote>)>, String> {
    use crate::wallet::{
        keys::HardwareSignerKind,
        signer_capability::{require, SignerCapability},
    };

    let account = db
        .get_account(account_id)
        .map_err(|e| format!("Read migration account: {e}"))?
        .ok_or("Account not found")?;
    let signer = crate::wallet::keys::hardware_signer_kind(account.source());
    require(signer, SignerCapability::IronwoodMigrationImmediate)?;
    let limit = super::tx_limits::immediate_orchard_input_limit(
        cfg!(any(target_os = "ios", target_os = "android")),
        signer,
    );
    let target = BlockHeight::from(target_height);
    let marginal_fee = crate::wallet::fees::marginal_fee(&network, target);
    let mut candidates = select_spendable_orchard_v2_notes(db, account_id, anchor_height)?;
    candidates.sort_by_key(|note| {
        (
            std::cmp::Reverse(note.note().value().inner()),
            *note.internal_note_id(),
        )
    });
    let mut notes = Vec::new();
    for note in candidates {
        // The minimum Orchard actions are already paid for. Replacing
        // padding with a positive input adds value without raising the fee.
        let incremental_fee = if notes.len() < MIGRATION_ORCHARD_ACTION_COUNT {
            0
        } else {
            marginal_fee
        };
        if notes.len() == limit || note.note().value().inner() <= incremental_fee {
            break;
        }
        // The historical snapshot can still contain reserved or pending spends.
        if db
            .get_spendable_note(
                note.txid(),
                ShieldedPool::Orchard,
                note.output_index() as u32,
                target_height,
                LockFilter::Policy(&LockedInputPolicy::Exclude),
            )
            .map_err(|e| format!("Revalidate Immediate migration input: {e}"))?
            .is_some()
        {
            notes.push(note);
        }
    }
    while let Some(plan) = immediate_migration_plan_for_values(
        network,
        target,
        notes.iter().map(|note| note.note().value().inner()),
    )? {
        if signer != Some(HardwareSignerKind::Vault)
            || vault_migration_fits(network, target, &notes, plan.migrated_zatoshi)?
        {
            return Ok(Some((plan, notes)));
        }
        notes.pop();
    }
    Ok(None)
}

/// An external Orchard spend leaves a sealed output in the compact request.
/// Change and padding use less space. Ask the same SDK policy as ordinary sends.
fn vault_migration_fits(
    network: WalletNetwork,
    target: BlockHeight,
    notes: &[OrchardReceivedNote],
    migrated: u64,
) -> Result<bool, String> {
    use vault_core::spend::{CompactSignerView, SpendShape, VarintBytes};

    let (network_id, branch, _) = vault_payment_limit(network, target)?;
    let orchard_actions = notes.len().max(MIGRATION_ORCHARD_ACTION_COUNT);
    let actions = orchard_actions + MIGRATION_IRONWOOD_ACTION_COUNT;
    let sealed = notes
        .iter()
        .filter(|note| note.spending_key_scope() == zip32::Scope::External)
        .count();
    let amounts = notes
        .iter()
        .map(|note| note.note().value().inner())
        .chain([migrated])
        .chain(std::iter::repeat_n(0, 2 * actions - notes.len() - 1));
    let shape = SpendShape {
        orchard_actions,
        ironwood_actions: MIGRATION_IRONWOOD_ACTION_COUNT,
        required_signatures: notes.len(),
        ..Default::default()
    };
    let view = CompactSignerView {
        actions,
        recoverable_outputs: actions - sealed,
        signed_spends: shape.required_signatures,
        spend_key_paths_cleared: true,
        amounts: VarintBytes::of(amounts),
        ..Default::default()
    };
    Ok(crate::wallet::vault::signing::policy::admits_one_payment(
        network_id, branch, shape, view,
    ))
}

fn dummy_orchard_merkle_path() -> Result<orchard::tree::MerklePath, String> {
    let zero = Option::<orchard::tree::MerkleHashOrchard>::from(
        orchard::tree::MerkleHashOrchard::from_bytes(&[0; 32]),
    )
    .ok_or("Zero Orchard Merkle hash is invalid")?;
    Ok(orchard::tree::MerklePath::from_parts(0, [zero; 32]))
}

/// Builds a migration child with 2 Orchard actions and 1 Ironwood action.
pub(super) fn migration_child_builder<P: consensus::Parameters>(
    network: P,
    target_height: BlockHeight,
    scheduled_height: BlockHeight,
    orchard_anchor: orchard::Anchor,
) -> Result<Builder<P, ()>, String> {
    let scheduled_height_u32: u32 = scheduled_height.into();
    let expiry_height =
        super::migration::zip318_canonical_migration_expiry_height(&network, scheduled_height_u32)?;

    Ok(Builder::new(
        network,
        target_height,
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: Some(orchard_anchor),
            ironwood_anchor: Some(orchard::Anchor::empty_tree()),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::UNPADDED,
        },
    )
    .with_expiry_height(BlockHeight::from(expiry_height)))
}

fn create_orchard_to_ironwood_pczt_from_predicted_note(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    predicted: &PredictedMigrationNote,
    migration_index: u32,
    schedule_block_offset: u32,
    persisted_schedule_origin_height: Option<u32>,
) -> Result<Option<CreatedMigrationPczt>, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let account = db
        .get_account(account_id)
        .map_err(|e| format!("{e}"))?
        .ok_or("Account not found")?;
    let ufvk = account.ufvk().ok_or("Account cannot create PCZTs")?;
    let account_derivation = account.source().key_derivation();
    let orchard_fvk = ufvk
        .orchard()
        .cloned()
        .ok_or("Orchard viewing key not available")?;
    let recipient = orchard_fvk.address_at(0u32, orchard::keys::Scope::Internal);
    let internal_ovk = Some(orchard_fvk.to_ovk(orchard::keys::Scope::Internal));
    let memo = MemoBytes::empty();
    let (current_target_height, _) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read target height: {e}"))?
        .ok_or("Wallet must sync before preparing migration")?;
    let (target_height, scheduled_height) = initial_migration_schedule_heights(
        u32::from(current_target_height),
        persisted_schedule_origin_height,
        schedule_block_offset,
    )?;
    let selected_value: Zatoshis = predicted
        .value_zatoshi
        .try_into()
        .map_err(|e| format!("Predicted migration note value invalid: {e}"))?;
    // Migration children are built from predicted denomination notes before the
    // split tx is mined. This dummy anchor is v6-only scaffolding. Orchard
    // spend signatures do not commit to it, and finalization replaces it with
    // the real anchor/witness before creating proofs.
    let dummy_witness = dummy_orchard_merkle_path()?;
    let dummy_anchor = {
        let cmx: orchard::note::ExtractedNoteCommitment = predicted.note.commitment().into();
        dummy_witness.root(cmx)
    };
    let fee_rule = ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target_height));
    let make_builder = |ironwood_amount: Zatoshis| {
        let mut builder =
            migration_child_builder(
                network,
                BlockHeight::from(target_height),
                BlockHeight::from(scheduled_height),
                dummy_anchor,
            )?;

        builder
            .add_orchard_spend::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                orchard_fvk.clone(),
                predicted.note,
                dummy_witness.clone(),
            )
            .map_err(|e| format!("Add predicted Orchard migration spend failed: {e}"))?;
        builder
            .add_ironwood_output::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                internal_ovk.clone(),
                recipient,
                ironwood_amount,
                memo.clone(),
            )
            .map_err(|e| format!("Add predicted Ironwood migration output failed: {e}"))?;
        Ok::<_, String>(builder)
    };

    let builder_with_minimum_amount = make_builder(
        Zatoshis::from_u64(MIN_IRONWOOD_MIGRATION_OUTPUT_ZATOSHI)
            .map_err(|_| "Bad migration minimum output")?,
    )?;
    let fee_amount = builder_with_minimum_amount
        .get_fee(&fee_rule)
        .map_err(|e| format!("Failed to estimate predicted migration fee: {e}"))?;
    if selected_value <= fee_amount {
        return Ok(None);
    }
    let migrated_amount: Zatoshis = (selected_value - fee_amount)
        .ok_or_else(|| "Predicted migration amount underflow".to_string())?;
    if !super::migration::is_zip318_canonical_denomination(u64::from(migrated_amount)) {
        return Err(
            "Predicted migration amount is not a ZIP 318 canonical denomination".to_string(),
        );
    }
    let builder = if migrated_amount
        == Zatoshis::from_u64(MIN_IRONWOOD_MIGRATION_OUTPUT_ZATOSHI)
            .map_err(|_| "Bad migration minimum output")?
    {
        builder_with_minimum_amount
    } else {
        make_builder(migrated_amount)?
    };

    let build_result = builder
        .build_for_pczt(voting_crypto_deps::rand::rngs::OsRng, &fee_rule)
        .map_err(|e| format!("Build predicted migration PCZT failed: {e}"))?;
    let expiry_height = u32::from(build_result.pczt_parts.expiry_height);
    let built_pczt = pczt_from_build_result(build_result, network, account_derivation, 1, 0)?;
    Ok(Some(CreatedMigrationPczt {
        part_index: migration_index.saturating_sub(1),
        id: format!("migration-{migration_index}"),
        base_pczt: built_pczt.bytes,
        orchard_spend_action_indices: built_pczt.orchard_spend_action_indices,
        pczt_with_proofs: None,
        redacted_pczt: built_pczt.redacted_bytes,
        target_height,
        anchor_boundary_height: None,
        expiry_height,
        scheduled_height,
        fee_zatoshi: u64::from(fee_amount),
        migrated_zatoshi: u64::from(migrated_amount),
        selected_note: super::migration::PreparedOrchardNoteRef {
            txid_hex: predicted.txid_hex.clone(),
            output_index: predicted.output_index,
            value_zatoshi: predicted.value_zatoshi,
            note_version: 2,
            nullifier_hex: None,
        },
    }))
}

fn initial_migration_schedule_heights(
    current_target_height: u32,
    persisted_schedule_origin_height: Option<u32>,
    schedule_block_offset: u32,
) -> Result<(u32, u32), String> {
    let schedule_origin_height =
        persisted_schedule_origin_height.unwrap_or_else(|| current_target_height.saturating_sub(1));
    let target_height = schedule_origin_height
        .checked_add(1)
        .ok_or("Migration target height overflow")?;
    let scheduled_height = schedule_origin_height
        .checked_add(schedule_block_offset)
        .ok_or("Migration scheduled height overflow")?;
    Ok((target_height, scheduled_height))
}

#[cfg(test)]
mod schedule_height_tests {
    use super::initial_migration_schedule_heights;

    #[test]
    fn later_signing_batches_reuse_the_first_absolute_schedule() {
        assert_eq!(
            initial_migration_schedule_heights(900, None, 4).unwrap(),
            (900, 903)
        );
        assert_eq!(
            initial_migration_schedule_heights(950, Some(899), 4).unwrap(),
            (900, 903)
        );
    }
}

#[cfg(all(test, target_os = "macos"))]
mod ledger_ironwood_fixture_tests {
    use std::{env, fs};

    use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater};
    use zeroize::Zeroizing;

    use super::*;

    #[derive(Clone, Copy, Debug)]
    struct Nu6_3MainNetwork;

    impl consensus::Parameters for Nu6_3MainNetwork {
        fn network_type(&self) -> zcash_protocol::consensus::NetworkType {
            zcash_protocol::consensus::NetworkType::Main
        }

        fn activation_height(&self, nu: consensus::NetworkUpgrade) -> Option<BlockHeight> {
            Some(BlockHeight::from_u32(match nu {
                consensus::NetworkUpgrade::Overwinter => 1,
                consensus::NetworkUpgrade::Sapling => 2,
                consensus::NetworkUpgrade::Blossom => 3,
                consensus::NetworkUpgrade::Heartwood => 4,
                consensus::NetworkUpgrade::Canopy => 5,
                consensus::NetworkUpgrade::Nu5 => 6,
                consensus::NetworkUpgrade::Nu6 => 7,
                consensus::NetworkUpgrade::Nu6_1 => 8,
                consensus::NetworkUpgrade::Nu6_2 => 9,
                consensus::NetworkUpgrade::Nu6_3 => 10,
                consensus::NetworkUpgrade::Nu7
                | consensus::NetworkUpgrade::Nu8
                | consensus::NetworkUpgrade::Nu9 => return None,
            }))
        }
    }

    /// Generates a synthetic V6 PCZT with a real Ironwood spend controlled by
    /// account 0 on the attached Ledger. The output file is temporary test
    /// material and must never be broadcast.
    #[test]
    #[ignore = "requires an unlocked Ledger with the Zcash app open"]
    fn build_device_controlled_ironwood_pczt() -> Result<(), String> {
        let output_path = env::var("VIZOR_LEDGER_FIXTURE_PATH")
            .map_err(|_| "VIZOR_LEDGER_FIXTURE_PATH must name the temporary PCZT file")?;

        let encoded_ufvk = Zeroizing::new(crate::wallet::ledger::get_ufvk(0, 133, None)?);
        let ufvk = zcash_keys::keys::UnifiedFullViewingKey::decode(
            &WalletNetwork::Main,
            encoded_ufvk.as_str(),
        )
        .map_err(|e| format!("Decode Ledger UFVK: {e:?}"))?;
        let orchard_fvk = ufvk
            .orchard()
            .cloned()
            .ok_or("Ledger UFVK has no Orchard component")?;

        let recipient = orchard_fvk.address_at(0u32, orchard::keys::Scope::Internal);
        let input_value = orchard::value::NoteValue::from_raw(1_000_000);
        let rho = orchard::note::Rho::from_bytes(&[3; 32])
            .into_option()
            .ok_or("Synthetic Ironwood rho is invalid")?;
        let rseed = (0u8..=255)
            .find_map(|byte| orchard::note::RandomSeed::from_bytes([byte; 32], &rho).into_option())
            .ok_or("Could not construct a synthetic Ironwood rseed")?;
        let note = orchard::Note::from_parts(
            recipient,
            input_value,
            rho,
            rseed,
            orchard::note::NoteVersion::V3,
        )
        .into_option()
        .ok_or("Could not construct a synthetic Ironwood note")?;

        let merkle_path = dummy_orchard_merkle_path()?;
        let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
        let ironwood_anchor = merkle_path.root(cmx);
        let mut builder = Builder::new(
            Nu6_3MainNetwork,
            BlockHeight::from_u32(120),
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: None,
                ironwood_anchor: Some(ironwood_anchor),
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        builder
            .add_ironwood_spend::<std::convert::Infallible>(
                orchard_fvk.clone(),
                note,
                merkle_path,
            )
            .map_err(|e| format!("Add synthetic Ironwood spend: {e}"))?;
        builder
            .add_ironwood_output::<std::convert::Infallible>(
                Some(orchard_fvk.to_ovk(orchard::keys::Scope::Internal)),
                recipient,
                Zatoshis::const_from_u64(990_000),
                MemoBytes::empty(),
            )
            .map_err(|e| format!("Add synthetic Ironwood output: {e}"))?;

        let build_result = builder
            .build_for_pczt(
                voting_crypto_deps::rand::rngs::OsRng,
                &zcash_primitives::transaction::fees::zip317::FeeRule::standard(),
            )
            .map_err(|e| format!("Build synthetic Ironwood PCZT: {e}"))?;
        let created = Creator::build_from_parts(build_result.pczt_parts)
            .ok_or("Create synthetic Ironwood PCZT")?;
        let finalized = IoFinalizer::new(created)
            .finalize_io()
            .map_err(|e| format!("Finalize synthetic Ironwood PCZT IO: {e:?}"))?;
        let action_count = finalized.ironwood().actions().len();
        let derivation_path = vec![
            zip32::ChildIndex::hardened(32).index(),
            zip32::ChildIndex::hardened(133).index(),
            zip32::ChildIndex::hardened(0).index(),
        ];
        let pczt = Updater::new(finalized)
            .update_ironwood_with(|mut updater| {
                for action_index in 0..action_count {
                    updater.update_action_with(action_index, |mut action| {
                        action.set_spend_zip32_derivation(
                            orchard::pczt::Zip32Derivation::parse([0; 32], derivation_path.clone())
                                .expect("valid Ledger ZIP32 path"),
                        );
                        Ok(())
                    })?;
                }
                Ok(())
            })
            .map_err(|e| format!("Annotate synthetic Ironwood PCZT: {e:?}"))?
            .finish();
        let bytes = pczt
            .serialize()
            .map_err(|e| format!("Serialize synthetic Ironwood PCZT: {e:?}"))?;
        fs::write(&output_path, &bytes)
            .map_err(|e| format!("Write temporary PCZT {output_path}: {e}"))?;
        println!(
            "temporary Ironwood PCZT: {output_path} ({} bytes)",
            bytes.len()
        );
        Ok(())
    }
}

fn create_deferred_orchard_to_ironwood_pczt_from_prepared_note(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    note_ref: &super::migration::PreparedOrchardNoteRef,
    migration_index: u32,
    schedule_block_offset: u32,
    persisted_schedule_origin_height: Option<u32>,
) -> Result<Option<CreatedMigrationPczt>, String> {
    if note_ref.note_version != 2 {
        return Err("Prepared migration note is not an Orchard V2 note".to_string());
    }
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let scanned_height = u32::try_from(super::get_sync_progress(db_path, network)?.scanned_height)
        .map_err(|_| "Migration scanned height exceeds u32".to_string())?;
    if scanned_height == 0 {
        return Err("Wallet must sync before preparing migration signatures".to_string());
    }
    let notes =
        select_spendable_orchard_v2_notes(&db, account_id, BlockHeight::from(scanned_height))?;
    let Some(note) = notes.iter().find(|note| {
        format!("{}", note.txid()).eq_ignore_ascii_case(&note_ref.txid_hex)
            && note.output_index() as u32 == note_ref.output_index
    }) else {
        return Ok(None);
    };
    let note_value = note
        .note_value()
        .map(u64::from)
        .map_err(|e| format!("Prepared note value invalid: {e}"))?;
    if note_value != note_ref.value_zatoshi {
        return Err("Prepared note value changed before Keystone signing".to_string());
    }
    let predicted = PredictedMigrationNote {
        txid_hex: note_ref.txid_hex.clone(),
        output_index: note_ref.output_index,
        value_zatoshi: note_ref.value_zatoshi,
        note: *note.note(),
    };
    drop(db);

    let mut created = create_orchard_to_ironwood_pczt_from_predicted_note(
        db_path,
        network,
        account_uuid,
        &predicted,
        migration_index,
        schedule_block_offset,
        persisted_schedule_origin_height,
    )?;
    if let Some(message) = created.as_mut() {
        message.selected_note = note_ref.clone();
    }
    Ok(created)
}

fn sign_orchard_migration_pczt_with_usk(
    pczt_bytes: &[u8],
    orchard_spend_action_indices: &[usize],
    usk: &UnifiedSpendingKey,
) -> Result<Vec<u8>, String> {
    use pczt::roles::signer::Signer;

    if orchard_spend_action_indices.is_empty() {
        return Err("Migration PCZT has no Orchard spend actions".to_string());
    }
    let pczt = pczt::Pczt::parse(pczt_bytes).map_err(|e| format!("Parse migration PCZT: {e:?}"))?;
    let orchard_ask = orchard::keys::SpendAuthorizingKey::from(usk.orchard());
    let mut signer =
        Signer::new(pczt).map_err(|e| format!("Create migration PCZT signer: {e:?}"))?;
    for index in orchard_spend_action_indices {
        signer
            .sign_orchard(*index, &orchard_ask)
            .map_err(|e| format!("Sign migration PCZT action {index}: {e:?}"))?;
    }
    signer
        .finish()
        .serialize()
        .map_err(|e| format!("Serialize signed migration PCZT: {e:?}"))
}

fn create_orchard_to_ironwood_pczt_from_note(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    run_id: &str,
    note_ref: &super::migration::PreparedOrchardNoteRef,
    migration_index: u32,
    schedule_block_offset: u32,
    recovery_schedule_origin_height: Option<u32>,
    timing_policy: super::migration::MigrationTimingPolicy,
    allow_replacing_local_spend: bool,
) -> Result<Option<CreatedMigrationPczt>, String> {
    if note_ref.note_version != 2 {
        return Err("Prepared migration note is not an Orchard V2 note".to_string());
    }

    let db = open_wallet_db(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let account = db
        .get_account(account_id)
        .map_err(|e| format!("{e}"))?
        .ok_or("Account not found")?;
    let ufvk = account.ufvk().ok_or("Account cannot create PCZTs")?;
    let account_derivation = account.source().key_derivation();
    let orchard_fvk = ufvk
        .orchard()
        .cloned()
        .ok_or("Orchard viewing key not available")?;
    let recipient = orchard_fvk.address_at(0u32, orchard::keys::Scope::Internal);
    let internal_ovk = Some(orchard_fvk.to_ovk(orchard::keys::Scope::Internal));
    let memo = MemoBytes::empty();

    let (target_height, anchor_height) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read anchor height: {e}"))?
        .ok_or("Wallet must sync before migrating denominations")?;

    let orchard_selected = if allow_replacing_local_spend {
        let available_notes =
            select_spendable_orchard_v2_notes(&db, account_id, anchor_height)?;
        let Some(selected) = available_notes.iter().find(|selected| {
            format!("{}", selected.txid()).eq_ignore_ascii_case(&note_ref.txid_hex)
                && selected.output_index() as u32 == note_ref.output_index
        }) else {
            return Ok(None);
        };
        ReceivedNote::from_parts(
            *selected.internal_note_id(),
            *selected.txid(),
            selected.output_index(),
            *selected.note(),
            selected.spending_key_scope(),
            selected.note_commitment_tree_position(),
            selected.mined_height(),
            selected.max_shielding_input_height(),
        )
    } else {
        let txid = parse_txid_hex(&note_ref.txid_hex)?;
        let lock_policy = migration_locked_input_policy(run_id);
        let selected = db
            .get_spendable_note(
                &txid,
                ShieldedPool::Orchard,
                note_ref.output_index,
                target_height,
                LockFilter::Policy(&lock_policy),
            )
            .map_err(|e| format!("Failed to revalidate prepared note: {e}"))?;
        let Some(selected) = selected else {
            return Ok(None);
        };
        let orchard_note = match selected.note() {
            Note::Orchard { note, .. } => *note,
            Note::Sapling(_) => return Err("Prepared note revalidated as Sapling".to_string()),
        };
        ReceivedNote::from_parts(
            *selected.internal_note_id(),
            *selected.txid(),
            selected.output_index(),
            orchard_note,
            selected.spending_key_scope(),
            selected.note_commitment_tree_position(),
            selected.mined_height(),
            selected.max_shielding_input_height(),
        )
    };
    let orchard_note = *orchard_selected.note();
    if orchard_note.version() != orchard::note::NoteVersion::V2 {
        return Err("Prepared note revalidated as non-V2 Orchard".to_string());
    }
    let selected_value: Zatoshis = orchard_note
        .value()
        .inner()
        .try_into()
        .map_err(|e| format!("Prepared note value invalid: {e}"))?;
    if u64::from(selected_value) != note_ref.value_zatoshi {
        return Err("Prepared note value changed during revalidation".to_string());
    }
    // The recovery origin controls only the broadcast ladder. Build at the
    // live target so the transaction matches the current consensus branch.
    let child_target_height: u32 = target_height.into();
    let schedule_origin_height = recovery_schedule_origin_height
        .ok_or("Migration rebuild schedule generation is missing its origin")?;
    let scheduled_height = schedule_origin_height
        .checked_add(schedule_block_offset)
        .ok_or("Migration scheduled height overflow")?;
    drop(db);
    let Some((anchor_boundary_height, orchard_anchor, orchard_witness)) =
        orchard_anchor_and_witness_for_prepared_note(
            db_path,
            network,
            account_uuid,
            note_ref,
            None,
            timing_policy,
        )?
    else {
        return Ok(None);
    };
    let orchard_inputs = [(orchard_note, orchard_witness)];
    let fee_rule = ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target_height));
    let make_builder = |ironwood_amount: Zatoshis| {
        let mut builder =
            migration_child_builder(
                network,
                BlockHeight::from(child_target_height),
                BlockHeight::from(scheduled_height),
                orchard_anchor,
            )?;

        for (note, merkle_path) in orchard_inputs.iter() {
            builder
                .add_orchard_spend::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                    orchard_fvk.clone(),
                    *note,
                    merkle_path.clone(),
                )
                .map_err(|e| format!("Add migration Orchard spend failed: {e}"))?;
        }
        builder
            .add_ironwood_output::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                internal_ovk.clone(),
                recipient,
                ironwood_amount,
                memo.clone(),
            )
            .map_err(|e| format!("Add migration Ironwood output failed: {e}"))?;
        Ok::<_, String>(builder)
    };

    let builder_with_minimum_amount = make_builder(
        Zatoshis::from_u64(MIN_IRONWOOD_MIGRATION_OUTPUT_ZATOSHI)
            .map_err(|_| "Bad migration minimum output")?,
    )?;
    let fee_amount = builder_with_minimum_amount
        .get_fee(&fee_rule)
        .map_err(|e| format!("Failed to estimate exact-note migration fee: {e}"))?;
    if selected_value <= fee_amount {
        return Ok(None);
    }
    let migrated_amount: Zatoshis = (selected_value - fee_amount)
        .ok_or_else(|| "Exact-note migration amount underflow".to_string())?;
    if !super::migration::is_zip318_canonical_denomination(u64::from(migrated_amount)) {
        return Err(
            "Exact-note migration amount is not a ZIP 318 canonical denomination".to_string(),
        );
    }
    let builder = if migrated_amount
        == Zatoshis::from_u64(MIN_IRONWOOD_MIGRATION_OUTPUT_ZATOSHI)
            .map_err(|_| "Bad migration minimum output")?
    {
        builder_with_minimum_amount
    } else {
        make_builder(migrated_amount)?
    };

    let build_result = builder
        .build_for_pczt(voting_crypto_deps::rand::rngs::OsRng, &fee_rule)
        .map_err(|e| format!("Build exact-note migration PCZT failed: {e}"))?;
    let expiry_height = u32::from(build_result.pczt_parts.expiry_height);
    let built_pczt = pczt_from_build_result(
        build_result,
        network,
        account_derivation,
        orchard_inputs.len(),
        0,
    )?;
    Ok(Some(CreatedMigrationPczt {
        part_index: migration_index.saturating_sub(1),
        id: format!("migration-{migration_index}"),
        base_pczt: built_pczt.bytes,
        orchard_spend_action_indices: built_pczt.orchard_spend_action_indices,
        pczt_with_proofs: None,
        redacted_pczt: built_pczt.redacted_bytes,
        target_height: child_target_height,
        anchor_boundary_height: Some(anchor_boundary_height),
        expiry_height,
        scheduled_height,
        fee_zatoshi: u64::from(fee_amount),
        migrated_zatoshi: u64::from(migrated_amount),
        selected_note: note_ref.clone(),
    }))
}
