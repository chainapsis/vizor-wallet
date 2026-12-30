//! Moves an account's whole balance in one shielded pool to another pool,
//! right away and in the open.
//!
//! A move is one ordinary transaction, or several when the notes do not fit
//! in one. Each spends notes of the source pool only and pays everything but
//! the fee to the account's own internal address in the destination pool, as
//! change. The amount leaving the source pool is public. Runs that hide it by
//! moving in scheduled parts live in `migration`.
//!
//! A batch is a stored proposal like a payment's, so signing on a device,
//! broadcasting, storing and releasing it are the send code's work.
//!
//! A [`PoolCrossing`] says which pools. What a source pool changes here is in
//! its `impl` below; the rest does not look at the pool.
//!
//! From NU9 on [`key_switch`] makes these moves instead: Sapling funds go to the
//! account's vault, and Orchard funds move along with the old keys.

use std::collections::BTreeMap;

use zcash_client_backend::{
    data_api::{
        wallet::{
            input_selection::{LockFilter, LockedInputPolicy},
            TargetHeight,
        },
        Account as _, AccountPurpose, InputSource, MaxSpendMode, TargetValue, WalletRead,
    },
    fees::{ChangeValue, TransactionBalance},
    proposal::{Proposal, ShieldedInputs},
    wallet::{Note, ReceivedNote},
    zip321::TransactionRequest,
};
use zcash_client_sqlite::{AccountUuid, ReceivedNoteId};
use zcash_primitives::transaction::fees::{transparent::InputSize, FeeRule, IronwoodFeeInputs};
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
    signer_capability::{require, SignerCapability},
};

use super::super::{
    key_switch, open_wallet_db, open_wallet_db_for_read,
    send::{
        lock_and_store_proposal, proposed_tx_version_for_send, ConservativeZip317FeeRule,
        RetainAllNotes, WalletFeeRule,
    },
    tx_limits::{tx_limits_for_account, validate_proposal_limits, TxLimits},
    StoredOvkPolicy, WalletDatabase,
};

use super::PoolCrossing;

/// Returned when the notes a batch would spend are no longer the ones the
/// user reviewed. Dart matches this text to show the new amounts.
pub(crate) const PLAN_CHANGED: &str =
    "POOL_MIGRATION_PLAN_CHANGED: The balance changed since this move was reviewed.";

const SCHEDULED_RUN_ACTIVE: &str = "A scheduled migration from this pool is already in progress";

const ORCHARD_NEEDS_KEY_SWITCH: &str = "From NU9 on Orchard funds move with a key switch";

impl PoolCrossing {
    /// The most notes to prove in one transaction, where that is fewer than
    /// fit in it. Proving holds the wallet write lock, so sync waits for it.
    /// Sapling makes a proof for each note; Orchard makes one for them all.
    fn proving_cap(self) -> Option<usize> {
        match self {
            Self::OrchardToIronwood => None,
            Self::SaplingToIronwood if cfg!(any(target_os = "ios", target_os = "android")) => {
                Some(8)
            }
            Self::SaplingToIronwood => Some(24),
        }
    }

    /// The fee of a transaction that spends `note_count` source notes into
    /// one destination note.
    fn batch_fee(
        self,
        network: WalletNetwork,
        target: BlockHeight,
        note_count: usize,
    ) -> Result<u64, String> {
        let (sapling_spends, sapling_outputs, orchard_actions) = match self {
            Self::OrchardToIronwood => (0, 0, note_count.max(MIN_ACTIONS)),
            Self::SaplingToIronwood => (
                note_count,
                sapling_crypto::builder::BundleType::DEFAULT
                    .num_outputs(note_count, 0)
                    .map_err(|e| format!("Count Sapling outputs: {e}"))?,
                0,
            ),
        };
        ConservativeZip317FeeRule::for_target(&network, target)
            .fee_required(
                &network,
                target,
                std::iter::empty::<InputSize>(),
                std::iter::empty::<usize>(),
                sapling_spends,
                sapling_outputs,
                orchard_actions,
                // One real output.
                IronwoodFeeInputs::without_payloads(MIN_ACTIONS),
            )
            .map(u64::from)
            .map_err(|e| format!("Calculate pool migration fee: {e}"))
    }
}

/// An Orchard or Ironwood bundle is padded to this many actions.
const MIN_ACTIONS: usize = 2;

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

impl PoolMigrationBatch {
    fn received_zatoshi(&self) -> u64 {
        self.input_zatoshi.saturating_sub(self.fee_zatoshi)
    }
}

pub(crate) struct PoolMigrationBatchProposal {
    pub proposal_id: u64,
    pub batch: PoolMigrationBatch,
    pub remaining_batches: u32,
    pub needs_sapling_params: bool,
}

struct SourceNotes {
    target_height: TargetHeight,
    anchor_height: BlockHeight,
    /// Spendable now, largest first.
    notes: Vec<ReceivedNote<ReceivedNoteId, Note>>,
}

