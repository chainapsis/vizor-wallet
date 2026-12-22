//! Pure note-consolidation planner and single-transaction execution primitive.
//!
//! Deliberately independent of `migration/preparation_plan.rs` (which mirrors
//! upstream ZIP-318). Consolidation operates one ordinary single transaction
//! at a time (at most 16 inputs on Orchard V2 / Ironwood V3, or 15 inputs on
//! legacy Orchard V3 post-NU6.3) using a single internal change output.
//!
//! Scope for v1: Orchard and Ironwood only. Sapling is excluded, and Orchard
//! is excluded whenever an active Ironwood migration reserves Orchard inputs.

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::convert::Infallible;

use secrecy::{ExposeSecret, SecretVec};
use zcash_client_backend::{
    data_api::{
        wallet::{
            self, create_proposed_transactions_on_branch,
            input_selection::{LockFilter, LockedInputPolicy},
            TargetHeight,
        },
        Account as _, InputSource, MaxSpendMode, ReceivedNotes, TargetValue, WalletRead,
    },
    fees::{ChangeValue, TransactionBalance},
    proposal::{Proposal, ShieldedInputs},
    wallet::{OvkPolicy, ReceivedNote},
    zip321::TransactionRequest,
};
use zcash_client_sqlite::{AccountUuid, ReceivedNoteId};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_primitives::transaction::{
    components::orchard::bundle_version_for_branch,
    fees::{transparent::InputSize as TransparentInputSize, FeeRule},
    TxId, TxVersion,
};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkUpgrade, Parameters},
    value::Zatoshis,
    ShieldedPool,
};

use crate::wallet::{
    confirmations_policy,
    db::with_wallet_db_write_lock,
    keys::parse_account_uuid,
    network::WalletNetwork,
    sync_engine,
};

use super::{
    open_wallet_db, open_wallet_db_for_read,
    send::{
        broadcast_created_transactions, checked_internal_transfer_expiry, lock_and_store_proposal,
        ordinary_send_spend_pools, proposal_has_orchard_payment,
        proposal_selected_orchard_note_versions, proposed_tx_version_for_send,
        resolve_internal_transfer_network, send_proposal_is_expired,
        should_downgrade_send_to_legacy_v5, ConservativeZip317FeeRule, NoOpOutputProver,
        NoOpSpendProver, ReservedInputSource, RetainAllNotes, WalletFeeRule,
    },
    tx_limits::{
        tx_limits_for_account, validate_proposal_limits, TxLimits,
        CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3, CONSOLIDATION_BATCH_INPUTS_MAX_SHARED,
    },
    WalletDatabase, StoredOvkPolicy,
};

/// Pre-NU7 marginal fee per logical ZIP-317 action in zatoshi (`5_000` zats).
#[cfg(test)]
pub const ZIP317_MARGINAL_FEE_ZATOSHI: u64 = 5_000;

/// Minimal pure representation of one spendable note candidate for planning.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ConsolidationCandidate {
    pub index: u32,
    pub value_zatoshi: u64,
}

/// Deterministic plan for one single-transaction consolidation batch.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SingleBatchPlan {
    pub input_indices: Vec<u32>,
    pub total_input_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub output_value_zatoshi: u64,
    pub actions_count: u32,
}

/// Aggregate multi-batch plan summary for one pool.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ConsolidationSummary {
    pub spendable_note_count: u32,
    pub target_notes_max: u32,
    pub batches_needed_count: u32,
    pub notes_to_consolidate_count: u32,
    pub total_estimated_fee_zatoshi: u64,
    pub can_consolidate: bool,
}

/// Wallet-level consolidation readiness returned to Dart.
pub(crate) struct NoteConsolidationStatus {
    pub spendable_note_count: u32,
    pub orchard_spendable_note_count: u32,
    pub ironwood_spendable_note_count: u32,
    pub tx_actions_count_max: u32,
    pub target_notes_max: u32,
    pub max_inputs_per_batch: u32,
    pub batches_needed_count: u32,
    pub notes_to_consolidate_count: u32,
    pub estimated_total_fee_zatoshi: u64,
    pub can_consolidate: bool,
    pub pool_name: String,
}

/// Result of proposing a single consolidation batch for hardware signing.
pub(crate) struct ConsolidationBatchProposalResult {
    pub proposal_id: u64,
    pub pool_name: String,
    pub inputs_count: u32,
    pub output_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub remaining_spendable_note_count: u32,
    pub needs_more_batches: bool,
    pub needs_more_after_confirmation: bool,
}

/// Result of executing and broadcasting one software consolidation batch.
pub(crate) struct ConsolidationBatchResult {
    pub txid: String,
    pub status: String,
    pub inputs_consolidated_count: u32,
    pub output_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub remaining_spendable_note_count: u32,
    pub needs_more_batches: bool,
    pub message: Option<String>,
    pub broadcast_failure_kind: Option<String>,
}

/// Returns whether Orchard uses the post-NU6.3 V3 bundle rules (`spends + outputs`)
/// at `target_height`.
pub(crate) fn is_orchard_v3_at_height(network: WalletNetwork, target_height: BlockHeight) -> bool {
    let branch_id = BranchId::for_height(&network, target_height);
    bundle_version_for_branch(branch_id, orchard::ValuePool::Orchard)
        .is_some_and(|version| version == orchard::bundle::BundleVersion::orchard_v3())
}

/// Returns the per-batch input ceiling for `pool`.
pub const fn max_inputs_per_batch_for_pool(pool: ShieldedPool, is_orchard_v3: bool) -> u32 {
    match pool {
        ShieldedPool::Orchard if is_orchard_v3 => CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3,
        ShieldedPool::Orchard | ShieldedPool::Ironwood => CONSOLIDATION_BATCH_INPUTS_MAX_SHARED,
        ShieldedPool::Sapling => 0,
    }
}

/// Returns the shielded action count for a single-change consolidation batch.
pub fn consolidation_batch_actions_count(
    input_count: u32,
    is_orchard_v3: bool,
) -> Result<u32, String> {
    assert!(input_count >= 2);
    if is_orchard_v3 {
        input_count
            .checked_add(1)
            .ok_or_else(|| "Consolidation action count overflow".to_string())
    } else {
        Ok(input_count.max(2))
    }
}

/// Computes the exact ZIP-317 fee for a single-change consolidation batch.
pub fn consolidation_batch_fee_zatoshi(
    input_count: u32,
    marginal_fee_zatoshi: u64,
    is_orchard_v3: bool,
) -> Result<u64, String> {
    assert!(input_count >= 2);
    assert!(marginal_fee_zatoshi > 0);
    let actions = consolidation_batch_actions_count(input_count, is_orchard_v3)?;
    let logical_actions = actions.max(2) as u64;
    logical_actions
        .checked_mul(marginal_fee_zatoshi)
        .ok_or_else(|| "Consolidation fee overflow".to_string())
}

/// Pure single-batch planner.
///
/// Filters out dust notes (`value <= marginal_fee_zatoshi`), orders eligible
/// notes smallest-first, and selects the smallest prefix of at most
/// `max_inputs_per_batch` notes whose consolidated output remains strictly
/// spendable (`output_value_zatoshi > marginal_fee_zatoshi`).
pub fn plan_single_consolidation_batch(
    candidates: &[ConsolidationCandidate],
    max_inputs_per_batch: u32,
    marginal_fee_zatoshi: u64,
    is_orchard_v3: bool,
) -> Option<SingleBatchPlan> {
    assert!(max_inputs_per_batch >= 2);
    assert!(marginal_fee_zatoshi > 0);

    let mut eligible: Vec<ConsolidationCandidate> = candidates
        .iter()
        .copied()
        .filter(|note| note.value_zatoshi > marginal_fee_zatoshi)
        .collect();
    if eligible.len() < 2 {
        return None;
    }
    eligible.sort_unstable_by_key(|note| (note.value_zatoshi, note.index));

    let max_inputs = max_inputs_per_batch as usize;
    for start in 0..eligible.len() {
        let remaining = eligible.len() - start;
        if remaining < 2 {
            break;
        }
        let take_len = remaining.min(max_inputs);
        let window = &eligible[start..start + take_len];
        let input_count = u32::try_from(window.len()).ok()?;
        let total_input_zatoshi = window
            .iter()
            .try_fold(0u64, |acc, note| acc.checked_add(note.value_zatoshi))?;
        let actions_count = consolidation_batch_actions_count(input_count, is_orchard_v3).ok()?;
        let fee_zatoshi =
            consolidation_batch_fee_zatoshi(input_count, marginal_fee_zatoshi, is_orchard_v3)
                .ok()?;
        let Some(output_value_zatoshi) = total_input_zatoshi.checked_sub(fee_zatoshi) else {
            continue;
        };
        if output_value_zatoshi > marginal_fee_zatoshi {
            assert!(window.len() >= 2 && window.len() <= max_inputs);
            assert_eq!(output_value_zatoshi + fee_zatoshi, total_input_zatoshi);
            return Some(SingleBatchPlan {
                input_indices: window.iter().map(|note| note.index).collect(),
                total_input_zatoshi,
                fee_zatoshi,
                output_value_zatoshi,
                actions_count,
            });
        }
    }

    None
}

