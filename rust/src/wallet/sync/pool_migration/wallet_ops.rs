//! Wallet-facing operations used by Vizor's Ironwood migration engine.
//!
//! The migration state machine and its `vizor_migration_*` persistence remain
//! application-owned. This module is the compatibility boundary for wallet
//! state owned by `librustzcash`: spendable notes, locks, anchors, witnesses,
//! and transaction storage. New wallet interactions belong here and must use
//! public wallet APIs. A few legacy confirmation/reorg inspection queries still
//! exist here and in `scheduled.rs` where the current generic API does not
//! expose the spender linkage or checkpoint detail they require; those are
//! compatibility debt, not a pattern to extend.

use rusqlite::{params, OptionalExtension};
use sha2::{Digest, Sha256};
use shardtree::error::ShardTreeError;
use std::collections::BTreeSet;

use zcash_client_backend::{
    data_api::{
        wallet::{
            input_selection::{LockFilter, LockedInputPolicy, NonEmptyBTreeSet},
            ConfirmationsPolicy, TargetHeight,
        },
        InputSource, OutputLockStore, WalletCommitmentTrees, WalletRead,
    },
    wallet::{LockOwner, Note, OutputRef, ReceivedNote},
};
use zcash_client_sqlite::{wallet::commitment_tree, AccountUuid, ReceivedNoteId};
use zcash_primitives::transaction::{fees::zip317, TxId};
use zcash_protocol::{consensus::BlockHeight, PoolType, ShieldedPool};

use crate::wallet::{db::with_wallet_db_write_lock, network::WalletNetwork};

use super::super::{open_wallet_db, WalletDatabase};
use super::PoolCrossing;

pub(in crate::wallet::sync) type OrchardReceivedNote = ReceivedNote<ReceivedNoteId, orchard::Note>;

/// Returns the spendable Orchard V2 notes visible at `anchor_height`.
///
/// V1 notes are intentionally excluded: the Orchard-to-Ironwood migration
/// transaction shape is defined for the V2 notes created for NU6.3 migration.
pub(in crate::wallet::sync) fn select_spendable_orchard_v2_notes(
    db: &WalletDatabase,
    account_id: AccountUuid,
    anchor_height: BlockHeight,
) -> Result<Vec<OrchardReceivedNote>, String> {
    db.get_unspent_orchard_notes_at_historical_height(account_id, anchor_height)
        .map(|notes| {
            notes
                .into_iter()
                .filter(|note| note.note().version() == orchard::note::NoteVersion::V2)
                .collect()
        })
        .map_err(|e| format!("Failed to select Orchard notes: {e}"))
}

/// Supplement the ordinary selection only for an Immediate Orchard move.
/// The SDK leaves values up to ZIP 317's original marginal fee out of both
/// MaxSpendable and the balance. The move prices them at its target height.
pub(super) fn include_small_orchard_notes(
    db: &mut WalletDatabase,
    account_id: AccountUuid,
    target: TargetHeight,
    anchor: BlockHeight,
    policy: ConfirmationsPolicy,
    notes: &mut Vec<ReceivedNote<ReceivedNoteId, Note>>,
) -> Result<(), String> {
    let mut small = select_spendable_orchard_v2_notes(db, account_id, anchor)?
        .into_iter()
        .filter(|note| (1..=u64::from(zip317::MARGINAL_FEE)).contains(&note.note().value().inner()))
        .peekable();
    if small.peek().is_none() {
        return Ok(());
    }

    let exposure = db
        .pending_untrusted_exposure(account_id, target, policy)
        .map_err(|e| format!("Read Orchard confirmation exposure: {e}"))?;
    let mut candidates = Vec::new();
    for historical in small {
        // A spend or lock may have appeared since the anchor. Use the live
        // note, including its shielding input height, for confirmation checks.
        let Some(note) = db
            .get_spendable_note(
                historical.txid(),
                ShieldedPool::Orchard,
                historical.output_index().into(),
                target,
                LockFilter::Policy(&LockedInputPolicy::Exclude),
            )
            .map_err(|e| format!("Recheck small Orchard input: {e}"))?
        else {
            continue;
        };
        // Individual lookup does not expose trust overrides. Require the
        // untrusted tier for external receipts and shielding inputs.
        if policy.confirmations_until_spendable_with_exposure(
            target,
            PoolType::ORCHARD,
            Some(note.spending_key_scope()),
            note.mined_height(),
            false,
            note.max_shielding_input_height(),
            false,
            &exposure,
            note.note().value(),
        ) == 0
        {
            candidates.push(note);
        }
    }
    // Check actual witnesses at the proposal anchor without caching writes.
    // An incomplete witness must not prevent moving the other notes.
    db.with_orchard_tree_mut(|tree| {
        for note in candidates.drain(..) {
            match tree.witness_at_checkpoint_id(note.note_commitment_tree_position(), &anchor) {
                Ok(Some(_)) => notes.push(note),
                Ok(None) | Err(ShardTreeError::Query(_)) => {}
                Err(error) => return Err(error),
            }
        }
        Ok(())
    })
    .map_err(|e: ShardTreeError<commitment_tree::Error>| {
        format!("Check Orchard migration witnesses: {e:?}")
    })
}

