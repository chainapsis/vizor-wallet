/// Private migration signs later parts long after it starts; a Vault
/// account cannot. Refuses before anything is stored, and fails closed when
/// the account cannot be read.
fn require_private_migration_signer(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<(), String> {
    use zcash_client_backend::data_api::{Account as _, WalletRead as _};
    let id = parse_account_uuid(account_uuid)?;
    let db = open_wallet_db_for_read(db_path, network)?;
    let account = db
        .get_account(id)
        .map_err(|e| format!("Read the migration account: {e}"))?
        .ok_or("Account not found")?;
    crate::wallet::signer_capability::require(
        crate::wallet::keys::hardware_signer_kind(account.source()),
        crate::wallet::signer_capability::SignerCapability::IronwoodMigrationPrivate,
    )
}

pub(crate) fn create_or_resume_private_migration_draft(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    approved_schedule: Vec<super::migration::MigrationScheduleEntry>,
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
) -> Result<String, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    require_private_migration_signer(db_path, network, account_uuid)?;
    let active_run = super::migration::active_migration_run(db_path, account_uuid, network)?;
    let draft_run = active_run.as_ref().filter(|run| {
        run.phase == super::migration::PHASE_AWAITING_PREPARATION
            || run.phase == super::migration::PHASE_AWAITING_DENOMINATION_SIGNATURE
    });
    let target_values_zatoshi =
        migration_target_values_for_request(draft_run, Some(&approved_schedule))?
            .ok_or("Approved migration schedule is empty")?;
    let plan = get_orchard_migration_private_plan_for_targets(
        db_path,
        network,
        account_uuid,
        preparation_timing_policy,
        Some(&target_values_zatoshi),
    )?
    .ok_or("Migration plan is unavailable")?;
    plan.ensure_first_part_precedes_upgrade_hold(network, &approved_schedule)?;
    super::migration::create_or_resume_private_migration_draft(
        db_path,
        account_uuid,
        network,
        &plan.target_values_zatoshi,
        &approved_schedule,
        preparation_timing_policy,
    )
}

pub(crate) fn prepare_orchard_migration_denominations_pczt(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    approved_schedule: Option<&[super::migration::MigrationScheduleEntry]>,
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
) -> Result<KeystoneMigrationSigningRequest, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    require_private_migration_signer(db_path, network, account_uuid)?;
    let draft_run = super::migration::active_migration_run(db_path, account_uuid, network)?;
    if draft_run.is_none()
        && super::migration::migration_reserves_orchard_inputs(db_path, account_uuid, network)?
    {
        return Err("Migration recovery must complete before preparing a new run".to_string());
    }
    if draft_run.as_ref().is_some_and(|run| {
        run.phase != super::migration::PHASE_AWAITING_PREPARATION
            && run.phase != super::migration::PHASE_AWAITING_DENOMINATION_SIGNATURE
    }) {
        return Err("Migration already has an active run. Start migration next.".to_string());
    }
    super::migration::ensure_migration_can_start_at_wallet_tip(db_path, network)?;
    if let Some(run) = &draft_run {
        super::migration::refresh_draft_schedule_for_upgrade(
            db_path,
            &run.run_id,
            network,
            approved_schedule.unwrap_or_default(),
        )?;
    }
    {
        let mut request_store = keystone_single_qr_migration_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone single QR request store: {e}"))?;
        ensure_no_live_single_qr_migration_request(&mut request_store, account_uuid, network)?;
    }
    {
        let mut request_store = keystone_denomination_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone denomination request store: {e}"))?;
        ensure_no_live_denomination_request(&mut request_store, account_uuid, network)?;
    }

    let (preparation_policy_for_build, migration_policy_for_build) = match &draft_run {
        Some(run) => (
            super::migration::preparation_timing_policy_for_run(db_path, &run.run_id)?,
            super::migration::timing_policy_for_run(db_path, &run.run_id, network)?,
        ),
        None => (
            preparation_timing_policy,
            super::migration::configured_timing_policy(network),
        ),
    };
    let schedule = match &draft_run {
        Some(run) => super::migration::approved_schedule_for_run(db_path, &run.run_id)?,
        None => approved_schedule.unwrap_or_default().to_vec(),
    };
    ensure_first_part_precedes_upgrade_hold(
        db_path,
        network,
        account_uuid,
        preparation_policy_for_build,
        &schedule,
    )?;
    let target_values_zatoshi =
        migration_target_values_for_request(draft_run.as_ref(), approved_schedule)?;
    let split = with_wallet_db_write_lock("send.migration.prepare_denominations_pczt", || {
        create_padded_orchard_denomination_pczts(
            db_path,
            network,
            account_uuid,
            preparation_policy_for_build,
            migration_policy_for_build,
            target_values_zatoshi.as_deref(),
        )
    })?;
    let Some(split) = split else {
        return Err(
            "Create migration denominations failed: insufficient spendable Orchard funds"
                .to_string(),
        );
    };
    if let Some(run) = &draft_run {
        if run.target_values_zatoshi != split.plan.migration_outputs {
            return Err("Saved Keystone migration plan no longer matches this balance".to_string());
        }
    }

    let request_id = new_keystone_migration_request_id("denominations");
    let messages = split
        .stages
        .iter()
        .map(|stage| {
            keystone_migration_message(
                &stage.id,
                &stage.redacted_pczt,
                stage.orchard_spend_action_indices.len(),
            )
        })
        .collect::<Vec<_>>();
    if !messages.is_empty() {
        validate_keystone_migration_messages(&messages)?;
    }
    let root_proofs = split
        .stages
        .iter()
        .filter(|stage| !stage.deferred)
        .map(|stage| (stage.id.clone(), stage.base_pczt.clone()))
        .collect::<Vec<_>>();
    if root_proofs.is_empty() && !split.stages.is_empty() {
        return Err("Padded denomination plan has no immediately provable root".to_string());
    }
    let request_state = if root_proofs.is_empty() {
        KeystoneMigrationRequestState::ProofReady
    } else {
        KeystoneMigrationRequestState::Proofing
    };
    let mut request_store = keystone_denomination_requests()
        .lock()
        .map_err(|e| format!("Lock Keystone denomination request store: {e}"))?;
    request_store.insert(
        request_id.clone(),
        StoredDenominationPczt {
            account_uuid: account_uuid.to_string(),
            network,
            preparation_timing_policy: preparation_policy_for_build,
            state: request_state,
            proof_error: None,
            draft_run_id: draft_run.map(|run| run.run_id),
            split_stages: split.stages,
            direct_prepared_refs: split.direct_prepared_refs,
            total_migratable_zatoshi: split.total_migratable_zatoshi,
            plan: split.plan,
        },
    );
    drop(request_store);
    if !root_proofs.is_empty() {
        spawn_denomination_proof_worker(request_id.clone(), root_proofs);
    }

    Ok(KeystoneMigrationSigningRequest {
        request_id,
        messages,
        signing_batch_limit: super::migration::MIGRATION_KEYSTONE_BATCH_MAX_PARTS,
    })
}