fn to_u32(value: usize, label: &str) -> Result<u32, String> {
    u32::try_from(value).map_err(|_| format!("{label} exceeds u32"))
}

/// Computes the effective post-consolidation spendable note-count target.
///
/// - On post-NU6.3 legacy Orchard (`has_legacy_orchard_v3 == true`), Orchard V3
///   spends cannot share actions with outputs, so standalone checks reserve 3
///   action slots (`1` Orchard change + `2` padded Ironwood recipient actions).
/// - When triggered by a blocked send (`required_action_reduction = Some(r)`
///   where `r = actions_required - actions_max > 0`), the target is further
///   bounded by `spendable_notes.saturating_sub(r)` (clamped to `[1, actions_max]`),
///   guaranteeing at least one batch whenever notes can be consolidated.
pub fn effective_consolidation_target_notes(
    spendable_notes: u32,
    actions_max: u32,
    has_legacy_orchard_v3: bool,
    required_action_reduction: Option<u32>,
) -> u32 {
    assert!(actions_max >= 1);
    let base_target = if has_legacy_orchard_v3 {
        actions_max.saturating_sub(3).max(1)
    } else {
        actions_max
    };
    match required_action_reduction {
        Some(reduction) if reduction > 0 => {
            let action_target = spendable_notes.saturating_sub(reduction).max(1);
            base_target.min(action_target).clamp(1, actions_max)
        }
        _ => base_target.clamp(1, actions_max),
    }
}

/// Pure multi-batch planner for one pool.
///
/// Simulates disjoint single-tx batches in a bounded non-recursive loop until
/// remaining spendable notes are `<= target_notes_max` or no profitable batch
/// remains.
pub fn plan_consolidation_summary(
    candidates: &[ConsolidationCandidate],
    max_inputs_per_batch: u32,
    actions_max: u32,
    marginal_fee_zatoshi: u64,
    is_orchard_v3: bool,
    required_action_reduction: Option<u32>,
) -> Result<ConsolidationSummary, String> {
    assert!(max_inputs_per_batch >= 2);
    assert!(actions_max >= 2);
    assert!(marginal_fee_zatoshi > 0);

    let mut working: Vec<ConsolidationCandidate> = candidates
        .iter()
        .copied()
        .filter(|note| note.value_zatoshi > marginal_fee_zatoshi)
        .collect();
    let spendable_note_count = to_u32(working.len(), "Spendable note count")?;
    let target_notes_max = effective_consolidation_target_notes(
        spendable_note_count,
        actions_max,
        is_orchard_v3 && spendable_note_count > 0,
        required_action_reduction,
    );
    let can_consolidate = plan_single_consolidation_batch(
        &working,
        max_inputs_per_batch,
        marginal_fee_zatoshi,
        is_orchard_v3,
    )
    .is_some();

    let net_reduction_per_batch = max_inputs_per_batch - 1;
    let max_iterations = spendable_note_count.div_ceil(net_reduction_per_batch);
    let mut batches_needed_count = 0u32;
    let mut notes_to_consolidate_count = 0u32;
    let mut total_estimated_fee_zatoshi = 0u64;
    for _ in 0..max_iterations {
        if working.len() <= target_notes_max as usize {
            break;
        }
        let Some(batch) = plan_single_consolidation_batch(
            &working,
            max_inputs_per_batch,
            marginal_fee_zatoshi,
            is_orchard_v3,
        ) else {
            break;
        };
        apply_simulated_batch(&mut working, &batch)?;
        batches_needed_count = batches_needed_count.saturating_add(1);
        let batch_inputs = to_u32(batch.input_indices.len(), "Batch input count")?;
        notes_to_consolidate_count = notes_to_consolidate_count.saturating_add(batch_inputs);
        total_estimated_fee_zatoshi =
            total_estimated_fee_zatoshi.saturating_add(batch.fee_zatoshi);
    }

    assert!(batches_needed_count == 0 || can_consolidate);
    Ok(ConsolidationSummary {
        spendable_note_count,
        target_notes_max,
        batches_needed_count,
        notes_to_consolidate_count,
        total_estimated_fee_zatoshi,
        can_consolidate,
    })
}

fn apply_simulated_batch(
    working: &mut Vec<ConsolidationCandidate>,
    batch: &SingleBatchPlan,
) -> Result<(), String> {
    // Source indices predate dust filtering, so the count can be a live ID.
    // Allocate before removing the inputs, independently in each pool.
    let index = working
        .iter()
        .map(|note| note.index)
        .max()
        .unwrap_or(0)
        .checked_add(1)
        .ok_or("Consolidation candidate index overflow")?;
    let spent: HashSet<u32> = batch.input_indices.iter().copied().collect();
    let before_len = working.len();
    working.retain(|note| !spent.contains(&note.index));
    assert_eq!(before_len - working.len(), batch.input_indices.len());
    working.push(ConsolidationCandidate {
        index,
        value_zatoshi: batch.output_value_zatoshi,
    });
    Ok(())
}

#[derive(Clone, Copy, Debug)]
struct PoolBatchSelection {
    pool: ShieldedPool,
    max_inputs_per_batch: u32,
}

fn pick_next_pool(
    orchard_working: &[ConsolidationCandidate],
    ironwood_working: &[ConsolidationCandidate],
    is_orchard_v3: bool,
    marginal_fee_zatoshi: u64,
) -> Option<(PoolBatchSelection, SingleBatchPlan)> {
    let orchard_max = max_inputs_per_batch_for_pool(ShieldedPool::Orchard, is_orchard_v3);
    let ironwood_max = max_inputs_per_batch_for_pool(ShieldedPool::Ironwood, false);

    let orchard_plan = plan_single_consolidation_batch(
        orchard_working,
        orchard_max,
        marginal_fee_zatoshi,
        is_orchard_v3,
    );
    let ironwood_plan = plan_single_consolidation_batch(
        ironwood_working,
        ironwood_max,
        marginal_fee_zatoshi,
        false,
    );

    match (orchard_plan, ironwood_plan) {
        (Some(o_plan), Some(i_plan)) => {
            if orchard_working.len() > ironwood_working.len() {
                Some((
                    PoolBatchSelection {
                        pool: ShieldedPool::Orchard,
                        max_inputs_per_batch: orchard_max,
                    },
                    o_plan,
                ))
            } else {
                Some((
                    PoolBatchSelection {
                        pool: ShieldedPool::Ironwood,
                        max_inputs_per_batch: ironwood_max,
                    },
                    i_plan,
                ))
            }
        }
        (Some(o_plan), None) => Some((
            PoolBatchSelection {
                pool: ShieldedPool::Orchard,
                max_inputs_per_batch: orchard_max,
            },
            o_plan,
        )),
        (None, Some(i_plan)) => Some((
            PoolBatchSelection {
                pool: ShieldedPool::Ironwood,
                max_inputs_per_batch: ironwood_max,
            },
            i_plan,
        )),
        (None, None) => None,
    }
}

fn pool_name_str(pool: Option<ShieldedPool>) -> &'static str {
    match pool {
        Some(ShieldedPool::Ironwood) => "ironwood",
        Some(ShieldedPool::Orchard) => "orchard",
        Some(ShieldedPool::Sapling) => "sapling",
        None => "none",
    }
}

