//! One-step moves of an account's balance from one shielded pool to another, or from its old
//! keys to its new ones.
//!
//! A proposed batch is an ordinary proposal: run it with `execute_proposal`,
//! or release it with `discard_proposal`.

use flutter_rust_bridge::DartFnFuture;

use crate::wallet::sync::{
    key_switch,
    pool_migration::{self, PoolCrossing},
};

use super::{sync::parse_network_and_migrate, wallet::catch};

/// Ask for permission to use public recovery only if this spend cannot use PIR.
pub fn set_ironwood_recovery_prompt(
    proposal_id: u64,
    send_flow_id: String,
    confirm_public: impl Fn() -> DartFnFuture<bool> + Send + Sync + 'static,
) -> Result<(), String> {
    key_switch::set_recovery_prompt(
        proposal_id,
        &send_flow_id,
        std::sync::Arc::new(confirm_public),
    )
}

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
}

impl From<pool_migration::PoolMigrationBatch> for PoolMigrationBatch {
    fn from(batch: pool_migration::PoolMigrationBatch) -> Self {
        Self {
            input_zatoshi: batch.input_zatoshi,
            fee_zatoshi: batch.fee_zatoshi,
            note_count: batch.note_count,
            public_zatoshi: batch.public_zatoshi,
        }
    }
}

/// The transactions that move the account's spendable balance now, in the
/// order they are sent. Empty when nothing it holds in the source pool can be
/// moved. That includes Sapling funds of a hardware account, and a key switch on
/// a Ledger. `crossing` is "sapling_to_ironwood" or "old_keys_to_new_keys".
pub fn get_pool_migration_plan(
    db_path: String,
    network: String,
    account_uuid: String,
    crossing: String,
) -> Result<Vec<PoolMigrationBatch>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let plan = if crossing == key_switch::MIGRATION {
            key_switch::get_plan(&db_path, network, &account_uuid)?
        } else {
            let crossing = PoolCrossing::parse(&crossing)?;
            pool_migration::get_pool_migration_plan(&db_path, network, &account_uuid, crossing)?
        };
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
        let proposal = if crossing == key_switch::MIGRATION {
            key_switch::propose(
                &db_path,
                network,
                &account_uuid,
                &send_flow_id,
                approved_input_zatoshi,
                approved_fee_zatoshi,
            )?
        } else {
            pool_migration::propose_pool_migration_batch(
                &db_path,
                network,
                &account_uuid,
                PoolCrossing::parse(&crossing)?,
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
        })
    })
}