fn migration_target_values_for_request(
    draft_run: Option<&super::migration::ActiveRun>,
    approved_schedule: Option<&[super::migration::MigrationScheduleEntry]>,
) -> Result<Option<Vec<u64>>, String> {
    if let Some(run) = draft_run {
        return Ok(Some(run.target_values_zatoshi.clone()));
    }

    match approved_schedule {
        None | Some([]) => Ok(None),
        Some(schedule) => super::migration::target_values_from_schedule(schedule).map(Some),
    }
}

pub(crate) async fn complete_orchard_migration_denominations_pczt(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    request_id: &str,
    signed_messages: Vec<KeystoneSignedMigrationMessage>,
    pending_password: &[u8],
    pending_salt_base64: &str,
    approved_schedule: Vec<super::migration::MigrationScheduleEntry>,
) -> Result<IronwoodMigrationResult, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    let signed_by_id = if signed_messages.is_empty() {
        HashMap::new()
    } else {
        signed_migration_messages_by_id(request_id, signed_messages)?
    };
    let stored = {
        let mut store = keystone_denomination_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone denomination request store: {e}"))?;
        let stored = store.get_mut(request_id).ok_or_else(|| {
            format!("Keystone denomination request {request_id} was not found or was already used")
        })?;
        if stored.account_uuid != account_uuid || stored.network != network {
            return Err(
                "Signed denomination request does not match the active account".to_string(),
            );
        }
        if signed_by_id.len() != stored.split_stages.len() {
            return Err(format!(
                "Keystone returned {} signed messages for {} requested denomination splits",
                signed_by_id.len(),
                stored.split_stages.len()
            ));
        }
        match stored.state {
            KeystoneMigrationRequestState::Proofing => {
                return Err(
                    "Vizor is still finishing migration proofs. Try again shortly.".to_string(),
                );
            }
            KeystoneMigrationRequestState::ProofFailed => {
                return Err(stored.proof_error.clone().unwrap_or_else(|| {
                    "Vizor proof generation failed. Reject and prepare a new request.".to_string()
                }));
            }
            KeystoneMigrationRequestState::Completing => {
                return Err("Keystone denomination request is already completing".to_string());
            }
            KeystoneMigrationRequestState::ProofReady => {}
        }
        if stored
            .split_stages
            .iter()
            .any(|stage| !stage.deferred && stage.pczt_with_proofs.is_none())
        {
            return Err("Keystone denomination root proofs are not ready".to_string());
        }
        stored.state = KeystoneMigrationRequestState::Completing;
        StoredDenominationCompletion {
            draft_run_id: stored.draft_run_id.clone(),
            preparation_timing_policy: stored.preparation_timing_policy,
            split_stages: stored.split_stages.clone(),
            direct_prepared_refs: stored.direct_prepared_refs.clone(),
            total_migratable_zatoshi: stored.total_migratable_zatoshi,
            plan: stored.plan.clone(),
        }
    };

    for stage in &stored.split_stages {
        if !signed_by_id.contains_key(&stage.id) {
            reset_denomination_request_after_failed_completion(request_id);
            return Err(format!("Keystone result missing {}", stage.id));
        }
    }
    let prepared_refs =
        prepared_refs_from_denomination_split(&stored.direct_prepared_refs, &stored.split_stages);
    let finalize_result = (|| -> Result<String, String> {
        let denomination_stages =
            signed_denomination_stage_inserts(&stored.split_stages, &signed_by_id)?;
        if let Some(run_id) = stored.draft_run_id.as_deref() {
            super::migration::finalize_private_migration_draft(
                db_path,
                run_id,
                account_uuid,
                network,
                &stored.plan,
                &prepared_refs,
                Vec::new(),
                denomination_stages,
                pending_password,
                pending_salt_base64,
            )?;
            Ok(run_id.to_string())
        } else {
            super::migration::create_run_with_staged_denominations_and_signed_children(
                db_path,
                account_uuid,
                network,
                &stored.plan,
                &prepared_refs,
                Vec::new(),
                denomination_stages,
                Some(&approved_schedule),
                stored.preparation_timing_policy,
                pending_password,
                pending_salt_base64,
            )
        }
    })();
    let run_id = match finalize_result {
        Ok(run_id) => run_id,
        Err(e) => {
            reset_denomination_request_after_failed_completion(request_id);
            return Err(e);
        }
    };
    if let Ok(mut store) = keystone_denomination_requests().lock() {
        store.remove(request_id);
    }

    if stored.split_stages.is_empty() {
        return Ok(IronwoodMigrationResult {
            txids: String::new(),
            status: super::migration::PHASE_READY_TO_MIGRATE.to_string(),
            broadcasted_count: 0,
            total_count: prepared_refs.len() as u32,
            message: Some(
                "Existing denomination notes are ready for migration signing.".to_string(),
            ),
            fee_zatoshi: 0,
            migrated_zatoshi: stored.total_migratable_zatoshi,
        });
    }

    let Some(broadcast) = broadcast_pending_denomination_stages(
        db_path,
        lightwalletd_url,
        network,
        &run_id,
        pending_password,
        pending_salt_base64,
        MigrationBroadcastPolicy::FOREGROUND,
    )
    .await?
    else {
        return Err(
            "Migration denomination split has no broadcastable root transaction".to_string(),
        );
    };

    Ok(migration_result_from_split_broadcast(
        broadcast,
        prepared_refs.len() as u32,
        stored.split_stages.iter().try_fold(0u64, |total, stage| {
            total
                .checked_add(stage.fee_zatoshi)
                .ok_or("Denomination stage fee total overflow")
        })?,
        stored.total_migratable_zatoshi,
    ))
}