/// The transactions that move the account's spendable balance now, in the
/// order they are sent. Empty when nothing it holds in the source pool is
/// worth its fee, or when [`refusal`] says why it cannot move.
pub(crate) fn get_pool_migration_plan(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    crossing: PoolCrossing,
) -> Result<Vec<PoolMigrationBatch>, String> {
    let mut db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    if crossing == PoolCrossing::SaplingToIronwood {
        if let Some(plan) = key_switch::sapling::plan(&db, network, account_id)? {
            return Ok(plan);
        }
    }
    let limits = tx_limits_for_account(&db, account_id)?;
    if refusal(
        &db,
        db_path,
        network,
        account_id,
        account_uuid,
        crossing,
        limits,
    )?
    .is_some()
    {
        return Ok(vec![]);
    }
    let Some(source) = select_source_notes(&mut db, network, account_id, crossing)? else {
        return Ok(vec![]);
    };
    plan_move(network, crossing, limits, &source, &db, account_id)
}

/// Locks and stores the first batch of the current plan for the send code to
/// sign and send. Fails with [`PLAN_CHANGED`] unless that batch still spends
/// and pays what the user approved.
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
        super::super::proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let account_id = parse_account_uuid(account_uuid)?;
        if crossing == PoolCrossing::SaplingToIronwood
            && key_switch::target_height(&db, network)?.is_some()
        {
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
        if let Some(refusal) = refusal(
            &db,
            db_path,
            network,
            account_id,
            account_uuid,
            crossing,
            limits,
        )? {
            return Err(refusal);
        }
        let source =
            select_source_notes(&mut db, network, account_id, crossing)?.ok_or(PLAN_CHANGED)?;
        let plan = plan_move(network, crossing, limits, &source, &db, account_id)?;
        let batch = plan
            .first()
            .filter(|batch| {
                (batch.input_zatoshi, batch.fee_zatoshi)
                    == (approved_input_zatoshi, approved_fee_zatoshi)
            })
            .ok_or(PLAN_CHANGED)?;

        let vault = limits.hardware_signer == Some(HardwareSignerKind::Vault);
        let proposal = build_batch_proposal(network, crossing, &source, batch, 0, vault)?;
        if vault {
            super::super::send::validate_vault_ordinary_send(network, &proposal, &db, account_id)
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
            needs_sapling_params: crossing.source() == ShieldedPool::Sapling,
        })
    })
}

/// Why the account cannot make this move now, whatever it holds.
fn refusal(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account_id: AccountUuid,
    account_uuid: &str,
    crossing: PoolCrossing,
    limits: TxLimits,
) -> Result<Option<String>, String> {
    let account = db
        .get_account(account_id)
        .map_err(|e| format!("Read account metadata for pool migration: {e}"))?
        .ok_or_else(|| "Account not found".to_string())?;
    if matches!(account.purpose(), AccountPurpose::ViewOnly) {
        return Ok(Some("View-only accounts cannot sign this move".to_string()));
    }
    if crossing == PoolCrossing::OrchardToIronwood {
        if key_switch::target_height(db, network)?.is_some() {
            return Ok(Some(ORCHARD_NEEDS_KEY_SWITCH.to_string()));
        }
        if let Err(reason) = require(
            limits.hardware_signer,
            SignerCapability::IronwoodMigrationImmediate,
        ) {
            return Ok(Some(reason));
        }
    } else if !matches!(
        limits.hardware_signer,
        None | Some(HardwareSignerKind::Vault)
    ) {
        return Ok(Some(
            "This account's device cannot sign this move".to_string(),
        ));
    }
    let reserved =
        super::scheduled::migration_reserves_source(db_path, account_uuid, network, crossing)?;
    Ok(reserved.then(|| SCHEDULED_RUN_ACTIVE.to_string()))
}

/// Consecutive slices of `source.notes`, one per batch.
fn plan_move(
    network: WalletNetwork,
    crossing: PoolCrossing,
    limits: TxLimits,
    source: &SourceNotes,
    db: &WalletDatabase,
    account_id: AccountUuid,
) -> Result<Vec<PoolMigrationBatch>, String> {
    let values: Vec<u64> = source
        .notes
        .iter()
        .map(|note| u64::from(note.note().value()))
        .collect();
    let target = BlockHeight::from(source.target_height);
    let marginal_fee = crate::wallet::fees::marginal_fee(&network, target);
    let vault = limits.hardware_signer == Some(HardwareSignerKind::Vault);
    let most = (limits.backend.total_shielded_actions_count_max() as usize)
        .min(crossing.proving_cap().unwrap_or(usize::MAX));
    plan_batches(crossing, &values, most, marginal_fee, |offset, values| {
        let batch = batch_of(network, crossing, target, values)?;
        if batch.received_zatoshi() <= marginal_fee {
            return Ok(Some(batch));
        }
        let proposal = build_batch_proposal(network, crossing, source, &batch, offset, vault)?;
        // External Orchard notes take more space in a Vault request than
        // change notes. Check the actual inputs of each reviewed batch.
        if validate_proposal_limits(&proposal, network, limits).is_err()
            || (vault
                && super::super::send::validate_vault_ordinary_send(
                    network, &proposal, db, account_id,
                )
                .is_err())
        {
            return Ok(None);
        }
        Ok(Some(batch))
    })
}

