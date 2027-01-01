//! One-step moves of an account's balance from one shielded pool to another, or from its old
//! keys to its new ones.
//!
//! A proposed batch is an ordinary proposal: a software account runs it with
//! `execute_proposal`, a hardware account signs it like a payment, and
//! `discard_proposal` releases it.

use crate::frb_generated::StreamSink;
use flutter_rust_bridge::{frb, DartFnFuture};
use std::sync::LazyLock;
use tokio::sync::watch;

use crate::wallet::sync::{
    key_switch,
    pool_migration::{one_step, PoolCrossing},
};

use super::{
    sync::{parse_network_and_migrate, ApiKeystoneSigningTime, KEY_SWITCH_TIME},
    wallet::catch,
};

// Invalidate queued bridge calls as well as active downloads on wallet or route changes.
static RECOVERY_GENERATION: LazyLock<watch::Sender<u32>> = LazyLock::new(|| watch::channel(0).0);

#[frb(sync)]
pub fn note_recovery_generation() -> u32 {
    *RECOVERY_GENERATION.borrow()
}

#[frb(sync)]
pub fn cancel_note_recovery() {
    RECOVERY_GENERATION.send_modify(|generation| *generation = generation.wrapping_add(1));
}

/// Stream compact block counts. Keep long downloads off the bridge's worker pool.
pub fn prepare_note_recovery(
    db_path: String,
    network: String,
    lightwalletd_url: String,
    crossing: String,
    generation: u32,
    sink: StreamSink<u32>,
) {
    std::thread::spawn(move || {
        let result = catch(std::panic::AssertUnwindSafe(|| {
            let mut cancelled = RECOVERY_GENERATION.subscribe();
            let stopped = || "Note recovery interrupted".to_owned();
            if *cancelled.borrow() != generation {
                return Err(stopped());
            }
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .map_err(|e| e.to_string())?;
            let network = crate::wallet::keys::parse_network(&network)?;
            runtime.block_on(async {
                tokio::select! {
                    biased;
                    _ = cancelled.changed() => Err(stopped()),
                    result = key_switch::prepare_note_recovery(
                        &db_path, network, &lightwalletd_url, &crossing,
                        |count| { let _ = sink.add(count); },
                    ) => result,
                }
            })
        }));
        if let Err(error) = result {
            let _ = sink.add_error(error);
        }
    });
}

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
    /// Only Orchard spends and post-NU9 Sapling withdrawals require these paths.
    pub needs_note_recovery: bool,
    /// How long a Keystone account takes to approve it, or `None` if no Keystone can.
    pub keystone_signing_time: Option<ApiKeystoneSigningTime>,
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
        let old_pool = key_switch::old_pool(&crossing);
        let plan = if let Some(pool) = old_pool {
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
            needs_note_recovery: batch.needs_note_recovery,
            keystone_signing_time: old_pool.map(|_| KEY_SWITCH_TIME),
        };
        Ok(plan.into_iter().map(batch).collect())
    })
}

/// How far an account is with moving a pool's funds to its new keys.
pub struct KeySwitchProgress {
    /// Transactions that did so and are mined, payments among them.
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