pub(crate) fn prepare_orchard_migration_single_qr_pczt(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    approved_schedule: Vec<super::migration::MigrationScheduleEntry>,
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
) -> Result<KeystoneMigrationSigningRequest, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    require_private_migration_signer(db_path, network, account_uuid)?;
    if super::migration::migration_reserves_orchard_inputs(db_path, account_uuid, network)? {
        return Err("Migration already has an active run.".to_string());
    }
    super::migration::ensure_migration_can_start_at_wallet_tip(db_path, network)?;
    {
        let mut store = keystone_denomination_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone denomination request store: {e}"))?;
        ensure_no_live_denomination_request(&mut store, account_uuid, network)?;
    }
    {
        let mut store = keystone_single_qr_migration_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone single QR request store: {e}"))?;
        ensure_no_live_single_qr_migration_request(&mut store, account_uuid, network)?;
    }

    ensure_first_part_precedes_upgrade_hold(
        db_path,
        network,
        account_uuid,
        preparation_timing_policy,
        &approved_schedule,
    )?;
    let target_values_zatoshi = super::migration::target_values_from_schedule(&approved_schedule)?;
    let split = with_wallet_db_write_lock("send.migration.prepare_single_qr_pczt", || {
        create_padded_orchard_denomination_pczts(
            db_path,
            network,
            account_uuid,
            preparation_timing_policy,
            super::migration::configured_timing_policy(network),
            Some(&target_values_zatoshi),
        )
    })?;
    let Some(split) = split else {
        return Err(
            "Create migration denominations failed: insufficient spendable Orchard funds"
                .to_string(),
        );
    };

    let total_messages = split
        .predicted_notes
        .len()
        .checked_add(split.stages.len())
        .ok_or("Keystone migration message count overflow")?;
    let next_height = u32::try_from(super::get_sync_progress(db_path, network)?.chain_tip_height)
        .map_err(|_| "Migration chain tip exceeds u32".to_string())?
        .saturating_add(1);
    super::migration::validate_new_run_schedule(
        &approved_schedule,
        &split.plan.migration_outputs,
        network,
        super::migration::configured_timing_policy(network),
        next_height,
    )?;
    let mut child_messages = Vec::with_capacity(split.predicted_notes.len());
    for (index, predicted) in split.predicted_notes.iter().enumerate() {
        let part_index = index as u32;
        let block_offset = super::migration::schedule_block_offset_for_part(
            &approved_schedule,
            &split.plan.migration_outputs,
            part_index,
            split.plan.migration_outputs[part_index as usize],
        )
        .ok_or("Generated migration schedule is missing a child")?;
        let pczt = create_orchard_to_ironwood_pczt_from_predicted_note(
            db_path,
            network,
            account_uuid,
            predicted,
            (index + 1) as u32,
            block_offset,
            None,
        )?
        .ok_or("Predicted migration note is below the migration fee threshold")?;
        child_messages.push(pczt);
    }

    let request_id = new_keystone_migration_request_id("single");
    let mut messages = Vec::with_capacity(total_messages);
    messages.extend(split.stages.iter().map(|stage| {
        keystone_migration_message(
            &stage.id,
            &stage.redacted_pczt,
            stage.orchard_spend_action_indices.len(),
        )
    }));
    messages.extend(child_messages.iter().map(|message| {
        keystone_migration_message(
            &message.id,
            &message.redacted_pczt,
            message.orchard_spend_action_indices.len(),
        )
    }));
    validate_keystone_migration_messages(&messages)?;

    let root_proofs = split
        .stages
        .iter()
        .filter(|stage| !stage.deferred)
        .map(|stage| (stage.id.clone(), stage.base_pczt.clone()))
        .collect::<Vec<_>>();
    if root_proofs.is_empty() && !split.stages.is_empty() {
        return Err("Padded denomination plan has no immediately provable root".to_string());
    }
    let request_state = if root_proofs.is_empty() {
        KeystoneMigrationRequestState::ProofReady
    } else {
        KeystoneMigrationRequestState::Proofing
    };
    let mut request_store = keystone_single_qr_migration_requests()
        .lock()
        .map_err(|e| format!("Lock Keystone single QR request store: {e}"))?;
    request_store.insert(
        request_id.clone(),
        StoredSingleQrMigrationPczt {
            account_uuid: account_uuid.to_string(),
            network,
            preparation_timing_policy,
            state: request_state,
            proof_error: None,
            split_stages: split.stages,
            direct_prepared_refs: split.direct_prepared_refs,
            total_migratable_zatoshi: split.total_migratable_zatoshi,
            plan: split.plan,
            child_messages,
            approved_schedule,
        },
    );
    drop(request_store);
    if !root_proofs.is_empty() {
        spawn_single_qr_split_proof_worker(request_id.clone(), root_proofs);
    }

    Ok(KeystoneMigrationSigningRequest {
        request_id,
        messages,
        signing_batch_limit: super::migration::MIGRATION_KEYSTONE_BATCH_MAX_PARTS,
    })
}