/// The first two Orchard spends replace already-paid actions. Every
/// additional spend must increase what arrives in Ironwood.
fn worth_moving(crossing: PoolCrossing, values: &[u64], marginal_fee: u64) -> &[u64] {
    let profitable = values.partition_point(|value| *value > marginal_fee);
    let count = match crossing {
        PoolCrossing::OrchardToIronwood => {
            let padded = values
                .iter()
                .take(MIN_ACTIONS)
                .take_while(|&&v| v > 0)
                .count();
            profitable.max(padded)
        }
        PoolCrossing::SaplingToIronwood => profitable,
    };
    &values[..count]
}

fn batch_of(
    network: WalletNetwork,
    crossing: PoolCrossing,
    target: BlockHeight,
    values: &[u64],
) -> Result<PoolMigrationBatch, String> {
    let input_zatoshi = values
        .iter()
        .try_fold(0u64, |total, value| total.checked_add(*value))
        .ok_or("Pool migration amount overflow")?;
    let fee_zatoshi = crossing.batch_fee(network, target, values.len())?;
    Ok(PoolMigrationBatch {
        input_zatoshi,
        fee_zatoshi,
        note_count: values.len() as u32,
        public_zatoshi: input_zatoshi.saturating_sub(fee_zatoshi),
        needs_note_recovery: false,
    })
}

/// Splits `values`, which run largest first so that an interrupted move has
/// moved the most value, into batches of at most `notes_per_batch`.
fn plan_batches(
    crossing: PoolCrossing,
    values: &[u64],
    notes_per_batch: usize,
    marginal_fee: u64,
    fitting_batch: impl Fn(usize, &[u64]) -> Result<Option<PoolMigrationBatch>, String>,
) -> Result<Vec<PoolMigrationBatch>, String> {
    let mut batches = Vec::new();
    let mut offset = 0;
    while offset < values.len() {
        let remaining = worth_moving(crossing, &values[offset..], marginal_fee);
        let mut next = None;
        for count in (1..=notes_per_batch.min(remaining.len())).rev() {
            if let Some(batch) = fitting_batch(offset, &remaining[..count])? {
                next = Some(batch);
                break;
            }
        }
        let Some(batch) = next else { break };
        if batch.received_zatoshi() <= marginal_fee {
            break;
        }
        offset += batch.note_count as usize;
        batches.push(batch);
    }
    Ok(batches)
}

/// Every note the account can spend from the source pool now, or `None`
/// before the destination pool exists or the wallet has synced.
fn select_source_notes(
    db: &mut WalletDatabase,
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
    let mut notes = received.into_vec(&RetainAllNotes);
    if crossing == PoolCrossing::OrchardToIronwood {
        super::wallet_ops::include_small_orchard_notes(
            db,
            account_id,
            target_height,
            anchor_height,
            policy,
            &mut notes,
        )?;
    }
    // Ties break on the note's position in the wallet, so the plan the user
    // reviewed and the one a batch is built from order notes the same way.
    notes.sort_by_key(|note| {
        (
            std::cmp::Reverse(note.note().value()),
            *note.internal_note_id(),
        )
    });
    Ok(Some(SourceNotes {
        target_height,
        anchor_height,
        notes,
    }))
}

/// One batch: `batch.note_count` source notes in, one internal output
/// in the destination pool.
fn build_batch_proposal(
    network: WalletNetwork,
    crossing: PoolCrossing,
    source: &SourceNotes,
    batch: &PoolMigrationBatch,
    offset: usize,
    vault: bool,
) -> Result<Proposal<WalletFeeRule, ReceivedNoteId>, String> {
    let notes = source.notes[offset..offset + batch.note_count as usize].to_vec();
    let inputs = nonempty::NonEmpty::from_vec(notes)
        .map(ShieldedInputs::from_parts)
        .ok_or("No notes selected for pool migration")?;
    let zatoshis =
        |value| Zatoshis::from_u64(value).map_err(|_| "Pool migration amount out of range");
    let mut change = vec![ChangeValue::shielded(
        crossing.destination(),
        zatoshis(batch.received_zatoshi())?,
        None,
    )];
    if vault {
        // Vault checks ownership even for padding outputs.
        change.push(ChangeValue::ironwood(Zatoshis::ZERO, None));
        if crossing.source() == ShieldedPool::Sapling {
            let outputs = sapling_crypto::builder::BundleType::DEFAULT
                .num_outputs(batch.note_count as usize, 0)
                .map_err(|e| format!("Count Sapling outputs: {e}"))?;
            change.extend(std::iter::repeat_n(
                ChangeValue::sapling(Zatoshis::ZERO, None),
                outputs,
            ));
        }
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