/// The wallet's tables for the notes of a run's source pool.
pub(in crate::wallet::sync) struct ReceivedNoteTables {
    pub received: &'static str,
    pub spends: &'static str,
}

pub(in crate::wallet::sync) fn received_note_tables(
    crossing: PoolCrossing,
) -> Result<ReceivedNoteTables, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => Ok(ReceivedNoteTables {
            received: "orchard_received_notes",
            spends: "orchard_received_note_spends",
        }),
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}

/// The nullifier and mined height of a source note, once the wallet knows
/// enough to spend it.
pub(in crate::wallet::sync) fn spend_metadata_of_note(
    conn: &rusqlite::Connection,
    crossing: PoolCrossing,
    txid: &[u8],
    output_index: u32,
    value_zatoshi: u64,
    note_version: u8,
) -> Result<Option<(String, u32)>, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => conn
            .query_row(
                "SELECT lower(hex(n.nf)), t.mined_height
                 FROM orchard_received_notes n
                 INNER JOIN transactions t ON t.id_tx = n.transaction_id
                 WHERE t.txid = ?1
                   AND t.mined_height IS NOT NULL
                   AND n.action_index = ?2
                   AND n.value = ?3
                   AND n.note_version = ?4
                   AND n.nf IS NOT NULL
                   AND n.commitment_tree_position IS NOT NULL",
                params![txid, output_index, value_zatoshi, note_version],
                |row| Ok((row.get::<_, String>(0)?, row.get::<_, u32>(1)?)),
            )
            .optional()
            .map_err(|e| format!("Read prepared denomination note confirmation: {e}")),
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}

/// Txids of the mined transactions that spent a source note.
pub(in crate::wallet::sync) fn mined_spends_of_note(
    conn: &rusqlite::Connection,
    crossing: PoolCrossing,
    txid: &[u8],
    output_index: u32,
    value_zatoshi: u64,
) -> Result<Vec<Vec<u8>>, String> {
    match crossing {
        PoolCrossing::OrchardToIronwood => {
            let mut stmt = conn
                .prepare_cached(
                    "SELECT spend_tx.txid
                     FROM orchard_received_notes note
                     INNER JOIN transactions source_tx
                         ON source_tx.id_tx = note.transaction_id
                     INNER JOIN orchard_received_note_spends spend
                         ON spend.orchard_received_note_id = note.id
                     INNER JOIN transactions spend_tx
                         ON spend_tx.id_tx = spend.transaction_id
                     WHERE source_tx.txid = ?1
                       AND note.action_index = ?2
                       AND note.value = ?3
                       AND spend_tx.mined_height IS NOT NULL",
                )
                .map_err(|e| format!("Prepare scheduled migration input spend query: {e}"))?;
            let txids = stmt
                .query_map(params![txid, output_index, value_zatoshi], |row| {
                    row.get::<_, Vec<u8>>(0)
                })
                .map_err(|e| format!("Check scheduled migration input spend: {e}"))?
                .collect::<Result<Vec<_>, _>>()
                .map_err(|e| format!("Read scheduled migration input spend: {e}"))?;
            Ok(txids)
        }
        PoolCrossing::SaplingToIronwood => Err(crossing.no_scheduled_run()),
    }
}

/// Derives the stable owner token used for all wallet-level note locks held by
/// one Vizor migration run.
pub(in crate::wallet::sync) fn migration_lock_owner(run_id: &str) -> LockOwner {
    let mut digest = Sha256::new();
    digest.update(b"vizor-ironwood-migration-lock-v1");
    digest.update(run_id.as_bytes());
    LockOwner::new(digest.finalize().into())
}