pub(crate) async fn complete_orchard_migration_single_qr_pczt(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    request_id: &str,
    signed_messages: Vec<KeystoneSignedMigrationMessage>,
    pending_password: &[u8],
    pending_salt_base64: &str,
) -> Result<IronwoodMigrationResult, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    let signed_by_id = signed_migration_messages_by_id(request_id, signed_messages)?;
    if super::migration::migration_reserves_orchard_inputs(db_path, account_uuid, network)? {
        return Err(
            "Migration already has an active run. Reject this Keystone request.".to_string(),
        );
    }

    let stored = {
        let mut store = keystone_single_qr_migration_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone single QR request store: {e}"))?;
        let stored = store.get_mut(request_id).ok_or_else(|| {
            format!("Keystone migration request {request_id} was not found or was already used")
        })?;
        if stored.account_uuid != account_uuid || stored.network != network {
            return Err("Signed migration request does not match the active account".to_string());
        }
        let expected_count = stored
            .child_messages
            .len()
            .checked_add(stored.split_stages.len())
            .ok_or("Keystone migration message count overflow")?;
        if signed_by_id.len() != expected_count {
            return Err(format!(
                "Keystone returned {} signed messages for {} requested messages",
                signed_by_id.len(),
                expected_count
            ));
        }
        match stored.state {
            KeystoneMigrationRequestState::Proofing => {
                return Err(
                    "Vizor is still finishing migration proofs. Try again shortly.".to_string(),
                );
            }
            KeystoneMigrationRequestState::ProofFailed => {
                return Err(stored.proof_error.clone().unwrap_or_else(|| {
                    "Vizor proof generation failed. Reject and prepare a new request.".to_string()
                }));
            }
            KeystoneMigrationRequestState::Completing => {
                return Err("Keystone migration request is already completing".to_string());
            }
            KeystoneMigrationRequestState::ProofReady => {}
        }
        if stored
            .split_stages
            .iter()
            .any(|stage| !stage.deferred && stage.pczt_with_proofs.is_none())
        {
            return Err("Keystone denomination root proofs are not ready".to_string());
        }
        stored.state = KeystoneMigrationRequestState::Completing;
        StoredSingleQrMigrationCompletion {
            preparation_timing_policy: stored.preparation_timing_policy,
            split_stages: stored.split_stages.clone(),
            direct_prepared_refs: stored.direct_prepared_refs.clone(),
            total_migratable_zatoshi: stored.total_migratable_zatoshi,
            plan: stored.plan.clone(),
            child_messages: stored.child_messages.clone(),
            approved_schedule: stored.approved_schedule.clone(),
        }
    };

    for id in stored
        .split_stages
        .iter()
        .map(|stage| stage.id.as_str())
        .chain(stored.child_messages.iter().map(|child| child.id.as_str()))
    {
        if !signed_by_id.contains_key(id) {
            reset_single_qr_request_after_failed_completion(request_id);
            return Err(format!("Keystone result missing {id}"));
        }
    }

    let prepared_refs =
        prepared_refs_from_denomination_split(&stored.direct_prepared_refs, &stored.split_stages);

    let finalize_result = (|| -> Result<String, String> {
        let denomination_stages =
            signed_denomination_stage_inserts(&stored.split_stages, &signed_by_id)?;
        let signed_children = stored
            .child_messages
            .iter()
            .map(|child| {
                let mut selected_note = child.selected_note.clone();
                selected_note.nullifier_hex = None;
                let sigs = signed_by_id
                    .get(&child.id)
                    .ok_or_else(|| format!("Keystone result missing {}", child.id))?
                    .clone();
                super::pczt::preflight_orchard_spend_auth_signatures(&child.base_pczt, &sigs)?;
                Ok(super::migration::SignedMigrationPcztInsert {
                    message_id: child.id.clone(),
                    child_index: child.part_index,
                    base_pczt: child.base_pczt.clone(),
                    sigs,
                    target_height: child.target_height,
                    anchor_boundary_height: child.anchor_boundary_height,
                    expiry_height: child.expiry_height,
                    scheduled_height: child.scheduled_height,
                    value_zatoshi: child.migrated_zatoshi,
                    fee_zatoshi: child.fee_zatoshi,
                    selected_note: selected_note.clone(),
                    metadata: super::migration::PendingMigrationTxMetadata {
                        tx_kind: "migration".to_string(),
                        funding_account_uuid: account_uuid.to_string(),
                        selected_note,
                    },
                })
            })
            .collect::<Result<Vec<_>, String>>()?;
        super::migration::create_run_with_staged_denominations_and_signed_children(
            db_path,
            account_uuid,
            network,
            &stored.plan,
            &prepared_refs,
            signed_children,
            denomination_stages,
            Some(&stored.approved_schedule),
            stored.preparation_timing_policy,
            pending_password,
            pending_salt_base64,
        )
    })();
    let run_id = match finalize_result {
        Ok(run_id) => run_id,
        Err(e) => {
            reset_single_qr_request_after_failed_completion(request_id);
            return Err(e);
        }
    };
    if let Ok(mut store) = keystone_single_qr_migration_requests().lock() {
        store.remove(request_id);
    }

    if stored.split_stages.is_empty() {
        let fallback_total_count = prepared_refs.len() as u32;
        let finalized = finalize_presigned_migration_children(
            db_path,
            network,
            account_uuid,
            &run_id,
            pending_password,
            pending_salt_base64,
            MigrationBroadcastPolicy::FOREGROUND,
        )?;
        if finalized == 0 {
            return Ok(prepared_notes_not_spendable_result(
                fallback_total_count,
                stored.total_migratable_zatoshi,
            ));
        }
        return broadcast_due_scheduled_migration_txs(
            db_path,
            lightwalletd_url,
            network,
            &run_id,
            pending_password,
            pending_salt_base64,
            fallback_total_count,
            stored.total_migratable_zatoshi,
            MigrationBroadcastPolicy::FOREGROUND,
        )
        .await
        .map(|advance| advance.result);
    }

    let Some(broadcast) = broadcast_pending_denomination_stages(
        db_path,
        lightwalletd_url,
        network,
        &run_id,
        pending_password,
        pending_salt_base64,
        MigrationBroadcastPolicy::FOREGROUND,
    )
    .await?
    else {
        return Err(
            "Migration denomination split has no broadcastable root transaction".to_string(),
        );
    };

    Ok(migration_result_from_split_broadcast(
        broadcast,
        prepared_refs.len() as u32,
        stored
            .split_stages
            .iter()
            .map(|stage| stage.fee_zatoshi)
            .sum(),
        stored.total_migratable_zatoshi,
    ))
}

/// `keystone_batch` selects Keystone's compact batch view. Ledger needs the
/// standard signer view, which keeps every spend's `alpha`.
pub(crate) fn prepare_orchard_migration_immediate_pczt(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    approved_plan: OrchardMigrationImmediatePlan,
    keystone_batch: bool,
) -> Result<KeystoneMigrationSigningRequest, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    if super::migration::migration_reserves_orchard_inputs(db_path, account_uuid, network)? {
        return Err("An Ironwood migration is already in progress for this account".to_string());
    }
    {
        let mut store = keystone_immediate_migration_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone Immediate migration request store: {e}"))?;
        ensure_no_live_immediate_migration_request(&mut store, account_uuid, network)?;
    }

    let built =
        build_orchard_migration_immediate_pczt(db_path, network, account_uuid, approved_plan)?;
    let redacted_pczt = if keystone_batch {
        super::pczt::redact_pczt_for_batch_signer(&built.base_pczt)?
    } else {
        super::pczt::redact_pczt_for_signer(&built.base_pczt)?
    };
    let request_id = new_keystone_migration_request_id("immediate");
    let message_id = format!("{request_id}-transaction");
    let messages = vec![keystone_migration_message(
        &message_id,
        &redacted_pczt,
        built.orchard_spend_action_indices.len(),
    )];
    validate_keystone_migration_messages(&messages)?;
    let base_pczt = built.base_pczt.clone();
    let mut store = keystone_immediate_migration_requests()
        .lock()
        .map_err(|e| format!("Lock Keystone Immediate migration request store: {e}"))?;
    ensure_no_live_immediate_migration_request(&mut store, account_uuid, network)?;
    store.insert(
        request_id.clone(),
        StoredImmediateMigrationPczt {
            account_uuid: account_uuid.to_string(),
            network,
            target_height: built.target_height,
            message_id,
            state: KeystoneMigrationRequestState::Proofing,
            proof_error: None,
            base_pczt: built.base_pczt,
            pczt_with_proofs: None,
            fee_zatoshi: built.fee_zatoshi,
            migrated_zatoshi: built.migrated_zatoshi,
            input_lock: Some(built.input_lock),
        },
    );
    drop(store);
    spawn_immediate_migration_proof_worker(request_id.clone(), base_pczt);

    Ok(KeystoneMigrationSigningRequest {
        request_id,
        messages,
        signing_batch_limit: 1,
    })
}

