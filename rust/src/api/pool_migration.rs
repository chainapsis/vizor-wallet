//! One-step moves of an account's balance from one shielded pool to another.
//!
//! A proposed batch is an ordinary proposal: a software account runs it with
//! `execute_proposal`, a hardware account signs it like a payment, and
//! `discard_proposal` releases it.

use crate::wallet::sync::pool_migration::{self, PoolCrossing};

use super::{sync::parse_network_and_migrate, wallet::catch};

/// One transaction of a move. The account receives `input_zatoshi` less
/// `fee_zatoshi`.
pub struct PoolMigrationBatch {
    pub input_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub note_count: u32,
}

pub struct PoolMigrationBatchProposal {
    pub proposal_id: u64,
    pub input_zatoshi: u64,
    pub fee_zatoshi: u64,
    /// Batches the plan still holds after this one.
    pub remaining_batches: u32,
    pub needs_sapling_params: bool,
}

impl From<pool_migration::PoolMigrationBatch> for PoolMigrationBatch {
    fn from(batch: pool_migration::PoolMigrationBatch) -> Self {
        Self {
            input_zatoshi: batch.input_zatoshi,
            fee_zatoshi: batch.fee_zatoshi,
            note_count: batch.note_count,
        }
    }
}

/// The transactions that move the account's spendable balance now, in the
/// order they are sent. Empty when nothing it holds in the source pool can be
/// moved now: also while a scheduled run holds the pool, and on a hardware
/// account whose device cannot sign the spend. `crossing` is
/// "orchard_to_ironwood" or "sapling_to_ironwood".
pub fn get_pool_migration_plan(
    db_path: String,
    network: String,
    account_uuid: String,
    crossing: String,
) -> Result<Vec<PoolMigrationBatch>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let plan = pool_migration::get_pool_migration_plan(
            &db_path,
            network,
            &account_uuid,
            PoolCrossing::from_stored(&crossing)?,
        )?;
        Ok(plan.into_iter().map(Into::into).collect())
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
        let proposal = pool_migration::propose_pool_migration_batch(
            &db_path,
            network,
            &account_uuid,
            PoolCrossing::from_stored(&crossing)?,
            &send_flow_id,
            approved_input_zatoshi,
            approved_fee_zatoshi,
        )?;
        Ok(PoolMigrationBatchProposal {
            proposal_id: proposal.proposal_id,
            input_zatoshi: proposal.batch.input_zatoshi,
            fee_zatoshi: proposal.batch.fee_zatoshi,
            remaining_batches: proposal.remaining_batches,
            needs_sapling_params: proposal.needs_sapling_params,
        })
    })
}
