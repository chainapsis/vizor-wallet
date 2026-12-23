pub(super) fn canonical_migration_fee_zatoshi(
    network: WalletNetwork,
    target_height: u32,
) -> Result<u64, String> {
    ConservativeZip317FeeRule::for_target(&network, BlockHeight::from_u32(target_height))
        .fee_required(
            &network,
            BlockHeight::from_u32(target_height),
            std::iter::empty::<TransparentInputSize>(),
            std::iter::empty::<usize>(),
            0,
            0,
            MIGRATION_ORCHARD_ACTION_COUNT,
            MIGRATION_IRONWOOD_ACTION_COUNT,
        )
        .map(u64::from)
        .map_err(|e| format!("Calculate canonical migration fee: {e}"))
}

/// Prior releases signed the same three-action migration shape at 5,000
/// zatoshis/action even on NU7. Preserve those signatures; only new construction
/// must use the current canonical fee. Other fee amounts remain invalid.
pub(super) fn stored_migration_fee_is_supported(
    network: WalletNetwork,
    target_height: u32,
    fee_zatoshi: u64,
) -> Result<bool, String> {
    let canonical = canonical_migration_fee_zatoshi(network, target_height)?;
    let legacy = (MIGRATION_ORCHARD_ACTION_COUNT + MIGRATION_IRONWOOD_ACTION_COUNT) as u64
        * crate::wallet::fees::LEGACY_MARGINAL_FEE;
    Ok(fee_zatoshi == canonical || fee_zatoshi == legacy)
}

fn nu6_3_activation_height_u32(network: WalletNetwork) -> Result<u32, String> {
    network
        .activation_height(consensus::NetworkUpgrade::Nu6_3)
        .map(u32::from)
        .ok_or("NU6.3 activation height unavailable".to_string())
}

fn orchard_witnesses(
    db: &mut WalletDatabase,
    anchor_height: BlockHeight,
    orchard_notes: &[ReceivedNote<ReceivedNoteId, orchard::Note>],
) -> Result<
    (
        orchard::Anchor,
        Vec<(orchard::Note, orchard::tree::MerklePath)>,
    ),
    String,
> {
    type WitnessError = WalletError<
        (),
        commitment_tree::Error,
        (),
        <ConservativeZip317FeeRule as FeeRule>::Error,
        (),
        ReceivedNoteId,
    >;

    let result: Result<_, WitnessError> = db.with_orchard_tree_mut(|orchard_tree| {
        let anchor = orchard_tree
            .root_at_checkpoint_id(&anchor_height)?
            .ok_or(ProposalError::AnchorNotFound(anchor_height))?
            .into();

        let inputs = orchard_notes
            .iter()
            .map(|selected| {
                orchard_tree
                    .witness_at_checkpoint_id_caching(
                        selected.note_commitment_tree_position(),
                        &anchor_height,
                    )
                    .and_then(|witness| {
                        witness.ok_or(ShardTreeError::Query(QueryError::CheckpointPruned))
                    })
                    .map(|merkle_path| (*selected.note(), merkle_path.into()))
                    .map_err(WalletError::from)
            })
            .collect::<Result<Vec<_>, _>>()?;

        Ok((anchor, inputs))
    });
    result.map_err(|e| format!("Read Orchard witnesses: {e:?}"))
}

fn orchard_witness_is_available(
    db: &mut WalletDatabase,
    anchor_height: BlockHeight,
    orchard_note: &ReceivedNote<ReceivedNoteId, orchard::Note>,
) -> Result<bool, String> {
    type WitnessError = WalletError<
        (),
        commitment_tree::Error,
        (),
        <ConservativeZip317FeeRule as FeeRule>::Error,
        (),
        ReceivedNoteId,
    >;

    let result: Result<bool, WitnessError> = db.with_orchard_tree_mut(|orchard_tree| {
        if orchard_tree
            .root_at_checkpoint_id(&anchor_height)?
            .is_none()
        {
            return Ok(false);
        }
        orchard_tree
            .witness_at_checkpoint_id(orchard_note.note_commitment_tree_position(), &anchor_height)
            .map(|witness| witness.is_some())
            .map_err(WalletError::from)
    });
    result.map_err(|e| format!("Read Orchard witnesses: {e:?}"))
}