/// The message id and wallet-owned original of a prepared Immediate request.
/// Vault verifies the whole transaction, not a signer-redacted view.
pub(crate) fn immediate_migration_original(
    request_id: &str,
    account_uuid: &str,
    network: WalletNetwork,
) -> Result<(String, Vec<u8>), String> {
    let store = keystone_immediate_migration_requests()
        .lock()
        .map_err(|e| format!("Lock Keystone Immediate migration request store: {e}"))?;
    let stored = store
        .get(request_id)
        .filter(|stored| stored.account_uuid == account_uuid && stored.network == network)
        .ok_or("Immediate migration request is unavailable")?;
    Ok((stored.message_id.clone(), stored.base_pczt.clone()))
}

pub(crate) async fn complete_orchard_migration_immediate_pczt(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    request_id: &str,
    signed_messages: Vec<KeystoneSignedMigrationMessage>,
) -> Result<IronwoodMigrationResult, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    let mut signed_by_id = signed_migration_messages_by_id(request_id, signed_messages)?;
    let mut stored = {
        let mut store = keystone_immediate_migration_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone Immediate migration request store: {e}"))?;
        let stored = store.get(request_id).ok_or_else(|| {
            format!(
                "Keystone Immediate migration request {request_id} was not found or was already used"
            )
        })?;
        if stored.account_uuid != account_uuid || stored.network != network {
            return Err(
                "Signed Immediate migration request does not match the active account".to_string(),
            );
        }
        if signed_by_id.len() != 1 || !signed_by_id.contains_key(&stored.message_id) {
            return Err("Keystone returned a different Immediate migration message".to_string());
        }
        match stored.state {
            KeystoneMigrationRequestState::Proofing => {
                return Err(
                    "Vizor is still finishing migration proofs. Try again shortly.".to_string(),
                );
            }
            KeystoneMigrationRequestState::ProofFailed => {
                return Err(stored.proof_error.clone().unwrap_or_else(|| {
                    "Vizor proof generation failed. Reject and prepare a new request.".to_string()
                }));
            }
            KeystoneMigrationRequestState::Completing => {
                return Err(
                    "Keystone Immediate migration request is already completing".to_string()
                );
            }
            KeystoneMigrationRequestState::ProofReady => {}
        }
        if stored.pczt_with_proofs.is_none() {
            return Err("Keystone Immediate migration proofs are not ready".to_string());
        }
        store
            .remove(request_id)
            .ok_or("Keystone Immediate migration request disappeared")?
    };
    // Signing can outlast the build-time hold check, and the wallet's tip can
    // trail the server's; dropping the request releases its inputs.
    let held = upgrade_holds_transaction_at_live_tip(
        db_path,
        lightwalletd_url,
        network,
        stored.target_height,
    )
    .await;
    match held {
        Ok(false) => {}
        Ok(true) => {
            return Err(crate::wallet::network_upgrade::START_HOLD_MESSAGE.to_string());
        }
        // Keep the signed request for a retry rather than send unchecked.
        Err(error) => {
            if let Ok(mut store) = keystone_immediate_migration_requests().lock() {
                store.insert(request_id.to_string(), stored);
            }
            return Err(error);
        }
    }
    let signatures = signed_by_id
        .remove(&stored.message_id)
        .ok_or("Keystone Immediate migration signature is missing")?;
    let extraction_result = (|| {
        super::pczt::preflight_orchard_spend_auth_signatures(&stored.base_pczt, &signatures)?;
        let proofed = stored
            .pczt_with_proofs
            .as_ref()
            .ok_or("Keystone Immediate migration proofs are not ready")?;
        super::pczt::apply_sigs_and_extract(proofed, &signatures, None, None)
    })();
    let extracted = match extraction_result {
        Ok(extracted) => extracted,
        Err(error) => {
            if let Ok(mut store) = keystone_immediate_migration_requests().lock() {
                store.insert(request_id.to_string(), stored);
            }
            return Err(error);
        }
    };
    let mut client =
        match crate::wallet::sync_engine::open_isolated_lwd_channel(lightwalletd_url).await {
            Ok(client) => client,
            Err(error) => {
                if let Ok(mut store) = keystone_immediate_migration_requests().lock() {
                    store.insert(request_id.to_string(), stored);
                }
                return Err(format!(
                    "Connect to lightwalletd for Immediate migration failed: {error}"
                ));
            }
        };
    let mut input_lock = stored
        .input_lock
        .take()
        .ok_or("Keystone Immediate migration input lock is missing")?;
    // A QR signing task can be cancelled or the process can terminate while
    // SendTransaction is in flight. Retain the durable recovery row before
    // starting the RPC so restart recovery cannot release a possibly-spent
    // input.
    input_lock.mark_broadcast_started()?;
    let response = match crate::wallet::sync_engine::send_transaction_with_status(
        &mut client,
        &extracted.raw_tx,
    )
    .await
    {
        Ok(response) => response,
        Err(status) => {
            let storage_message = match decrypt_and_store_migration_tx(
                db_path,
                network,
                &extracted.raw_tx,
            ) {
                Ok(()) => {
                    if let Err(error) = input_lock.release() {
                        log::warn!(
                                "Keystone Immediate migration stored after ambiguous broadcast but input unlock failed: {error}"
                            );
                    }
                    "The transaction was stored locally and will retry automatically during sync."
                        .to_string()
                }
                Err(error) => {
                    input_lock.retain_until_expiry();
                    format!("Local tracking also failed: {error}")
                }
            };
            return Ok(IronwoodMigrationResult {
                txids: extracted.txid.to_string(),
                status: CreatedBroadcastResult::PENDING_BROADCAST.to_string(),
                broadcasted_count: 0,
                total_count: 1,
                message: Some(format!(
                    "The Immediate migration broadcast response was unavailable ({status}) and may already be on the network. {storage_message}"
                )),
                fee_zatoshi: stored.fee_zatoshi,
                migrated_zatoshi: stored.migrated_zatoshi,
            });
        }
    };
    if let Some(error) = super::broadcast::send_response_rejection_error(&response) {
        return match input_lock.release() {
            Ok(()) => Err(error),
            Err(release_error) => Err(format!(
                "{error}; additionally failed to release Keystone Immediate migration inputs: \
                 {release_error}"
            )),
        };
    }
    let storage_error = decrypt_and_store_migration_tx(db_path, network, &extracted.raw_tx).err();
    if storage_error.is_some() {
        input_lock.retain_until_expiry();
    } else if let Err(error) = input_lock.release() {
        log::warn!("Keystone Immediate migration stored but input unlock failed: {error}");
    }

    Ok(IronwoodMigrationResult {
        txids: extracted.txid.to_string(),
        status: super::migration::PHASE_BROADCASTING.to_string(),
        broadcasted_count: 1,
        total_count: 1,
        message: storage_error.map(|error| {
            format!(
                "The Immediate migration was accepted, but local tracking failed: {error}. Sync will recover the transaction."
            )
        }),
        fee_zatoshi: stored.fee_zatoshi,
        migrated_zatoshi: stored.migrated_zatoshi,
    })
}