/// Restricts migration input selection to this run's own locks while
/// preferring those reserved notes over unrelated unlocked funds.
pub(in crate::wallet::sync) fn migration_locked_input_policy(run_id: &str) -> LockedInputPolicy {
    LockedInputPolicy::PreferLocked(NonEmptyBTreeSet::singleton(migration_lock_owner(run_id)))
}

/// Ensures that every candidate that currently exists as a spendable note of
/// `pool`, the run's source pool, is locked for this run.
///
/// Candidates may include outputs of denomination transactions that have not
/// been mined yet. Those are deliberately ignored until a later reconciliation
/// call can see them through the wallet API.
pub(in crate::wallet::sync) fn ensure_migration_locks(
    db_path: &str,
    network: WalletNetwork,
    run_id: &str,
    pool: ShieldedPool,
    candidates: &[(String, u32)],
) -> Result<bool, String> {
    if candidates.is_empty() {
        return Ok(true);
    }

    with_wallet_db_write_lock("migration.ensure_migration_locks", || {
        let candidates = candidates
            .iter()
            .map(|(txid_hex, output_index)| migration_output_ref(pool, txid_hex, *output_index))
            .collect::<Result<Vec<_>, _>>()?;
        let mut db = open_wallet_db(db_path, network)?;
        let Some((target_height, _)) = db
            .get_target_and_anchor_heights(ConfirmationsPolicy::default().trusted())
            .map_err(|e| format!("Read wallet target height for migration locks: {e}"))?
        else {
            // Startup can inspect durable migration state before the wallet has
            // restored a usable target height. Existing locks remain persisted;
            // the next post-sync reconciliation will discover any new outputs.
            return Ok(false);
        };
        let mut outputs = Vec::new();
        let mut seen = BTreeSet::new();
        for output in candidates {
            let key = (*output.txid(), output.output_index());
            if seen.insert(key)
                && db
                    .get_spendable_note(
                        output.txid(),
                        pool,
                        output.output_index(),
                        target_height,
                        LockFilter::Unfiltered,
                    )
                    .map_err(|e| format!("Resolve migration input through wallet API: {e}"))?
                    .is_some()
            {
                outputs.push(output);
            }
        }
        if outputs.is_empty() {
            return Ok(true);
        }
        db.lock_outputs(
            &outputs,
            migration_lock_owner(run_id),
            BlockHeight::from_u32(u32::MAX),
        )
        .map(|_| true)
        .map_err(|e| format!("Lock migration inputs in wallet DB: {e:?}"))
    })
}

pub(in crate::wallet::sync) fn unlock_migration_outputs(
    db_path: &str,
    network: WalletNetwork,
    run_id: &str,
    pool: ShieldedPool,
    candidates: &[(String, u32)],
) -> Result<(), String> {
    if candidates.is_empty() {
        return Ok(());
    }

    with_wallet_db_write_lock("migration.unlock_migration_outputs", || {
        let owner = migration_lock_owner(run_id);
        let mut db = open_wallet_db(db_path, network)?;
        for (txid_hex, output_index) in candidates {
            let output = migration_output_ref(pool, txid_hex, *output_index)?;
            db.unlock_output(&output, owner)
                .map_err(|e| format!("Unlock migration input in wallet DB: {e}"))?;
        }
        Ok(())
    })
}

/// Each pool numbers a transaction's outputs from zero, so a txid and an index
/// name a note only together with its pool.
pub(in crate::wallet::sync) fn migration_output_ref(
    pool: ShieldedPool,
    txid_hex: &str,
    output_index: u32,
) -> Result<OutputRef, String> {
    let mut txid_bytes: [u8; 32] = hex::decode(txid_hex)
        .map_err(|e| format!("Decode migration input txid: {e}"))?
        .try_into()
        .map_err(|_| "Migration input txid must be 32 bytes".to_string())?;
    txid_bytes.reverse();
    Ok(OutputRef::new(
        TxId::from_bytes(txid_bytes),
        PoolType::Shielded(pool),
        output_index,
    ))
}

#[cfg(test)]
mod tests {
    use super::{migration_lock_owner, migration_locked_input_policy};

    #[test]
    fn migration_lock_owner_is_stable_and_domain_separated() {
        let first = migration_lock_owner("run-1");
        assert_eq!(first, migration_lock_owner("run-1"));
        assert_ne!(first, migration_lock_owner("run-2"));
        assert!(migration_locked_input_policy("run-1")
            .overridable_owners()
            .contains(&first));
    }
}