/// Plans multi-pool consolidation status across eligible Orchard and Ironwood
/// candidates, stopping once total spendable notes across both pools are
/// `<= target_notes_max`.
fn plan_multi_pool_status(
    orchard_candidates: &[ConsolidationCandidate],
    ironwood_candidates: &[ConsolidationCandidate],
    is_orchard_v3: bool,
    actions_max: u32,
    marginal_fee_zatoshi: u64,
    required_action_reduction: Option<u32>,
) -> Result<NoteConsolidationStatus, String> {
    let mut orchard_working: Vec<ConsolidationCandidate> = orchard_candidates
        .iter()
        .copied()
        .filter(|note| note.value_zatoshi > marginal_fee_zatoshi)
        .collect();
    let mut ironwood_working: Vec<ConsolidationCandidate> = ironwood_candidates
        .iter()
        .copied()
        .filter(|note| note.value_zatoshi > marginal_fee_zatoshi)
        .collect();

    let orchard_count = to_u32(orchard_working.len(), "Orchard spendable note count")?;
    let ironwood_count = to_u32(ironwood_working.len(), "Ironwood spendable note count")?;
    let total_count = orchard_count
        .checked_add(ironwood_count)
        .ok_or("Total spendable note count overflow")?;

    // Single-pool fast path delegates directly to the pure single-pool planner.
    if orchard_working.is_empty() || ironwood_working.is_empty() {
        let (pool, working, pool_is_orchard_v3) = if !ironwood_working.is_empty() {
            (ShieldedPool::Ironwood, &ironwood_working, false)
        } else {
            (ShieldedPool::Orchard, &orchard_working, is_orchard_v3)
        };
        let max_inputs = max_inputs_per_batch_for_pool(pool, pool_is_orchard_v3);
        let summary = plan_consolidation_summary(
            working,
            max_inputs,
            actions_max,
            marginal_fee_zatoshi,
            pool_is_orchard_v3,
            required_action_reduction,
        )?;
        return Ok(NoteConsolidationStatus {
            spendable_note_count: summary.spendable_note_count,
            orchard_spendable_note_count: orchard_count,
            ironwood_spendable_note_count: ironwood_count,
            tx_actions_count_max: actions_max,
            target_notes_max: summary.target_notes_max,
            max_inputs_per_batch: max_inputs,
            batches_needed_count: summary.batches_needed_count,
            notes_to_consolidate_count: summary.notes_to_consolidate_count,
            estimated_total_fee_zatoshi: summary.total_estimated_fee_zatoshi,
            can_consolidate: summary.can_consolidate,
            pool_name: pool_name_str(summary.can_consolidate.then_some(pool)).to_string(),
        });
    }

    let target_notes_max = effective_consolidation_target_notes(
        total_count,
        actions_max,
        is_orchard_v3 && orchard_count > 0,
        required_action_reduction,
    );

    let first_pick = pick_next_pool(
        &orchard_working,
        &ironwood_working,
        is_orchard_v3,
        marginal_fee_zatoshi,
    );
    let can_consolidate = first_pick.is_some();
    let primary_pool = first_pick.as_ref().map(|(sel, _)| sel.pool);
    let max_inputs_per_batch = first_pick
        .as_ref()
        .map(|(sel, _)| sel.max_inputs_per_batch)
        .unwrap_or(CONSOLIDATION_BATCH_INPUTS_MAX_SHARED);

    let min_net_reduction = CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3 - 1;
    let max_iterations = total_count.div_ceil(min_net_reduction);
    let mut batches_needed_count = 0u32;
    let mut notes_to_consolidate_count = 0u32;
    let mut estimated_total_fee_zatoshi = 0u64;

    for _ in 0..max_iterations {
        let combined_len = orchard_working
            .len()
            .checked_add(ironwood_working.len())
            .ok_or("Combined spendable note count overflow")?;
        if combined_len <= target_notes_max as usize {
            break;
        }
        let Some((selection, batch)) = pick_next_pool(
            &orchard_working,
            &ironwood_working,
            is_orchard_v3,
            marginal_fee_zatoshi,
        ) else {
            break;
        };
        match selection.pool {
            ShieldedPool::Orchard => {
                apply_simulated_batch(&mut orchard_working, &batch)?;
            }
            ShieldedPool::Ironwood => {
                apply_simulated_batch(&mut ironwood_working, &batch)?;
            }
            ShieldedPool::Sapling => unreachable!("Sapling is excluded from consolidation"),
        }
        batches_needed_count = batches_needed_count.saturating_add(1);
        let batch_inputs = to_u32(batch.input_indices.len(), "Batch input count")?;
        notes_to_consolidate_count = notes_to_consolidate_count.saturating_add(batch_inputs);
        estimated_total_fee_zatoshi =
            estimated_total_fee_zatoshi.saturating_add(batch.fee_zatoshi);
    }

    Ok(NoteConsolidationStatus {
        spendable_note_count: total_count,
        orchard_spendable_note_count: orchard_count,
        ironwood_spendable_note_count: ironwood_count,
        tx_actions_count_max: actions_max,
        target_notes_max,
        max_inputs_per_batch,
        batches_needed_count,
        notes_to_consolidate_count,
        estimated_total_fee_zatoshi,
        can_consolidate,
        pool_name: pool_name_str(primary_pool).to_string(),
    })
}

/// Pools eligible for v1 note consolidation: Orchard and Ironwood only,
/// excluding Orchard whenever migration reserves Orchard inputs.
pub(crate) fn consolidation_spend_pools(orchard_reserved_for_migration: bool) -> Vec<ShieldedPool> {
    ordinary_send_spend_pools(orchard_reserved_for_migration)
        .into_iter()
        .filter(|pool| matches!(pool, ShieldedPool::Orchard | ShieldedPool::Ironwood))
        .collect()
}

struct AuthoritativeSpendableNotes {
    target_height: TargetHeight,
    anchor_height: BlockHeight,
    orchard: Vec<ReceivedNote<ReceivedNoteId, orchard::Note>>,
    ironwood: Vec<ReceivedNote<ReceivedNoteId, orchard::Note>>,
    is_orchard_v3: bool,
}

fn query_authoritative_consolidation_notes(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account_id: AccountUuid,
    account_uuid: &str,
) -> Result<AuthoritativeSpendableNotes, String> {
    let policy = confirmations_policy();
    let (target_height, anchor_height) = db
        .get_target_and_anchor_heights(policy.trusted())
        .map_err(|e| format!("Read wallet heights for note consolidation: {e}"))?
        .ok_or("Wallet must sync before checking note consolidation")?;
    let migration_locks = super::migration::locked_migration_note_refs(db_path, account_uuid)?;
    let orchard_reserved =
        super::migration::migration_reserves_orchard_inputs(db_path, account_uuid, network)?;
    let pools = consolidation_spend_pools(orchard_reserved);
    let reserved_set = BTreeSet::new();
    let reserved_db = ReservedInputSource {
        inner: db,
        reserved: &reserved_set,
        migration_locks: &migration_locks,
        transparent_allowlist: None,
    };
    let notes = reserved_db
        .select_spendable_notes(
            account_id,
            TargetValue::AllFunds(MaxSpendMode::MaxSpendable),
            &pools,
            target_height,
            policy,
            &[],
            LockFilter::Policy(&LockedInputPolicy::Exclude),
        )
        .map_err(|e| format!("Select spendable notes for consolidation: {e}"))?;
    let is_orchard_v3 = is_orchard_v3_at_height(network, BlockHeight::from(target_height));

    Ok(AuthoritativeSpendableNotes {
        target_height,
        anchor_height,
        orchard: notes.orchard().to_vec(),
        ironwood: notes.ironwood().to_vec(),
        is_orchard_v3,
    })
}

fn to_candidates(
    notes: &[ReceivedNote<ReceivedNoteId, orchard::Note>],
) -> Result<Vec<ConsolidationCandidate>, String> {
    notes
        .iter()
        .enumerate()
        .map(|(idx, note)| {
            let index = to_u32(idx, "Spendable note index")?;
            Ok(ConsolidationCandidate {
                index,
                value_zatoshi: note.note().value().inner(),
            })
        })
        .collect()
}

fn effective_status_actions_max(
    limits: TxLimits,
    eligible_orchard_count: usize,
    eligible_ironwood_count: usize,
    network: WalletNetwork,
    target_height: BlockHeight,
) -> u32 {
    let all_orchard_legacy_v5 = !network.is_nu_active(NetworkUpgrade::Nu6_3, target_height)
        || (eligible_orchard_count > 0 && eligible_ironwood_count == 0);
    limits.effective_actions_count_max(all_orchard_legacy_v5)
}