fn migration_orchard_witnesses(
    db: &mut WalletDatabase,
    network: WalletNetwork,
    anchor_boundary_height: BlockHeight,
    orchard_notes: &[ReceivedNote<ReceivedNoteId, orchard::Note>],
) -> Result<
    (
        orchard::Anchor,
        Vec<(orchard::Note, orchard::tree::MerklePath)>,
    ),
    String,
> {
    if network != WalletNetwork::Regtest {
        return orchard_witnesses(db, anchor_boundary_height, orchard_notes);
    }

    let newest_note_height = orchard_notes
        .iter()
        .filter_map(|note| note.mined_height())
        .map(u32::from)
        .max()
        .ok_or("Prepared migration note mined height unavailable")?;
    let boundary = u32::from(anchor_boundary_height);
    let oldest_candidate = boundary
        .saturating_sub(super::migration::ZIP318_ANCHOR_AGE_CAP)
        .max(newest_note_height);
    let mut last_error = None;

    for checkpoint in (oldest_candidate..=boundary).rev() {
        match orchard_witnesses(db, BlockHeight::from(checkpoint), orchard_notes) {
            Ok(result) => return Ok(result),
            Err(error) if is_orchard_witness_not_ready_error(&error) => {
                last_error = Some(error);
            }
            Err(error) => return Err(error),
        }
    }

    Err(last_error.unwrap_or_else(|| {
        "Read Orchard witnesses: no regtest checkpoint at or before anchor boundary".to_string()
    }))
}

fn orchard_checkpoint_heights(db: &mut WalletDatabase) -> Result<Vec<u32>, String> {
    let result: Result<Vec<u32>, ShardTreeError<commitment_tree::Error>> = db
        .with_orchard_tree_mut(|tree| {
            let checkpoint_count = tree
                .store()
                .checkpoint_count()
                .map_err(ShardTreeError::Storage)?;
            let mut heights = Vec::with_capacity(checkpoint_count);
            tree.store()
                .for_each_checkpoint(checkpoint_count, |height, _| {
                    heights.push(u32::from(*height));
                    Ok(())
                })
                .map_err(ShardTreeError::Storage)?;
            Ok(heights)
        });
    result.map_err(|e| format!("Read Orchard checkpoint heights: {e:?}"))
}

fn representative_orchard_checkpoint(
    checkpoint_heights: &[u32],
    logical_boundary_height: u32,
    note_mined_height: u32,
) -> Option<u32> {
    checkpoint_heights
        .iter()
        .copied()
        .filter(|height| *height >= note_mined_height && *height <= logical_boundary_height)
        .max()
}

fn migration_anchor_retention_boundary(
    network: WalletNetwork,
    timing_policy: super::migration::MigrationTimingPolicy,
    anchor_height: u32,
    note_mined_height: u32,
) -> Option<u32> {
    super::migration::zip318_anchor_boundary_at_or_before_with_policy(
        network,
        timing_policy,
        anchor_height,
    )
    .filter(|boundary| *boundary >= note_mined_height)
}

fn migration_anchor_checkpoints_to_retain(
    network: WalletNetwork,
    timing_policy: super::migration::MigrationTimingPolicy,
    anchor_height: u32,
    note_mined_height: u32,
    nu6_3_activation_height: u32,
    checkpoint_heights: &[u32],
) -> BTreeSet<u32> {
    let Some(latest_boundary) = migration_anchor_retention_boundary(
        network,
        timing_policy,
        anchor_height,
        note_mined_height,
    ) else {
        return BTreeSet::new();
    };
    let first_eligible_boundary = super::migration::zip318_anchor_candidate_boundaries_with_policy(
        network,
        timing_policy,
        anchor_height,
        note_mined_height,
        nu6_3_activation_height,
    )
    .into_iter()
    .next();

    std::iter::once(latest_boundary)
        .chain(first_eligible_boundary)
        .filter_map(|boundary| {
            representative_orchard_checkpoint(checkpoint_heights, boundary, note_mined_height)
        })
        .collect()
}

fn available_orchard_anchor_candidates(
    logical_boundaries: &[u32],
    checkpoint_heights: &[u32],
    note_mined_height: u32,
) -> Vec<(u32, u32)> {
    let mut seen_checkpoints = BTreeSet::new();
    logical_boundaries
        .iter()
        .filter_map(|boundary| {
            let checkpoint = representative_orchard_checkpoint(
                checkpoint_heights,
                *boundary,
                note_mined_height,
            )?;
            // Several empty ZIP 318 buckets can share one Orchard root. Treat
            // that root as one cohort instead of multiplying its draw weight
            // and per-cohort allowance under different logical heights.
            seen_checkpoints
                .insert(checkpoint)
                .then_some((*boundary, checkpoint))
        })
        .collect()
}

