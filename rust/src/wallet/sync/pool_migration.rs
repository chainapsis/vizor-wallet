//! Moves an account's whole balance in one shielded pool to another pool,
//! right away and in the open.
//!
//! A move is one or more ordinary transactions. Each spends notes of the
//! source pool only and pays everything but the fee to the account's own
//! internal address in the destination pool, as change. The amount leaving
//! the source pool is public. The scheduled, private migration of Orchard
//! funds lives in `migration` and does not use this module.
//!
//! A [`PoolCrossing`] says which pools. To add one, give it a source pool, a
//! destination pool and a batch size, and teach [`select_source_notes`] and
//! [`batch_fee`] its source pool.

use std::collections::BTreeMap;

use zcash_client_backend::{
    data_api::{
        wallet::{
            input_selection::{LockFilter, LockedInputPolicy},
            TargetHeight,
        },
        InputSource, MaxSpendMode, ReceivedNotes, TargetValue, WalletRead,
    },
    fees::{ChangeValue, TransactionBalance},
    proposal::{Proposal, ShieldedInputs},
    wallet::ReceivedNote,
    zip321::TransactionRequest,
};
use zcash_client_sqlite::{AccountUuid, ReceivedNoteId};
use zcash_primitives::transaction::fees::{transparent::InputSize, FeeRule};
use zcash_protocol::{
    consensus::{BlockHeight, NetworkUpgrade, Parameters},
    value::Zatoshis,
    ShieldedPool,
};

use crate::wallet::{
    confirmations_policy,
    db::with_wallet_db_write_lock,
    keys::{parse_account_uuid, HardwareSignerKind},
    network::WalletNetwork,
};

use super::{
    key_switch, open_wallet_db, open_wallet_db_for_read,
    send::{
        lock_and_store_proposal, proposed_tx_version_for_send, ConservativeZip317FeeRule,
        RetainAllNotes, WalletFeeRule,
    },
    tx_limits::{tx_limits_for_account, validate_proposal_limits},
    StoredOvkPolicy, WalletDatabase,
};

/// Returned when the notes a batch would spend are no longer the ones the
/// user reviewed. Dart matches this text to show the new amounts.
pub(crate) const PLAN_CHANGED: &str =
    "POOL_MIGRATION_PLAN_CHANGED: The balance changed since this move was reviewed.";

/// A source pool and the pool its funds move to.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PoolCrossing {
    SaplingToIronwood,
}

impl PoolCrossing {
    pub(crate) fn parse(name: &str) -> Result<Self, String> {
        match name {
            "sapling_to_ironwood" => Ok(Self::SaplingToIronwood),
            _ => Err(format!("Unsupported pool migration: {name}")),
        }
    }

    fn source(self) -> ShieldedPool {
        match self {
            Self::SaplingToIronwood => ShieldedPool::Sapling,
        }
    }

    fn destination(self) -> ShieldedPool {
        match self {
            Self::SaplingToIronwood => ShieldedPool::Ironwood,
        }
    }

    /// The most notes one transaction spends. Proving runs under the wallet
    /// write lock, so this bounds how long a batch can hold up sync, well
    /// inside the size limits [`validate_proposal_limits`] enforces.
    fn notes_per_batch(self) -> usize {
        match self {
            Self::SaplingToIronwood if cfg!(any(target_os = "ios", target_os = "android")) => 8,
            Self::SaplingToIronwood => 24,
        }
    }
}

/// One transaction of a move.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct PoolMigrationBatch {
    pub input_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub note_count: u32,
    /// What the pools' value balances give away.
    pub public_zatoshi: u64,
    pub needs_note_recovery: bool,
}

pub(crate) struct PoolMigrationBatchProposal {
    pub proposal_id: u64,
    pub batch: PoolMigrationBatch,
    pub remaining_batches: u32,
}

type SaplingNote = ReceivedNote<ReceivedNoteId, sapling_crypto::Note>;

struct SourceNotes {
    target_height: TargetHeight,
    anchor_height: BlockHeight,
    /// Spendable now, largest first.
    notes: Vec<SaplingNote>,
}

/// Only Vault can return the proof keys needed for a Sapling spend.
fn can_move(signer: Option<HardwareSignerKind>) -> bool {
    matches!(signer, None | Some(HardwareSignerKind::Vault))
}

fn sapling_outputs(spends: usize) -> Result<usize, String> {
    sapling_crypto::builder::BundleType::DEFAULT
        .num_outputs(spends, 0)
        .map_err(|e| format!("Count Sapling outputs: {e}"))
}