pub(crate) fn prepare_orchard_migration_batch_pczt(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<KeystoneMigrationSigningRequest, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    require_private_migration_signer(db_path, network, account_uuid)?;
    let run = super::migration::active_migration_run(db_path, account_uuid, network)?
        .ok_or("No active migration run")?;
    // Parts signed in the hold would target the old branch and stop the run;
    // signed once the next block is on the new branch, they carry on.
    super::migration::ensure_migration_can_start_at_wallet_tip(db_path, network)?;
    let chain_tip_height =
        u32::try_from(super::get_sync_progress(db_path, network)?.chain_tip_height)
            .map_err(|_| "Migration chain tip exceeds u32".to_string())?;
    if let Some(message) =
        pending_migration_policy_rebuild_message(db_path, network, &run.run_id, chain_tip_height)?
    {
        super::migration::retire_run_for_rebuild(db_path, network, &run.run_id, &message)?;
        return Err(message);
    }
    super::migration::mark_expired_pending_parts_for_resign(
        db_path,
        &run.run_id,
        chain_tip_height,
    )?;
    let recoveries = super::migration::pending_parts_needing_resign(db_path, &run.run_id)?;
    let initial_signing = recoveries.is_empty();
    let all_prepared_notes = super::migration::prepared_notes_for_run(db_path, &run.run_id)?;
    let pending_totals = super::migration::pending_totals_for_run(db_path, &run.run_id)?;
    let signed_child_pczt_count = super::migration::signed_child_pczt_count(db_path, &run.run_id)?;
    let recovery_part_indices = recoveries
        .iter()
        .map(|recovery| recovery.part_index)
        .collect::<Vec<_>>();
    let signing_part_indices = super::migration::select_migration_batch_signing_part_indices(
        u32::try_from(all_prepared_notes.len())
            .map_err(|_| "Prepared migration note count exceeds u32".to_string())?,
        pending_totals.total_count,
        signed_child_pczt_count,
        &recovery_part_indices,
    )?;
    let prepared_notes = if initial_signing {
        signing_part_indices
            .iter()
            .map(|part_index| {
                all_prepared_notes
                    .get(*part_index as usize)
                    .cloned()
                    .ok_or("Migration signing part is outside prepared notes")
            })
            .collect::<Result<Vec<_>, _>>()?
    } else {
        recoveries
            .iter()
            .take(signing_part_indices.len())
            .map(|recovery| recovery.selected_note.clone())
            .collect()
    };
    if !initial_signing && !prepared_note_spend_metadata_is_available(db_path, &run.run_id)? {
        return Err(
            "Prepared denomination notes are not spendable yet. Sync and try again.".to_string(),
        );
    }
    {
        let mut request_store = keystone_migration_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone migration request store: {e}"))?;
        ensure_no_live_migration_request(&mut request_store, account_uuid, network, &run.run_id)?;
    }

    let mut created = Vec::with_capacity(prepared_notes.len());
    let timing_policy = super::migration::timing_policy_for_run(db_path, &run.run_id, network)?;
    if initial_signing {
        super::migration::refresh_unsigned_schedule_for_upgrade(db_path, &run.run_id, network)?;
    }
    let approved_schedule = super::migration::approved_schedule_for_run(db_path, &run.run_id)?;
    let signed_schedule_origin =
        super::migration::signed_schedule_origin_for_run(db_path, &run.run_id)?;
    // Recovery batches consume the run's persisted recovery-schedule
    // generation, so every QR session extends one ladder instead of
    // anchoring a fresh per-batch ladder at its own chain tip; see
    // `ensure_rebuild_schedule_generation`.
    let recovery_generation = if initial_signing {
        None
    } else {
        Some(
            super::migration::ensure_rebuild_schedule_generation(
                db_path,
                &run.run_id,
                network,
                chain_tip_height,
            )?
            .ok_or("Migration rebuild schedule generation is missing its recovery parts")?,
        )
    };
    for (index, note_ref) in prepared_notes.iter().enumerate() {
        let part_index = *signing_part_indices
            .get(index)
            .ok_or("Migration signing selector omitted a prepared note")?;
        let schedule_block_offset = if initial_signing {
            super::migration::schedule_block_offset_for_part(
                &approved_schedule,
                &run.target_values_zatoshi,
                part_index,
                *run.target_values_zatoshi
                    .get(part_index as usize)
                    .ok_or("Migration part is outside the approved target list")?,
            )
            .ok_or("Approved migration schedule is missing a child")?
        } else {
            recovery_generation
                .as_ref()
                .zip(recoveries.get(index))
                .and_then(|(generation, recovery)| {
                    generation
                        .offsets_by_txid
                        .get(&recovery.old_txid_hex.to_ascii_lowercase())
                        .copied()
                })
                .ok_or("Migration rebuild schedule omitted a rebuilt part")?
        };
        let migration_index = part_index + 1;
        let pczt_result = if initial_signing {
            create_deferred_orchard_to_ironwood_pczt_from_prepared_note(
                db_path,
                network,
                account_uuid,
                note_ref,
                migration_index,
                schedule_block_offset,
                signed_schedule_origin,
            )
        } else {
            let recovery_origin_height = recovery_generation
                .as_ref()
                .map(|generation| generation.origin_height);
            with_wallet_db_write_lock("send.migration.prepare_exact_note_pczt", || {
                create_orchard_to_ironwood_pczt_from_note(
                    db_path,
                    network,
                    account_uuid,
                    &run.run_id,
                    note_ref,
                    migration_index,
                    schedule_block_offset,
                    recovery_origin_height,
                    timing_policy,
                    true,
                )
            })
        };
        let pczt = match pczt_result {
            Ok(pczt) => pczt,
            Err(e) if is_orchard_witness_not_ready_error(&e) => {
                mark_prepared_notes_waiting(db_path, &run.run_id)?;
                return Err(
                    "Prepared denomination notes are not spendable yet. Sync and try again."
                        .to_string(),
                );
            }
            Err(e) => return Err(e),
        };
        let Some(pczt) = pczt else {
            if initial_signing {
                return Err(
                    "Prepared denomination note is not available for Keystone signing. Sync and try again."
                        .to_string(),
                );
            } else {
                mark_prepared_notes_waiting(db_path, &run.run_id)?;
                return Err(
                    "Prepared denomination notes are not spendable yet. Sync and try again."
                        .to_string(),
                );
            }
        };
        if let Some(recovery) = recoveries.get(index) {
            if pczt.migrated_zatoshi != recovery.value_zatoshi {
                return Err("Expired migration denomination changed during rebuild".to_string());
            }
            if pczt.fee_zatoshi != recovery.fee_zatoshi {
                return Err(
                    "Canonical migration fee changed while rebuilding an expired part".to_string(),
                );
            }
        }
        created.push(pczt);
    }

    let request_id = new_keystone_migration_request_id("batch");
    let messages = created
        .iter()
        .map(|message| {
            keystone_migration_message(
                &message.id,
                &message.redacted_pczt,
                message.orchard_spend_action_indices.len(),
            )
        })
        .collect::<Vec<_>>();
    validate_keystone_migration_messages(&messages)?;
    let proof_worker_messages = created
        .iter()
        .map(|message| (message.id.clone(), message.base_pczt.clone()))
        .collect::<Vec<_>>();
    let mut request_store = keystone_migration_requests()
        .lock()
        .map_err(|e| format!("Lock Keystone migration request store: {e}"))?;
    request_store.insert(
        request_id.clone(),
        StoredMigrationPcztBatch {
            account_uuid: account_uuid.to_string(),
            network,
            run_id: run.run_id,
            fallback_total_count: run.target_values_zatoshi.len() as u32,
            fallback_migrated_zatoshi: run.target_values_zatoshi.iter().sum(),
            recovery_old_txids: recoveries
                .iter()
                .take(signing_part_indices.len())
                .map(|recovery| recovery.old_txid_hex.clone())
                .collect(),
            state: if initial_signing {
                KeystoneMigrationRequestState::ProofReady
            } else {
                KeystoneMigrationRequestState::Proofing
            },
            proof_error: None,
            messages: created,
        },
    );
    drop(request_store);
    if !initial_signing {
        spawn_migration_proof_worker(request_id.clone(), proof_worker_messages);
    }

    Ok(KeystoneMigrationSigningRequest {
        request_id,
        messages,
        signing_batch_limit: super::migration::MIGRATION_KEYSTONE_BATCH_MAX_PARTS,
    })
}