fn retain_orchard_checkpoint(
    db: &mut WalletDatabase,
    checkpoint_height: u32,
) -> Result<(), String> {
    let result: Result<(), ShardTreeError<commitment_tree::Error>> =
        db.with_orchard_tree_mut(|tree| tree.ensure_retained(BlockHeight::from(checkpoint_height)));
    result.map_err(|e| format!("Retain Orchard migration checkpoint: {e:?}"))
}

fn retained_orchard_checkpoint_heights(db: &mut WalletDatabase) -> Result<BTreeSet<u32>, String> {
    let result: Result<BTreeSet<u32>, ShardTreeError<commitment_tree::Error>> = db
        .with_orchard_tree_mut(|tree| {
            tree.store()
                .retained_checkpoints()
                .map(|heights| heights.into_iter().map(u32::from).collect())
                .map_err(ShardTreeError::Storage)
        });
    result.map_err(|e| format!("Read retained Orchard checkpoints: {e:?}"))
}

fn release_orchard_checkpoint(
    db: &mut WalletDatabase,
    checkpoint_height: u32,
) -> Result<(), String> {
    let result: Result<(), ShardTreeError<commitment_tree::Error>> =
        db.with_orchard_tree_mut(|tree| {
            tree.remove_retained_checkpoint(&BlockHeight::from(checkpoint_height))
        });
    result.map_err(|e| format!("Release Orchard migration checkpoint: {e:?}"))
}

fn checkpoint_representatives_for_scan(
    checkpoint_heights: &[u32],
    activation_height: u32,
    frontier_height: u32,
    batch_end: u32,
    grid: zcash_protocol::zip318::AnchorGrid,
) -> BTreeSet<u32> {
    if frontier_height >= batch_end {
        return BTreeSet::new();
    }

    let first_eligible_height = frontier_height.max(activation_height.saturating_add(1));
    let mut representatives = BTreeSet::new();
    let mut boundary = grid.boundary_at_or_above(BlockHeight::from_u32(first_eligible_height));
    while u32::from(boundary) < batch_end {
        representatives.extend(representative_orchard_checkpoint(
            checkpoint_heights,
            u32::from(boundary),
            0,
        ));
        boundary = grid.boundary_after(boundary);
    }
    representatives
}

pub(crate) fn retain_migration_anchor_checkpoints_before_scan(
    db_path: &str,
    network: WalletNetwork,
    db: &mut WalletDatabase,
    frontier_height: u32,
    batch_end: u32,
    incoming_checkpoint_heights: &BTreeSet<u32>,
) -> Result<usize, String> {
    let candidates = super::migration::prepared_anchor_retention_candidates(db_path, network)?;
    if candidates.is_empty() {
        return Ok(0);
    }

    let mut run_policies = BTreeMap::new();
    for candidate in candidates {
        run_policies
            .entry(candidate.run_id)
            .or_insert(candidate.timing_policy);
    }

    let mut checkpoint_heights = orchard_checkpoint_heights(db)?
        .into_iter()
        .collect::<BTreeSet<_>>();
    // `update_tree` inserts the downloaded tree state as a checkpoint before
    // adding the batch. It can become the representative of an otherwise
    // empty migration boundary and must be protected from the same batch's
    // pruning.
    checkpoint_heights.insert(frontier_height);
    checkpoint_heights.extend(incoming_checkpoint_heights);
    let checkpoint_heights = checkpoint_heights.into_iter().collect::<Vec<_>>();
    let activation_height = nu6_3_activation_height_u32(network)?;
    let retained_before_maintenance = retained_orchard_checkpoint_heights(db)?;
    let mut desired_references =
        super::migration::migration_anchor_retention_references(db_path, network)?;

    for (run_id, timing_policy) in run_policies {
        for checkpoint_height in checkpoint_representatives_for_scan(
            &checkpoint_heights,
            activation_height,
            frontier_height,
            batch_end,
            super::migration::anchor_grid(network, timing_policy),
        ) {
            desired_references.insert((run_id.clone(), checkpoint_height));
        }
    }

    // Keep the current owners alongside the speculative batch references. A
    // crash before the scan commits can therefore only leave extra pins; the
    // next post-scan reconciliation releases anything no longer needed.
    let released = super::migration::stage_migration_anchor_retention_references(
        db_path,
        network,
        &desired_references,
        &retained_before_maintenance,
    )?;
    // Reapply every ledger-backed pin, not only the ones projected for this
    // batch. This repairs a process interruption after ownership was staged
    // but before `ensure_retained` reached the tree store.
    let desired_heights = desired_references
        .iter()
        .map(|(_, checkpoint_height)| *checkpoint_height)
        .collect::<BTreeSet<_>>();
    for checkpoint_height in &desired_heights {
        retain_orchard_checkpoint(db, *checkpoint_height)?;
    }
    for checkpoint_height in &released {
        release_orchard_checkpoint(db, *checkpoint_height)?;
    }
    super::migration::finish_migration_anchor_retention_releases(db_path, network, &released)?;
    Ok(desired_heights.len())
}