/// The transactions that move the account's spendable balance now, in the
/// order they are sent. Empty when nothing it holds in the source pool is
/// worth its fee, or the signer cannot authorize Sapling.
pub(crate) fn get_pool_migration_plan(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    crossing: PoolCrossing,
) -> Result<Vec<PoolMigrationBatch>, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    if let Some(plan) = key_switch::sapling::plan(&db, network, account_id)? {
        return Ok(plan);
    }
    if !can_move(tx_limits_for_account(&db, account_id)?.hardware_signer) {
        return Ok(vec![]);
    }
    let Some(source) = select_source_notes(&db, network, account_id, crossing)? else {
        return Ok(vec![]);
    };
    plan_move(network, crossing, &source)
}

/// Locks and stores the first batch of the current plan for
/// `execute_proposal`. Fails with [`PLAN_CHANGED`] unless that batch still
/// spends and pays what the user approved.
#[allow(clippy::too_many_arguments)]
pub(crate) fn propose_pool_migration_batch(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    crossing: PoolCrossing,
    send_flow_id: &str,
    approved_input_zatoshi: u64,
    approved_fee_zatoshi: u64,
) -> Result<PoolMigrationBatchProposal, String> {
    if send_flow_id.is_empty() {
        return Err("Send flow id is required".to_string());
    }
    with_wallet_db_write_lock("pool_migration.propose_batch", || {
        super::proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let account_id = parse_account_uuid(account_uuid)?;
        if key_switch::target_height(&db, network)?.is_some() {
            let approved = (approved_input_zatoshi, approved_fee_zatoshi);
            return key_switch::sapling::propose(
                &mut db,
                db_path,
                network,
                account_id,
                send_flow_id,
                approved,
            );
        }
        let limits = tx_limits_for_account(&db, account_id)?;
        if !can_move(limits.hardware_signer) {
            return Err("This account's device cannot sign this move".to_string());
        }
        let source =
            select_source_notes(&db, network, account_id, crossing)?.ok_or(PLAN_CHANGED)?;
        let plan = plan_move(network, crossing, &source)?;
        let batch = plan
            .first()
            .filter(|batch| {
                (batch.input_zatoshi, batch.fee_zatoshi)
                    == (approved_input_zatoshi, approved_fee_zatoshi)
            })
            .ok_or(PLAN_CHANGED)?;

        let vault = limits.hardware_signer == Some(HardwareSignerKind::Vault);
        let proposal = build_batch_proposal(network, crossing, &source, batch, vault)?;
        if vault {
            super::send::validate_vault_ordinary_send(network, &proposal, &db, account_id)
                .map_err(|error| error.to_string())?;
        }
        validate_proposal_limits(&proposal, network, limits)?;
        let tx_version = proposed_tx_version_for_send(network, source.target_height);
        let proposal_id = lock_and_store_proposal(
            &mut db,
            db_path,
            network,
            account_id,
            send_flow_id,
            proposal,
            tx_version,
            StoredOvkPolicy::Sender,
        )?;
        Ok(PoolMigrationBatchProposal {
            proposal_id,
            batch: batch.clone(),
            remaining_batches: plan.len() as u32 - 1,
        })
    })
}

/// Consecutive slices of `source.notes`, one per batch.
fn plan_move(
    network: WalletNetwork,
    crossing: PoolCrossing,
    source: &SourceNotes,
) -> Result<Vec<PoolMigrationBatch>, String> {
    let values: Vec<u64> = source
        .notes
        .iter()
        .map(|note| note.note().value().inner())
        .collect();
    let target = BlockHeight::from(source.target_height);
    plan_batches(
        &values,
        crossing.notes_per_batch(),
        crate::wallet::fees::marginal_fee(&network, target),
        |note_count| batch_fee(network, crossing, target, note_count),
    )
}

/// Splits `values`, which run largest first so that an interrupted move has
/// moved the most value, into batches of at most `notes_per_batch`. Notes
/// worth no more than the fee they would add stay behind.
fn plan_batches(
    values: &[u64],
    notes_per_batch: usize,
    marginal_fee: u64,
    fee_for: impl Fn(usize) -> Result<u64, String>,
) -> Result<Vec<PoolMigrationBatch>, String> {
    let worth_moving = values.partition_point(|value| *value > marginal_fee);
    let mut batches = Vec::new();
    for batch in values[..worth_moving].chunks(notes_per_batch) {
        let input_zatoshi = batch
            .iter()
            .try_fold(0u64, |total, value| total.checked_add(*value))
            .ok_or("Pool migration amount overflow")?;
        let fee_zatoshi = fee_for(batch.len())?;
        // The new note must itself be worth spending. Later batches hold
        // smaller notes, so none of them can do better.
        if input_zatoshi.saturating_sub(fee_zatoshi) <= marginal_fee {
            break;
        }
        batches.push(PoolMigrationBatch {
            input_zatoshi,
            fee_zatoshi,
            note_count: batch.len() as u32,
            public_zatoshi: input_zatoshi - fee_zatoshi,
            needs_note_recovery: false,
        });
    }
    Ok(batches)
}

