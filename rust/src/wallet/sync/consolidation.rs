//! Pure note-consolidation planner and single-transaction execution primitive.
//!
//! Deliberately independent of `migration/preparation_plan.rs` (which mirrors
//! upstream ZIP-318). Consolidation operates one ordinary single transaction
//! at a time (at most 16 inputs on Orchard V2 / Ironwood V3, or 15 inputs on
//! legacy Orchard V3 post-NU6.3) using a single internal change output.
//!
//! Scope for v1: Orchard and Ironwood only. Sapling is excluded, and Orchard
//! is excluded whenever an active Ironwood migration reserves Orchard inputs.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::convert::Infallible;
use std::sync::{Arc, Mutex, OnceLock};

use rand::RngCore;
use secrecy::{ExposeSecret, SecretVec};
use zcash_client_backend::{
    data_api::{
        wallet::{
            self, create_pczt_from_proposal as zcb_create_pczt, create_proposed_transactions_on_branch,
            decrypt_and_store_transaction, extract_and_store_transaction_from_pczt,
            input_selection::{LockFilter, LockedInputPolicy},
            TargetHeight,
        },
        Account as _, InputSource, MaxSpendMode, OutputLockStore, ReceivedNotes, TargetValue,
        WalletRead,
    },
    fees::{ChangeValue, TransactionBalance},
    proposal::{Proposal, ShieldedInputs},
    wallet::{LockOwner, OutputRef, OvkPolicy, ReceivedNote},
    zip321::TransactionRequest,
};
use zcash_client_sqlite::{AccountUuid, ReceivedNoteId};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_primitives::transaction::{
    builder::BundlePadding,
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
    db::{with_wallet_db_write_lock, READ_DB_BUSY_TIMEOUT},
    keys::parse_account_uuid,
    keystone::{
        decode_zcash_batch_sign_response, encode_zcash_sign_batch_ur_parts,
        zcash_sign_batch_round_message_counts, ZcashBatchMessageInput,
        ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES, ZCASH_SIGN_BATCH_MAX_MESSAGES,
        ZCASH_SIGN_BATCH_MAX_SIGNATURES,
    },
    network::WalletNetwork,
    sync_engine,
};

use super::{
    open_wallet_db, open_wallet_db_for_read,
    send::{
        broadcast_created_transactions, checked_internal_transfer_expiry, lock_and_store_proposal,
        ordinary_send_spend_pools, proposal_has_orchard_payment, proposal_input_refs,
        proposal_selected_orchard_note_versions, proposed_tx_version_for_send,
        resolve_internal_transfer_network, send_proposal_is_expired,
        should_downgrade_send_to_legacy_v5, ConservativeZip317FeeRule, NoOpOutputProver,
        NoOpSpendProver, ReservedInputSource, RetainAllNotes, WalletFeeRule,
    },
    tx_limits::{
        tx_limits_for_account, validate_proposal_limits, TxLimits,
        CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3, CONSOLIDATION_BATCH_INPUTS_MAX_SHARED,
    },
    StoredOvkPolicy, WalletDatabase,
};

mod nu9_preparation;
pub(crate) use nu9_preparation::get_nu9_preparation_status;

/// Pre-NU7 marginal fee per logical ZIP-317 action in zatoshi (`5_000` zats).
#[cfg(test)]
pub const ZIP317_MARGINAL_FEE_ZATOSHI: u64 = 5_000;

/// Minimal pure representation of one spendable note candidate for planning.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ConsolidationCandidate {
    pub index: u32,
    pub value_zatoshi: u64,
    /// The one-time address that holds the note. Only the NU9 preparation reads this.
    pub one_time_key: Option<zakura_one_time_ivk::KeyId>,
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

/// One independent consolidation transaction packed into a Keystone batch QR round.
pub(crate) struct KeystoneConsolidationRoundMessage {
    pub id: String,
    pub redacted_pczt: Vec<u8>,
    pub expected_signature_count: u32,
    pub inputs_count: u32,
    pub output_zatoshi: u64,
    pub fee_zatoshi: u64,
}

/// Result of preparing a multi-tx Keystone consolidation batch signing round.
pub(crate) struct KeystoneConsolidationRoundResult {
    pub request_id: String,
    pub pool_name: String,
    pub batch_count: u32,
    pub total_inputs_count: u32,
    pub total_output_zatoshi: u64,
    pub total_fee_zatoshi: u64,
    pub remaining_spendable_note_count: u32,
    pub needs_more_rounds: bool,
    pub ur_parts: Vec<String>,
    pub messages: Vec<KeystoneConsolidationRoundMessage>,
}