pub(crate) fn migration_anchor_retention_required(
    db_path: &str,
    network: WalletNetwork,
) -> Result<bool, String> {
    let has_candidates =
        !super::migration::prepared_anchor_retention_candidates(db_path, network)?.is_empty();
    Ok(has_candidates
        || super::migration::migration_anchor_retention_references_exist(db_path, network)?)
}

pub(crate) fn retain_prepared_note_anchor_checkpoints_after_scan(
    db_path: &str,
    network: WalletNetwork,
    db: &mut WalletDatabase,
) -> Result<usize, String> {
    // This is deliberately a sync maintenance operation rather than part of a
    // migration status read. Keep both the newest observed bucket and the first
    // bucket currently eligible for ZIP 318 selection. The newest bucket ages
    // into eligibility on the next boundary; retaining only that bucket would
    // release the non-boundary checkpoint the current proof path still needs.
    let candidates = super::migration::prepared_anchor_retention_candidates(db_path, network)?;
    let retained_before_maintenance = retained_orchard_checkpoint_heights(db)?;
    let mut desired_references = BTreeSet::new();
    if candidates.is_empty() {
        let released = super::migration::stage_migration_anchor_retention_references(
            db_path,
            network,
            &desired_references,
            &retained_before_maintenance,
        )?;
        for checkpoint_height in &released {
            release_orchard_checkpoint(db, *checkpoint_height)?;
        }
        super::migration::finish_migration_anchor_retention_releases(db_path, network, &released)?;
        return Ok(0);
    }
    let Some((_, anchor_height)) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Read migration anchor retention height: {e}"))?
    else {
        return Ok(0);
    };
    let anchor_height = u32::from(anchor_height);
    let checkpoint_heights = orchard_checkpoint_heights(db)?;
    let nu6_3_activation_height = nu6_3_activation_height_u32(network)?;
    let mut candidates_by_account = HashMap::<String, Vec<_>>::new();
    for candidate in candidates {
        candidates_by_account
            .entry(candidate.account_uuid.clone())
            .or_default()
            .push(candidate);
    }

    let mut checkpoints_to_retain = BTreeSet::new();
    for (account_uuid, candidates) in candidates_by_account {
        let account_id = parse_account_uuid(&account_uuid)?;
        db.get_account(account_id)
            .map_err(|e| format!("{e}"))?
            .ok_or("Migration anchor retention account not found")?;
        let available_notes =
            select_spendable_orchard_v2_notes(db, account_id, BlockHeight::from(anchor_height))?;
        for candidate in candidates {
            let Some(selected) = available_notes.iter().find(|selected| {
                format!("{}", selected.txid()).eq_ignore_ascii_case(&candidate.note.txid_hex)
                    && selected.output_index() as u32 == candidate.note.output_index
            }) else {
                continue;
            };
            if selected.note().version() != orchard::note::NoteVersion::V2 {
                return Err("Prepared note revalidated as non-V2 Orchard".to_string());
            }
            let selected_value: Zatoshis = selected
                .note()
                .value()
                .inner()
                .try_into()
                .map_err(|e| format!("Prepared note value invalid: {e}"))?;
            if u64::from(selected_value) != candidate.note.value_zatoshi {
                return Err("Prepared note value changed during anchor retention".to_string());
            }
            let mined_height = selected
                .mined_height()
                .map(u32::from)
                .ok_or("Prepared migration note mined height unavailable")?;
            let checkpoints = migration_anchor_checkpoints_to_retain(
                network,
                candidate.timing_policy,
                anchor_height,
                mined_height,
                nu6_3_activation_height,
                &checkpoint_heights,
            );
            for checkpoint_height in checkpoints {
                checkpoints_to_retain.insert(checkpoint_height);
                desired_references.insert((candidate.run_id.clone(), checkpoint_height));
            }
        }
    }

    // Stage ownership before mutating the tree. If the process is interrupted,
    // the next sync can finish both newly requested retention and stale release
    // without losing track of either checkpoint.
    let released = super::migration::stage_migration_anchor_retention_references(
        db_path,
        network,
        &desired_references,
        &retained_before_maintenance,
    )?;
    for checkpoint_height in &checkpoints_to_retain {
        retain_orchard_checkpoint(db, *checkpoint_height)?;
    }
    for checkpoint_height in &released {
        release_orchard_checkpoint(db, *checkpoint_height)?;
    }
    super::migration::finish_migration_anchor_retention_releases(db_path, network, &released)?;
    Ok(checkpoints_to_retain.len())
}