/// Every note the account can spend from the source pool now, or `None`
/// before the destination pool exists or the wallet has synced.
fn select_source_notes(
    db: &WalletDatabase,
    network: WalletNetwork,
    account_id: AccountUuid,
    crossing: PoolCrossing,
) -> Result<Option<SourceNotes>, String> {
    let policy = confirmations_policy();
    let Some((target_height, anchor_height)) =
        db.get_target_and_anchor_heights(policy.trusted())
            .map_err(|e| format!("Read wallet heights for pool migration: {e}"))?
    else {
        return Ok(None);
    };
    if !network.is_nu_active(NetworkUpgrade::Nu6_3, BlockHeight::from(target_height)) {
        return Ok(None);
    }
    let received = db
        .select_spendable_notes(
            account_id,
            TargetValue::AllFunds(MaxSpendMode::MaxSpendable),
            &[crossing.source()],
            target_height,
            policy,
            &[],
            LockFilter::Policy(&LockedInputPolicy::Exclude),
        )
        .map_err(|e| format!("Select notes for pool migration: {e}"))?;
    let mut notes = match crossing {
        PoolCrossing::SaplingToIronwood => received.sapling().to_vec(),
    };
    // Ties break on the note's position in the wallet, so the plan the user
    // reviewed and the one a batch is built from order notes the same way.
    notes.sort_by_key(|note| {
        (
            std::cmp::Reverse(note.note().value().inner()),
            *note.internal_note_id(),
        )
    });
    Ok(Some(SourceNotes {
        target_height,
        anchor_height,
        notes,
    }))
}

fn batch_fee(
    network: WalletNetwork,
    crossing: PoolCrossing,
    target: BlockHeight,
    note_count: usize,
) -> Result<u64, String> {
    let (sapling_spends, sapling_outputs) = match crossing {
        PoolCrossing::SaplingToIronwood => (note_count, sapling_outputs(note_count)?),
    };
    // One real output, padded to the bundle's two-action minimum.
    let ironwood_actions = 2;
    ConservativeZip317FeeRule::for_target(&network, target)
        .fee_required(
            &network,
            target,
            std::iter::empty::<InputSize>(),
            std::iter::empty::<usize>(),
            sapling_spends,
            sapling_outputs,
            0,
            zcash_primitives::transaction::fees::IronwoodFeeInputs::without_payloads(
                ironwood_actions,
            ),
        )
        .map(u64::from)
        .map_err(|e| format!("Calculate pool migration fee: {e}"))
}

/// The first batch: `batch.note_count` source notes in, one internal output
/// in the destination pool.
fn build_batch_proposal(
    network: WalletNetwork,
    crossing: PoolCrossing,
    source: &SourceNotes,
    batch: &PoolMigrationBatch,
    vault: bool,
) -> Result<Proposal<WalletFeeRule, ReceivedNoteId>, String> {
    let notes = source.notes[..batch.note_count as usize].to_vec();
    let received = match crossing {
        PoolCrossing::SaplingToIronwood => ReceivedNotes::new(notes, vec![], vec![]),
    };
    let inputs = nonempty::NonEmpty::from_vec(received.into_vec(&RetainAllNotes))
        .map(ShieldedInputs::from_parts)
        .ok_or("No notes selected for pool migration")?;
    let zatoshis =
        |value| Zatoshis::from_u64(value).map_err(|_| "Pool migration amount out of range");
    let mut change = vec![ChangeValue::shielded(
        crossing.destination(),
        zatoshis(batch.input_zatoshi - batch.fee_zatoshi)?,
        None,
    )];
    if vault {
        // Replace the builder's random padding one for one. Vault checks
        // ownership even for zero-value outputs. The fee already counts them.
        change.push(ChangeValue::ironwood(Zatoshis::ZERO, None));
        change.extend(std::iter::repeat_n(
            ChangeValue::sapling(Zatoshis::ZERO, None),
            sapling_outputs(batch.note_count as usize)?,
        ));
    }
    let balance = TransactionBalance::new(change, zatoshis(batch.fee_zatoshi)?)
        .map_err(|e| format!("Build pool migration balance: {e}"))?;

    Proposal::single_step(
        TransactionRequest::empty(),
        BTreeMap::new(),
        vec![],
        Some(inputs),
        source.anchor_height,
        balance,
        ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(source.target_height)),
        source.target_height,
        confirmations_policy(),
        false,
        true,
    )
    .map_err(|e| format!("Build pool migration proposal: {e}"))
}

#[cfg(test)]
mod tests;