/// Result of verifying, broadcasting, and storing a signed Keystone consolidation round.
pub(crate) struct KeystoneConsolidationCompleteResult {
    pub txids: Vec<String>,
    pub status: String,
    pub broadcasted_count: u32,
    pub total_count: u32,
    pub inputs_consolidated_count: u32,
    pub remaining_spendable_note_count: u32,
    pub needs_more_rounds: bool,
    pub needs_more_after_confirmation: bool,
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
        if working.len() + batches_needed_count as usize <= target_notes_max as usize {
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
        remove_spent_inputs(&mut working, &batch);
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

/// Pending change counts toward the target, but cannot be selected as an
/// input or used to break ties between pools until it has confirmed.
fn remove_spent_inputs(working: &mut Vec<ConsolidationCandidate>, batch: &SingleBatchPlan) {
    let spent: HashSet<u32> = batch.input_indices.iter().copied().collect();
    let before_len = working.len();
    working.retain(|note| !spent.contains(&note.index));
    assert_eq!(before_len - working.len(), batch.input_indices.len());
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
            let eligible = |notes: &[ConsolidationCandidate]| {
                notes.iter().filter(|n| n.value_zatoshi > marginal_fee_zatoshi).count()
            };
            if eligible(orchard_working) > eligible(ironwood_working) {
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
        if combined_len + batches_needed_count as usize <= target_notes_max as usize {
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
                remove_spent_inputs(&mut orchard_working, &batch);
            }
            ShieldedPool::Ironwood => {
                remove_spent_inputs(&mut ironwood_working, &batch);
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

/// Pools eligible for v1 note consolidation: the ones an ordinary send spends.
pub(crate) fn consolidation_spend_pools(orchard_reserved_for_migration: bool) -> Vec<ShieldedPool> {
    ordinary_send_spend_pools(orchard_reserved_for_migration)
}

struct AuthoritativeSpendableNotes {
    orchard_reserved: bool,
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
) -> Result<AuthoritativeSpendableNotes, String> {
    let policy = confirmations_policy();
    let (target_height, anchor_height) = db
        .get_target_and_anchor_heights(policy.trusted())
        .map_err(|e| format!("Read wallet heights for note consolidation: {e}"))?
        .ok_or("Wallet must sync before checking note consolidation")?;
    let canonical_uuid = account_id.expose_uuid().to_string();
    let migration_locks =
        super::pool_migration::scheduled::locked_migration_note_refs(db_path, &canonical_uuid)?;
    let orchard_reserved = super::pool_migration::scheduled::migration_reserves_orchard_inputs(
        db_path,
        &canonical_uuid,
        network,
    )?;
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
        orchard_reserved,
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
                one_time_key: note.one_time_key_id(),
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
        query_authoritative_consolidation_notes(&db, db_path, network, account_id)?;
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
    limits: TxLimits,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    nu9_approval: Option<&[String]>,
) -> Result<BuiltConsolidationBatch, String> {
    let mut spendable =
        query_authoritative_consolidation_notes(db, db_path, network, account_id)?;
    let approved = nu9_approval.map(|approval| {
        nu9_preparation::approved_batches(
            db, db_path, network, account_id, &mut spendable, prior_pending_outputs_count,
            target_notes_max, approval,
        )
    }).transpose()?;
    let orchard_candidates = to_candidates(&spendable.orchard)?;
    let ironwood_candidates = to_candidates(&spendable.ironwood)?;
    let marginal_fee_zatoshi =
        crate::wallet::fees::marginal_fee(&network, BlockHeight::from(spendable.target_height));
    let (pool, batch) = if let Some(batches) = approved {
        let first = batches.into_iter().next().ok_or(nu9_preparation::CHANGED)?;
        (first.pool, first.plan)
    } else {
        let (selection, batch) = pick_next_pool(
            &orchard_candidates,
            &ironwood_candidates,
            spendable.is_orchard_v3,
            marginal_fee_zatoshi,
        )
        .ok_or_else(|| "No eligible notes are available to consolidate".to_string())?;
        (selection.pool, batch)
    };

    let source_notes = match pool {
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
        pool,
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
        Some(target) if nu9_approval.is_some() => target,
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
        pool,
        &batch.input_indices,
        spendable.is_orchard_v3,
        effective_target_notes_max,
        prior_pending_outputs_count,
        marginal_fee_zatoshi,
    )?;

    Ok(BuiltConsolidationBatch {
        proposal,
        proposed_tx_version,
        pool,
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
pub(crate) async fn propose_consolidation_batch(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    nu9_approval: Option<&[String]>,
    lightwalletd_url: Option<&str>,
) -> Result<ConsolidationBatchProposalResult, String> {
    let resolved = if nu9_approval.is_some() {
        super::proposal_locks::require_active_session()?;
        let url = lightwalletd_url.ok_or(nu9_preparation::CHANGED)?;
        Some(resolve_internal_transfer_network(db_path, url, network).await
            .map_err(|e| format!("Resolve network before note consolidation: {e}"))?)
    } else {
        None
    };
    propose_consolidation_batch_at_live_tip(
        db_path, network, account_uuid, send_flow_id, prior_pending_outputs_count,
        target_notes_max, nu9_approval, resolved,
    )
}

fn propose_consolidation_batch_at_live_tip(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    nu9_approval: Option<&[String]>,
    resolved: Option<sync_engine::ResolvedSendNetwork>,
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
            limits,
            prior_pending_outputs_count,
            target_notes_max,
            nu9_approval,
        )?;
        if nu9_approval.is_some() {
            let live = resolved.ok_or(nu9_preparation::CHANGED)?;
            nu9_preparation::check_live_branch(&live)?;
            checked_internal_transfer_expiry(live, built.proposal.min_target_height().into())?;
        }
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
    nu9_approval: Option<&[String]>,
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
        nu9_approval,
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
    nu9_approval: Option<&[String]>,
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
        nu9_approval,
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
    nu9_approval: Option<&[String]>,
) -> Result<(TxId, BuiltConsolidationBatch), String> {
    if nu9_approval.is_some() {
        nu9_preparation::check_live_branch(&resolved)?;
    }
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
            limits,
            prior_pending_outputs_count,
            target_notes_max,
            nu9_approval,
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

// ======================== Multi-TX Keystone Batch Consolidation ========================

const KEYSTONE_CONSOLIDATION_MAX_BATCHES_PER_ROUND: usize = 32;

const _: () = {
    assert!(KEYSTONE_CONSOLIDATION_MAX_BATCHES_PER_ROUND >= 1);
    assert!(KEYSTONE_CONSOLIDATION_MAX_BATCHES_PER_ROUND <= ZCASH_SIGN_BATCH_MAX_MESSAGES);
};

#[derive(Clone)]
struct StoredKeystoneConsolidationEntry {
    id: String,
    base_pczt: Vec<u8>,
    pczt_with_proofs: Option<Vec<u8>>,
    expected_signature_count: u32,
    inputs_count: u32,
    input_refs: Vec<OutputRef>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum KeystoneRoundPhase {
    Ready,
    Completing { abandoned: bool },
    CleanupOnly,
}

struct KeystoneRoundSlot {
    phase: KeystoneRoundPhase,
    round: Arc<StoredKeystoneConsolidationRound>,
}

#[derive(Clone)]
struct StoredKeystoneConsolidationRound {
    db_path: String,
    network: WalletNetwork,
    account_uuid: String,
    lock_owner: LockOwner,
    all_input_refs: Vec<OutputRef>,
    reserved_remaining_spendable: u32,
    prior_pending_outputs_count: u32,
    effective_target_notes_max: u32,
    entries: Vec<StoredKeystoneConsolidationEntry>,
}

impl StoredKeystoneConsolidationRound {
    fn projected_note_count(
        &self,
        remaining_spendable: u32,
        persist_prefix_len: usize,
    ) -> Result<u32, String> {
        // The reservation excluded every input. Unsent batches release theirs
        // before the fresh read, so these inputs cannot represent confirmations.
        let expected_spendable = self.entries[persist_prefix_len..]
            .iter()
            .try_fold(self.reserved_remaining_spendable, |count, entry| {
                count.checked_add(entry.inputs_count)
            })
            .ok_or("Remaining spendable note count overflow")?;
        // As in HardwareConsolidationProgress.pendingFor, a prior output that
        // became spendable during signing already appears in the fresh count.
        let newly_spendable = remaining_spendable.saturating_sub(expected_spendable);
        let still_pending = self
            .prior_pending_outputs_count
            .saturating_sub(newly_spendable);
        let persisted_count = to_u32(persist_prefix_len, "Persisted batch count")?;
        remaining_spendable
            .checked_add(still_pending)
            .and_then(|v| v.checked_add(persisted_count))
            .ok_or_else(|| "Projected confirmed note count overflow".to_string())
    }
}

fn keystone_consolidation_rounds() -> &'static Mutex<HashMap<String, KeystoneRoundSlot>> {
    static ROUNDS: OnceLock<Mutex<HashMap<String, KeystoneRoundSlot>>> = OnceLock::new();
    ROUNDS.get_or_init(|| Mutex::new(HashMap::new()))
}

// A verified response owns submission through storage. A closing UI can
// relinquish a future retry, but cannot cancel this signed submission.
struct KeystoneCompletion {
    request_id: String,
    round: Arc<StoredKeystoneConsolidationRound>,
    active: bool,
}

impl KeystoneCompletion {
    fn pre_dispatch_failure(
        mut self,
        error: String,
        retryable: bool,
    ) -> Result<KeystoneConsolidationCompleteResult, String> {
        let mut rounds = keystone_consolidation_rounds()
            .lock()
            .map_err(|e| format!("Lock Keystone consolidation rounds: {e}"))?;
        let slot = rounds
            .get_mut(&self.request_id)
            .ok_or("Missing Keystone submission")?;
        self.active = false;
        if retryable && slot.phase == (KeystoneRoundPhase::Completing { abandoned: false }) {
            slot.phase = KeystoneRoundPhase::Ready;
            return Ok(KeystoneConsolidationCompleteResult {
                txids: vec![],
                status: "retryable".to_string(),
                broadcasted_count: 0,
                total_count: self.round.entries.len() as u32,
                inputs_consolidated_count: 0,
                remaining_spendable_note_count: 0,
                needs_more_rounds: false,
                needs_more_after_confirmation: false,
                message: Some(error),
                broadcast_failure_kind: None,
            });
        }
        slot.phase = KeystoneRoundPhase::CleanupOnly;
        drop(rounds);
        discard_keystone_consolidation_round(&self.request_id).map_err(|cleanup| {
            format!("{error}; failed to release consolidation inputs: {cleanup}")
        })?;
        Err(error)
    }
}

impl Drop for KeystoneCompletion {
    fn drop(&mut self) {
        if self.active {
            if let Ok(mut rounds) = keystone_consolidation_rounds().lock() {
                rounds.remove(&self.request_id);
            }
        }
    }
}

fn new_keystone_consolidation_request_id() -> String {
    let mut bytes = [0u8; 8];
    rand::rngs::OsRng.fill_bytes(&mut bytes);
    format!("consolidate-{:016x}", u64::from_le_bytes(bytes))
}

struct PlannedBatch {
    pool: ShieldedPool,
    plan: SingleBatchPlan,
}

struct BuiltKeystoneCandidateBatch {
    id: String,
    pool: ShieldedPool,
    plan: SingleBatchPlan,
    base_pczt: Vec<u8>,
    redacted_pczt: Vec<u8>,
    expected_signature_count: u32,
    input_refs: Vec<OutputRef>,
}

struct PreparedKeystoneSignedBatch {
    combined: pczt::Pczt,
    extracted: super::pczt::ExtractedPcztTransaction,
    inputs_count: u32,
    input_refs: Vec<OutputRef>,
}

#[derive(Debug)]
enum KeystoneBatchStoreError {
    Sqlite(rusqlite::Error),
    Store(String),
}

impl From<rusqlite::Error> for KeystoneBatchStoreError {
    fn from(error: rusqlite::Error) -> Self {
        Self::Sqlite(error)
    }
}

impl std::fmt::Display for KeystoneBatchStoreError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Sqlite(error) => write!(formatter, "{error}"),
            Self::Store(error) => formatter.write_str(error),
        }
    }
}

fn pczt_orchard_family_spend_nullifiers(pczt_bytes: &[u8]) -> Result<Vec<String>, String> {
    let pczt = pczt::Pczt::parse(pczt_bytes).map_err(|e| format!("Parse PCZT nullifiers: {e:?}"))?;
    let mut nullifiers = Vec::with_capacity(
        pczt.orchard()
            .actions()
            .len()
            .saturating_add(pczt.ironwood().actions().len()),
    );
    for action in pczt.orchard().actions() {
        if action.spend().spend_auth_sig().is_none() {
            nullifiers.push(format!(
                "orchard:{}",
                hex::encode(action.spend().nullifier())
            ));
        }
    }
    for action in pczt.ironwood().actions() {
        if action.spend().spend_auth_sig().is_none() {
            nullifiers.push(format!(
                "ironwood:{}",
                hex::encode(action.spend().nullifier())
            ));
        }
    }
    Ok(nullifiers)
}

fn plan_disjoint_keystone_batches(
    orchard_candidates: &[ConsolidationCandidate],
    ironwood_candidates: &[ConsolidationCandidate],
    is_orchard_v3: bool,
    marginal_fee_zatoshi: u64,
    prior_pending_outputs_count: u32,
    effective_target_notes_max: u32,
) -> Result<Vec<PlannedBatch>, String> {
    let mut rem_orchard: Vec<ConsolidationCandidate> = orchard_candidates
        .iter()
        .copied()
        .filter(|n| n.value_zatoshi > marginal_fee_zatoshi)
        .collect();
    let mut rem_ironwood: Vec<ConsolidationCandidate> = ironwood_candidates
        .iter()
        .copied()
        .filter(|n| n.value_zatoshi > marginal_fee_zatoshi)
        .collect();
    let mut spent_orchard = HashSet::new();
    let mut spent_ironwood = HashSet::new();
    let max_batches = ZCASH_SIGN_BATCH_MAX_MESSAGES.min(KEYSTONE_CONSOLIDATION_MAX_BATCHES_PER_ROUND);
    let mut planned = Vec::new();

    for _ in 0..max_batches {
        let remaining_spendable = to_u32(
            rem_orchard
                .len()
                .checked_add(rem_ironwood.len())
                .ok_or("Remaining spendable note count overflow")?,
            "Remaining spendable note count",
        )?;
        let planned_len = to_u32(planned.len(), "Planned Keystone batch count")?;
        let projected_confirmed = remaining_spendable
            .checked_add(prior_pending_outputs_count)
            .and_then(|v| v.checked_add(planned_len))
            .ok_or("Projected confirmed note count overflow")?;
        if !planned.is_empty() && projected_confirmed <= effective_target_notes_max {
            break;
        }
        let Some((selection, batch)) = pick_next_pool(
            &rem_orchard,
            &rem_ironwood,
            is_orchard_v3,
            marginal_fee_zatoshi,
        ) else {
            break;
        };
        let spent_set: HashSet<u32> = batch.input_indices.iter().copied().collect();
        assert_eq!(spent_set.len(), batch.input_indices.len());
        match selection.pool {
            ShieldedPool::Orchard => {
                for &idx in &batch.input_indices {
                    assert!(
                        spent_orchard.insert(idx),
                        "Duplicate Orchard note index {idx} across Keystone consolidation batches"
                    );
                }
                let before = rem_orchard.len();
                rem_orchard.retain(|n| !spent_set.contains(&n.index));
                assert_eq!(before - rem_orchard.len(), batch.input_indices.len());
            }
            ShieldedPool::Ironwood => {
                for &idx in &batch.input_indices {
                    assert!(
                        spent_ironwood.insert(idx),
                        "Duplicate Ironwood note index {idx} across Keystone consolidation batches"
                    );
                }
                let before = rem_ironwood.len();
                rem_ironwood.retain(|n| !spent_set.contains(&n.index));
                assert_eq!(before - rem_ironwood.len(), batch.input_indices.len());
            }
            ShieldedPool::Sapling => unreachable!("Sapling is excluded from consolidation"),
        }
        planned.push(PlannedBatch {
            pool: selection.pool,
            plan: batch,
        });
    }

    Ok(planned)
}

#[allow(clippy::too_many_arguments)]
fn build_keystone_candidate_batches(
    db: &mut WalletDatabase,
    network: WalletNetwork,
    account_id: AccountUuid,
    spendable: &AuthoritativeSpendableNotes,
    limits: TxLimits,
    live_expiry_height: BlockHeight,
    runtime_network: &crate::wallet::network::RuntimeNetwork,
    lock_owner: LockOwner,
    planned: Vec<PlannedBatch>,
) -> Result<Vec<BuiltKeystoneCandidateBatch>, String> {
    let initial_tx_version = proposed_tx_version_for_send(network, spendable.target_height);
    let mut seen_output_refs = BTreeSet::new();
    let mut seen_nullifiers = HashSet::new();
    let mut candidates = Vec::with_capacity(planned.len());
    let mut cumulative_redacted_bytes = 0usize;
    let mut cumulative_sigs = 0usize;

    for (batch_idx, planned_batch) in planned.into_iter().enumerate() {
        let source_notes = match planned_batch.pool {
            ShieldedPool::Orchard => &spendable.orchard,
            ShieldedPool::Ironwood => &spendable.ironwood,
            ShieldedPool::Sapling => {
                return Err("Sapling consolidation is unsupported".to_string());
            }
        };
        let selected_notes: Vec<ReceivedNote<ReceivedNoteId, orchard::Note>> = planned_batch
            .plan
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
            planned_batch.pool,
            selected_notes,
            &planned_batch.plan,
        )?;
        let proposed_tx_version = if should_downgrade_send_to_legacy_v5(
            initial_tx_version,
            &proposal_selected_orchard_note_versions(&proposal),
            proposal_has_orchard_payment(&proposal),
        ) {
            Some(TxVersion::V5)
        } else {
            initial_tx_version
        };
        let proposal_for_pczt = proposal.with_proposed_version(proposed_tx_version);
        let _step_byte_estimates = validate_proposal_limits(&proposal_for_pczt, network, limits)?;

        let input_refs = proposal_input_refs(&proposal_for_pczt);
        for output_ref in &input_refs {
            let key = (*output_ref.txid(), output_ref.pool(), output_ref.output_index());
            if !seen_output_refs.insert(key) {
                return Err(
                    "Duplicate input note detected across Keystone consolidation batches"
                        .to_string(),
                );
            }
        }

        let pczt = zcb_create_pczt::<_, _, Infallible, _, Infallible, _>(
            db,
            runtime_network,
            account_id,
            OvkPolicy::Sender,
            &proposal_for_pczt,
            Some(live_expiry_height),
            BundlePadding::DEFAULT,
        )
        .map_err(|e| format!("Create Keystone consolidation PCZT: {e}"))?;
        let base_pczt = super::proposal_locks::bind_pczt(pczt, lock_owner)
            .serialize()
            .map_err(|e| format!("Serialize Keystone consolidation PCZT: {e:?}"))?;

        for nullifier in pczt_orchard_family_spend_nullifiers(&base_pczt)? {
            if !seen_nullifiers.insert(nullifier) {
                return Err(
                    "Duplicate spend nullifier detected across Keystone consolidation batches"
                        .to_string(),
                );
            }
        }

        let batch_pczt = super::pczt::prepare_pczt_for_keystone_batch(&base_pczt)
            .map_err(|e| e.message)?;
        cumulative_redacted_bytes =
            cumulative_redacted_bytes.saturating_add(batch_pczt.redacted_pczt.len());
        cumulative_sigs =
            cumulative_sigs.saturating_add(batch_pczt.expected_signature_count as usize);

        candidates.push(BuiltKeystoneCandidateBatch {
            id: format!("consolidate-{}", batch_idx + 1),
            pool: planned_batch.pool,
            plan: planned_batch.plan,
            base_pczt,
            redacted_pczt: batch_pczt.redacted_pczt,
            expected_signature_count: batch_pczt.expected_signature_count,
            input_refs,
        });

        // Once the accumulated redacted PCZTs or expected signatures already exceed
        // round 1's hard ceiling, no later batch can join `counts[0]`.
        if cumulative_redacted_bytes > ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES
            || cumulative_sigs > ZCASH_SIGN_BATCH_MAX_SIGNATURES
        {
            break;
        }
    }

    Ok(candidates)
}

fn round_pool_name(batches: &[BuiltKeystoneCandidateBatch]) -> String {
    let mut has_orchard = false;
    let mut has_ironwood = false;
    for batch in batches {
        match batch.pool {
            ShieldedPool::Orchard => has_orchard = true,
            ShieldedPool::Ironwood => has_ironwood = true,
            ShieldedPool::Sapling => {}
        }
    }
    match (has_orchard, has_ironwood) {
        (true, true) => "mixed".to_string(),
        (true, false) => "orchard".to_string(),
        (false, true) => "ironwood".to_string(),
        (false, false) => "none".to_string(),
    }
}

#[allow(clippy::too_many_arguments)]
fn remaining_after_keystone_round(
    orchard_candidates: &[ConsolidationCandidate],
    ironwood_candidates: &[ConsolidationCandidate],
    kept: &[BuiltKeystoneCandidateBatch],
    is_orchard_v3: bool,
    effective_target_notes_max: u32,
    prior_pending_outputs_count: u32,
    marginal_fee_zatoshi: u64,
) -> Result<(u32, bool), String> {
    let mut spent_orchard = HashSet::new();
    let mut spent_ironwood = HashSet::new();
    for batch in kept {
        match batch.pool {
            ShieldedPool::Orchard => spent_orchard.extend(batch.plan.input_indices.iter().copied()),
            ShieldedPool::Ironwood => {
                spent_ironwood.extend(batch.plan.input_indices.iter().copied());
            }
            ShieldedPool::Sapling => {}
        }
    }

    let rem_orchard: Vec<ConsolidationCandidate> = orchard_candidates
        .iter()
        .copied()
        .filter(|n| n.value_zatoshi > marginal_fee_zatoshi && !spent_orchard.contains(&n.index))
        .collect();
    let rem_ironwood: Vec<ConsolidationCandidate> = ironwood_candidates
        .iter()
        .copied()
        .filter(|n| n.value_zatoshi > marginal_fee_zatoshi && !spent_ironwood.contains(&n.index))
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
    let kept_count = to_u32(kept.len(), "Kept Keystone batch count")?;
    let projected_confirmed = remaining_spendable
        .checked_add(prior_pending_outputs_count)
        .and_then(|v| v.checked_add(kept_count))
        .ok_or("Projected confirmed note count overflow")?;
    let needs_more_rounds = projected_confirmed > effective_target_notes_max && has_next_batch;
    Ok((remaining_spendable, needs_more_rounds))
}

// Caller holds the wallet write lock throughout replacement or cancellation.
fn release_keystone_round_locks_locked(
    db_path: &str,
    network: WalletNetwork,
    lock_owner: LockOwner,
    input_refs: &[OutputRef],
) -> Result<(), String> {
    let mut db = open_wallet_db(db_path, network)?;
    for output_ref in input_refs {
        db.unlock_output(output_ref, lock_owner)
            .map_err(|e| format!("Unlock Keystone consolidation input: {e}"))?;
    }
    super::proposal_locks::release_with_timeout(db_path, lock_owner, READ_DB_BUSY_TIMEOUT)?;
    Ok(())
}

fn canonical_account_uuid_str(account_uuid: &str) -> String {
    parse_account_uuid(account_uuid)
        .map(|id| id.expose_uuid().to_string())
        .unwrap_or_else(|_| account_uuid.to_string())
}

fn discard_keystone_consolidation_rounds_for_account_locked(
    db_path: &str,
    account_uuid: &str,
) -> Result<(), String> {
    let canonical_uuid = canonical_account_uuid_str(account_uuid);
    let request_ids: Vec<_> = keystone_consolidation_rounds()
        .lock()
        .map_err(|e| format!("Lock Keystone consolidation rounds: {e}"))?
        .iter()
        .filter(|(_, slot)| {
            slot.round.db_path == db_path && slot.round.account_uuid == canonical_uuid
        })
        .map(|(id, _)| id.clone())
        .collect();
    for id in request_ids {
        discard_keystone_consolidation_round_locked(&id, false)?;
    }
    Ok(())
}

/// Prepares one multi-tx Keystone batch consolidation signing round (`zcash-sign-batch`),
/// packing as many disjoint consolidation transactions as fit inside Keystone's
/// firmware 3.1.4+ limits (`32 KiB` compact CBOR, `466 KiB` resolved, `96` sigs,
/// `40` messages) and locking all kept inputs in SQLite.
pub(crate) async fn prepare_keystone_consolidation_round(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    max_fragment_len: usize,
    nu9_approval: Option<&[String]>,
) -> Result<KeystoneConsolidationRoundResult, String> {
    super::proposal_locks::require_active_session()?;
    let resolved = resolve_internal_transfer_network(db_path, lightwalletd_url, network)
        .await
        .map_err(|e| format!("Resolve network before Keystone consolidation: {e}"))?;
    resolved.payment.require_device_support().map_err(|e| e.to_string())?;
    prepare_keystone_consolidation_round_at_live_tip(
        db_path,
        network,
        account_uuid,
        resolved,
        prior_pending_outputs_count,
        target_notes_max,
        max_fragment_len,
        nu9_approval,
    )
}

fn prepare_keystone_consolidation_round_at_live_tip(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    resolved: sync_engine::ResolvedSendNetwork,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    max_fragment_len: usize,
    nu9_approval: Option<&[String]>,
) -> Result<KeystoneConsolidationRoundResult, String> {
    if nu9_approval.is_some() {
        nu9_preparation::check_live_branch(&resolved)?;
    }
    super::proposal_locks::require_active_session()?;
    if max_fragment_len == 0 {
        return Err("Keystone QR max_fragment_len must be positive".to_string());
    }
    with_wallet_db_write_lock("consolidation.prepare_keystone_round", || {
        super::proposal_locks::require_active_session()?;
        // Serialize replacement with selection, reservation and registration.
        discard_keystone_consolidation_rounds_for_account_locked(db_path, account_uuid)?;
        let mut db = open_wallet_db(db_path, network)?;
        let account_id = parse_account_uuid(account_uuid)?;
        let limits = tx_limits_for_account(&db, account_id)?;
        let mut spendable = query_authoritative_consolidation_notes(
            &db,
            db_path,
            network,
            account_id,
        )?;
        let target_height = BlockHeight::from(spendable.target_height);
        let live_expiry_height = checked_internal_transfer_expiry(resolved, target_height)?;

        let approved = nu9_approval.map(|approval| {
            nu9_preparation::approved_batches(
                &db, db_path, network, account_id, &mut spendable, prior_pending_outputs_count,
                target_notes_max, approval,
            )
        }).transpose()?;
        let orchard_candidates = to_candidates(&spendable.orchard)?;
        let ironwood_candidates = to_candidates(&spendable.ironwood)?;
        let marginal_fee_zatoshi = crate::wallet::fees::marginal_fee(&network, target_height);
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
        let effective_actions_max = effective_status_actions_max(
            limits,
            eligible_orchard_count,
            eligible_ironwood_count,
            network,
            target_height,
        );
        let has_legacy_orchard_v3 = spendable.is_orchard_v3 && eligible_orchard_count > 0;
        let effective_target_notes_max = match target_notes_max {
            Some(target) if nu9_approval.is_some() => target,
            Some(target) => target.clamp(1, effective_actions_max),
            None => effective_consolidation_target_notes(
                total_eligible,
                effective_actions_max,
                has_legacy_orchard_v3,
                None,
            ),
        };

        let planned = match approved {
            Some(batches) => batches,
            None => plan_disjoint_keystone_batches(
                &orchard_candidates,
                &ironwood_candidates,
                spendable.is_orchard_v3,
                marginal_fee_zatoshi,
                prior_pending_outputs_count,
                effective_target_notes_max,
            )?,
        };
        if planned.is_empty() {
            return Err("No eligible notes are available to consolidate".to_string());
        }

        let request_id = new_keystone_consolidation_request_id();
        let lock_owner = LockOwner::random(&mut voting_crypto_deps::rand::rngs::OsRng);
        let mut candidates = build_keystone_candidate_batches(
            &mut db,
            network,
            account_id,
            &spendable,
            limits,
            live_expiry_height,
            &resolved.network,
            lock_owner,
            planned,
        )?;
        assert!(!candidates.is_empty());

        let batch_inputs: Vec<ZcashBatchMessageInput> = candidates
            .iter()
            .map(|c| ZcashBatchMessageInput {
                id: c.id.clone(),
                pczt_bytes: c.redacted_pczt.clone(),
                expected_signature_count: c.expected_signature_count,
            })
            .collect();
        let counts = zcash_sign_batch_round_message_counts(
            &request_id,
            &batch_inputs,
            ZCASH_SIGN_BATCH_MAX_MESSAGES,
        )?;
        let kept_count = usize::try_from(
            *counts
                .first()
                .ok_or("No Keystone consolidation batch fits in a signing round")?,
        )
        .map_err(|_| "Kept Keystone batch count exceeds usize")?;
        assert!(kept_count >= 1 && kept_count <= candidates.len());
        candidates.truncate(kept_count);

        let round_inputs = &batch_inputs[..kept_count];
        let ur_parts =
            encode_zcash_sign_batch_ur_parts(&request_id, round_inputs, max_fragment_len)?;

        let (remaining_spendable_note_count, needs_more_rounds) = remaining_after_keystone_round(
            &orchard_candidates,
            &ironwood_candidates,
            &candidates,
            spendable.is_orchard_v3,
            effective_target_notes_max,
            prior_pending_outputs_count,
            marginal_fee_zatoshi,
        )?;

        let all_input_refs: Vec<OutputRef> = candidates
            .iter()
            .flat_map(|c| c.input_refs.iter().copied())
            .collect();
        assert!(!all_input_refs.is_empty());
        super::proposal_locks::persist(db_path, lock_owner, &all_input_refs, live_expiry_height)?;
        if let Err(lock_err) = db.lock_outputs(&all_input_refs, lock_owner, live_expiry_height) {
            let cleanup = super::proposal_locks::remove(db_path, lock_owner);
            return Err(format!(
                "Lock Keystone consolidation inputs: {lock_err:?}; cleanup: {cleanup:?}"
            ));
        }

        let pool_name = round_pool_name(&candidates);
        let batch_count = to_u32(candidates.len(), "Keystone consolidation batch count")?;
        let mut total_inputs_count = 0u32;
        let mut total_output_zatoshi = 0u64;
        let mut total_fee_zatoshi = 0u64;
        let mut messages = Vec::with_capacity(candidates.len());
        let mut stored_entries = Vec::with_capacity(candidates.len());

        for candidate in candidates {
            let inputs_count = to_u32(
                candidate.plan.input_indices.len(),
                "Keystone batch input count",
            )?;
            total_inputs_count = total_inputs_count
                .checked_add(inputs_count)
                .ok_or("Total Keystone consolidation input count overflow")?;
            total_output_zatoshi = total_output_zatoshi
                .checked_add(candidate.plan.output_value_zatoshi)
                .ok_or("Total Keystone consolidation output overflow")?;
            total_fee_zatoshi = total_fee_zatoshi
                .checked_add(candidate.plan.fee_zatoshi)
                .ok_or("Total Keystone consolidation fee overflow")?;
            messages.push(KeystoneConsolidationRoundMessage {
                id: candidate.id.clone(),
                redacted_pczt: candidate.redacted_pczt,
                expected_signature_count: candidate.expected_signature_count,
                inputs_count,
                output_zatoshi: candidate.plan.output_value_zatoshi,
                fee_zatoshi: candidate.plan.fee_zatoshi,
            });
            stored_entries.push(StoredKeystoneConsolidationEntry {
                id: candidate.id,
                base_pczt: candidate.base_pczt,
                pczt_with_proofs: None,
                expected_signature_count: candidate.expected_signature_count,
                inputs_count,
                input_refs: candidate.input_refs,
            });
        }

        let stored = StoredKeystoneConsolidationRound {
            db_path: db_path.to_string(),
            network,
            account_uuid: account_id.expose_uuid().to_string(),
            lock_owner,
            all_input_refs: all_input_refs.clone(),
            reserved_remaining_spendable: remaining_spendable_note_count,
            prior_pending_outputs_count,
            effective_target_notes_max,
            entries: stored_entries,
        };

        let mut rounds = match keystone_consolidation_rounds().lock() {
            Ok(guard) => guard,
            Err(error) => {
                for input in &all_input_refs {
                    let _ = db.unlock_output(input, lock_owner);
                }
                let _ = super::proposal_locks::release_with_timeout(
                    db_path,
                    lock_owner,
                    READ_DB_BUSY_TIMEOUT,
                );
                return Err(format!("Lock Keystone consolidation rounds: {error}"));
            }
        };
        rounds.insert(
            request_id.clone(),
            KeystoneRoundSlot {
                phase: KeystoneRoundPhase::Ready,
                round: Arc::new(stored),
            },
        );

        Ok(KeystoneConsolidationRoundResult {
            request_id,
            pool_name,
            batch_count,
            total_inputs_count,
            total_output_zatoshi,
            total_fee_zatoshi,
            remaining_spendable_note_count,
            needs_more_rounds,
            ur_parts,
            messages,
        })
    })
}

/// Proves all unproved PCZTs in a stored Keystone consolidation round without
/// holding the round-store mutex during Halo 2 proving.
pub(crate) fn prove_keystone_consolidation_round(request_id: &str) -> Result<(), String> {
    let pending: Vec<(usize, Vec<u8>)> = {
        let rounds = keystone_consolidation_rounds()
            .lock()
            .map_err(|e| format!("Lock Keystone consolidation rounds: {e}"))?;
        let Some(round) = rounds
            .get(request_id)
            .filter(|slot| slot.phase == KeystoneRoundPhase::Ready)
            .map(|slot| &slot.round)
        else {
            return Ok(());
        };
        round
            .entries
            .iter()
            .enumerate()
            .filter_map(|(idx, entry)| {
                entry
                    .pczt_with_proofs
                    .is_none()
                    .then(|| (idx, entry.base_pczt.clone()))
            })
            .collect()
    };

    for (index, base_pczt) in pending {
        let still_active = {
            let rounds = keystone_consolidation_rounds()
                .lock()
                .map_err(|e| format!("Lock Keystone consolidation rounds: {e}"))?;
            rounds
                .get(request_id)
                .is_some_and(|slot| slot.phase == KeystoneRoundPhase::Ready)
        };
        if !still_active {
            return Ok(());
        }
        let proved = super::pczt::add_proofs_to_pczt(&base_pczt, None, None)?;
        let mut rounds = keystone_consolidation_rounds()
            .lock()
            .map_err(|e| format!("Lock Keystone consolidation rounds: {e}"))?;
        let Some(round) = rounds
            .get_mut(request_id)
            .filter(|slot| slot.phase == KeystoneRoundPhase::Ready)
            .map(|slot| Arc::make_mut(&mut slot.round))
        else {
            return Ok(());
        };
        if let Some(entry) = round.entries.get_mut(index) {
            entry.pczt_with_proofs = Some(proved);
        }
    }

    Ok(())
}

fn validate_and_take_keystone_consolidation_round(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    request_id: &str,
    response_cbor: &[u8],
) -> Result<
    (
        KeystoneCompletion,
        Vec<Vec<pczt::roles::signer::SpendAuthSignature>>,
    ),
    String,
> {
    if request_id.is_empty() {
        return Err("Keystone consolidation request id must not be empty".to_string());
    }
    let (_firmware_version, echoed_request_id, decoded) =
        decode_zcash_batch_sign_response(response_cbor)?;
    if echoed_request_id != request_id.as_bytes() {
        return Err("Keystone batch result request id does not match the request".to_string());
    }

    let canonical_uuid = canonical_account_uuid_str(account_uuid);
    let base_pczts: Vec<(String, Vec<u8>, u32)> = {
        let rounds = keystone_consolidation_rounds()
            .lock()
            .map_err(|e| format!("Lock Keystone consolidation rounds: {e}"))?;
        let round = rounds
            .get(request_id)
            .filter(|slot| slot.phase == KeystoneRoundPhase::Ready)
            .map(|slot| &slot.round)
            .ok_or_else(|| {
                "Keystone consolidation round not found or already completed".to_string()
            })?;
        if round.db_path != db_path
            || round.network != network
            || round.account_uuid != canonical_uuid
        {
            return Err(
                "Keystone consolidation round belongs to a different wallet, network, or account"
                    .to_string(),
            );
        }
        if decoded.signatures().len() != round.entries.len() {
            return Err(format!(
                "Keystone batch result contains {} message(s), expected {}",
                decoded.signatures().len(),
                round.entries.len(),
            ));
        }
        round
            .entries
            .iter()
            .map(|e| {
                (
                    e.id.clone(),
                    e.base_pczt.clone(),
                    e.expected_signature_count,
                )
            })
            .collect()
    };

    let all_sigs: Vec<Vec<pczt::roles::signer::SpendAuthSignature>> = decoded
        .signatures()
        .iter()
        .map(|sigs| sigs.to_vec())
        .collect();
    for ((id, base_pczt, expected_count), sigs) in base_pczts.iter().zip(&all_sigs) {
        if sigs.len() != *expected_count as usize {
            return Err(format!(
                "Keystone consolidation batch {id} returned {} signature(s), expected {expected_count}",
                sigs.len(),
            ));
        }
        super::pczt::preflight_orchard_spend_auth_signatures(base_pczt, sigs)
            .map_err(|e| format!("Verify Keystone consolidation signatures for {id}: {e}"))?;
    }

    let round = {
        let mut rounds = keystone_consolidation_rounds()
            .lock()
            .map_err(|e| format!("Lock Keystone consolidation rounds: {e}"))?;
        let slot = rounds
            .get_mut(request_id)
            .filter(|slot| slot.phase == KeystoneRoundPhase::Ready)
            .ok_or_else(|| {
                "Keystone consolidation round was discarded while verifying signatures".to_string()
            })?;
        let round = &slot.round;
        if round.db_path != db_path
            || round.network != network
            || round.account_uuid != canonical_uuid
        {
            return Err(
                "Keystone consolidation round belongs to a different wallet, network, or account"
                    .to_string(),
            );
        }
        slot.phase = KeystoneRoundPhase::Completing { abandoned: false };
        KeystoneCompletion {
            request_id: request_id.to_string(),
            round: Arc::clone(round),
            active: true,
        }
    };

    Ok((round, all_sigs))
}

fn finalize_keystone_consolidation_entries(
    entries: &[StoredKeystoneConsolidationEntry],
    all_sigs: &[Vec<pczt::roles::signer::SpendAuthSignature>],
) -> Result<Vec<PreparedKeystoneSignedBatch>, String> {
    assert!(!entries.is_empty());
    assert_eq!(entries.len(), all_sigs.len());
    let mut prepared = Vec::with_capacity(entries.len());
    let mut seen_txids = HashSet::with_capacity(entries.len());

    for (entry, sigs) in entries.iter().zip(all_sigs) {
        let proved_bytes = match &entry.pczt_with_proofs {
            Some(bytes) => bytes.clone(),
            None => super::pczt::add_proofs_to_pczt(&entry.base_pczt, None, None)?,
        };
        let pczt = pczt::Pczt::parse(&proved_bytes)
            .map_err(|e| format!("Parse proved PCZT for {}: {e:?}", entry.id))?;
        let combined = super::pczt::apply_compact_orchard_spend_auth_signatures(pczt, sigs)
            .map_err(|e| format!("Apply Keystone signatures for {}: {}", entry.id, String::from(e)))?;
        let extracted = super::pczt::finalize_and_extract(combined.clone(), None)
            .map_err(|e| format!("Finalize Keystone consolidation {}: {e}", entry.id))?;
        if !seen_txids.insert(extracted.txid) {
            return Err("Duplicate transaction ID across Keystone consolidation batches".to_string());
        }
        prepared.push(PreparedKeystoneSignedBatch {
            combined,
            extracted,
            inputs_count: entry.inputs_count,
            input_refs: entry.input_refs.clone(),
        });
    }

    assert_eq!(prepared.len(), entries.len());
    assert_eq!(seen_txids.len(), entries.len());
    Ok(prepared)
}

fn store_keystone_consolidation_prefix(
    db: &mut WalletDatabase,
    network: WalletNetwork,
    prepared: &[PreparedKeystoneSignedBatch],
    persist_prefix_len: usize,
) -> Result<(), String> {
    if persist_prefix_len == 0 {
        return Ok(());
    }
    let primary_result = db.transactionally(|transactional_db| {
        for (index, item) in prepared.iter().take(persist_prefix_len).enumerate() {
            let consensus_branch_id = *item.combined.global().consensus_branch_id();
            let orchard_vk =
                super::pczt::orchard_verifying_key_for_consensus_branch(consensus_branch_id);
            extract_and_store_transaction_from_pczt::<_, ReceivedNoteId>(
                transactional_db,
                &network,
                item.combined.clone(),
                None,
                Some(&orchard_vk),
            )
            .map_err(|error| {
                KeystoneBatchStoreError::Store(format!(
                    "Store Keystone consolidation batch {}: {error}",
                    index + 1
                ))
            })?;
        }
        Ok::<(), KeystoneBatchStoreError>(())
    });

    if let Err(primary_error) = primary_result {
        log::warn!(
            "consolidation: atomic PCZT-aware storage failed after broadcast: {primary_error}. \
             Falling back to chain-style transaction storage."
        );
        db.transactionally(|transactional_db| {
            for (index, item) in prepared.iter().take(persist_prefix_len).enumerate() {
                decrypt_and_store_transaction(&network, transactional_db, &item.extracted.tx, None)
                    .map_err(|error| {
                        KeystoneBatchStoreError::Store(format!(
                            "Fallback-store Keystone consolidation batch {}: {error}",
                            index + 1
                        ))
                    })?;
                super::pczt::record_creation_of_fallback_round(
                    transactional_db,
                    &network,
                    &item.extracted.tx,
                )
                .map_err(|error| {
                    KeystoneBatchStoreError::Store(format!(
                        "Record creation of Keystone consolidation batch {}: {error}",
                        index + 1
                    ))
                })?;
            }
            Ok::<(), KeystoneBatchStoreError>(())
        })
        .map_err(|fallback_error| {
            format!(
                "Primary PCZT storage failed: {primary_error}. Fallback storage failed: {fallback_error}"
            )
        })?;
    }

    Ok(())
}

fn keystone_completion_status(
    acknowledged: u32,
    total: u32,
    ambiguous: bool,
    storage_failed: bool,
) -> &'static str {
    if acknowledged == total {
        if storage_failed { "broadcasted_storage_failed" } else { "broadcasted" }
    } else if storage_failed && (acknowledged > 0 || ambiguous) {
        "partial_storage_failed"
    } else if ambiguous {
        "broadcast_unknown"
    } else if acknowledged > 0 {
        // Only the acknowledged prefix was submitted. Nothing is queued for
        // the remainder when opening its independent route failed.
        "partial_broadcast"
    } else {
        "pending_broadcast"
    }
}

/// Completes a signed Keystone multi-tx consolidation round: verifies all
/// signatures, proves any unproved entries, extracts and validates every
/// serialized transaction before touching network/SQLite, broadcasts each
/// independent transaction, stores the accepted-or-ambiguous prefix atomically,
/// and cleanly reconciles SQLite input locks.
pub(crate) async fn complete_keystone_consolidation_round(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    request_id: &str,
    response_cbor: &[u8],
) -> Result<KeystoneConsolidationCompleteResult, String> {
    super::proposal_locks::require_active_session()?;
    let (completion, all_sigs) = validate_and_take_keystone_consolidation_round(
        db_path,
        network,
        account_uuid,
        request_id,
        response_cbor,
    )?;

    let round = &completion.round;
    let prepared = match finalize_keystone_consolidation_entries(&round.entries, &all_sigs) {
        Ok(prepared) => prepared,
        Err(error) => return completion.pre_dispatch_failure(error, false),
    };
    let total_count = prepared.len() as u32; // bounded by the Keystone message limit
    let unmined: Vec<_> = prepared.iter().map(|item| &item.extracted.tx).collect();

    // A connection failure before dispatch can reuse the signed response.
    // Reservations remain process-scoped until this first route is ready.
    let scope = sync_engine::TipRequestScope::capture();
    let transport = match sync_engine::open_isolated_lwd_transport(lightwalletd_url).await {
        Ok(transport) => transport,
        Err(error) => {
            return completion.pre_dispatch_failure(format!("Open broadcast route: {error}"), true)
        }
    };
    use super::pczt::PcztSubmissionError;
    match super::pczt::ensure_pczt_submission_unexpired(
        &transport,
        lightwalletd_url,
        network,
        scope,
        &unmined,
    )
    .await
    {
        Ok(_) => {}
        Err(PcztSubmissionError::Expired(notice)) => {
            return completion.pre_dispatch_failure(notice.sentence(), false)
        }
        Err(PcztSubmissionError::TipUnavailable(error)) => {
            return completion.pre_dispatch_failure(error, true)
        }
        Err(_) => {
            return completion
                .pre_dispatch_failure("Unexpected Keystone preflight failure".to_string(), false)
        }
    }
    let mut first_transport = Some(transport);
    let mut broadcasted_count = 0u32;
    let mut persist_prefix_len = 0usize;
    let mut has_ambiguous = false;
    let mut failure_kind: Option<String> = None;
    let mut failure_message: Option<String> = None;

    for (index, item) in prepared.iter().enumerate() {
        let mut client = if let Some(transport) = first_transport.take() {
            use zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient;
            let client = CompactTxStreamerClient::new(transport);
            if let Err(error) = with_wallet_db_write_lock(
                "consolidation.mark_keystone_broadcast_started",
                || super::proposal_locks::mark_retain_until_expiry(db_path, round.lock_owner),
            ) {
                return completion.pre_dispatch_failure(error, false);
            }
            client
        } else {
            match sync_engine::open_isolated_lwd_channel(lightwalletd_url).await {
                Ok(client) => client,
                Err(error) => {
                    failure_kind = Some("unknown".to_string());
                    failure_message = Some(format!(
                        "Open broadcast route for consolidation transaction {} of {total_count}: {error}",
                        index + 1
                    ));
                    break;
                }
            }
        };
        match sync_engine::send_transaction(&mut client, &item.extracted.raw_tx).await {
            Ok(response) => match super::broadcast::send_response_rejection_error(&response) {
                None => {
                    broadcasted_count = broadcasted_count.saturating_add(1);
                    persist_prefix_len = index + 1;
                    log::info!(
                        "consolidation(keystone): broadcast {} ({} bytes)",
                        item.extracted.txid,
                        item.extracted.raw_tx.len()
                    );
                }
                Some(rejection) => {
                    // Zebra/Zakura can re-queue a transaction with finite expiry
                    // after a nonzero SendResponse, so keep its inputs locked
                    // until expiry (matching `pczt.rs`) instead of unlocking.
                    if u32::from(item.extracted.tx.expiry_height()) != 0 {
                        persist_prefix_len = index + 1;
                        has_ambiguous = true;
                        failure_kind = Some("unknown".to_string());
                    } else {
                        failure_kind = Some("rejected".to_string());
                    }
                    failure_message = Some(rejection);
                    break;
                }
            },
            Err(error) => {
                persist_prefix_len = index + 1;
                has_ambiguous = true;
                failure_kind = Some("unknown".to_string());
                failure_message = Some(format!("SendTransaction gRPC failed: {error}"));
                break;
            }
        }
    }

    let post_broadcast = with_wallet_db_write_lock("consolidation.complete_keystone_round", || {
        let mut db = open_wallet_db(db_path, network)?;
        let mut errors: Vec<String> = Vec::new();
        let store_err =
            store_keystone_consolidation_prefix(&mut db, network, &prepared, persist_prefix_len)
                .err();
        if let Some(ref err) = store_err {
            errors.push(err.clone());
        }

        if store_err.is_none() || persist_prefix_len == 0 {
            // Stored transactions now own the spent notes of `0..persist_prefix_len`,
            // and unsent transactions `persist_prefix_len..` are unlocked.
            for input in &round.all_input_refs {
                if let Err(e) = db.unlock_output(input, round.lock_owner) {
                    errors.push(format!("Unlock Keystone consolidation input: {e}"));
                }
            }
            if let Err(e) = super::proposal_locks::release_with_timeout(
                db_path,
                round.lock_owner,
                READ_DB_BUSY_TIMEOUT,
            ) {
                errors.push(e);
            }
        } else {
            // Storage failed after broadcast: unlock only unsent inputs while
            // keeping the durable `retain_until_expiry` lock row intact so the
            // accepted-or-ambiguous prefix stays protected until expiry.
            for item in &prepared[persist_prefix_len..] {
                for input in &item.input_refs {
                    if let Err(e) = db.unlock_output(input, round.lock_owner) {
                        errors.push(format!("Unlock unsent Keystone consolidation input: {e}"));
                    }
                }
            }
        }

        let (remaining_spendable, needs_more, needs_more_after_confirmation) = (|| -> Result<(u32, bool, bool), String> {
            let account_id = parse_account_uuid(account_uuid)?;
            let spendable = query_authoritative_consolidation_notes(
                &db,
                db_path,
                network,
                account_id,
            )?;
            let orchard_candidates = to_candidates(&spendable.orchard)?;
            let ironwood_candidates = to_candidates(&spendable.ironwood)?;
            let marginal_fee_zatoshi = crate::wallet::fees::marginal_fee(
                &network,
                BlockHeight::from(spendable.target_height),
            );
            let eligible_orchard: Vec<ConsolidationCandidate> = orchard_candidates
                .into_iter()
                .filter(|n| n.value_zatoshi > marginal_fee_zatoshi)
                .collect();
            let eligible_ironwood: Vec<ConsolidationCandidate> = ironwood_candidates
                .into_iter()
                .filter(|n| n.value_zatoshi > marginal_fee_zatoshi)
                .collect();
            let remaining_spendable = to_u32(
                eligible_orchard
                    .len()
                    .checked_add(eligible_ironwood.len())
                    .ok_or("Remaining spendable note count overflow")?,
                "Remaining spendable note count",
            )?;
            let has_next_batch = pick_next_pool(
                &eligible_orchard,
                &eligible_ironwood,
                spendable.is_orchard_v3,
                marginal_fee_zatoshi,
            )
            .is_some();
            let projected_confirmed =
                round.projected_note_count(remaining_spendable, persist_prefix_len)?;
            let needs_more =
                projected_confirmed > round.effective_target_notes_max && has_next_batch;
            let needs_more_after_confirmation =
                projected_confirmed > round.effective_target_notes_max && !has_next_batch;
            Ok((remaining_spendable, needs_more, needs_more_after_confirmation))
        })()
        .unwrap_or_else(|e| {
            errors.push(e);
            (0, false, false)
        });

        let storage_error = (!errors.is_empty()).then(|| errors.join("; "));
        Ok::<_, String>((
            storage_error,
            remaining_spendable,
            needs_more,
            needs_more_after_confirmation,
        ))
    });

    let (
        storage_error,
        remaining_spendable_note_count,
        needs_more_rounds,
        needs_more_after_confirmation,
    ) = match post_broadcast {
        Ok(values) => values,
        Err(error) if persist_prefix_len > 0 => (Some(error), 0, false, false),
        Err(error) => return Err(error),
    };

    let txids: Vec<String> = prepared
        .iter()
        .take(persist_prefix_len)
        .map(|item| item.extracted.txid.to_string())
        .collect();
    let inputs_consolidated_count: u32 = prepared
        .iter()
        .take(broadcasted_count as usize)
        .fold(0u32, |acc, item| acc.saturating_add(item.inputs_count));

    let status = keystone_completion_status(
        broadcasted_count,
        total_count,
        has_ambiguous,
        storage_error.is_some(),
    )
    .to_string();

    let message = match (failure_message, storage_error) {
        (Some(f), Some(s)) => Some(format!("{f}; local storage failed: {s}")),
        (Some(f), None) => Some(f),
        (None, Some(s)) => Some(format!("Broadcast succeeded but local storage failed: {s}")),
        (None, None) => None,
    };

    Ok(KeystoneConsolidationCompleteResult {
        txids,
        status,
        broadcasted_count,
        total_count,
        inputs_consolidated_count,
        remaining_spendable_note_count,
        needs_more_rounds,
        needs_more_after_confirmation,
        message,
        broadcast_failure_kind: failure_kind,
    })
}

/// Release a pending round, or relinquish retries for an accepted submission.
pub(crate) fn discard_keystone_consolidation_round(request_id: &str) -> Result<(), String> {
    with_wallet_db_write_lock("consolidation.release_keystone_locks", || {
        discard_keystone_consolidation_round_locked(request_id, true)
    })
}

fn discard_keystone_consolidation_round_locked(
    request_id: &str,
    abandon_retry: bool,
) -> Result<(), String> {
    let round = {
        let mut rounds = keystone_consolidation_rounds()
            .lock()
            .map_err(|e| format!("Lock Keystone consolidation rounds: {e}"))?;
        let Some(slot) = rounds.get_mut(request_id) else {
            return Ok(());
        };
        if let KeystoneRoundPhase::Completing { abandoned } = &mut slot.phase {
            *abandoned |= abandon_retry;
            return Err("Keystone consolidation submission already in progress".to_string());
        }
        // Failed unlocks may be retried but must never permit another submission.
        slot.phase = KeystoneRoundPhase::CleanupOnly;
        Arc::clone(&slot.round)
    };
    release_keystone_round_locks_locked(
        &round.db_path,
        round.network,
        round.lock_owner,
        &round.all_input_refs,
    )?;
    keystone_consolidation_rounds()
        .lock()
        .map_err(|e| format!("Lock Keystone consolidation rounds: {e}"))?
        .remove(request_id);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::sync::tx_limits::{
        TX_ACTIONS_COUNT_MAX_DESKTOP, TX_ACTIONS_COUNT_MAX_LEDGER, TX_ACTIONS_COUNT_MAX_MOBILE,
    };

    fn uniform_candidates(count: u32, value_zatoshi: u64) -> Vec<ConsolidationCandidate> {
        (0..count)
            .map(|index| ConsolidationCandidate { index, value_zatoshi, one_time_key: None })
            .collect()
    }

    #[test]
    fn keystone_completion_distinguishes_unsent_unknown_and_unstored_transactions() {
        for (acknowledged, ambiguous, failed, expected) in [
            (2, false, false, "broadcasted"),
            (2, false, true, "broadcasted_storage_failed"),
            (1, false, false, "partial_broadcast"),
            (1, true, false, "broadcast_unknown"),
            (0, true, false, "broadcast_unknown"),
            (0, true, true, "partial_storage_failed"),
            (1, false, true, "partial_storage_failed"),
        ] {
            assert_eq!(keystone_completion_status(acknowledged, 2, ambiguous, failed), expected);
        }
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
        near_dust.push(ConsolidationCandidate { index: 47, value_zatoshi: 100_000, one_time_key: None });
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
        remove_spent_inputs(&mut notes, &batch);
        assert!(notes.is_empty());
    }

    #[test]
    fn mixed_pool_quotes_match_disjoint_execution_before_change_confirms() {
        for (o, i, expected_batches, fee) in [(15, 30, 2, 160_000), (22, 37, 3, 240_000)] {
            let orchard = uniform_candidates(o, 100_000);
            let ironwood = uniform_candidates(i, 100_000);
            let quote = plan_multi_pool_status(&orchard, &ironwood, true, 32, 5_000, None).unwrap();
            let batches = plan_disjoint_keystone_batches(
                &orchard, &ironwood, true, 5_000, 0, quote.target_notes_max,
            ).unwrap();
            assert_eq!(quote.batches_needed_count, expected_batches);
            assert_eq!(quote.estimated_total_fee_zatoshi, fee);
            assert_eq!(batches.len(), expected_batches as usize);
            assert_eq!(batches.iter().map(|b| b.plan.fee_zatoshi).sum::<u64>(), fee);
        }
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
        mixed.push(ConsolidationCandidate { index: 99, value_zatoshi: 100_000, one_time_key: None });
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
        note_version: orchard::note::NoteVersion,
        outputs: impl IntoIterator<Item = (orchard::Address, u64)>,
    ) -> Vec<zcash_client_backend::proto::compact_formats::CompactOrchardAction> {
        use orchard::note::{ExtractedNoteCommitment, Nullifier, RandomSeed, Rho};
        use orchard::note_encryption::{OrchardDomain, OrchardNoteEncryption};
        use zcash_note_encryption::Domain;

        outputs
            .into_iter()
            .enumerate()
            .map(|(index, (recipient, value))| {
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
        signer: Option<crate::wallet::keys::HardwareSignerKind>,
    ) -> (tempfile::TempDir, String, String, SecretVec<u8>, String) {
        seed_regtest_wallet_with_one_time_notes(orchard_values, ironwood_values, &[], signer)
    }

    /// Also pays each of `one_time`, the index of a one-time address and a value. Scanning
    /// alone doesn't find those, so the wallet's lookups are answered too.
    fn seed_regtest_wallet_with_one_time_notes(
        orchard_values: &[u64],
        ironwood_values: &[u64],
        one_time: &[(u64, u64)],
        signer: Option<crate::wallet::keys::HardwareSignerKind>,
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

        let (account_id, ufvk) = if let Some(hw) = signer {
            init_wallet_db(&mut db, None).unwrap();
            let ufvk = UnifiedSpendingKey::from_seed(&net, &seed_bytes, zip32::AccountId::ZERO).unwrap().to_unified_full_viewing_key();
            let (label, key_source) = match hw {
                crate::wallet::keys::HardwareSignerKind::Ledger => ("Ledger Test", crate::wallet::keys::KEY_SOURCE_LEDGER),
                crate::wallet::keys::HardwareSignerKind::Keystone => ("Keystone Test", crate::wallet::keys::KEY_SOURCE_KEYSTONE),
                crate::wallet::keys::HardwareSignerKind::Vault | crate::wallet::keys::HardwareSignerKind::Unavailable => panic!("not a regtest consolidation signer"),
            };
            let acct = db.import_account_ufvk(
                label, &ufvk, &birthday,
                zcash_client_backend::data_api::AccountPurpose::Spending {
                    derivation: Some(zcash_client_backend::data_api::Zip32Derivation::new(
                        zip32::fingerprint::SeedFingerprint::from_seed(&seed_bytes).unwrap(), zip32::AccountId::ZERO,
                    )),
                },
                Some(key_source),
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
            let actions = compact_orchard_actions(orchard::note::NoteVersion::V2, orchard_values.iter().map(|&value| (recipient, value)));
            orchard_tree = actions.len() as u32;
            txs.push(CompactTx { index: txs.len() as u64, txid: vec![0xA1u8; 32], actions, ..Default::default() });
        }
        let one_time_outputs = one_time.iter().map(|&(index, value)| {
            let key = zakura_one_time_ivk::KeyId::new(zakura_one_time_ivk::Purpose::Receive, index);
            let key = key.derive(ufvk.orchard().unwrap()).unwrap();
            (key.address_at(0u32, orchard::keys::Scope::External), value)
        });
        let paid: Vec<_> = ironwood_values.iter().map(|&value| (recipient, value)).chain(one_time_outputs).collect();
        if !paid.is_empty() {
            let actions = compact_orchard_actions(orchard::note::NoteVersion::V3, paid.iter().copied());
            ironwood_tree = actions.len() as u32;
            // Index 0 is that of a coinbase, which the swap directory refuses.
            txs.push(CompactTx { index: txs.len() as u64 + 1, txid: vec![0xB2u8; 32], ironwood_actions: actions, ..Default::default() });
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
        let last_tx = blocks[0].vtx.last().cloned();
        scan_cached_blocks(&net, &VecBlockSource(blocks), &mut db, BlockHeight::from_u32(10), &prior, 10).unwrap();
        if !one_time.is_empty() {
            answer_one_time_lookups(&mut db, account_id, &last_tx.unwrap(), &paid, ironwood_values.len());
        }
        let taddr = zcash_address::ZcashAddress::from_transparent_p2pkh(zcash_protocol::consensus::NetworkType::Regtest, [0x33u8; 20]).encode();
        (dir, db_path, account_id.expose_uuid().to_string(), SecretVec::new(seed_bytes), taddr)
    }

    /// Answers every lookup of one-time addresses with the outputs of `tx` in block 10 from
    /// `first` on. `paid` has the address of each output.
    fn answer_one_time_lookups(
        db: &mut WalletDatabase,
        account: AccountUuid,
        tx: &zcash_client_backend::proto::compact_formats::CompactTx,
        paid: &[(orchard::Address, u64)],
        first: usize,
    ) {
        use zcash_client_backend::data_api::one_time_ivk::restore::{
            DirectoryPayment, DirectoryRecord, LookupPage, LookupRecord, PublicationEnd,
            RecoveryPublication, SegmentRef, StepShard,
        };
        let hash = |height: u8| {
            let mut hash = [0u8; 32];
            hash[0] = height;
            hash
        };
        let leaves: Vec<[u8; 32]> = tx
            .ironwood_actions
            .iter()
            .map(|a| a.cmx[..].try_into().unwrap())
            .collect();
        let end = PublicationEnd { height: 15.into(), hash: hash(15), tree_size: leaves.len() as u64 };
        let publication = RecoveryPublication {
            id: [1; 32],
            history_revision: 0,
            start_height: WalletNetwork::Regtest.activation_height(NetworkUpgrade::Nu6_3).unwrap(),
            end,
        };
        db.enable_one_time_recovery(account).unwrap();
        db.begin_one_time_recovery(account, publication, false).unwrap();
        while let Some(work) = db.one_time_recovery(account, 0, None).unwrap().lookups.pop() {
            let receiver = work.work.receiver;
            let found: Vec<_> = (first..paid.len())
                .filter(|&i| paid[i].0.to_raw_address_bytes() == receiver)
                .collect();
            let total = found.len() as u32;
            let records = (0u32..).zip(found).map(|(page, index)| {
                let action = &tx.ironwood_actions[index];
                let payment = DirectoryPayment {
                    height: 10,
                    block_hash: hash(10),
                    txid: tx.txid[..].try_into().unwrap(),
                    tx_index: tx.index as u32,
                    action_index: index as u32,
                    position: index as u64,
                    action_nullifier: action.nullifier[..].try_into().unwrap(),
                    cmx: leaves[index],
                    ephemeral_key: action.ephemeral_key[..].try_into().unwrap(),
                    ciphertext_prefix: action.ciphertext[..].try_into().unwrap(),
                };
                LookupRecord {
                    payload: zakura_pir_publisher::receiver::witness::payloads(&leaves, &[index as u64])
                        .unwrap()[0],
                    record: DirectoryRecord { receiver, page, total, payment, ordinal: page },
                }
            });
            let page = LookupPage {
                publication,
                inventory_shards: 1,
                shards: vec![StepShard {
                    index: 0,
                    start_height: publication.start_height,
                    end_height: end.height,
                    segments: 1,
                    excluded: false,
                }],
                segment: Some(SegmentRef {
                    shard: 0,
                    segment: 0,
                    directory: publication.id,
                    companion: [2; 32],
                    tree: end,
                }),
                records: records.collect(),
                checked_through: Some(end.height),
                next: None,
            };
            assert!(db.record_one_time_lookup(account, &work, &page, 0).unwrap());
        }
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

    #[cfg(feature = "bonsai-regtest")]
    mod nu9_preparation_tests {
        mod continuation;
        mod one_time_notes;

        use super::*;
        use crate::wallet::keys::HardwareSignerKind;

        fn activate_nu8() -> WalletNetwork {
            crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
            crate::wallet::network::configure_regtest_nu7_activation_height(11).unwrap();
            crate::wallet::network::configure_bonsai(12, 12).unwrap();
            WalletNetwork::Regtest
        }

        #[test]
        fn hardware_approval_ignores_swap_receipts_without_changing_ordinary_selection() {
            use zakura_one_time_ivk::{KeyId, Purpose};

            let network = activate_nu8();
            let (_dir, path, uuid, _, _) =
                seed_regtest_wallet(&[], &[1_000_000; 21], Some(HardwareSignerKind::Ledger));
            let (status, tokens) = get_nu9_preparation_status(&path, network, &uuid)
                .unwrap().unwrap();
            let db = open_wallet_db_for_read(&path, network).unwrap();
            let account = parse_account_uuid(&uuid).unwrap();
            let mut notes = query_authoritative_consolidation_notes(&db, &path, network, account).unwrap();
            // Model recovered notes at the SDK boundary. An additional receipt
            // must neither change the reviewed counts nor shift input indexes.
            for purpose in [Purpose::Receive, Purpose::Refund] {
                let receipt = notes.ironwood[0].clone()
                    .with_one_time_key_id(Some(KeyId::new(purpose, 0)));
                notes.ironwood.insert(0, receipt);
            }
            assert_eq!(to_candidates(&notes.ironwood).unwrap().len(), 23);
            let approve = |notes: &mut AuthoritativeSpendableNotes| {
                nu9_preparation::approved_batches(
                    &db, &path, network, account, notes, 0, Some(status.target_notes_max), &tokens,
                )
            };
            let batches = approve(&mut notes).unwrap();
            assert_eq!(notes.ironwood.len(), 21);
            assert!(batches[0].plan.input_indices.iter().all(|&index|
                notes.ironwood[index as usize].one_time_key_id().is_none()));
            for note in &mut notes.ironwood {
                *note = note.clone().with_one_time_key_id(Some(KeyId::new(Purpose::Receive, 1)));
            }
            assert!(approve(&mut notes).is_err());
            assert!(notes.ironwood.is_empty());
        }

        #[test]
        fn nu9_skips_wallet_dust_before_planning() {
            let network = activate_nu8();
            let (_dir, path, account, _, _) =
                seed_regtest_wallet(&[], &[2_000; 21], Some(HardwareSignerKind::Ledger));
            assert!(get_nu9_preparation_status(&path, network, &account).unwrap().is_none());
        }

        #[test]
        fn nu9_savings_must_survive_sdk_and_fixed_switch_fees() {
            let network = activate_nu8();
            for (large, tail, expected) in [
                (6_000, 6_000, false),
                (100_000, 10_000, false),
                // Only the SDK fee makes a switch of the tail worthwhile.
                (200_000, 180_001, false),
                // A single Ironwood group must leave a positive output.
                (400_000, 300_000, false),
                (400_000, 300_001, true),
            ] {
                let values = [[large; 10].as_slice(), &[tail]].concat();
                let (_dir, path, account, _, _) =
                    seed_regtest_wallet(&[], &values, Some(HardwareSignerKind::Ledger));
                let quote = get_nu9_preparation_status(&path, network, &account).unwrap();
                assert_eq!(quote.is_some(), expected, "large {large}, tail {tail}");
            }
        }

        #[test]
        fn nu9_headroom_fits_the_original_keystone_round() {
            let network = activate_nu8();
            // (Orchard, Ironwood, target, original transaction count, Orchard batches)
            for (orchard, ironwood, target, batches, orchard_batches) in [
                (0, 11, 7, 1, 0),
                (0, 22, 7, 1, 0),
                (0, 23, 8, 1, 0),
                (0, 24, 9, 1, 0),
                (0, 25, 10, 1, 0),
                (0, 50, 7, 3, 0),
                (26, 0, 7, 2, 2),
                // The pools share the room for three more notes.
                (21, 26, 17, 3, 1),
                // The conservative QR estimate permits only one extra input here.
                (30, 0, 9, 2, 2),
                (31, 0, 10, 2, 2),
            ] {
                let (_dir, path, account, _, _) = seed_regtest_wallet(
                    &vec![600_000; orchard],
                    &vec![600_000; ironwood],
                    Some(HardwareSignerKind::Keystone),
                );
                let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
                    .unwrap()
                    .unwrap();
                assert_eq!(status.target_notes_max, target, "O={orchard}, I={ironwood}");
                assert_eq!(tokens.len(), batches);
                let inputs = (orchard + ironwood + batches) as u32 - target;
                assert_eq!(status.notes_to_consolidate_count, inputs);
                let fee = u64::from(inputs + orchard_batches) * 1_000;
                assert_eq!(status.estimated_total_fee_zatoshi, fee);
                let round = prepare_keystone_consolidation_round_at_live_tip(
                    &path,
                    network,
                    &account,
                    regtest_network(15),
                    0,
                    Some(target),
                    400,
                    Some(&tokens),
                )
                .unwrap();
                assert_eq!(round.total_inputs_count, inputs);
                assert_eq!(round.total_fee_zatoshi, status.estimated_total_fee_zatoshi);
                assert!(!round.needs_more_rounds);
                discard_keystone_consolidation_round(&round.request_id).unwrap();
            }
        }

        #[test]
        fn nu9_searches_for_more_inputs_when_the_first_plan_saves_nothing() {
            let network = activate_nu8();
            // The first plan leaves 20 notes. It only combines small ones, so
            // the 11 large notes still need two switches. Combining nine of
            // those too leaves one group that can pay for a switch.
            let orchard = [vec![10_000; 126], vec![600_000; 11]].concat();
            let (_dir, path, account, _, _) =
                seed_regtest_wallet(&orchard, &[], Some(HardwareSignerKind::Ledger));
            let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
                .unwrap()
                .unwrap();
            assert_eq!(status.target_notes_max, 11);
            assert_eq!(status.notes_to_consolidate_count, 9 * 15);
            assert_eq!(status.estimated_total_fee_zatoshi, 9 * 16_000);
            assert_eq!(tokens.len(), 9);
        }

        #[test]
        fn nu9_combines_a_valid_orchard_plan_with_an_ironwood_fallback() {
            let network = activate_nu8();
            // Ironwood needs the search to get from 146 notes to 11. That
            // must keep Orchard's plan, which also takes the headroom.
            let ironwood = [vec![6_000; 135], vec![500_000; 11]].concat();
            let (_dir, path, account, _, _) = seed_regtest_wallet(
                &[600_000; 21],
                &ironwood,
                Some(HardwareSignerKind::Ledger),
            );
            let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
                .unwrap()
                .unwrap();
            assert_eq!(status.target_notes_max, 7 + 11);
            assert_eq!(status.notes_to_consolidate_count, 15 + 144);
            assert_eq!(status.estimated_total_fee_zatoshi, 16_000 + 144_000);
            assert_eq!(tokens.len(), 1 + 9);
        }

        #[test]
        fn nu9_only_includes_pools_with_their_own_savings() {
            use ShieldedPool::{Ironwood, Orchard};
            let network = activate_nu8();
            // In the first five, the other pool cannot fund a switch at the fixed fee.
            // In the last two, one switch moves all of it.
            for (o, i, pool, inputs, fee) in [
                (vec![45_000; 12], vec![51_000; 20], Ironwood, 14, 14_000),
                (vec![50_000; 14], vec![150_000; 20], Ironwood, 14, 14_000),
                (vec![6_000; 21], vec![600_000; 20], Ironwood, 14, 14_000),
                (vec![600_000; 11], vec![6_000; 20], Orchard, 5, 6_000),
                // Ironwood's 520 notes use up all 32 transactions of the first plan.
                (vec![600_000; 15], vec![6_000; 520], Orchard, 9, 10_000),
                (vec![600_000; 9], vec![600_000; 11], Ironwood, 5, 5_000),
                (vec![400_000; 10], vec![400_000; 21], Ironwood, 15, 15_000),
            ] {
                let (_dir, path, account, _, _) =
                    seed_regtest_wallet(&o, &i, Some(HardwareSignerKind::Ledger));
                let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
                    .unwrap()
                    .expect("one eligible pool");
                assert_eq!(tokens.len(), 1);
                assert_eq!(status.batches_needed_count, 1);
                assert_eq!(status.notes_to_consolidate_count, inputs);
                assert_eq!(status.estimated_total_fee_zatoshi, fee);
                assert_eq!(status.target_notes_max, (o.len() + i.len()) as u32 + 1 - inputs);
                let db = open_wallet_db_for_read(&path, network).unwrap();
                let id = parse_account_uuid(&account).unwrap();
                let mut notes =
                    query_authoritative_consolidation_notes(&db, &path, network, id).unwrap();
                let approved = nu9_preparation::approved_batches(
                    &db,
                    &path,
                    network,
                    id,
                    &mut notes,
                    0,
                    Some(status.target_notes_max),
                    &tokens,
                )
                .unwrap();
                assert_eq!(approved.len(), 1);
                assert_eq!(approved[0].pool, pool);
                assert_eq!(approved[0].plan.input_indices.len(), inputs as usize);
                assert_eq!(approved[0].plan.fee_zatoshi, fee);
            }
        }

        #[test]
        fn nu9_skips_pools_that_one_switch_each_can_move() {
            let network = activate_nu8();
            // Even with ample funds, fewer notes still need one switch per
            // pool, since the pools are switched separately.
            let notes = [1_000_000; 10];
            let (_dir, path, account, _, _) =
                seed_regtest_wallet(&notes, &notes, Some(HardwareSignerKind::Ledger));
            assert!(get_nu9_preparation_status(&path, network, &account)
                .unwrap()
                .is_none());
        }

        #[test]
        fn preparation_stops_if_a_migration_starts_or_scan_falls_behind() {
            use crate::wallet::sync::pool_migration::scheduled::{
                create_or_resume_private_migration_draft, planned_transfer_schedule, PreparationTimingPolicy,
            };
            use zcash_client_backend::data_api::WalletWrite;
            let network = activate_nu8();
            for migration in [false, true] {
                let (_dir, path, account, _, _) =
                    seed_regtest_wallet(&[], &[400_000; 21], Some(HardwareSignerKind::Ledger));
                let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
                    .unwrap().unwrap();
                if migration {
                    create_or_resume_private_migration_draft(
                        &path, &account, network, &[100_000],
                        &planned_transfer_schedule([100_000], network, 16, &mut rand::rngs::OsRng),
                        PreparationTimingPolicy::Immediate,
                    ).unwrap();
                } else {
                    open_wallet_db(&path, network).unwrap().update_chain_tip(16.into()).unwrap();
                }
                assert!(get_nu9_preparation_status(&path, network, &account).unwrap().is_none());
                let error = propose_consolidation_batch_at_live_tip(
                    &path, network, &account, "stale", 0, Some(status.target_notes_max),
                    Some(&tokens), Some(regtest_network(16)),
                ).err().unwrap();
                assert_eq!(error, nu9_preparation::CHANGED);
            }
        }

        #[test]
        fn nu9_preparation_and_immediate_migration_respect_each_others_orchard_locks() {
            use crate::wallet::sync::{
                pczt::discard_proposal,
                pool_migration::{
                    one_step::{
                        get_pool_migration_plan, propose_pool_migration_batch, PLAN_CHANGED,
                    },
                    PoolCrossing::OrchardToIronwood,
                },
            };

            let network = activate_nu8();
            let (_dir, path, account, _, _) =
                seed_regtest_wallet(&[1_000_000; 21], &[], Some(HardwareSignerKind::Ledger));
            let plan =
                || get_pool_migration_plan(&path, network, &account, OrchardToIronwood).unwrap();
            let reviewed = plan();
            let [batch] = reviewed.as_slice() else {
                panic!("expected one migration batch")
            };
            let migrate = || {
                propose_pool_migration_batch(
                    &path,
                    network,
                    &account,
                    OrchardToIronwood,
                    "move",
                    batch.input_zatoshi,
                    batch.fee_zatoshi,
                )
            };
            let quote = || get_nu9_preparation_status(&path, network, &account).unwrap();
            let (status, approvals) = quote().unwrap();
            let consolidate = || {
                propose_consolidation_batch_at_live_tip(
                    &path,
                    network,
                    &account,
                    "prepare",
                    0,
                    Some(status.target_notes_max),
                    Some(&approvals),
                    Some(regtest_network(15)),
                )
            };

            // Both reviews started before either flow reserved the notes.
            let migration = migrate().unwrap();
            assert!(quote().is_none());
            assert_eq!(consolidate().err().unwrap(), nu9_preparation::CHANGED);
            discard_proposal(migration.proposal_id, "move").unwrap();

            let preparation = consolidate().unwrap();
            assert_eq!(migrate().err().unwrap(), PLAN_CHANGED);
            discard_proposal(preparation.proposal_id, "prepare").unwrap();
            assert_eq!(plan(), reviewed);
        }

        #[test]
        fn ledger_validates_the_whole_suffix_and_never_falls_back_to_send() {
            let network = activate_nu8();
            let (_dir, path, account, _, _) =
                seed_regtest_wallet(&[], &[100_000; 40], Some(HardwareSignerKind::Ledger));
            let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
                .unwrap()
                .unwrap();
            assert_eq!(status.target_notes_max, 10);
            assert_eq!(status.batches_needed_count, 2);
            assert_eq!(status.notes_to_consolidate_count, 32);
            assert_eq!(status.estimated_total_fee_zatoshi, 32_000);
            assert_eq!(tokens.len(), 2);
            let propose = |flow: &str, prior, target, approval: &[String]| {
                propose_consolidation_batch_at_live_tip(
                    &path,
                    network,
                    &account,
                    flow,
                    prior,
                    Some(target),
                    Some(approval),
                    Some(regtest_network(15)),
                )
            };
            let mut stale = tokens.clone();
            stale[1] = stale[0].clone();
            for (prior, target, approvals) in [
                (0, 10, &tokens[..0]),
                (0, 10, &tokens[..1]),
                (0, 10, &stale[..]),
                (0, 9, &tokens[..]),
                (1, 10, &tokens[..]),
            ] {
                let error = propose("reject", prior, target, approvals).err().unwrap();
                assert_eq!(error, nu9_preparation::CHANGED);
            }
            let first = propose("first", 0, 10, &tokens).unwrap();
            assert_eq!((first.inputs_count, first.fee_zatoshi), (16, 16_000));
            assert!(first.needs_more_batches);
            assert!(propose("stale", 0, 10, &tokens).is_err());
            let last = propose("last", 1, 10, &tokens[1..]).unwrap();
            assert_eq!((last.inputs_count, last.fee_zatoshi), (16, 16_000));
            assert!(!last.needs_more_batches);
            assert_eq!(last.remaining_spendable_note_count, 8);
            super::super::super::pczt::discard_proposal(first.proposal_id, "first").unwrap();
            super::super::super::pczt::discard_proposal(last.proposal_id, "last").unwrap();
        }

        #[test]
        fn keystone_preserves_the_reviewed_orchard_batch_including_change_action() {
            let network = activate_nu8();
            let (_dir, path, account, _, _) =
                seed_regtest_wallet(&[600_000; 21], &[], Some(HardwareSignerKind::Keystone));
            let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
                .unwrap()
                .unwrap();
            assert_eq!(status.pool_name, "orchard");
            assert_eq!(status.estimated_total_fee_zatoshi, 16_000);
            let round = prepare_keystone_consolidation_round_at_live_tip(
                &path,
                network,
                &account,
                regtest_network(15),
                0,
                Some(status.target_notes_max),
                400,
                Some(&tokens),
            )
            .unwrap();
            assert_eq!(round.total_inputs_count, 15);
            assert_eq!(round.total_fee_zatoshi, status.estimated_total_fee_zatoshi);
            assert!(!round.needs_more_rounds);
            discard_keystone_consolidation_round(&round.request_id).unwrap();
        }

        #[test]
        fn nu9_excludes_dust_and_suppresses_pending_internal_change() {
            let network = activate_nu8();
            // Orchard keeps its ten notes. Ironwood gets room for three more.
            let mut values = vec![400_000; 21];
            values.extend([999, 1_000]);
            let (_dir, path, account, seed, _) =
                seed_regtest_wallet(&[400_000; 10], &values, Some(HardwareSignerKind::Ledger));
            let (status, tokens) = get_nu9_preparation_status(&path, network, &account)
                .unwrap()
                .unwrap();
            assert_eq!(status.spendable_note_count, 31);
            assert_eq!(status.target_notes_max, 17);
            let (_, built) = create_and_store_consolidation_tx(
                &path,
                network,
                &account,
                seed,
                regtest_network(15),
                0,
                Some(status.target_notes_max),
                Some(&tokens),
            )
            .unwrap();
            assert_eq!(
                (built.pool, built.inputs_count, built.fee_zatoshi),
                (ShieldedPool::Ironwood, 15, 15_000)
            );
            let db = open_wallet_db_for_read(&path, network).unwrap();
            let id = parse_account_uuid(&account).unwrap();
            let notes = query_authoritative_consolidation_notes(&db, &path, network, id).unwrap();
            assert!(nu9_preparation::pending_change(
                &path,
                id,
                notes.target_height.into(),
                notes.anchor_height
            )
            .unwrap());
            assert!(get_nu9_preparation_status(&path, network, &account)
                .unwrap()
                .is_none());
        }
    }

    #[test]
    fn consolidation_rechecks_pending_upgrade_before_storing_a_batch() {
        let (_dir, path, account, seed, _) = seed_regtest_wallet(&[], &[100_000; 16], None);
        let network = WalletNetwork::Regtest;
        // At tip 14 the next block's 40-block expiry fits before height 56.
        // The wallet advanced to tip 15, so its actual proposal no longer fits.
        let resolved = sync_engine::ResolvedSendNetwork {
            skipped_pending: Some(sync_engine::PendingUpgrade::for_test(network, 14, 56)),
            ..regtest_network(14)
        };
        let error = create_and_store_consolidation_tx(
            &path, network, &account, seed, resolved, 0, Some(1), None,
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
        let (_dir, db_path, acct, seed, taddr) = seed_regtest_wallet(&[], &values, None);

        let status = get_note_consolidation_status(&db_path, net, &acct, None).unwrap();
        assert_eq!((status.spendable_note_count, status.tx_actions_count_max, status.batches_needed_count, status.estimated_total_fee_zatoshi), (66, 64, 1, 80_000));
        assert_eq!(status.pool_name, "ironwood");

        // Oversized send-max, fee estimate, and propose_send all fail before locking inputs.
        let max_err = super::super::send::estimate_send_max(&db_path, net, &acct, &taddr, None).err().unwrap();
        assert!(max_err.message.starts_with("TX_LIMIT_EXCEEDED:actions_required=66:actions_max=64:") && max_err.message.contains(":consolidatable=true "));
        assert!(super::super::send::estimate_fee(&db_path, net, &acct, &taddr, 6_200_000, None).unwrap_err().message.starts_with("TX_LIMIT_EXCEEDED:"));
        assert!(super::super::send::propose_send(&db_path, net, &acct, "flow-oversized", &taddr, 6_200_000, None).err().unwrap().message.starts_with("TX_LIMIT_EXCEEDED:"));

        // Hardware proposal locks 16 notes and discards cleanly; stale tip (>= 40 blocks behind) is rejected.
        let prop = propose_consolidation_batch_at_live_tip(&db_path, net, &acct, "flow-hw-1", 0, Some(status.target_notes_max), None, None).unwrap();
        assert_eq!((prop.inputs_count, prop.fee_zatoshi, prop.output_zatoshi, prop.remaining_spendable_note_count, prop.needs_more_batches, prop.needs_more_after_confirmation), (16, 80_000, 1_520_000, 50, false, false));
        super::super::pczt::discard_proposal(prop.proposal_id, "flow-hw-1").unwrap();
        assert!(create_and_store_consolidation_tx(&db_path, net, &acct, SecretVec::new(vec![0x5Au8; 32]), regtest_network(60), 0, Some(status.target_notes_max), None)
            .err().unwrap().contains("behind the live chain tip"));

        // Software batch proves, verifies wire size <= estimate <= 240 KB, and stores V6 tx (66 -> 50 notes).
        let (txid, built) = create_and_store_consolidation_tx(&db_path, net, &acct, seed, regtest_network(15), 0, Some(status.target_notes_max), None).unwrap();
        assert_eq!((built.inputs_count, built.fee_zatoshi, built.output_zatoshi), (16, 80_000, 1_520_000));
        assert_eq!(get_note_consolidation_status(&db_path, net, &acct, None).unwrap().spendable_note_count, 50);
        let tx = open_wallet_db_for_read(&db_path, net).unwrap().get_transaction(txid).unwrap().unwrap();
        assert_eq!(tx.version(), TxVersion::V6);
        let mut raw = Vec::new();
        tx.write(&mut raw).unwrap();
        assert!(raw.len() <= built.step_byte_estimates[0] as usize && raw.len() <= super::super::tx_limits::TX_SIZE_BYTES_MAX as usize);
        assert_batch_history(&db_path, &acct, txid, &built);

        // Ledger account enforces 32-action cap (63 notes -> 3 batches, blocked on send-max, batch 1 needs more).
        let (_ldir, ldb, lacct, _, ltaddr) = seed_regtest_wallet(
            &[],
            &vec![100_000u64; 63],
            Some(crate::wallet::keys::HardwareSignerKind::Ledger),
        );
        let lstatus = get_note_consolidation_status(&ldb, net, &lacct, None).unwrap();
        assert_eq!((lstatus.tx_actions_count_max, lstatus.target_notes_max, lstatus.batches_needed_count), (32, 32, 3));
        let lerr = super::super::send::estimate_send_max(&ldb, net, &lacct, &ltaddr, None).err().unwrap();
        assert!(lerr.message.starts_with("TX_LIMIT_EXCEEDED:actions_required=63:actions_max=32:") && lerr.message.contains(":consolidatable=true "));
        let lprop = propose_consolidation_batch_at_live_tip(&ldb, net, &lacct, "flow-ledger-1", 0, Some(lstatus.target_notes_max), None, None).unwrap();
        assert_eq!((lprop.inputs_count, lprop.remaining_spendable_note_count, lprop.needs_more_batches, lprop.needs_more_after_confirmation), (16, 47, true, false));
        super::super::pczt::discard_proposal(lprop.proposal_id, "flow-ledger-1").unwrap();
    }

    #[test]
    fn e2e_orchard_v3_15_input_consolidation_downgrades_to_v5() {
        let net = WalletNetwork::Regtest;
        let (_dir, db_path, acct, seed, _) = seed_regtest_wallet(&vec![100_000u64; 17], &[], None);

        let status = get_note_consolidation_status(&db_path, net, &acct, None).unwrap();
        assert_eq!((status.orchard_spendable_note_count, status.max_inputs_per_batch, status.can_consolidate), (17, 15, true));
        assert_eq!(status.pool_name, "orchard");

        let (txid, built) = create_and_store_consolidation_tx(&db_path, net, &acct, seed, regtest_network(15), 0, None, None).unwrap();
        assert_eq!((built.inputs_count, built.fee_zatoshi, built.output_zatoshi, built.proposed_tx_version), (15, 80_000, 1_420_000, Some(TxVersion::V5)));

        let tx = open_wallet_db_for_read(&db_path, net).unwrap().get_transaction(txid).unwrap().unwrap();
        assert_eq!((tx.version(), tx.orchard_bundle().unwrap().actions().len(), tx.ironwood_bundle().is_none()), (TxVersion::V5, 16, true));
        let mut raw = Vec::new();
        tx.write(&mut raw).unwrap();
        assert!(raw.len() <= built.step_byte_estimates[0] as usize && raw.len() <= super::super::tx_limits::TX_SIZE_BYTES_MAX as usize);
        assert_batch_history(&db_path, &acct, txid, &built);
        assert_eq!(get_note_consolidation_status(&db_path, net, &acct, None).unwrap().orchard_spendable_note_count, 2);
    }

    fn decode_ur_parts_to_cbor(parts: &[String]) -> Vec<u8> {
        let first = parts[0].to_lowercase();
        let (kind, message) = ur::decode(&first).expect("UR should decode");
        match kind {
            ur::ur::Kind::SinglePart => message,
            ur::ur::Kind::MultiPart => {
                let mut decoder = ur::Decoder::default();
                for part in parts {
                    decoder.receive(&part.to_lowercase()).expect("receive UR part");
                    if decoder.complete() {
                        break;
                    }
                }
                assert!(decoder.complete());
                decoder.message().expect("UR message").expect("complete UR message")
            }
        }
    }

    fn encode_test_batch_sig_response(
        request_id: &str,
        sigs: Vec<Vec<pczt::roles::signer::SpendAuthSignature>>,
    ) -> Vec<u8> {
        let response = pczt::roles::signer::batch::BatchSignResponse::new(sigs)
            .serialize()
            .expect("serialize batch sig response");
        ur_registry::zcash::zcash_batch_sig_result::ZcashBatchSigResult::new(
            request_id.as_bytes().to_vec(),
            response,
            [3, 1, 4],
        )
        .try_into()
        .expect("encode zcash-batch-sig-result CBOR")
    }

    #[test]
    fn keystone_v5_and_v6_batch_pczt_sizes_and_limits() {
        use pczt::roles::signer::batch::BatchSignRequest;
        use ur_registry::zcash::zcash_sign_batch::ZcashSignBatch;

        let net = WalletNetwork::Regtest;
        let req_id = b"keystone-consolidation-0123456789abcdef-round-1-of-1".to_vec();
        let measure = |pczt: pczt::Pczt| -> (usize, usize, u32) {
            let base_bytes = pczt.serialize().unwrap();
            let batch = super::super::pczt::prepare_pczt_for_keystone_batch(&base_bytes).unwrap();
            let compact_pczt = pczt::Pczt::parse(&batch.redacted_pczt).unwrap();
            let mut resolved_pczt = compact_pczt.clone();
            resolved_pczt.resolve_fields().unwrap();
            let compact_req = BatchSignRequest::new(vec![compact_pczt]).serialize().unwrap();
            let compact_cbor: Vec<u8> = ZcashSignBatch::new(req_id.clone(), compact_req)
                .try_into()
                .unwrap();
            let resolved_req = BatchSignRequest::new(vec![resolved_pczt]).serialize().unwrap();
            (compact_cbor.len(), resolved_req.len(), batch.expected_signature_count)
        };

        // 1. Legacy V5 Orchard (uncompacted PCZT v1): 24 actions fit < 32 KiB; 32 actions exceed 32 KiB.
        let (_d1, db_path_o, acct_o, _, taddr_o) = seed_regtest_wallet(
            &vec![100_000u64; 32],
            &[],
            Some(crate::wallet::keys::HardwareSignerKind::Keystone),
        );
        let mut db_o = open_wallet_db(&db_path_o, net).unwrap();
        let aid_o = parse_account_uuid(&acct_o).unwrap();
        let spendable_o =
            query_authoritative_consolidation_notes(&db_o, &db_path_o, net, aid_o).unwrap();
        let build_orchard_pczt = |db: &mut WalletDatabase, inputs: u32, ver: TxVersion| {
            let batch = SingleBatchPlan {
                input_indices: (0..inputs).collect(),
                total_input_zatoshi: inputs as u64 * 100_000,
                fee_zatoshi: (inputs as u64 + 1) * 5_000,
                output_value_zatoshi: inputs as u64 * 100_000 - (inputs as u64 + 1) * 5_000,
                actions_count: inputs + 1,
            };
            let prop = build_change_only_consolidation_proposal(
                net, spendable_o.target_height, spendable_o.anchor_height,
                ShieldedPool::Orchard, spendable_o.orchard[..inputs as usize].to_vec(), &batch,
            ).unwrap().with_proposed_version(Some(ver));
            zcb_create_pczt::<_, _, Infallible, _, Infallible, _>(
                db, &net, aid_o, OvkPolicy::Sender, &prop, Some(BlockHeight::from_u32(55)), BundlePadding::DEFAULT,
            ).unwrap()
        };

        let (v5_24_cbor, v5_24_res, v5_24_sigs) = measure(build_orchard_pczt(&mut db_o, 23, TxVersion::V5));
        let (v5_32_cbor, _, _) = measure(build_orchard_pczt(&mut db_o, 31, TxVersion::V5));
        let (v6_o32_cbor, _, _) = measure(build_orchard_pczt(&mut db_o, 31, TxVersion::V6));
        assert!(v5_24_cbor <= ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES);
        assert!(v5_24_res <= crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES);
        assert_eq!(v5_24_sigs, 24);
        assert!(v5_32_cbor > ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES);
        assert!(v6_o32_cbor > ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES);

        // Keystone send-max on 32 legacy Orchard notes fails with TX_LIMIT_EXCEEDED before QR generation.
        let ks_status = get_note_consolidation_status(&db_path_o, net, &acct_o, None).unwrap();
        assert_eq!(
            (ks_status.tx_actions_count_max, ks_status.target_notes_max, ks_status.batches_needed_count),
            (super::super::tx_limits::TX_ACTIONS_COUNT_MAX_KEYSTONE_V5, 21, 1)
        );
        let ks_err = super::super::send::estimate_send_max(&db_path_o, net, &acct_o, &taddr_o, None)
            .err()
            .unwrap();
        assert!(
            ks_err.message.starts_with("TX_LIMIT_EXCEEDED:actions_required=32:actions_max=24:")
                && ks_err.message.contains(":consolidatable=true "),
            "unexpected Keystone V5 send-max error: {}",
            ks_err.message
        );

        // 2. V6 Ironwood (compacted PCZT v2): 64 actions fit under 32 KiB compact CBOR & 466 KiB resolved.
        let (_d2, db_path_i, acct_i, _, _) = seed_regtest_wallet(
            &[],
            &vec![100_000u64; 64],
            Some(crate::wallet::keys::HardwareSignerKind::Keystone),
        );
        let mut db_i = open_wallet_db(&db_path_i, net).unwrap();
        let aid_i = parse_account_uuid(&acct_i).unwrap();
        let spendable_i =
            query_authoritative_consolidation_notes(&db_i, &db_path_i, net, aid_i).unwrap();
        let batch64 = SingleBatchPlan {
            input_indices: (0..64).collect(),
            total_input_zatoshi: 64 * 100_000,
            fee_zatoshi: 64 * 5_000,
            output_value_zatoshi: 64 * 100_000 - 64 * 5_000,
            actions_count: 64,
        };
        let prop64 = build_change_only_consolidation_proposal(
            net, spendable_i.target_height, spendable_i.anchor_height,
            ShieldedPool::Ironwood, spendable_i.ironwood[..64].to_vec(), &batch64,
        ).unwrap().with_proposed_version(Some(TxVersion::V6));
        let pczt64 = zcb_create_pczt::<_, _, Infallible, _, Infallible, _>(
            &mut db_i, &net, aid_i, OvkPolicy::Sender, &prop64, Some(BlockHeight::from_u32(55)), BundlePadding::DEFAULT,
        ).unwrap();
        let (v6_64_cbor, v6_64_res, v6_64_sigs) = measure(pczt64);
        assert!(v6_64_cbor <= ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES);
        assert!(v6_64_res <= crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES);
        assert_eq!(v6_64_sigs, 64);
    }

    #[test]
    fn keystone_projection_counts_confirmed_prior_outputs_once() {
        // The first four transactions consume 64 of 149 Ironwood notes.
        // The second round starts before any of their four outputs confirm.
        let net = WalletNetwork::Regtest;
        let (_dir, path, account, _, _) = seed_regtest_wallet(
            &[],
            &[100_000; 85],
            Some(crate::wallet::keys::HardwareSignerKind::Keystone),
        );
        let request = prepare_keystone_consolidation_round_at_live_tip(
            &path,
            net,
            &account,
            regtest_network(15),
            4,
            Some(32),
            400,
            None,
        )
        .unwrap();
        assert_eq!(request.batch_count, 4);
        assert_eq!(request.remaining_spendable_note_count, 21);
        assert!(!request.needs_more_rounds);
        let round = keystone_consolidation_rounds()
            .lock()
            .unwrap()
            .get(&request.request_id)
            .unwrap()
            .round
            .clone();
        discard_keystone_consolidation_round(&request.request_id).unwrap();

        // No, some or all prior outputs can confirm during signing.
        for confirmed in 0..=4 {
            let projected = round.projected_note_count(21 + confirmed, 4).unwrap();
            assert_eq!(projected, 29);
            assert!(projected <= round.effective_target_notes_max);
            // A partial broadcast also returns 16 unsubmitted inputs.
            let partial = round.projected_note_count(37 + confirmed, 3).unwrap();
            assert_eq!(partial, 44);
            assert!(partial > round.effective_target_notes_max);
        }
        // Only four prior outputs can be removed from the pending count.
        assert_eq!(round.projected_note_count(30, 4).unwrap(), 34);
        assert_eq!(round.projected_note_count(85, 0).unwrap(), 89);
    }

    #[test]
    fn concurrent_keystone_preparations_replace_the_entire_previous_reservation() {
        let net = WalletNetwork::Regtest;
        let (_dir, path, account, _, _) = seed_regtest_wallet(
            &[],
            &[100_000u64; 80],
            Some(crate::wallet::keys::HardwareSignerKind::Keystone),
        );
        let start = std::sync::Barrier::new(2);
        let prepare = || {
            // Test network overrides are thread-local.
            crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
            start.wait();
            prepare_keystone_consolidation_round_at_live_tip(
                &path, net, &account, regtest_network(15), 0, Some(18), 400, None,
            ).unwrap()
        };
        let requests = std::thread::scope(|scope| {
            let first = scope.spawn(prepare);
            [prepare(), first.join().unwrap()]
        });
        assert!(requests.iter().all(|round| round.total_inputs_count == 64));
        let active = {
            let rounds = keystone_consolidation_rounds().lock().unwrap();
            requests.iter().filter(|r| rounds.contains_key(&r.request_id)).collect::<Vec<_>>()
        };
        assert_eq!(active.len(), 1);
        discard_keystone_consolidation_round(&active[0].request_id).unwrap();
        let status = get_note_consolidation_status(&path, net, &account, None).unwrap();
        assert_eq!(status.spendable_note_count, 80);
    }

    #[test]
    fn keystone_multi_tx_consolidation_round_v6_v5_ur_decode_and_discard() {
        use pczt::roles::signer::batch::BatchSignRequest;
        use ur_registry::zcash::zcash_sign_batch::ZcashSignBatch;

        let net = WalletNetwork::Regtest;

        // V6 Ironwood: 80 notes targeting 18 plans 5 batches, and Keystone's 32 KiB
        // compact CBOR cap keeps the first 4 disjoint 16-input txs (64 inputs, 64 sigs)
        // in 1 QR round, leaving 16 spendable notes and `needs_more_rounds = true`.
        let (_dir_i, db_i, acct_i, _, _) = seed_regtest_wallet(
            &[],
            &vec![100_000u64; 80],
            Some(crate::wallet::keys::HardwareSignerKind::Keystone),
        );
        let round_i = prepare_keystone_consolidation_round_at_live_tip(
            &db_i, net, &acct_i, regtest_network(15), 0, Some(18), 400, None,
        ).unwrap();
        assert_eq!(
            (
                round_i.pool_name.as_str(),
                round_i.batch_count,
                round_i.total_inputs_count,
                round_i.total_fee_zatoshi,
                round_i.total_output_zatoshi,
                round_i.remaining_spendable_note_count,
                round_i.needs_more_rounds,
            ),
            ("ironwood", 4, 64, 320_000, 6_080_000, 16, true)
        );
        assert_eq!(round_i.messages.len(), 4);

        // Decoded UR stays strictly within Keystone 32 KiB compact CBOR / 466 KiB resolved / 96 sigs.
        let cbor_i = decode_ur_parts_to_cbor(&round_i.ur_parts);
        assert!(cbor_i.len() <= ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES);
        let env_i = ZcashSignBatch::try_from(cbor_i).unwrap();
        assert_eq!(env_i.get_request_id(), round_i.request_id.as_bytes());
        let req_i = BatchSignRequest::parse(env_i.get_data()).unwrap();
        assert_eq!(req_i.pczts().len(), 4);
        let total_sigs_i: u32 = round_i.messages.iter().map(|m| m.expected_signature_count).sum();
        assert_eq!(total_sigs_i, 64);
        assert!(total_sigs_i as usize <= ZCASH_SIGN_BATCH_MAX_SIGNATURES);
        let mut resolved_i = Vec::new();
        for pczt in req_i.pczts() {
            let mut r = pczt.clone();
            r.resolve_fields().unwrap();
            resolved_i.push(r);
        }
        let resolved_bytes_i = BatchSignRequest::new(resolved_i).serialize().unwrap().len();
        assert!(resolved_bytes_i <= crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES);

        // Locked inputs are excluded from spendable notes until discarded; discard is idempotent.
        assert_eq!(get_note_consolidation_status(&db_i, net, &acct_i, None).unwrap().spendable_note_count, 16);
        discard_keystone_consolidation_round(&round_i.request_id).unwrap();
        discard_keystone_consolidation_round(&round_i.request_id).unwrap();
        assert_eq!(get_note_consolidation_status(&db_i, net, &acct_i, None).unwrap().spendable_note_count, 80);

        // V5 Orchard: 32 notes packs 1 disjoint 15-input batch (2 V5 batches would exceed 32 KiB).
        let (_dir_o, db_o, acct_o, _, _) = seed_regtest_wallet(
            &vec![100_000u64; 32],
            &[],
            Some(crate::wallet::keys::HardwareSignerKind::Keystone),
        );
        let round_o = prepare_keystone_consolidation_round_at_live_tip(
            &db_o, net, &acct_o, regtest_network(15), 0, Some(21), 400, None,
        ).unwrap();
        assert_eq!(
            (
                round_o.pool_name.as_str(),
                round_o.batch_count,
                round_o.total_inputs_count,
                round_o.remaining_spendable_note_count,
                round_o.needs_more_rounds,
            ),
            ("orchard", 1, 15, 17, false)
        );
        let cbor_o = decode_ur_parts_to_cbor(&round_o.ur_parts);
        assert!(cbor_o.len() <= ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES);
        assert_eq!(get_note_consolidation_status(&db_o, net, &acct_o, None).unwrap().spendable_note_count, 17);
        discard_keystone_consolidation_round(&round_o.request_id).unwrap();
        assert_eq!(get_note_consolidation_status(&db_o, net, &acct_o, None).unwrap().spendable_note_count, 32);
    }

    fn sign_ironwood_round(seed: &SecretVec<u8>, request_id: &str) -> Vec<u8> {
        let net = WalletNetwork::Regtest;
        let usk = UnifiedSpendingKey::from_seed(&net, seed.expose_secret(), zip32::AccountId::ZERO)
            .unwrap();
        let ask = orchard::keys::SpendAuthorizingKey::from(usk.orchard());
        let base_pczts: Vec<(Vec<u8>, u32)> = {
            let rounds = keystone_consolidation_rounds().lock().unwrap();
            rounds
                .get(request_id)
                .unwrap()
                .round
                .entries
                .iter()
                .map(|e| (e.base_pczt.clone(), e.expected_signature_count))
                .collect()
        };
        let mut real_sigs = Vec::new();
        for (base_pczt, sig_count) in base_pczts {
            let parsed = pczt::Pczt::parse(&base_pczt).unwrap();
            let mut signer = pczt::roles::signer::Signer::new(parsed).unwrap();
            for idx in 0..sig_count as usize {
                signer.sign_ironwood(idx, &ask).unwrap();
            }
            let signed_pczt = signer.finish();
            real_sigs
                .push(super::super::pczt::extract_compact_sigs_from_pczt(&signed_pczt).unwrap());
        }
        encode_test_batch_sig_response(request_id, real_sigs)
    }

    #[test]
    fn a_discard_during_keystone_submission_prevents_retry_after_preflight_failure() {
        let net = WalletNetwork::Regtest;
        let (_dir, path, account, seed, _) = seed_regtest_wallet(
            &[],
            &[100_000u64; 34],
            Some(crate::wallet::keys::HardwareSignerKind::Keystone),
        );
        let prepare = || {
            prepare_keystone_consolidation_round_at_live_tip(
                &path,
                net,
                &account,
                regtest_network(15),
                0,
                Some(5),
                400,
                None,
            )
        };
        let id = prepare().unwrap().request_id;
        let response = sign_ironwood_round(&seed, &id);
        let claim =
            || validate_and_take_keystone_consolidation_round(&path, net, &account, &id, &response);
        let (submission, _) = claim().unwrap();
        assert!(claim().is_err());
        assert!(prepare().err().unwrap().contains("already in progress"));
        // A blocked replacement must not abandon the owner's retry.
        let retry = submission
            .pre_dispatch_failure("offline".into(), true)
            .unwrap();
        assert_eq!(retry.status, "retryable");
        let (submission, _) = claim().unwrap();
        assert!(discard_keystone_consolidation_round(&id)
            .unwrap_err()
            .contains("already in progress"));
        let spendable = || {
            get_note_consolidation_status(&path, net, &account, None)
                .unwrap()
                .spendable_note_count
        };
        assert_eq!(spendable(), 2);
        assert!(submission
            .pre_dispatch_failure("offline".into(), true)
            .is_err());
        assert!(claim().is_err());
        assert!(!keystone_consolidation_rounds()
            .lock()
            .unwrap()
            .contains_key(&id));
        assert_eq!(spendable(), 34);
    }

    #[test]
    fn keystone_consolidation_complete_rejects_bad_responses_and_finalizes_valid_sigs() {
        let net = WalletNetwork::Regtest;
        let (_dir, db_path, acct, seed, _) = seed_regtest_wallet(
            &[],
            &vec![100_000u64; 34],
            Some(crate::wallet::keys::HardwareSignerKind::Keystone),
        );
        let round = prepare_keystone_consolidation_round_at_live_tip(
            &db_path, net, &acct, regtest_network(15), 0, Some(5), 400, None,
        ).unwrap();
        assert_eq!((round.batch_count, round.total_inputs_count), (2, 32));

        let dummy_sig = |idx: usize| {
            pczt::roles::signer::SpendAuthSignature::from_parts(
                orchard::ValuePool::Ironwood,
                idx,
                [0u8; 64],
            )
        };
        let rt = tokio::runtime::Runtime::new().unwrap();

        // 1. Mismatched request_id is rejected without storing anything or dropping the round.
        let bad_req_cbor = encode_test_batch_sig_response(
            "wrong-request-id",
            vec![(0..16).map(dummy_sig).collect(), (0..16).map(dummy_sig).collect()],
        );
        let err = rt
            .block_on(complete_keystone_consolidation_round(
                &db_path, "http://127.0.0.1:1", net, &acct, &round.request_id, &bad_req_cbor,
            ))
            .err()
            .unwrap();
        assert!(err.contains("request id does not match"), "unexpected error: {err}");

        // 2. Wrong signature count per entry is rejected without storing anything.
        let short_sig_cbor = encode_test_batch_sig_response(
            &round.request_id,
            vec![(0..15).map(dummy_sig).collect(), (0..16).map(dummy_sig).collect()],
        );
        let err = rt
            .block_on(complete_keystone_consolidation_round(
                &db_path, "http://127.0.0.1:1", net, &acct, &round.request_id, &short_sig_cbor,
            ))
            .err()
            .unwrap();
        assert!(err.contains("expected 16"), "unexpected error: {err}");

        // 3. Invalid cryptographic signature is rejected by preflight without storing anything.
        let bad_sig_cbor = encode_test_batch_sig_response(
            &round.request_id,
            vec![(0..16).map(dummy_sig).collect(), (0..16).map(dummy_sig).collect()],
        );
        let err = rt
            .block_on(complete_keystone_consolidation_round(
                &db_path, "http://127.0.0.1:1", net, &acct, &round.request_id, &bad_sig_cbor,
            ))
            .err()
            .unwrap();
        assert!(err.contains("Verify Keystone consolidation signatures"), "unexpected error: {err}");

        // Nothing was stored in SQLite (still only the 1 incoming tx from block 10).
        assert_eq!(
            open_wallet_db_for_read(&db_path, net).unwrap().get_transaction(TxId::from_bytes([0xB2u8; 32])).unwrap().is_none(),
            true
        );

        // 4. Prove in background, sign both entries with real Orchard SpendAuthorizingKey,
        //    validate, finalize/extract, and store atomically.
        prove_keystone_consolidation_round(&round.request_id).unwrap();
        let valid_cbor = sign_ironwood_round(&seed, &round.request_id);
        // A failed route must leave a reusable request and no durable locks.
        let retry = tokio::runtime::Runtime::new().unwrap().block_on(
            complete_keystone_consolidation_round(
                &db_path, "http://127.0.0.1:1", net, &acct, &round.request_id, &valid_cbor,
            ),
        ).unwrap();
        assert_eq!(retry.status, "retryable");
        assert!(retry.txids.is_empty());
        let db = rusqlite::Connection::open(&db_path).unwrap();
        let retained: i64 = db.query_row(
            "SELECT MAX(retain_until_expiry) FROM vizor_send_proposal_locks",
            [], |row| row.get(0),
        ).unwrap();
        assert_eq!(retained, 0);
        drop(db);

        let (completion, verified_sigs) = validate_and_take_keystone_consolidation_round(
            &db_path, net, &acct, &round.request_id, &valid_cbor,
        ).unwrap();
        // Dismissing the UI cannot interrupt an accepted, valid submission.
        assert!(discard_keystone_consolidation_round(&round.request_id).is_err());
        let prepared = finalize_keystone_consolidation_entries(&completion.round.entries, &verified_sigs).unwrap();
        assert_eq!(prepared.len(), 2);
        assert_ne!(prepared[0].extracted.txid, prepared[1].extracted.txid);

        let mut db = open_wallet_db(&db_path, net).unwrap();
        store_keystone_consolidation_prefix(&mut db, net, &prepared, 2).unwrap();
        drop(db);
        let stored_round = &completion.round;
        with_wallet_db_write_lock("test.release_keystone_round", || {
            release_keystone_round_locks_locked(
                &stored_round.db_path,
                stored_round.network,
                stored_round.lock_owner,
                &stored_round.all_input_refs,
            )
        }).unwrap();
        drop(completion);
        assert!(open_wallet_db_for_read(&db_path, net).unwrap().get_transaction(prepared[0].extracted.txid).unwrap().is_some());
        assert!(open_wallet_db_for_read(&db_path, net).unwrap().get_transaction(prepared[1].extracted.txid).unwrap().is_some());
        assert_eq!(get_note_consolidation_status(&db_path, net, &acct, None).unwrap().spendable_note_count, 2);
    }
}