pub(crate) fn complete_orchard_migration_batch_pczt(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    request_id: &str,
    signed_messages: Vec<KeystoneSignedMigrationMessage>,
    pending_password: &[u8],
    pending_salt_base64: &str,
) -> Result<IronwoodMigrationResult, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    let signed_by_id = signed_migration_messages_by_id(request_id, signed_messages)?;
    let stored = {
        let mut store = keystone_migration_requests()
            .lock()
            .map_err(|e| format!("Lock Keystone migration request store: {e}"))?;
        let stored = store.get_mut(request_id).ok_or_else(|| {
            format!("Keystone migration request {request_id} was not found or was already used")
        })?;
        if stored.account_uuid != account_uuid || stored.network != network {
            return Err("Signed migration request does not match the active account".to_string());
        }
        if signed_by_id.len() != stored.messages.len() {
            return Err(format!(
                "Keystone returned {} signed messages for {} requested messages",
                signed_by_id.len(),
                stored.messages.len()
            ));
        }
        match stored.state {
            KeystoneMigrationRequestState::Proofing => {
                return Err(
                    "Vizor is still finishing migration proofs. Try again shortly.".to_string(),
                );
            }
            KeystoneMigrationRequestState::ProofFailed => {
                return Err(stored.proof_error.clone().unwrap_or_else(|| {
                    "Vizor proof generation failed. Reject and prepare a new request.".to_string()
                }));
            }
            KeystoneMigrationRequestState::Completing => {
                return Err("Keystone migration request is already completing".to_string());
            }
            KeystoneMigrationRequestState::ProofReady => {}
        }
        if !stored.recovery_old_txids.is_empty()
            && stored
                .messages
                .iter()
                .any(|message| message.pczt_with_proofs.is_none())
        {
            return Err("Keystone migration proofs are not ready".to_string());
        }
        stored.state = KeystoneMigrationRequestState::Completing;
        StoredMigrationBatchCompletion {
            run_id: stored.run_id.clone(),
            fallback_total_count: stored.fallback_total_count,
            fallback_migrated_zatoshi: stored.fallback_migrated_zatoshi,
            recovery_old_txids: stored.recovery_old_txids.clone(),
            messages: stored.messages.clone(),
        }
    };

    let run = super::migration::active_migration_run(db_path, account_uuid, network)?
        .ok_or("No active migration run")?;
    if run.run_id != stored.run_id {
        reset_migration_request_after_failed_completion(request_id);
        return Err("Signed migration request is for an old migration run".to_string());
    }
    let current_prepared = super::migration::prepared_notes_for_run(db_path, &run.run_id)?;
    let request_prepared = stored
        .messages
        .iter()
        .map(|message| message.selected_note.clone())
        .collect::<Vec<_>>();
    let prepared_notes_unchanged = request_prepared.iter().all(|requested| {
        current_prepared
            .iter()
            .any(|current| same_prepared_note_without_nullifier(current, requested))
    });
    if !prepared_notes_unchanged {
        reset_migration_request_after_failed_completion(request_id);
        return Err("Prepared migration notes changed before completion".to_string());
    }
    if stored.recovery_old_txids.is_empty() {
        let completion_result = (|| -> Result<u64, String> {
            if stored
                .messages
                .iter()
                .any(|message| message.pczt_with_proofs.is_some())
            {
                return Err(
                    "Initial Keystone migration request unexpectedly contains proofs".to_string(),
                );
            }
            let mut total_fee_zatoshi = 0u64;
            let signed_children = stored
                .messages
                .clone()
                .into_iter()
                .map(|message| {
                    let sigs = signed_by_id
                        .get(&message.id)
                        .ok_or_else(|| format!("Keystone result missing {}", message.id))?
                        .clone();
                    super::pczt::preflight_orchard_spend_auth_signatures(
                        &message.base_pczt,
                        &sigs,
                    )?;
                    total_fee_zatoshi = total_fee_zatoshi
                        .checked_add(message.fee_zatoshi)
                        .ok_or("Migration fee total overflow")?;
                    Ok(super::migration::SignedMigrationPcztInsert {
                        message_id: message.id,
                        child_index: message.part_index,
                        base_pczt: message.base_pczt,
                        sigs,
                        target_height: message.target_height,
                        anchor_boundary_height: None,
                        expiry_height: message.expiry_height,
                        scheduled_height: message.scheduled_height,
                        value_zatoshi: message.migrated_zatoshi,
                        fee_zatoshi: message.fee_zatoshi,
                        selected_note: message.selected_note.clone(),
                        metadata: super::migration::PendingMigrationTxMetadata {
                            tx_kind: "migration".to_string(),
                            funding_account_uuid: account_uuid.to_string(),
                            selected_note: message.selected_note,
                        },
                    })
                })
                .collect::<Result<Vec<_>, String>>()?;
            super::migration::persist_signed_child_pczts_for_run(
                db_path,
                &stored.run_id,
                signed_children,
                pending_password,
                pending_salt_base64,
            )?;
            Ok(total_fee_zatoshi)
        })();
        if completion_result.is_err() {
            reset_migration_request_after_failed_completion(request_id);
        }
        let total_fee_zatoshi = completion_result?;
        if let Ok(mut store) = keystone_migration_requests().lock() {
            store.remove(request_id);
        }
        return Ok(IronwoodMigrationResult {
            txids: String::new(),
            status: super::migration::PHASE_READY_TO_MIGRATE.to_string(),
            broadcasted_count: 0,
            total_count: stored.fallback_total_count,
            message: Some(
                "Migration transactions were signed and will continue when the safe anchor is ready."
                    .to_string(),
            ),
            fee_zatoshi: total_fee_zatoshi,
            migrated_zatoshi: stored.fallback_migrated_zatoshi,
        });
    }

    let completion_result = (|| -> Result<super::migration::PendingMigrationTotals, String> {
        let mut pending_inserts = Vec::with_capacity(stored.messages.len());
        for message in stored.messages.clone() {
            let sigs = signed_by_id
                .get(&message.id)
                .ok_or_else(|| format!("Keystone result missing {}", message.id))?;
            let extracted = super::pczt::apply_sigs_and_extract(
                message
                    .pczt_with_proofs
                    .as_ref()
                    .ok_or("Keystone migration proof missing")?,
                sigs,
                None,
                None,
            )?;
            pending_inserts.push(super::migration::PendingMigrationTxInsert {
                part_index: message.part_index,
                txid_hex: extracted.txid.to_string(),
                raw_tx: extracted.raw_tx,
                target_height: message.target_height,
                anchor_boundary_height: message.anchor_boundary_height,
                expiry_height: message.expiry_height,
                scheduled_height: message.scheduled_height,
                value_zatoshi: message.migrated_zatoshi,
                fee_zatoshi: message.fee_zatoshi,
                selected_note: message.selected_note.clone(),
                metadata: super::migration::PendingMigrationTxMetadata {
                    tx_kind: "migration".to_string(),
                    funding_account_uuid: account_uuid.to_string(),
                    selected_note: message.selected_note,
                },
            });
        }

        if stored.recovery_old_txids.is_empty() {
            super::migration::insert_pending_txs(
                db_path,
                &stored.run_id,
                pending_inserts,
                pending_password,
                pending_salt_base64,
            )?;
        } else {
            if stored.recovery_old_txids.len() != pending_inserts.len() {
                return Err("Expired migration recovery batch changed size".to_string());
            }
            let replacements = stored
                .recovery_old_txids
                .iter()
                .cloned()
                .zip(pending_inserts)
                .map(|(old_txid_hex, replacement)| {
                    super::migration::PendingMigrationTxReplacement {
                        old_txid_hex,
                        replacement,
                    }
                })
                .collect();
            let chain_tip_height =
                u32::try_from(super::get_sync_progress(db_path, network)?.chain_tip_height)
                    .map_err(|_| "Migration chain tip exceeds u32".to_string())?;
            super::migration::replace_resigned_pending_parts(
                db_path,
                &stored.run_id,
                network,
                chain_tip_height,
                replacements,
                Vec::new(),
                pending_password,
                pending_salt_base64,
            )?;
        }
        super::migration::pending_totals_for_run(db_path, &stored.run_id)
    })();
    if completion_result.is_err() {
        reset_migration_request_after_failed_completion(request_id);
    }
    let totals = completion_result?;
    if let Ok(mut store) = keystone_migration_requests().lock() {
        store.remove(request_id);
    }
    Ok(migration_result_from_pending_totals(
        totals,
        super::migration::PHASE_BROADCAST_SCHEDULED,
        Some("Migration transactions were signed and scheduled for delayed broadcast.".to_string()),
        stored.fallback_total_count,
        stored.fallback_migrated_zatoshi,
    ))
}

include!("ironwood_migration/status_advance.rs");

include!("ironwood_migration/keystone_requests.rs");

include!("ironwood_migration/denomination_split.rs");

include!("ironwood_migration/plan_child.rs");
