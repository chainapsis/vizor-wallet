//! One-step moves of an account's balance from one shielded pool to another, or from its old
//! keys to its new ones.
//!
//! A proposed batch is an ordinary proposal: a software account runs it with
//! `execute_proposal`, a hardware account signs it like a payment, and
//! `discard_proposal` releases it.

use crate::wallet::sync::{
    key_switch,
    pool_migration::{one_step, PoolCrossing},
};

use super::{sync::parse_network_and_migrate, wallet::catch};

/// One transaction of a move. The account receives `input_zatoshi` less
/// `fee_zatoshi`.
pub struct PoolMigrationBatch {
    pub input_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub note_count: u32,
    /// The amount that anyone can read off the blockchain, or zero.
    pub public_zatoshi: u64,
}

pub struct PoolMigrationBatchProposal {
    pub proposal_id: u64,
    pub input_zatoshi: u64,
    pub fee_zatoshi: u64,
    /// Batches the plan still holds after this one.
    pub remaining_batches: u32,
    pub needs_sapling_params: bool,
}

/// The transactions that move the account's spendable balance now, in the
/// order they are sent. Empty when nothing it holds in the source pool can be
/// moved now: also while a scheduled run holds the pool, and on a hardware
/// account whose device cannot sign the spend. `crossing` is
/// "orchard_to_ironwood", "sapling_to_ironwood", "orchard_to_new_keys" or
/// "ironwood_to_new_keys". The last two are key switches.
pub fn get_pool_migration_plan(
    db_path: String,
    network: String,
    account_uuid: String,
    crossing: String,
) -> Result<Vec<PoolMigrationBatch>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let plan = if let Some(pool) = key_switch::old_pool(&crossing) {
            key_switch::get_plan(&db_path, network, &account_uuid, pool)?
        } else {
            let crossing = PoolCrossing::from_stored(&crossing)?;
            one_step::get_pool_migration_plan(&db_path, network, &account_uuid, crossing)?
        };
        let batch = |batch: one_step::PoolMigrationBatch| PoolMigrationBatch {
            input_zatoshi: batch.input_zatoshi,
            fee_zatoshi: batch.fee_zatoshi,
            note_count: batch.note_count,
            public_zatoshi: batch.public_zatoshi,
        };
        Ok(plan.into_iter().map(batch).collect())
    })
}

/// How far an account is with moving a pool's funds to its new keys.
pub struct KeySwitchProgress {
    /// Transactions that did so and are mined.
    pub mined: u32,
    /// Whether a key switch of either pool can still be mined.
    pub confirming: bool,
}

/// The progress with `crossing`, which must be a key switch.
pub fn get_key_switch_progress(
    db_path: String,
    network: String,
    account_uuid: String,
    crossing: String,
) -> Result<KeySwitchProgress, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let pool = key_switch::old_pool(&crossing).ok_or("Not a key switch")?;
        let progress = key_switch::progress(&db_path, network, &account_uuid, pool)?;
        Ok(KeySwitchProgress {
            mined: progress.mined,
            confirming: progress.confirming,
        })
    })
}

/// Proposes the first batch of the current plan. Fails with an error starting
/// "POOL_MIGRATION_PLAN_CHANGED:" unless it still spends and pays what the
/// user approved.
pub fn propose_pool_migration_batch(
    db_path: String,
    network: String,
    account_uuid: String,
    crossing: String,
    send_flow_id: String,
    approved_input_zatoshi: u64,
    approved_fee_zatoshi: u64,
) -> Result<PoolMigrationBatchProposal, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let proposal = if let Some(pool) = key_switch::old_pool(&crossing) {
            key_switch::propose(
                &db_path,
                network,
                &account_uuid,
                pool,
                &send_flow_id,
                approved_input_zatoshi,
                approved_fee_zatoshi,
            )?
        } else {
            one_step::propose_pool_migration_batch(
                &db_path,
                network,
                &account_uuid,
                PoolCrossing::from_stored(&crossing)?,
                &send_flow_id,
                approved_input_zatoshi,
                approved_fee_zatoshi,
            )?
        };
        Ok(PoolMigrationBatchProposal {
            proposal_id: proposal.proposal_id,
            input_zatoshi: proposal.batch.input_zatoshi,
            fee_zatoshi: proposal.batch.fee_zatoshi,
            remaining_batches: proposal.remaining_batches,
            needs_sapling_params: proposal.needs_sapling_params,
        })
    })
}