/// Returns the authoritative note-consolidation status for `account_uuid`.
pub(crate) fn get_note_consolidation_status(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    required_action_reduction: Option<u32>,
) -> Result<NoteConsolidationStatus, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let limits = tx_limits_for_account(&db, account_id)?;
    let spendable =
        query_authoritative_consolidation_notes(&db, db_path, network, account_id, account_uuid)?;
    let orchard_candidates = to_candidates(&spendable.orchard)?;
    let ironwood_candidates = to_candidates(&spendable.ironwood)?;
    let target_height = BlockHeight::from(spendable.target_height);
    let marginal_fee_zatoshi = crate::wallet::fees::marginal_fee(&network, target_height);
    let eligible_orchard = orchard_candidates
        .iter()
        .filter(|n| n.value_zatoshi > marginal_fee_zatoshi)
        .count();
    let eligible_ironwood = ironwood_candidates
        .iter()
        .filter(|n| n.value_zatoshi > marginal_fee_zatoshi)
        .count();
    let effective_actions_max = effective_status_actions_max(
        limits,
        eligible_orchard,
        eligible_ironwood,
        network,
        target_height,
    );

    plan_multi_pool_status(
        &orchard_candidates,
        &ironwood_candidates,
        spendable.is_orchard_v3,
        effective_actions_max,
        marginal_fee_zatoshi,
        required_action_reduction,
    )
}

struct BuiltConsolidationBatch {
    proposal: Proposal<WalletFeeRule, ReceivedNoteId>,
    proposed_tx_version: Option<TxVersion>,
    pool: ShieldedPool,
    inputs_count: u32,
    output_zatoshi: u64,
    fee_zatoshi: u64,
    remaining_spendable_note_count: u32,
    needs_more_batches: bool,
    needs_more_after_confirmation: bool,
    step_byte_estimates: Vec<u32>,
}

fn build_consolidation_batch_proposal(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account_id: AccountUuid,
    account_uuid: &str,
    limits: TxLimits,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
) -> Result<BuiltConsolidationBatch, String> {
    let spendable =
        query_authoritative_consolidation_notes(db, db_path, network, account_id, account_uuid)?;
    let orchard_candidates = to_candidates(&spendable.orchard)?;
    let ironwood_candidates = to_candidates(&spendable.ironwood)?;
    let marginal_fee_zatoshi =
        crate::wallet::fees::marginal_fee(&network, BlockHeight::from(spendable.target_height));
    let (selection, batch) = pick_next_pool(
        &orchard_candidates,
        &ironwood_candidates,
        spendable.is_orchard_v3,
        marginal_fee_zatoshi,
    )
    .ok_or_else(|| "No eligible notes are available to consolidate".to_string())?;

    let source_notes = match selection.pool {
        ShieldedPool::Orchard => &spendable.orchard,
        ShieldedPool::Ironwood => &spendable.ironwood,
        ShieldedPool::Sapling => return Err("Sapling consolidation is unsupported".to_string()),
    };
    let selected_notes: Vec<ReceivedNote<ReceivedNoteId, orchard::Note>> = batch
        .input_indices
        .iter()
        .map(|&idx| {
            source_notes
                .get(idx as usize)
                .cloned()
                .ok_or_else(|| "Selected consolidation note index out of range".to_string())
        })
        .collect::<Result<Vec<_>, _>>()?;

    let proposal = build_change_only_consolidation_proposal(
        network,
        spendable.target_height,
        spendable.anchor_height,
        selection.pool,
        selected_notes,
        &batch,
    )?;
    // Apply the same legacy-V5 downgrade rule as `propose_send` so all-Orchard
    // V2 consolidation keeps V2 change notes in a V5 transaction post-NU6.3.
    let initial_tx_version = proposed_tx_version_for_send(network, spendable.target_height);
    let proposed_tx_version = if should_downgrade_send_to_legacy_v5(
        initial_tx_version,
        &proposal_selected_orchard_note_versions(&proposal),
        proposal_has_orchard_payment(&proposal),
    ) {
        Some(TxVersion::V5)
    } else {
        initial_tx_version
    };
    let step_byte_estimates = validate_proposal_limits(&proposal, network, limits)?;

    let eligible_orchard_count = orchard_candidates
        .iter()
        .filter(|n| n.value_zatoshi > marginal_fee_zatoshi)
        .count();
    let eligible_ironwood_count = ironwood_candidates
        .iter()
        .filter(|n| n.value_zatoshi > marginal_fee_zatoshi)
        .count();
    let total_eligible = to_u32(
        eligible_orchard_count
            .checked_add(eligible_ironwood_count)
            .ok_or("Spendable note count overflow")?,
        "Spendable note count",
    )?;
    let has_legacy_orchard_v3 = spendable.is_orchard_v3 && eligible_orchard_count > 0;
    let effective_actions_max = effective_status_actions_max(
        limits,
        eligible_orchard_count,
        eligible_ironwood_count,
        network,
        BlockHeight::from(spendable.target_height),
    );
    let effective_target_notes_max = match target_notes_max {
        Some(target) => target.clamp(1, effective_actions_max),
        None => effective_consolidation_target_notes(
            total_eligible,
            effective_actions_max,
            has_legacy_orchard_v3,
            None,
        ),
    };

    let (
        remaining_spendable_note_count,
        needs_more_batches,
        needs_more_after_confirmation,
    ) = remaining_after_batch(
        &orchard_candidates,
        &ironwood_candidates,
        selection.pool,
        &batch.input_indices,
        spendable.is_orchard_v3,
        effective_target_notes_max,
        prior_pending_outputs_count,
        marginal_fee_zatoshi,
    )?;

    Ok(BuiltConsolidationBatch {
        proposal,
        proposed_tx_version,
        pool: selection.pool,
        inputs_count: to_u32(batch.input_indices.len(), "Consolidation input count")?,
        output_zatoshi: batch.output_value_zatoshi,
        fee_zatoshi: batch.fee_zatoshi,
        remaining_spendable_note_count,
        needs_more_batches,
        needs_more_after_confirmation,
        step_byte_estimates,
    })
}

/// Computes the immediately spendable note count after this batch (excluding
/// its spent inputs) and whether additional batches are still required once
/// `prior_pending_outputs_count + 1` pending consolidation outputs confirm.
#[allow(clippy::too_many_arguments)]
fn remaining_after_batch(
    orchard_candidates: &[ConsolidationCandidate],
    ironwood_candidates: &[ConsolidationCandidate],
    spent_pool: ShieldedPool,
    spent_indices: &[u32],
    is_orchard_v3: bool,
    effective_target_notes_max: u32,
    prior_pending_outputs_count: u32,
    marginal_fee_zatoshi: u64,
) -> Result<(u32, bool, bool), String> {
    let spent_set: HashSet<u32> = spent_indices.iter().copied().collect();
    let rem_orchard: Vec<ConsolidationCandidate> = orchard_candidates
        .iter()
        .copied()
        .filter(|n| {
            n.value_zatoshi > marginal_fee_zatoshi
                && !(spent_pool == ShieldedPool::Orchard && spent_set.contains(&n.index))
        })
        .collect();
    let rem_ironwood: Vec<ConsolidationCandidate> = ironwood_candidates
        .iter()
        .copied()
        .filter(|n| {
            n.value_zatoshi > marginal_fee_zatoshi
                && !(spent_pool == ShieldedPool::Ironwood && spent_set.contains(&n.index))
        })
        .collect();
    let remaining_spendable = to_u32(
        rem_orchard
            .len()
            .checked_add(rem_ironwood.len())
            .ok_or("Remaining spendable note count overflow")?,
        "Remaining spendable note count",
    )?;
    let has_next_batch = pick_next_pool(
        &rem_orchard,
        &rem_ironwood,
        is_orchard_v3,
        marginal_fee_zatoshi,
    )
    .is_some();
    let projected_confirmed_count = remaining_spendable
        .checked_add(prior_pending_outputs_count)
        .and_then(|v| v.checked_add(1))
        .ok_or("Projected confirmed note count overflow")?;
    let needs_more_batches = projected_confirmed_count > effective_target_notes_max && has_next_batch;
    let needs_more_after_confirmation =
        projected_confirmed_count > effective_target_notes_max && !has_next_batch;
    Ok((
        remaining_spendable,
        needs_more_batches,
        needs_more_after_confirmation,
    ))
}