#[allow(clippy::too_many_arguments)]
fn make_orchard_split_builder_with_padding(
    network: WalletNetwork,
    target_height: u32,
    expiry_height: u32,
    orchard_anchor: orchard::Anchor,
    orchard_inputs: &[(orchard::Note, orchard::tree::MerklePath)],
    orchard_fvk: &orchard::keys::FullViewingKey,
    internal_ovk: Option<orchard::keys::OutgoingViewingKey>,
    recipient: orchard::Address,
    outputs: &[u64],
    memo: &MemoBytes,
    bundle_padding: BundlePadding,
) -> Result<Builder<WalletNetwork, ()>, String> {
    let mut builder = Builder::new(
        network,
        BlockHeight::from(target_height),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: Some(orchard_anchor),
            ironwood_anchor: Some(orchard::Anchor::empty_tree()),
            // A denomination stage is an ordinary private Orchard-to-Orchard split;
            // keep it padded like regular sends.
            orchard_padding: bundle_padding,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    )
    .with_expiry_height(BlockHeight::from(expiry_height));

    if network.is_nu_active(
        zcash_protocol::consensus::NetworkUpgrade::Nu6_3,
        BlockHeight::from(target_height),
    ) {
        builder
            .propose_version::<<ConservativeZip317FeeRule as FeeRule>::Error>(TxVersion::V6)
            .map_err(|e| format!("Use V6 for Orchard denomination split PCZT: {e:?}"))?;
    }

    for (note, merkle_path) in orchard_inputs {
        builder
            .add_orchard_spend::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                orchard_fvk.clone(),
                *note,
                merkle_path.clone(),
            )
            .map_err(|e| format!("Add Orchard denomination spend failed: {e}"))?;
    }

    for value in outputs {
        builder
            .add_orchard_change_output::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                orchard_fvk.clone(),
                internal_ovk.clone(),
                recipient,
                Zatoshis::from_u64(*value).map_err(|_| "Bad denomination output value")?,
                memo.clone(),
            )
            .map_err(|e| format!("Add Orchard denomination output failed: {e}"))?;
    }

    Ok(builder)
}

