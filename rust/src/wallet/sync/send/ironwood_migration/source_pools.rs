// What the scheduled engine asks of the pool a run empties. Runs, schedules,
// note locks, broadcasts, the outbox and upgrade stops do not depend on it.
//
// Each function here is one match on the crossing, as are the wallet queries
// in `migration_wallet_ops` and `balance_can_start_run` in `migration`. A pool
// gets scheduled runs once no arm of its crossing answers `no_scheduled_run`.
// Anchor checkpoints are pinned for Orchard only, in `orchard_source.rs`.

/// Everything a source needs to build and sign a software run.
struct SoftwareRunRequest<'a> {
    db_path: &'a str,
    network: WalletNetwork,
    account_uuid: &'a str,
    seed: SecretVec<u8>,
    draft_run: Option<&'a super::migration::ActiveRun>,
    schedule: &'a [super::migration::MigrationScheduleEntry],
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
    migration_timing_policy: super::migration::MigrationTimingPolicy,
}

/// A part that was signed again and proved in one go.
struct ResignedMigrationPart {
    /// What to save so the part can be proved again without the seed.
    base_pczt: Vec<u8>,
    sigs: Vec<pczt::roles::signer::SpendAuthSignature>,
    txid: TxId,
    raw_tx: Vec<u8>,
}

struct ProvedMigrationPart {
    anchor_boundary_height: u32,
    txid: TxId,
    raw_tx: Vec<u8>,
}

/// Selects the notes of a new run, builds its transactions and signs them.
/// `None` when the pool holds nothing to move. A crossing without a
/// preparation stage returns no denomination stages.
fn prepare_software_run(
    crossing: PoolCrossing,
    request: SoftwareRunRequest<'_>,
) -> Result<Option<PreparedSoftwareMigrationRun>, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => prepare_orchard_software_run(request),
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}

/// Builds a replacement for an expired part from its note, `None` while no
/// canonical anchor can witness the note.
#[allow(clippy::too_many_arguments)]
fn build_replacement_part(
    crossing: PoolCrossing,
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    run_id: &str,
    note_ref: &super::migration::PreparedOrchardNoteRef,
    migration_index: u32,
    schedule_block_offset: u32,
    schedule_origin_height: u32,
    timing_policy: super::migration::MigrationTimingPolicy,
) -> Result<Option<CreatedMigrationPczt>, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => create_orchard_to_ironwood_pczt_from_note(
            db_path,
            network,
            account_uuid,
            run_id,
            note_ref,
            migration_index,
            schedule_block_offset,
            Some(schedule_origin_height),
            timing_policy,
            true,
        ),
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}

fn sign_and_prove_part(
    crossing: PoolCrossing,
    part: &CreatedMigrationPczt,
    usk: &UnifiedSpendingKey,
) -> Result<ResignedMigrationPart, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => sign_and_prove_orchard_part(part, usk),
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}

/// Proves a part signed earlier, `None` while no canonical anchor can witness
/// its note. `current_note` is the run's record of that note, which carries
/// what the wallet learned about it since.
fn prove_signed_part(
    crossing: PoolCrossing,
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    part: &super::migration::SignedMigrationPczt,
    current_note: &super::migration::PreparedOrchardNoteRef,
    timing_policy: super::migration::MigrationTimingPolicy,
) -> Result<Option<ProvedMigrationPart>, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => prove_signed_orchard_part(
            db_path,
            network,
            account_uuid,
            part,
            current_note,
            timing_policy,
        ),
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}

/// Whether [`prove_signed_part`] would find an anchor now. Status and the iOS
/// background task poll it, so it must not write.
fn part_can_be_proved(
    crossing: PoolCrossing,
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    candidate: &super::migration::SignedChildProofCandidate,
    timing_policy: super::migration::MigrationTimingPolicy,
) -> Result<bool, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => orchard_witness_is_available_for_prepared_note(
            db_path,
            network,
            account_uuid,
            &candidate.selected_note,
            candidate.anchor_boundary_height,
            timing_policy,
        ),
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}

/// The fee of a part signed at `target_height` today.
pub(super) fn part_fee_zatoshi(
    crossing: PoolCrossing,
    network: WalletNetwork,
    target_height: u32,
) -> Result<u64, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => canonical_migration_fee_zatoshi(network, target_height),
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}

/// Whether a saved part may still be sent with the fee it was signed with.
pub(super) fn saved_part_fee_is_supported(
    crossing: PoolCrossing,
    network: WalletNetwork,
    target_height: u32,
    fee_zatoshi: u64,
) -> Result<bool, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => {
            stored_migration_fee_is_supported(network, target_height, fee_zatoshi)
        }
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}