fn build_change_only_consolidation_proposal(
    network: WalletNetwork,
    target_height: TargetHeight,
    anchor_height: BlockHeight,
    pool: ShieldedPool,
    selected_notes: Vec<ReceivedNote<ReceivedNoteId, orchard::Note>>,
    batch: &SingleBatchPlan,
) -> Result<Proposal<WalletFeeRule, ReceivedNoteId>, String> {
    let fee_rule = ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target_height));
    let (orchard_actions, ironwood_actions) = match pool {
        ShieldedPool::Orchard => (batch.actions_count as usize, 0usize),
        ShieldedPool::Ironwood => (0usize, batch.actions_count as usize),
        ShieldedPool::Sapling => return Err("Sapling consolidation is unsupported".to_string()),
    };
    let fee = fee_rule
        .fee_required(
            &network,
            BlockHeight::from(target_height),
            std::iter::empty::<TransparentInputSize>(),
            std::iter::empty::<usize>(),
            0,
            0,
            orchard_actions,
            ironwood_actions,
        )
        .map_err(|e| format!("Calculate consolidation fee: {e}"))?;
    assert_eq!(u64::from(fee), batch.fee_zatoshi);

    let output_value = Zatoshis::from_u64(batch.output_value_zatoshi)
        .map_err(|_| "Consolidation output value out of range")?;
    let received_notes = match pool {
        ShieldedPool::Orchard => ReceivedNotes::new(vec![], selected_notes, vec![]),
        ShieldedPool::Ironwood => ReceivedNotes::new(vec![], vec![], selected_notes),
        ShieldedPool::Sapling => unreachable!(),
    };
    let shielded_inputs =
        nonempty::NonEmpty::from_vec(received_notes.into_vec(&RetainAllNotes))
            .map(ShieldedInputs::from_parts)
            .ok_or("No shielded inputs selected for consolidation")?;
    let balance = TransactionBalance::new(vec![ChangeValue::shielded(pool, output_value, None)], fee)
        .map_err(|e| format!("Build consolidation balance: {e}"))?;
    let ironwood_active = network.is_nu_active(NetworkUpgrade::Nu6_3, BlockHeight::from(target_height));

    Proposal::single_step(
        TransactionRequest::empty(),
        BTreeMap::new(),
        vec![],
        Some(shielded_inputs),
        anchor_height,
        balance,
        fee_rule,
        target_height,
        confirmations_policy(),
        false,
        ironwood_active,
    )
    .map_err(|e| format!("Build consolidation proposal: {e}"))
}

/// Proposes one single-transaction consolidation batch and stores it in
/// `PROPOSAL_STORE` so existing hardware PCZT (Ledger & Keystone) or software
/// execution flows can sign and broadcast it without a new batch protocol.
pub(crate) fn propose_consolidation_batch(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
) -> Result<ConsolidationBatchProposalResult, String> {
    if send_flow_id.is_empty() {
        return Err("Send flow id is required".to_string());
    }

    with_wallet_db_write_lock("consolidation.propose_batch", || {
        super::proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let account_id = parse_account_uuid(account_uuid)?;
        let limits = tx_limits_for_account(&db, account_id)?;
        let built = build_consolidation_batch_proposal(
            &db,
            db_path,
            network,
            account_id,
            account_uuid,
            limits,
            prior_pending_outputs_count,
            target_notes_max,
        )?;
        let proposal_id = lock_and_store_proposal(
            &mut db,
            db_path,
            network,
            account_id,
            send_flow_id,
            built.proposal,
            built.proposed_tx_version,
            StoredOvkPolicy::Sender,
        )?;

        Ok(ConsolidationBatchProposalResult {
            proposal_id,
            pool_name: pool_name_str(Some(built.pool)).to_string(),
            inputs_count: built.inputs_count,
            output_zatoshi: built.output_zatoshi,
            fee_zatoshi: built.fee_zatoshi,
            remaining_spendable_note_count: built.remaining_spendable_note_count,
            needs_more_batches: built.needs_more_batches,
            needs_more_after_confirmation: built.needs_more_after_confirmation,
        })
    })
}

/// Executes and broadcasts one software-signed consolidation transaction.
pub(crate) async fn consolidate_one_batch(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    seed: SecretVec<u8>,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
) -> Result<ConsolidationBatchResult, String> {
    super::proposal_locks::require_active_session()?;
    let resolved = resolve_internal_transfer_network(db_path, lightwalletd_url, network)
        .await
        .map_err(|e| format!("Resolve network before note consolidation: {e}"))?;
    let (txid, built) = create_and_store_consolidation_tx(
        db_path,
        network,
        account_uuid,
        seed,
        resolved,
        prior_pending_outputs_count,
        target_notes_max,
    )?;

    let broadcast =
        broadcast_created_transactions(db_path, lightwalletd_url, network, &[txid], "consolidate")
            .await
            .into_execute_result();
    let message = broadcast.message.or_else(|| {
        built.needs_more_after_confirmation.then(|| {
            format!(
                "More consolidation is needed after {} confirmations once pending outputs become spendable.",
                crate::wallet::TRUSTED_CONFIRMATIONS
            )
        })
    });
    Ok(ConsolidationBatchResult {
        txid: txid.to_string(),
        status: broadcast.status,
        inputs_consolidated_count: built.inputs_count,
        output_zatoshi: built.output_zatoshi,
        fee_zatoshi: built.fee_zatoshi,
        remaining_spendable_note_count: built.remaining_spendable_note_count,
        needs_more_batches: built.needs_more_batches,
        message,
        broadcast_failure_kind: broadcast.broadcast_failure_kind,
    })
}

/// macOS-compatible wrapper that loads the seed inside Rust before executing
/// one consolidation batch.
pub(crate) async fn consolidate_one_batch_with_seed_loader<F>(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    load_seed: F,
) -> Result<ConsolidationBatchResult, String>
where
    F: FnOnce(WalletNetwork, AccountUuid) -> Result<SecretVec<u8>, String>,
{
    super::proposal_locks::require_active_session()?;
    let account_id = parse_account_uuid(account_uuid)?;
    let seed = load_seed(network, account_id)?;
    consolidate_one_batch(
        db_path,
        lightwalletd_url,
        network,
        account_uuid,
        seed,
        prior_pending_outputs_count,
        target_notes_max,
    )
    .await
}