fn orchard_anchor_and_witnesses_for_denomination_inputs(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    inputs: &[super::migration::DenominationStageInputRef],
) -> Result<Option<(orchard::Anchor, Vec<(String, orchard::tree::MerklePath)>)>, String> {
    if inputs.is_empty() {
        return Err("Denomination stage has no inputs".to_string());
    }

    let mut db = open_wallet_db(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let account = db
        .get_account(account_id)
        .map_err(|e| format!("{e}"))?
        .ok_or("Account not found")?;
    let orchard_fvk = account
        .ufvk()
        .and_then(|ufvk| ufvk.orchard().cloned())
        .ok_or("Orchard viewing key not available")?;
    let (_, anchor_height) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read anchor height: {e}"))?
        .ok_or("Wallet must sync before finalizing a denomination stage")?;
    // Select at the trusted anchor rather than through `get_spendable_note`.
    // The latter intentionally hides a note once any unexpired local
    // transaction spends it. After a reorg we need to reprove the same signed
    // effecting data, so the old unmined authorization must not hide the
    // stage-owned input from recovery.
    let available_notes = select_spendable_orchard_v2_notes(&db, account_id, anchor_height)?;

    let mut selected_notes = Vec::with_capacity(inputs.len());
    let mut nullifiers = Vec::with_capacity(inputs.len());
    for input in inputs {
        if input.note_version != 2 {
            return Err("Denomination stage input is not an Orchard V2 note".to_string());
        }
        let Some(selected) = available_notes.iter().find(|selected| {
            format!("{}", selected.txid()).eq_ignore_ascii_case(&input.txid_hex)
                && selected.output_index() as u32 == input.output_index
        }) else {
            return Ok(None);
        };
        let orchard_note = *selected.note();
        if orchard_note.version() != orchard::note::NoteVersion::V2 {
            return Err("Denomination stage input revalidated as non-V2 Orchard".to_string());
        }
        let selected_value: Zatoshis = orchard_note
            .value()
            .inner()
            .try_into()
            .map_err(|e| format!("Denomination stage input value invalid: {e}"))?;
        if u64::from(selected_value) != input.value_zatoshi {
            return Err("Denomination stage input value changed during revalidation".to_string());
        }
        let nullifier_hex = hex::encode(orchard_note.nullifier(&orchard_fvk).to_bytes());
        let expected_nullifier = input
            .nullifier_hex
            .as_deref()
            .ok_or("Denomination stage input nullifier is missing")?;
        if !nullifier_hex.eq_ignore_ascii_case(expected_nullifier) {
            return Err(
                "Denomination stage input nullifier changed during revalidation".to_string(),
            );
        }
        nullifiers.push(nullifier_hex);
        selected_notes.push(ReceivedNote::from_parts(
            *selected.internal_note_id(),
            *selected.txid(),
            selected.output_index(),
            orchard_note,
            selected.spending_key_scope(),
            selected.note_commitment_tree_position(),
            selected.mined_height(),
            selected.max_shielding_input_height(),
        ));
    }

    let (anchor, witnesses) = orchard_witnesses(&mut db, anchor_height, &selected_notes)?;
    if witnesses.len() != nullifiers.len() {
        return Err("Denomination stage witness count changed".to_string());
    }
    Ok(Some((
        anchor,
        nullifiers
            .into_iter()
            .zip(witnesses.into_iter().map(|(_, witness)| witness))
            .collect(),
    )))
}

fn orchard_anchor_and_witness_for_prepared_note(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    note_ref: &super::migration::PreparedOrchardNoteRef,
    preferred_anchor_boundary_height: Option<u32>,
    timing_policy: super::migration::MigrationTimingPolicy,
) -> Result<Option<(u32, orchard::Anchor, orchard::tree::MerklePath)>, String> {
    if note_ref.note_version != 2 {
        return Err("Prepared migration note is not an Orchard V2 note".to_string());
    }

    let mut db = open_wallet_db(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    db.get_account(account_id)
        .map_err(|e| format!("{e}"))?
        .ok_or("Account not found")?;

    let (_, anchor_height) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read anchor height: {e}"))?
        .ok_or("Wallet must sync before finalizing migration")?;
    let available_notes = select_spendable_orchard_v2_notes(&db, account_id, anchor_height)?;
    let Some(selected) = available_notes.iter().find(|selected| {
        format!("{}", selected.txid()).eq_ignore_ascii_case(&note_ref.txid_hex)
            && selected.output_index() as u32 == note_ref.output_index
    }) else {
        return Ok(None);
    };
    let orchard_note = *selected.note();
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
    let anchor_height_u32 = u32::from(anchor_height);
    let nu6_3_activation_height = nu6_3_activation_height_u32(network)?;
    let mined_height = selected
        .mined_height()
        .ok_or("Prepared migration note mined height unavailable")?;
    let mined_height = u32::from(mined_height);
    let checkpoint_heights = orchard_checkpoint_heights(&mut db)?;
    let policy_candidates = super::migration::zip318_anchor_candidate_boundaries_with_policy(
        network,
        timing_policy,
        anchor_height_u32,
        mined_height,
        nu6_3_activation_height,
    );
    let available_anchor_candidates =
        available_orchard_anchor_candidates(&policy_candidates, &checkpoint_heights, mined_height);
    let orchard_selected = ReceivedNote::from_parts(
        *selected.internal_note_id(),
        *selected.txid(),
        selected.output_index(),
        orchard_note,
        selected.spending_key_scope(),
        selected.note_commitment_tree_position(),
        selected.mined_height(),
        selected.max_shielding_input_height(),
    );
    let preferred = preferred_anchor_boundary_height.filter(|boundary| {
        super::migration::zip318_anchor_boundary_is_candidate_with_policy(
            network,
            timing_policy,
            *boundary,
            anchor_height_u32,
            mined_height,
            nu6_3_activation_height,
        ) && available_anchor_candidates
            .iter()
            .any(|(candidate, _)| candidate == boundary)
    });
    let mut witnessable_candidates = Vec::new();
    for (anchor_boundary_height, checkpoint_height) in available_anchor_candidates {
        let (orchard_anchor, mut orchard_inputs) = match migration_orchard_witnesses(
            &mut db,
            network,
            BlockHeight::from(checkpoint_height),
            std::slice::from_ref(&orchard_selected),
        ) {
            Ok(result) => result,
            Err(error) if is_orchard_witness_not_ready_error(&error) => continue,
            Err(error) => return Err(error),
        };
        let (_, witness) = orchard_inputs
            .pop()
            .ok_or("Prepared migration note witness missing")?;
        witnessable_candidates.push((anchor_boundary_height, orchard_anchor, witness));
    }
    let witnessable_boundaries = witnessable_candidates
        .iter()
        .map(|(boundary, _, _)| *boundary)
        .collect::<Vec<_>>();
    let selected_boundary = preferred
        .filter(|boundary| witnessable_boundaries.contains(boundary))
        .or_else(|| {
            super::migration::zip318_draw_anchor_boundary_from_available_with_policy(
                network,
                timing_policy,
                anchor_height_u32,
                &witnessable_boundaries,
            )
        });
    let Some(selected_boundary) = selected_boundary else {
        return Ok(None);
    };
    let selected_index = witnessable_candidates
        .iter()
        .position(|(boundary, _, _)| *boundary == selected_boundary)
        .ok_or("Selected Orchard migration witness disappeared")?;
    Ok(Some(witnessable_candidates.swap_remove(selected_index)))
}

fn orchard_witness_is_available_for_prepared_note(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    note_ref: &super::migration::PreparedOrchardNoteRef,
    preferred_anchor_boundary_height: Option<u32>,
    timing_policy: super::migration::MigrationTimingPolicy,
) -> Result<bool, String> {
    if note_ref.note_version != 2 {
        return Err("Prepared migration note is not an Orchard V2 note".to_string());
    }

    // Status polling must stay read-only: unlike proof finalization this path
    // neither retains checkpoints nor caches witness nodes.
    let mut db = open_wallet_db_readonly_with_timeout(db_path, network, READ_DB_BUSY_TIMEOUT)?;
    let account_id = parse_account_uuid(account_uuid)?;
    db.get_account(account_id)
        .map_err(|e| format!("{e}"))?
        .ok_or("Account not found")?;

    let Some((_, anchor_height)) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read anchor height: {e}"))?
    else {
        return Ok(false);
    };
    let available_notes = select_spendable_orchard_v2_notes(&db, account_id, anchor_height)?;
    let Some(selected) = available_notes.iter().find(|selected| {
        format!("{}", selected.txid()).eq_ignore_ascii_case(&note_ref.txid_hex)
            && selected.output_index() as u32 == note_ref.output_index
    }) else {
        return Ok(false);
    };
    let orchard_note = *selected.note();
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

    let anchor_height_u32 = u32::from(anchor_height);
    let mined_height = selected
        .mined_height()
        .ok_or("Prepared migration note mined height unavailable")?;
    let mined_height = u32::from(mined_height);
    let checkpoint_heights = orchard_checkpoint_heights(&mut db)?;
    let policy_candidates = super::migration::zip318_anchor_candidate_boundaries_with_policy(
        network,
        timing_policy,
        anchor_height_u32,
        mined_height,
        nu6_3_activation_height_u32(network)?,
    );
    let mut available_anchor_candidates =
        available_orchard_anchor_candidates(&policy_candidates, &checkpoint_heights, mined_height);
    if let Some(preferred) = preferred_anchor_boundary_height {
        if let Some(index) = available_anchor_candidates
            .iter()
            .position(|(boundary, _)| *boundary == preferred)
        {
            available_anchor_candidates.swap(0, index);
        }
    }

    for (_, checkpoint_height) in available_anchor_candidates {
        match orchard_witness_is_available(&mut db, BlockHeight::from(checkpoint_height), selected)
        {
            Ok(true) => return Ok(true),
            Ok(false) => {}
            Err(error) if is_orchard_witness_not_ready_error(&error) => {}
            Err(error) => return Err(error),
        }
    }
    Ok(false)
}

fn prepare_orchard_software_run(
    request: SoftwareRunRequest<'_>,
) -> Result<Option<PreparedSoftwareMigrationRun>, String> {
    let SoftwareRunRequest {
        db_path,
        network,
        account_uuid,
        seed,
        draft_run,
        schedule,
        preparation_timing_policy,
        migration_timing_policy,
    } = request;
    ensure_first_part_precedes_upgrade_hold(
        db_path,
        network,
        account_uuid,
        preparation_timing_policy,
        schedule,
    )?;
    let target_values_zatoshi = migration_target_values_for_request(draft_run, Some(schedule))?;
    with_wallet_db_write_lock("send.migration.create_denominations", move || {
        prepare_software_migration_run(
            db_path,
            network,
            account_uuid,
            seed,
            schedule,
            target_values_zatoshi.as_deref(),
            preparation_timing_policy,
            migration_timing_policy,
        )
    })
}

fn sign_and_prove_orchard_part(
    part: &CreatedMigrationPczt,
    usk: &UnifiedSpendingKey,
) -> Result<ResignedMigrationPart, String> {
    let signed_pczt = sign_orchard_migration_pczt_with_usk(
        &part.base_pczt,
        &part.orchard_spend_action_indices,
        usk,
    )?;
    let sigs = super::pczt::extract_required_compact_sigs_from_signed_pczt(
        &part.base_pczt,
        &signed_pczt,
    )?;
    super::pczt::preflight_orchard_spend_auth_signatures(&part.base_pczt, &sigs)?;
    let proofed = super::pczt::add_proofs_to_pczt(&part.base_pczt, None, None)?;
    let extracted = super::pczt::apply_sigs_and_extract(&proofed, &sigs, None, None)?;
    Ok(ResignedMigrationPart {
        base_pczt: part.base_pczt.clone(),
        sigs,
        txid: extracted.txid,
        raw_tx: extracted.raw_tx,
    })
}

fn prove_signed_orchard_part(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    part: &super::migration::SignedMigrationPczt,
    current_note: &super::migration::PreparedOrchardNoteRef,
    timing_policy: super::migration::MigrationTimingPolicy,
) -> Result<Option<ProvedMigrationPart>, String> {
    let Some((anchor_boundary_height, orchard_anchor, orchard_witness)) =
        (match orchard_anchor_and_witness_for_prepared_note(
            db_path,
            network,
            account_uuid,
            current_note,
            part.anchor_boundary_height,
            timing_policy,
        ) {
            Ok(result) => result,
            Err(e) if is_orchard_witness_not_ready_error(&e) => return Ok(None),
            Err(e) => return Err(e),
        })
    else {
        return Ok(None);
    };
    let current_note_nullifier_hex = current_note
        .nullifier_hex
        .as_deref()
        .ok_or("Prepared migration note nullifier unavailable")?;

    // Set the real anchor/witness on the base before proving — Orchard
    // proofs depend on the real anchor. The stored spend-authorization
    // signatures are anchor-independent (the ZIP-244 spend-auth sighash does
    // not commit to the anchor), so we apply them directly onto the proofed
    // base via the compact path instead of re-anchoring a full signed PCZT.
    let base_pczt = super::pczt::set_orchard_anchor_and_witness(
        &part.base_pczt,
        orchard_anchor,
        &orchard_witness,
        current_note_nullifier_hex,
    )?;
    let pczt_with_proofs = super::pczt::add_proofs_to_pczt(&base_pczt, None, None)?;
    let extracted =
        super::pczt::apply_sigs_and_extract(&pczt_with_proofs, &part.sigs, None, None)?;
    Ok(Some(ProvedMigrationPart {
        anchor_boundary_height,
        txid: extracted.txid,
        raw_tx: extracted.raw_tx,
    }))
}