fn create_and_store_consolidation_tx(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    seed: SecretVec<u8>,
    resolved: sync_engine::ResolvedSendNetwork,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
) -> Result<(TxId, BuiltConsolidationBatch), String> {
    with_wallet_db_write_lock("consolidation.execute_batch", move || {
        super::proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let account_id = parse_account_uuid(account_uuid)?;
        let account = db
            .get_account(account_id)
            .map_err(|e| format!("{e}"))?
            .ok_or("Account not found")?;
        let zip32_index = account
            .source()
            .key_derivation()
            .ok_or("No key derivation")?
            .account_index();
        let usk = UnifiedSpendingKey::from_seed(&network, seed.expose_secret(), zip32_index)
            .map_err(|e| format!("USK derivation failed: {e:?}"))?;
        drop(seed);

        let limits = tx_limits_for_account(&db, account_id)?;
        let built = build_consolidation_batch_proposal(
            &db,
            db_path,
            network,
            account_id,
            account_uuid,
            limits,
            prior_pending_outputs_count,
            target_notes_max,
        )?;
        let proposal = built
            .proposal
            .clone()
            .with_proposed_version(built.proposed_tx_version)
            .with_tx_limits(Some(limits.backend));
        let target = BlockHeight::from(proposal.min_target_height());
        let live_target = resolved
            .tip_height
            .checked_add(1)
            .ok_or("Consolidation chain tip overflow")?;
        if send_proposal_is_expired(&resolved.network, target, live_target.into()) {
            return Err("Wallet is behind the live chain tip; sync and retry consolidation.".into());
        }
        // The wallet may have advanced while the RPC was in flight. Check
        // the actual proposal against the branch and any pending activation.
        let expiry_height = checked_internal_transfer_expiry(resolved, target)?;

        let spend_prover = NoOpSpendProver;
        let output_prover = NoOpOutputProver;
        let txids = create_proposed_transactions_on_branch::<_, _, Infallible, _, Infallible, _>(
            &mut db,
            &resolved.network,
            resolved.payment,
            &spend_prover,
            &output_prover,
            &wallet::SpendingKeys::from_unified_spending_key(usk),
            OvkPolicy::Sender,
            &proposal,
            Some(expiry_height),
        )
        .map_err(|e| format!("Create consolidation TX failed: {e}"))?;

        let txids_vec: Vec<TxId> = txids.iter().copied().collect();
        assert_eq!(txids_vec.len(), 1);
        Ok((txids_vec[0], built))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::sync::tx_limits::{
        TX_ACTIONS_COUNT_MAX_DESKTOP, TX_ACTIONS_COUNT_MAX_LEDGER, TX_ACTIONS_COUNT_MAX_MOBILE,
    };

    fn uniform_candidates(count: u32, value_zatoshi: u64) -> Vec<ConsolidationCandidate> {
        (0..count)
            .map(|index| ConsolidationCandidate { index, value_zatoshi })
            .collect()
    }

    #[test]
    fn planner_batches_and_multi_batch_progression() {
        // 16-input shared (Ironwood/Orchard V2) vs 15-input Orchard V3 (15 spends + 1 change = 16 actions).
        for count in [2u32, 16, 17] {
            let shared = plan_single_consolidation_batch(&uniform_candidates(count, 100_000), CONSOLIDATION_BATCH_INPUTS_MAX_SHARED, 5_000, false).unwrap();
            let exp = count.min(16);
            assert_eq!((shared.input_indices.len() as u32, shared.actions_count, shared.fee_zatoshi), (exp, exp, exp as u64 * 5_000));
            assert_eq!(shared.output_value_zatoshi, exp as u64 * 100_000 - shared.fee_zatoshi);

            let v3 = plan_single_consolidation_batch(&uniform_candidates(count, 100_000), CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3, 5_000, true).unwrap();
            let exp_v3 = count.min(15);
            assert_eq!((v3.input_indices.len() as u32, v3.actions_count, v3.fee_zatoshi), (exp_v3, exp_v3 + 1, (exp_v3 as u64 + 1) * 5_000));
        }

        // Summary batch counts across mobile (32), Ledger (32), desktop (64), and Orchard V3.
        let c80 = uniform_candidates(80, 100_000);
        let s_mob = plan_consolidation_summary(&c80, 16, TX_ACTIONS_COUNT_MAX_MOBILE, 5_000, false, None).unwrap();
        assert_eq!((s_mob.batches_needed_count, s_mob.target_notes_max, s_mob.total_estimated_fee_zatoshi), (4, 32, 320_000));
        assert_eq!(plan_consolidation_summary(&c80, 16, TX_ACTIONS_COUNT_MAX_LEDGER, 5_000, false, None).unwrap().batches_needed_count, 4);
        assert_eq!(plan_consolidation_summary(&c80, 16, TX_ACTIONS_COUNT_MAX_DESKTOP, 5_000, false, None).unwrap().batches_needed_count, 2);
        assert_eq!(plan_consolidation_summary(&uniform_candidates(32, 100_000), 16, 32, 5_000, false, None).unwrap().batches_needed_count, 0);
        assert_eq!(plan_consolidation_summary(&uniform_candidates(33, 100_000), 16, 32, 5_000, false, None).unwrap().batches_needed_count, 1);
        assert_eq!(plan_consolidation_summary(&uniform_candidates(64, 100_000), 16, 64, 5_000, false, None).unwrap().batches_needed_count, 0);
        let s_v3_100 = plan_consolidation_summary(&uniform_candidates(100, 100_000), 15, 32, 5_000, true, None).unwrap();
        assert_eq!((s_v3_100.target_notes_max, s_v3_100.batches_needed_count), (29, 6));

        // 32 legacy Orchard V3 notes post-NU6.3 reserve 3 slots (target 29 -> 1 batch); triggered reduction also lowers Ironwood target.
        let o32 = uniform_candidates(32, 100_000);
        let standalone = plan_multi_pool_status(&o32, &[], true, 32, 5_000, None).unwrap();
        assert_eq!((standalone.target_notes_max, standalone.batches_needed_count, standalone.can_consolidate), (29, 1, true));
        let triggered = plan_multi_pool_status(&o32, &[], true, 32, 5_000, Some(3)).unwrap();
        assert_eq!((triggered.target_notes_max, triggered.batches_needed_count), (29, 1));
        let iw30 = plan_multi_pool_status(&[], &uniform_candidates(30, 100_000), true, 32, 5_000, Some(3)).unwrap();
        assert_eq!((iw30.target_notes_max, iw30.batches_needed_count), (27, 1));

        // 63-note 3-batch progression tracks prior_pending_outputs_count (0 -> 1 -> 2) plus near-dust needs_more_after_confirmation.
        let spent16: Vec<u32> = (0..16).collect();
        assert_eq!(remaining_after_batch(&[], &uniform_candidates(63, 100_000), ShieldedPool::Ironwood, &spent16, true, 32, 0, ZIP317_MARGINAL_FEE_ZATOSHI).unwrap(), (47, true, false));
        assert_eq!(remaining_after_batch(&[], &uniform_candidates(47, 100_000), ShieldedPool::Ironwood, &spent16, true, 32, 1, ZIP317_MARGINAL_FEE_ZATOSHI).unwrap(), (31, true, false));
        assert_eq!(remaining_after_batch(&[], &uniform_candidates(31, 100_000), ShieldedPool::Ironwood, &spent16, true, 32, 2, ZIP317_MARGINAL_FEE_ZATOSHI).unwrap(), (15, false, false));

        let mut near_dust = uniform_candidates(47, 5_001);
        near_dust.push(ConsolidationCandidate { index: 47, value_zatoshi: 100_000 });
        let nd_spent: Vec<u32> = (0..15).chain(std::iter::once(47)).collect();
        assert_eq!(remaining_after_batch(&[], &near_dust, ShieldedPool::Ironwood, &nd_spent, true, 32, 0, ZIP317_MARGINAL_FEE_ZATOSHI).unwrap(), (32, false, true));
    }

    #[test]
    fn mixed_pool_simulation_keeps_indices_unique_after_dust_filtering() {
        for dust_indices in [[0, 1], [7, 19], [50, 51]] {
            let mut large = uniform_candidates(52, 100_000);
            for idx in dust_indices {
                large[idx].value_zatoshi = 5_000;
            }
            let small = uniform_candidates(2, 100_000);
            for (orchard, ironwood) in [(&large, &small), (&small, &large)] {
                let status = plan_multi_pool_status(
                    orchard, ironwood, false, 16, 5_000, None,
                ).unwrap();
                assert_eq!(status.spendable_note_count, 52);
                assert_eq!(status.batches_needed_count, 3);
                assert_eq!(status.notes_to_consolidate_count, 48);
            }
        }

        let mut notes = uniform_candidates(2, 100_000);
        notes[1].index = u32::MAX;
        let batch = plan_single_consolidation_batch(&notes, 16, 5_000, false).unwrap();
        assert!(apply_simulated_batch(&mut notes, &batch).is_err());
        assert_eq!(notes.len(), 2);
    }

    #[test]
    fn planner_negative_space_and_multi_pool_status() {
        // 0, 1, all-dust (<= 5_000), and near-dust pair (2 x 5_001 -> output 2 <= 5_000) cannot consolidate.
        assert!(plan_single_consolidation_batch(&[], 16, 5_000, false).is_none());
        assert!(plan_single_consolidation_batch(&uniform_candidates(1, 100_000), 16, 5_000, false).is_none());
        assert!(plan_single_consolidation_batch(&uniform_candidates(20, 5_000), 16, 5_000, false).is_none());
        assert!(plan_single_consolidation_batch(&uniform_candidates(2, 5_001), 16, 5_000, false).is_none());

        // 16 x 5_001 + 1 x 100_000 skips the unprofitable bottom note so output > 5_000.
        let mut mixed = uniform_candidates(16, 5_001);
        mixed.push(ConsolidationCandidate { index: 99, value_zatoshi: 100_000 });
        let plan = plan_single_consolidation_batch(&mixed, 16, 5_000, false).unwrap();
        assert_eq!(plan.input_indices.len(), 16);
        assert!(plan.input_indices.contains(&99) && plan.output_value_zatoshi > 5_000);

        // Sapling is never consolidated; active migration reserves Orchard and spends Ironwood only.
        let normal = consolidation_spend_pools(false);
        assert!(normal.contains(&ShieldedPool::Orchard) && normal.contains(&ShieldedPool::Ironwood) && !normal.contains(&ShieldedPool::Sapling));
        assert_eq!(consolidation_spend_pools(true), vec![ShieldedPool::Ironwood]);

        // Combined Orchard + Ironwood overflow (20 + 20 = 40 > 29): 1 Ironwood batch reduces total to 25 <= 29.
        let status = plan_multi_pool_status(
            &uniform_candidates(20, 100_000),
            &uniform_candidates(20, 100_000),
            true,
            TX_ACTIONS_COUNT_MAX_MOBILE,
            ZIP317_MARGINAL_FEE_ZATOSHI,
            None,
        )
        .unwrap();
        assert_eq!((status.spendable_note_count, status.orchard_spendable_note_count, status.ironwood_spendable_note_count), (40, 20, 20));
        assert_eq!((status.target_notes_max, status.batches_needed_count, status.can_consolidate), (29, 1, true));
        assert_eq!(status.pool_name, "ironwood");
    }

    struct VecBlockSource(Vec<zcash_client_backend::proto::compact_formats::CompactBlock>);

    impl zcash_client_backend::data_api::chain::BlockSource for VecBlockSource {
        type Error = Infallible;
        fn with_blocks<F, W>(
            &self,
            from_height: Option<BlockHeight>,
            limit: Option<usize>,
            mut with_block: F,
        ) -> Result<(), zcash_client_backend::data_api::chain::error::Error<W, Self::Error>>
        where
            F: FnMut(&zcash_client_backend::proto::compact_formats::CompactBlock)
                -> Result<(), zcash_client_backend::data_api::chain::error::Error<W, Self::Error>>,
        {
            let start = from_height.map(u32::from).unwrap_or(0) as u64;
            let iter = self.0.iter().filter(|b| b.height >= start);
            for block in iter.take(limit.unwrap_or(usize::MAX)) {
                with_block(block)?;
            }
            Ok(())
        }
    }

    fn compact_orchard_actions(
        recipient: orchard::Address,
        note_version: orchard::note::NoteVersion,
        values: &[u64],
    ) -> Vec<zcash_client_backend::proto::compact_formats::CompactOrchardAction> {
        use orchard::note::{ExtractedNoteCommitment, Nullifier, RandomSeed, Rho};
        use orchard::note_encryption::{OrchardDomain, OrchardNoteEncryption};
        use zcash_note_encryption::Domain;

        values
            .iter()
            .enumerate()
            .map(|(index, &value)| {
                let mut nf_bytes = [0u8; 32];
                nf_bytes[..4].copy_from_slice(&(index as u32 + 1).to_le_bytes());
                nf_bytes[4] = match note_version {
                    orchard::note::NoteVersion::V2 => 0x22,
                    orchard::note::NoteVersion::V3 => 0x33,
                };
                let nf = Nullifier::from_bytes(&nf_bytes).unwrap();
                let rho = Rho::from_bytes(&nf.to_bytes()).unwrap();
                let rseed = (0u8..=255)
                    .find_map(|b| RandomSeed::from_bytes([b; 32], &rho).into_option())
                    .expect("test rseed");
                let note = orchard::Note::from_parts(
                    recipient,
                    orchard::value::NoteValue::from_raw(value),
                    rho,
                    rseed,
                    note_version,
                )
                .unwrap();
                let encryptor = OrchardNoteEncryption::new(None, note, [0u8; 512]);
                zcash_client_backend::proto::compact_formats::CompactOrchardAction {
                    nullifier: nf.to_bytes().to_vec(),
                    cmx: ExtractedNoteCommitment::from(note.commitment())
                        .to_bytes()
                        .to_vec(),
                    ephemeral_key: OrchardDomain::epk_bytes(encryptor.epk()).0.to_vec(),
                    ciphertext: encryptor.encrypt_note_plaintext()[..52].to_vec(),
                }
            })
            .collect()
    }

    fn seed_regtest_wallet(
        orchard_values: &[u64],
        ironwood_values: &[u64],
        is_ledger: bool,
    ) -> (tempfile::TempDir, String, String, SecretVec<u8>, String) {
        use zcash_address::ToAddress;
        use zcash_client_backend::{
            data_api::{chain::{scan_cached_blocks, ChainState}, AccountBirthday, WalletWrite},
            proto::{compact_formats::{ChainMetadata, CompactBlock, CompactTx}, service::TreeState},
        };
        use zcash_client_sqlite::wallet::init::init_wallet_db;
        use zcash_primitives::block::BlockHash;

        crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
        let net = WalletNetwork::Regtest;
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("wallet.db").to_str().unwrap().to_string();
        let seed_bytes = vec![0x5Au8; 32];
        let mut db = open_wallet_db(&db_path, net).unwrap();
        let birthday = AccountBirthday::from_treestate(TreeState {
            network: "regtest".into(), height: 9, hash: hex::encode([0x09u8; 32]),
            time: 1_700_000_000, sapling_tree: String::new(), orchard_tree: String::new(), ironwood_tree: String::new(),
        }, None).unwrap();

        let (account_id, ufvk) = if is_ledger {
            init_wallet_db(&mut db, None).unwrap();
            let ufvk = UnifiedSpendingKey::from_seed(&net, &seed_bytes, zip32::AccountId::ZERO).unwrap().to_unified_full_viewing_key();
            let acct = db.import_account_ufvk(
                "Ledger Test", &ufvk, &birthday,
                zcash_client_backend::data_api::AccountPurpose::Spending {
                    derivation: Some(zcash_client_backend::data_api::Zip32Derivation::new(
                        zip32::fingerprint::SeedFingerprint::from_seed(&seed_bytes).unwrap(), zip32::AccountId::ZERO,
                    )),
                },
                Some(crate::wallet::keys::KEY_SOURCE_LEDGER),
            ).unwrap();
            (acct.id(), ufvk)
        } else {
            init_wallet_db(&mut db, Some(SecretVec::new(seed_bytes.clone()))).unwrap();
            let (id, usk) = db.create_account("Software Test", &SecretVec::new(seed_bytes.clone()), &birthday, None).unwrap();
            (id, usk.to_unified_full_viewing_key())
        };

        let recipient = ufvk.orchard().unwrap().address_at(0u32, orchard::keys::Scope::External);
        let mut txs = Vec::new();
        let (mut orchard_tree, mut ironwood_tree) = (0u32, 0u32);
        if !orchard_values.is_empty() {
            let actions = compact_orchard_actions(recipient, orchard::note::NoteVersion::V2, orchard_values);
            orchard_tree = actions.len() as u32;
            txs.push(CompactTx { index: txs.len() as u64, txid: vec![0xA1u8; 32], actions, ..Default::default() });
        }
        if !ironwood_values.is_empty() {
            let actions = compact_orchard_actions(recipient, orchard::note::NoteVersion::V3, ironwood_values);
            ironwood_tree = actions.len() as u32;
            txs.push(CompactTx { index: txs.len() as u64, txid: vec![0xB2u8; 32], ironwood_actions: actions, ..Default::default() });
        }

        let mut prev_hash = [0x09u8; 32];
        let blocks: Vec<_> = (10u64..=15).map(|h| {
            let mut hash = [0u8; 32];
            hash[0] = h as u8;
            let block = CompactBlock {
                height: h, hash: hash.to_vec(), prev_hash: prev_hash.to_vec(), time: 1_700_000_000 + (h as u32 * 75),
                vtx: if h == 10 { txs.clone() } else { vec![] },
                chain_metadata: Some(ChainMetadata {
                    sapling_commitment_tree_size: 0, orchard_commitment_tree_size: orchard_tree, ironwood_commitment_tree_size: ironwood_tree,
                }),
                ..Default::default()
            };
            prev_hash = hash;
            block
        }).collect();

        db.update_chain_tip(BlockHeight::from_u32(15)).unwrap();
        let prior = ChainState::empty(BlockHeight::from_u32(9), BlockHash([0x09u8; 32]));
        scan_cached_blocks(&net, &VecBlockSource(blocks), &mut db, BlockHeight::from_u32(10), &prior, 10).unwrap();
        let taddr = zcash_address::ZcashAddress::from_transparent_p2pkh(zcash_protocol::consensus::NetworkType::Regtest, [0x33u8; 20]).encode();
        (dir, db_path, account_id.expose_uuid().to_string(), SecretVec::new(seed_bytes), taddr)
    }

    fn regtest_network(tip_height: u32) -> sync_engine::ResolvedSendNetwork {
        let network = WalletNetwork::Regtest;
        sync_engine::ResolvedSendNetwork {
            network: crate::wallet::network::RuntimeNetwork::from_base(network),
            payment: BranchId::for_height(&network, (tip_height + 1).into()).into(),
            tip_height,
            skipped_pending: None,
        }
    }

    fn assert_batch_history(
        path: &str,
        account: &str,
        txid: TxId,
        batch: &BuiltConsolidationBatch,
    ) {
        use super::super::transactions::{
            get_resubmittable_txs, get_transaction_detail, get_transaction_history,
        };
        // Like other locally stored sends, a fee-only debit remains eligible
        // for sync to retry until it is mined or expires.
        let pending = get_resubmittable_txs(path, 15).unwrap();
        let stored = pending.iter().find(|tx| tx.txid_bytes == txid.as_ref()).unwrap();
        assert!(!stored.raw_tx.is_empty());
        assert!(stored.expiry_height > 15);
        assert!(get_resubmittable_txs(path, stored.expiry_height)
            .unwrap()
            .iter()
            .all(|tx| tx.txid_bytes != txid.as_ref()));
        let net = WalletNetwork::Regtest;
        let id = hex::encode(txid.as_ref());
        for limit in [None, Some(20)] {
            let rows = get_transaction_history(path, net, limit, account).unwrap();
            let matching: Vec<_> = rows.iter().filter(|row| row.txid_hex == id).collect();
            assert_eq!(matching.len(), 1, "{rows:?}");
            let row = matching[0];
            assert_eq!(row.tx_kind, "consolidation");
            assert_eq!(row.display_amount, batch.output_zatoshi);
            assert_eq!(row.fee, batch.fee_zatoshi);
            assert_eq!(row.account_balance_delta, -(batch.fee_zatoshi as i64));
        }
        let detail = get_transaction_detail(path, net, account, &id, "consolidation").unwrap();
        assert!(detail.primary_address.is_none());
        assert_eq!(detail.outputs.len(), 1);
        assert!(detail.outputs[0].address.is_none());
    }

    #[test]
    fn consolidation_rechecks_pending_upgrade_before_storing_a_batch() {
        let (_dir, path, account, seed, _) = seed_regtest_wallet(&[], &[100_000; 16], false);
        let network = WalletNetwork::Regtest;
        // At tip 14 the next block's 40-block expiry fits before height 56.
        // The wallet advanced to tip 15, so its actual proposal no longer fits.
        let resolved = sync_engine::ResolvedSendNetwork {
            skipped_pending: Some(sync_engine::PendingUpgrade::for_test(network, 14, 56)),
            ..regtest_network(14)
        };
        let error = create_and_store_consolidation_tx(
            &path, network, &account, seed, resolved, 0, Some(1),
        )
        .err()
        .expect("must not sign across the pending branch change");
        assert_eq!(error, crate::wallet::network_upgrade::SEND_HOLD_MESSAGE);
        let status = get_note_consolidation_status(&path, network, &account, None).unwrap();
        assert_eq!(status.spendable_note_count, 16);
    }

    #[test]
    fn e2e_ironwood_limits_single_batch_stale_tip_and_ledger_cap() {
        let net = WalletNetwork::Regtest;
        let mut values = vec![100_000u64; 66];
        values.extend([4_000, 5_000]); // dust excluded
        let (_dir, db_path, acct, seed, taddr) = seed_regtest_wallet(&[], &values, false);

        let status = get_note_consolidation_status(&db_path, net, &acct, None).unwrap();
        assert_eq!((status.spendable_note_count, status.tx_actions_count_max, status.batches_needed_count, status.estimated_total_fee_zatoshi), (66, 64, 1, 80_000));
        assert_eq!(status.pool_name, "ironwood");

        // Oversized send-max, fee estimate, and propose_send all fail before locking inputs.
        let max_err = super::super::send::estimate_send_max(&db_path, net, &acct, &taddr, None).err().unwrap();
        assert!(max_err.message.starts_with("TX_LIMIT_EXCEEDED:actions_required=66:actions_max=64:") && max_err.message.contains(":consolidatable=true "));
        assert!(super::super::send::estimate_fee(&db_path, net, &acct, &taddr, 6_200_000, None).unwrap_err().message.starts_with("TX_LIMIT_EXCEEDED:"));
        assert!(super::super::send::propose_send(&db_path, net, &acct, "flow-oversized", &taddr, 6_200_000, None).err().unwrap().message.starts_with("TX_LIMIT_EXCEEDED:"));

        // Hardware proposal locks 16 notes and discards cleanly; stale tip (>= 40 blocks behind) is rejected.
        let prop = propose_consolidation_batch(&db_path, net, &acct, "flow-hw-1", 0, Some(status.target_notes_max)).unwrap();
        assert_eq!((prop.inputs_count, prop.fee_zatoshi, prop.output_zatoshi, prop.remaining_spendable_note_count, prop.needs_more_batches, prop.needs_more_after_confirmation), (16, 80_000, 1_520_000, 50, false, false));
        super::super::pczt::discard_proposal(prop.proposal_id, "flow-hw-1").unwrap();
        assert!(create_and_store_consolidation_tx(&db_path, net, &acct, SecretVec::new(vec![0x5Au8; 32]), regtest_network(60), 0, Some(status.target_notes_max))
            .err().unwrap().contains("behind the live chain tip"));

        // Software batch proves, verifies wire size <= estimate <= 240 KB, and stores V6 tx (66 -> 50 notes).
        let (txid, built) = create_and_store_consolidation_tx(&db_path, net, &acct, seed, regtest_network(15), 0, Some(status.target_notes_max)).unwrap();
        assert_eq!((built.inputs_count, built.fee_zatoshi, built.output_zatoshi), (16, 80_000, 1_520_000));
        assert_eq!(get_note_consolidation_status(&db_path, net, &acct, None).unwrap().spendable_note_count, 50);
        let tx = open_wallet_db_for_read(&db_path, net).unwrap().get_transaction(txid).unwrap().unwrap();
        assert_eq!(tx.version(), TxVersion::V6);
        let mut raw = Vec::new();
        tx.write(&mut raw).unwrap();
        assert!(raw.len() <= built.step_byte_estimates[0] as usize && raw.len() <= super::super::tx_limits::TX_SIZE_BYTES_MAX as usize);
        assert_batch_history(&db_path, &acct, txid, &built);

        // Ledger account enforces 32-action cap (63 notes -> 3 batches, blocked on send-max, batch 1 needs more).
        let (_ldir, ldb, lacct, _, ltaddr) = seed_regtest_wallet(&[], &vec![100_000u64; 63], true);
        let lstatus = get_note_consolidation_status(&ldb, net, &lacct, None).unwrap();
        assert_eq!((lstatus.tx_actions_count_max, lstatus.target_notes_max, lstatus.batches_needed_count), (32, 32, 3));
        let lerr = super::super::send::estimate_send_max(&ldb, net, &lacct, &ltaddr, None).err().unwrap();
        assert!(lerr.message.starts_with("TX_LIMIT_EXCEEDED:actions_required=63:actions_max=32:") && lerr.message.contains(":consolidatable=true "));
        let lprop = propose_consolidation_batch(&ldb, net, &lacct, "flow-ledger-1", 0, Some(lstatus.target_notes_max)).unwrap();
        assert_eq!((lprop.inputs_count, lprop.remaining_spendable_note_count, lprop.needs_more_batches, lprop.needs_more_after_confirmation), (16, 47, true, false));
        super::super::pczt::discard_proposal(lprop.proposal_id, "flow-ledger-1").unwrap();
    }

    #[test]
    fn e2e_orchard_v3_15_input_consolidation_downgrades_to_v5() {
        let net = WalletNetwork::Regtest;
        let (_dir, db_path, acct, seed, _) = seed_regtest_wallet(&vec![100_000u64; 17], &[], false);

        let status = get_note_consolidation_status(&db_path, net, &acct, None).unwrap();
        assert_eq!((status.orchard_spendable_note_count, status.max_inputs_per_batch, status.can_consolidate), (17, 15, true));
        assert_eq!(status.pool_name, "orchard");

        let (txid, built) = create_and_store_consolidation_tx(&db_path, net, &acct, seed, regtest_network(15), 0, None).unwrap();
        assert_eq!((built.inputs_count, built.fee_zatoshi, built.output_zatoshi, built.proposed_tx_version), (15, 80_000, 1_420_000, Some(TxVersion::V5)));

        let tx = open_wallet_db_for_read(&db_path, net).unwrap().get_transaction(txid).unwrap().unwrap();
        assert_eq!((tx.version(), tx.orchard_bundle().unwrap().actions().len(), tx.ironwood_bundle().is_none()), (TxVersion::V5, 16, true));
        let mut raw = Vec::new();
        tx.write(&mut raw).unwrap();
        assert!(raw.len() <= built.step_byte_estimates[0] as usize && raw.len() <= super::super::tx_limits::TX_SIZE_BYTES_MAX as usize);
        assert_batch_history(&db_path, &acct, txid, &built);
        assert_eq!(get_note_consolidation_status(&db_path, net, &acct, None).unwrap().orchard_spendable_note_count, 2);
    }
}
