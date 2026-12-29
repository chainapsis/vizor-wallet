//! Software-wallet send flow.
//!
//! This module owns the three-step software-key send pipeline:
//!
//!   1. [`propose_send`] — build a librustzcash `Proposal` from a
//!      user-supplied (address, amount, memo) tuple, stash it in the
//!      shared `PROPOSAL_STORE`, and return enough metadata to drive
//!      the confirmation UI (`ProposalResult`: proposal id, fee,
//!      whether the recipient forces a Sapling bundle).
//!
//!   2. [`estimate_fee`] — the validation-only mirror of
//!      `propose_send`: runs the same proposal construction but does
//!      NOT store the result. Safe to call on every keystroke in the
//!      amount field.
//!
//!   3. [`execute_proposal_with_seed_loader`] — consume the stored proposal,
//!      check the live tip, then load the seed and derive the USK to build
//!      and sign the transaction(s). Retire the seed before broadcasting
//!      them via `send_transaction` gRPC. Once transaction creation
//!      succeeds, broadcast failures are returned as a structured
//!      pending-broadcast result instead of a fatal send failure.
//!
//! The `PROPOSAL_STORE` stays in `sync/mod.rs` because the hardware
//! PCZT pipeline also consumes from it (see `sync/pczt.rs`) and
//! keeping it in the parent avoids a cross-submodule cycle.
//!
//! **Sapling-proofs shortcut**: Orchard-only sends (recipient has an
//! Orchard receiver) go through [`NoOpSpendProver`] /
//! [`NoOpOutputProver`] so we don't have to ship the 50MB Sapling
//! params with the app. `create_proposed_transactions` only touches
//! the provers for Sapling spend/output circuits, so for an
//! Orchard-only proposal these never get called — if they do get
//! called it's a bug (the proposal contained unexpected Sapling
//! components) and the provers log+fail loudly rather than produce a
//! silently-invalid proof.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::convert::Infallible;
use std::num::NonZeroUsize;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Mutex, OnceLock,
};
use std::thread;
use std::time::Instant;

use rand::{rngs::OsRng, Rng};
use secrecy::{ExposeSecret, SecretVec};
use shardtree::{
    error::{QueryError, ShardTreeError},
    store::ShardStore,
};
use transparent::{address::TransparentAddress, bundle::OutPoint, keys::TransparentKeyScope};
use vizor_vault_core as vault_core;
use vizor_vault_protocol as vault_protocol;
#[cfg(test)]
use zcash_client_backend::data_api::wallet::create_proposed_transactions;
use zcash_client_backend::data_api::wallet::input_selection::{
    ConsolidationOptions, GreedyInputSelector, InputSelector, InputSelectorError, LockFilter,
    LockedInputPolicy, NoteSelection, ShieldingSelector, SpendPolicy,
};
use zcash_client_backend::{
    data_api::{
        error::Error as WalletError,
        transparent_ledger::{TransparentAuthority, TransparentLedgerMode, TransparentLedgerRead},
        wallet::{
            self, create_proposed_transactions_on_branch, propose_send_max_transfer_with_limits,
            propose_shielding_with_limits, ConfirmationsPolicy, TargetHeight,
        },
        Account as _, AccountMeta, Balance, CoinbaseFilter, ConsolidationNotes, InputSource,
        MaxSpendMode, NoteFilter, NoteRetention, OutputLockStore, ReceivedNotes, TargetValue,
        TransparentBalances, TransparentKeyOrigin, WalletCommitmentTrees, WalletRead,
    },
    fees::{
        zip317::{MultiOutputChangeStrategy, Zip317FeeRule},
        DustOutputPolicy, SplitPolicy, TransactionBalance,
    },
    proposal::{Proposal, ProposalError, ShieldedInputs},
    wallet::{LockOwner, Note, OutputRef, OvkPolicy, ReceivedNote, WalletTransparentOutput},
    zip321::{Payment, TransactionRequest},
};
use zcash_client_sqlite::{
    error::SqliteClientError,
    wallet::{commitment_tree, one_time_ivk::swap::verify_refund_funding_proposal},
    AccountUuid, ReceivedNoteId,
};
use zcash_keys::{address::Address, keys::UnifiedSpendingKey};
use zcash_primitives::block::BlockHash;
use zcash_primitives::transaction::TxVersion;
use zcash_primitives::transaction::{
    builder::{default_tx_expiry_delta, BuildConfig, Builder, BundlePadding},
    fees::{
        transparent::InputSize as TransparentInputSize,
        zip317::{
            FeeRule as PrimitiveZip317FeeRule, P2PKH_STANDARD_INPUT_SIZE,
            P2PKH_STANDARD_OUTPUT_SIZE,
        },
        FeeRule,
    },
    TxId,
};
use zcash_proofs::prover::LocalTxProver;
use zcash_protocol::{
    consensus::{self, BlockHeight, NetworkConstants, Parameters},
    memo::{Memo, MemoBytes},
    value::Zatoshis,
    PoolType, ShieldedPool,
};

use crate::wallet::db::{
    open_wallet_db_readonly_with_timeout, open_wallet_raw_conn_with_timeout,
    with_wallet_db_write_lock, READ_DB_BUSY_TIMEOUT,
};
use crate::wallet::failure::{FailureCode, WalletFailure};
use crate::wallet::keys::parse_account_uuid;
use crate::wallet::network::WalletNetwork;
use crate::wallet::network_upgrade;
use crate::wallet::sync_engine;
use crate::wallet::sync_engine::enhancement::private_queries_active;
use crate::wallet::{confirmations_policy, payment_link_claim_confirmations_policy};

mod gift_card_input;
mod owned_sapling_padding;

use super::broadcast_notice::BroadcastNotice;
use super::hardware_authority::{CATCH_UP_POLL, CATCH_UP_WAIT};
#[cfg(feature = "bonsai-regtest")]
use super::key_switch::shield;
use super::migration::MIN_IRONWOOD_MIGRATION_OUTPUT_ZATOSHI;
use super::migration_wallet_ops::{
    migration_locked_input_policy, select_spendable_orchard_v2_notes, OrchardReceivedNote,
};
use super::{
    consume_stored_proposal, finish_stored_proposal, open_readonly_conn, open_wallet_db,
    open_wallet_db_for_read, stored_proposal_lock, wallet_target_height, StoredOvkPolicy,
    StoredProposal, WalletDatabase, PROPOSAL_STORE,
};
use owned_sapling_padding::OwnedSaplingPadding;

/// Selects the confirmation and outgoing viewing key policies for a send.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SendPurpose {
    Ordinary,
    /// Spends a Gift Card's bearer wallet into the recipient's account.
    PaymentLinkClaim,
}

impl SendPurpose {
    fn confirmations_policy(self) -> ConfirmationsPolicy {
        match self {
            Self::Ordinary => confirmations_policy(),
            Self::PaymentLinkClaim => payment_link_claim_confirmations_policy(),
        }
    }

    fn ovk_policy(self) -> StoredOvkPolicy {
        match self {
            Self::Ordinary => StoredOvkPolicy::Sender,
            Self::PaymentLinkClaim => StoredOvkPolicy::Discard,
        }
    }
}

const UNBROADCAST_MIGRATION_RECOVERY_SAFETY_BLOCKS: u32 = 10;

/// Default expiry and input-lock window for a transaction targeting
/// `target_height`, capped at the end of its consensus branch.
fn send_expiry_height_for_target<P: Parameters>(
    network: &P,
    target_height: BlockHeight,
) -> BlockHeight {
    let delta = default_tx_expiry_delta(network, target_height);
    let expiry = BlockHeight::from_u32(u32::from(target_height).saturating_add(delta));
    network_upgrade::cap_expiry_at_branch_end(network, target_height, expiry)
}

/// Refuses a transaction whose expiry the next upgrade cuts so short that
/// nodes would reject it as expiring soon.
pub(super) fn ensure_send_outside_upgrade_edge<P: Parameters>(
    network: &P,
    target_height: BlockHeight,
) -> Result<(), String> {
    if send_expiry_height_for_target(network, target_height)
        < target_height + network_upgrade::TX_EXPIRING_SOON_BLOCKS
    {
        return Err(network_upgrade::SEND_HOLD_MESSAGE.to_string());
    }
    Ok(())
}

/// `error` for a proposal that expired by `current_target`, or the upgrade
/// hold when a new proposal would be refused there too.
fn expired_send_proposal_error<P: Parameters>(
    network: &P,
    current_target: BlockHeight,
    error: &str,
) -> String {
    ensure_send_outside_upgrade_edge(network, current_target)
        .err()
        .unwrap_or_else(|| error.to_string())
}

pub(super) fn send_proposal_lock_expiry<P: Parameters>(
    network: &P,
    min_target_height: BlockHeight,
) -> BlockHeight {
    send_expiry_height_for_target(network, min_target_height)
}

pub(super) fn send_proposal_is_expired<P: Parameters>(
    network: &P,
    min_target_height: BlockHeight,
    current_target_height: BlockHeight,
) -> bool {
    current_target_height >= send_proposal_lock_expiry(network, min_target_height)
}

pub(super) struct LiveSendContext {
    payment: zcash_client_backend::proto::PaymentBranch,
    pub(super) network: crate::wallet::network::RuntimeNetwork,
    pub(super) expiry_height: BlockHeight,
}

fn send_precedes_upgrade(
    network: WalletNetwork,
    min_target: BlockHeight,
    pending: sync_engine::PendingUpgrade,
) -> bool {
    send_expiry_height_for_live_tip(&network, min_target, pending.tip_height).is_ok_and(|expiry| {
        pending.allows(
            consensus::BranchId::for_height(&network, min_target),
            expiry,
        )
    })
}

pub(super) async fn live_send_context(
    lightwalletd_url: &str,
    network: WalletNetwork,
    proposal: &Proposal<WalletFeeRule, ReceivedNoteId>,
    hardware: bool,
) -> Result<LiveSendContext, WalletFailure> {
    let min_target_height = BlockHeight::from(proposal.min_target_height());
    let live = live_context(lightwalletd_url, network, min_target_height).await?;
    if hardware {
        live.payment
            .require_device_support()
            .map_err(|e| e.to_string())?;
    }
    refuse_sapling_deposit_after_nu8(&live.network, proposal)?;
    Ok(live)
}

/// The branch and expiry height of a transaction that was proposed for
/// `min_target_height`, from the live chain tip.
pub(super) async fn live_context(
    lightwalletd_url: &str,
    network: WalletNetwork,
    min_target_height: BlockHeight,
) -> Result<LiveSendContext, String> {
    let resolved = sync_engine::resolve_send_network(lightwalletd_url, network, |pending| {
        send_precedes_upgrade(network, min_target_height, pending)
    })
    .await
    .map_err(|e| format!("Read live chain tip before transaction construction: {e}"))?;
    let expiry_height =
        send_expiry_height_for_live_tip(&resolved.network, min_target_height, resolved.tip_height)?;
    let expiry_height = resolved.checked_expiry(min_target_height, expiry_height)?;
    Ok(LiveSendContext {
        payment: resolved.payment,
        network: resolved.network,
        expiry_height,
    })
}

/// Whether a stored proposal is a one-step transparent shield, as
/// [`propose_vault_shield`] stores it.
pub(super) fn is_shielding_proposal<NoteRef>(proposal: &Proposal<WalletFeeRule, NoteRef>) -> bool {
    proposal.steps().len() == 1 && proposal.steps().head.is_shielding()
}

/// The live context for a stored shield: the same shielding expiry policy and
/// upgrade hold as [`create_shield_transparent_pczt`] gives Keystone and Ledger,
/// in place of the ordinary send policy.
pub(super) async fn live_shielding_context(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    proposal: &Proposal<WalletFeeRule, ReceivedNoteId>,
) -> Result<LiveSendContext, WalletFailure> {
    let resolved = resolve_internal_transfer_network(db_path, lightwalletd_url, network)
        .await
        .map_err(|e| format!("Read live chain tip before shielding PCZT: {e}"))?;
    resolved
        .payment
        .require_device_support()
        .map_err(|e| e.to_string())?;
    let expiry_height =
        checked_internal_transfer_expiry(resolved, BlockHeight::from(proposal.min_target_height()))?;
    Ok(LiveSendContext {
        payment: resolved.payment,
        network: resolved.network,
        expiry_height,
    })
}

/// Checks a stored shield's PCZT the way the hardware shielding path does:
/// from NU6.3 it must shield into Ironwood.
pub(super) fn ensure_stored_shielding_pczt_pool(
    network: WalletNetwork,
    proposal: &Proposal<WalletFeeRule, ReceivedNoteId>,
    pczt_bytes: &[u8],
) -> Result<(), String> {
    let ironwood_active_at_target = network.is_nu_active(
        consensus::NetworkUpgrade::Nu6_3,
        BlockHeight::from(proposal.min_target_height()),
    );
    ensure_transparent_shielding_pczt_targets_expected_pool(pczt_bytes, ironwood_active_at_target)
}

/// ZIP 219: from NU8, a transaction may not add value to the Sapling pool.
/// Refuses a proposal when NU8 is active at its target height and a step pays
/// more into Sapling (payments plus change) than it spends from Sapling.
fn refuse_sapling_deposit_after_nu8<P: Parameters, FR, NoteRef>(
    network: &P,
    proposal: &Proposal<FR, NoteRef>,
) -> Result<(), WalletFailure> {
    let target_height = BlockHeight::from(proposal.min_target_height());
    if !network.is_nu_active(
        zcash_protocol::consensus::NetworkUpgrade::Nu8,
        target_height,
    ) {
        return Ok(());
    }
    let sapling = PoolType::Shielded(ShieldedPool::Sapling);
    for step in proposal.steps() {
        let spent: u64 = step
            .shielded_inputs()
            .into_iter()
            .flat_map(|inputs| inputs.notes().iter())
            .filter(|note| note.note().pool() == ShieldedPool::Sapling)
            .map(|note| u64::from(note.note().value()))
            .sum();
        let paid: u64 = step
            .payment_pools()
            .iter()
            .filter(|(_, pool)| **pool == sapling)
            .filter_map(|(index, _)| step.transaction_request().payments().get(index))
            .filter_map(|payment| payment.amount())
            .map(u64::from)
            .sum();
        let change: u64 = step
            .balance()
            .proposed_change()
            .iter()
            .filter(|change| change.output_pool() == sapling)
            .map(|change| u64::from(change.value()))
            .sum();
        if paid + change > spent {
            return Err(WalletFailure::coded(
                FailureCode::SaplingDepositAfterNu8,
                "Sapling addresses can't receive new funds after NU8. Ask the recipient for a Unified address.",
            ));
        }
    }
    Ok(())
}

pub(super) fn send_expiry_height_for_live_tip<P: Parameters>(
    network: &P,
    min_target_height: BlockHeight,
    live_tip: u32,
) -> Result<BlockHeight, String> {
    let live_target = live_tip
        .checked_add(1)
        .ok_or("Live transaction target height overflow")?;
    let original_expiry = u32::from(send_proposal_lock_expiry(network, min_target_height));
    if live_target >= original_expiry {
        return Err(expired_send_proposal_error(
            network,
            BlockHeight::from_u32(live_target),
            "Send proposal expired against the live chain tip; review the payment and create a new proposal",
        ));
    }
    let target_height = BlockHeight::from_u32(live_target).max(min_target_height);
    ensure_send_outside_upgrade_edge(network, target_height)?;
    Ok(send_expiry_height_for_target(network, target_height))
}

/// Expiry for a shielding proposal targeting `min_target_height`, built
/// against the live tip, which the wallet's target can trail. Refused when the
/// live tip has passed the proposal's branch or nodes would reject it as
/// expiring soon.
fn shielding_expiry_for_proposal<P: Parameters>(
    network: &P,
    min_target_height: BlockHeight,
    live_tip: u32,
) -> Result<BlockHeight, String> {
    let live_target = BlockHeight::from_u32(
        live_tip
            .checked_add(1)
            .ok_or("Shielding target height overflow")?,
    )
    .max(min_target_height);
    if network_upgrade::crosses(
        network,
        u32::from(min_target_height),
        u32::from(live_target),
    ) {
        return Err(network_upgrade::SEND_HOLD_MESSAGE.to_string());
    }
    ensure_send_outside_upgrade_edge(network, live_target)?;
    Ok(send_expiry_height_for_target(network, live_target)
        .max(send_proposal_lock_expiry(network, min_target_height)))
}

fn immediate_migration_lock_expiry(
    network: WalletNetwork,
    target_height: BlockHeight,
) -> Result<BlockHeight, String> {
    super::migration::zip318_canonical_migration_expiry_height(&network, u32::from(target_height))
        .map(BlockHeight::from_u32)
}

struct ImmediateMigrationInputLock {
    db_path: String,
    network: WalletNetwork,
    owner: LockOwner,
    outputs: Vec<OutputRef>,
    active: bool,
    retain_on_drop: bool,
}

impl ImmediateMigrationInputLock {
    fn new(
        db_path: &str,
        network: WalletNetwork,
        owner: LockOwner,
        outputs: Vec<OutputRef>,
    ) -> Self {
        Self {
            db_path: db_path.to_string(),
            network,
            owner,
            outputs,
            active: true,
            retain_on_drop: false,
        }
    }

    fn mark_broadcast_started(&mut self) -> Result<(), String> {
        super::proposal_locks::mark_retain_until_expiry(&self.db_path, self.owner)?;
        self.retain_on_drop = true;
        Ok(())
    }

    fn release(&mut self) -> Result<(), String> {
        if !self.active {
            return Ok(());
        }
        // A definite rejection or successful local store makes it safe to
        // retry release from Drop if this explicit attempt fails.
        self.retain_on_drop = false;
        with_wallet_db_write_lock("send.immediate_migration.unlock", || {
            let mut db = open_wallet_db(&self.db_path, self.network)?;
            for output in &self.outputs {
                db.unlock_output(output, self.owner)
                    .map_err(|e| format!("Unlock Immediate migration input: {e}"))?;
            }
            Ok::<(), String>(())
        })?;
        super::proposal_locks::remove(&self.db_path, self.owner)?;
        self.active = false;
        Ok(())
    }

    fn retain_until_expiry(&mut self) {
        if !self.retain_on_drop {
            // Best effort: the transaction may already be on the network, so
            // an ambiguity outcome must not surface as a new failure.
            if let Err(error) =
                super::proposal_locks::mark_retain_until_expiry(&self.db_path, self.owner)
            {
                log::warn!(
                    "Immediate migration failed to retain its input lock for the \
                     ambiguous broadcast window: {error}"
                );
            }
        }
        self.retain_on_drop = true;
        self.active = false;
    }
}

impl Drop for ImmediateMigrationInputLock {
    fn drop(&mut self) {
        if self.retain_on_drop {
            return;
        }
        if let Err(error) = self.release() {
            log::warn!(
                "Immediate migration failed to release reserved inputs; \
                 height-based expiry will recover them: {error}"
            );
        }
    }
}

struct BuiltImmediateMigration {
    base_pczt: Vec<u8>,
    target_height: u32,
    orchard_spend_action_indices: Vec<usize>,
    fee_zatoshi: u64,
    migrated_zatoshi: u64,
    input_lock: ImmediateMigrationInputLock,
}

#[derive(Clone, Copy)]
struct MigrationBroadcastPolicy<'a> {
    max_per_step: Option<usize>,
    max_proofs_per_step: Option<usize>,
    defer_broadcast_after_proving: bool,
    reschedule_wallet_overdue: bool,
    /// Minimum tip used when redrawing wallet-overdue transfers after an
    /// accepted broadcast. The desktop wallet-open snapshot is taken against
    /// lightwalletd's authoritative tip, which can be ahead of the locally
    /// synced tip during early-epoch catch-up. Redrawing only up to the local
    /// tip would leave snapshot parts in that window scheduled at their
    /// original heights; once the on-open allowance is consumed they could
    /// never broadcast until the next epoch. Flooring the redraw at the
    /// wallet-open tip guarantees every part of the on-open overdue set is
    /// redrawn by the single fallback acceptance.
    wallet_overdue_redraw_floor: Option<u32>,
    cancel: Option<&'a AtomicBool>,
}

impl MigrationBroadcastPolicy<'_> {
    const FOREGROUND: Self = Self {
        max_per_step: None,
        max_proofs_per_step: None,
        defer_broadcast_after_proving: false,
        reschedule_wallet_overdue: false,
        wallet_overdue_redraw_floor: None,
        cancel: None,
    };

    const ONE_FOREGROUND: Self = Self {
        max_per_step: Some(1),
        max_proofs_per_step: None,
        defer_broadcast_after_proving: false,
        reschedule_wallet_overdue: true,
        wallet_overdue_redraw_floor: None,
        cancel: None,
    };

    fn with_wallet_overdue_redraw_floor(self, floor: Option<u32>) -> Self {
        Self {
            wallet_overdue_redraw_floor: floor,
            ..self
        }
    }

    fn background_preparation(cancel: &AtomicBool) -> MigrationBroadcastPolicy<'_> {
        MigrationBroadcastPolicy {
            max_per_step: None,
            max_proofs_per_step: None,
            defer_broadcast_after_proving: false,
            reschedule_wallet_overdue: false,
            wallet_overdue_redraw_floor: None,
            cancel: Some(cancel),
        }
    }

    fn is_cancelled(self) -> bool {
        self.cancel
            .is_some_and(|cancel| cancel.load(Ordering::SeqCst))
    }

    fn limit(self, total: usize) -> usize {
        self.max_per_step.unwrap_or(total).min(total)
    }

    fn proof_limit(self, total: usize) -> usize {
        self.max_proofs_per_step.unwrap_or(total).min(total)
    }

    fn should_defer_broadcast(self, proofs_created: usize) -> bool {
        self.defer_broadcast_after_proving && proofs_created > 0
    }
}

/// Result of a successful [`propose_send`]. `proposal_id` is the
/// handle the caller feeds back to [`execute_proposal_with_seed_loader`] or
/// `create_pczt_from_proposal`. `needs_sapling_params` tells the UI
/// whether it has to download the Sapling proving parameters (~50MB)
/// before the send can actually complete; `fee_zatoshi` lets the
/// confirmation dialog show a real fee rather than an estimate.
pub(crate) struct ProposalResult {
    pub proposal_id: u64,
    pub needs_sapling_params: bool,
    pub fee_zatoshi: u64,
}

pub struct ExecuteProposalResult {
    pub txids: String,
    pub status: String,
    pub broadcasted_count: u32,
    pub total_count: u32,
    pub message: Option<String>,
    /// `message` as notices when it is [`broadcast_notice::english`] of them;
    /// empty otherwise.
    pub notices: Vec<BroadcastNotice>,
    /// Server rejection is distinct from a missing response, but is not finality.
    pub broadcast_failure_kind: Option<String>,
    /// The pool the server's node refused the transaction for touching
    /// because it is frozen: "sapling", "orchard" or "ironwood".
    pub frozen_pool: Option<String>,
}

pub struct IronwoodMigrationResult {
    pub txids: String,
    pub status: String,
    pub broadcasted_count: u32,
    pub total_count: u32,
    pub message: Option<String>,
    pub fee_zatoshi: u64,
    pub migrated_zatoshi: u64,
}

struct MigrationBroadcastAdvance {
    result: IronwoodMigrationResult,
    accepted_txids: Vec<String>,
}

impl MigrationBroadcastAdvance {
    fn without_acceptance(result: IronwoodMigrationResult) -> Self {
        Self {
            result,
            accepted_txids: Vec::new(),
        }
    }
}

fn one_due_migration_result(advance: MigrationBroadcastAdvance) -> IronwoodMigrationResult {
    let mut result = advance.result;
    // Unlike the general migration result, the one-due endpoint reports only
    // transactions accepted by this invocation. The desktop on-open fallback
    // can therefore commit its wallet-wide allowance without interpreting
    // aggregate run totals as the current operation's outcome.
    result.txids = advance.accepted_txids.join(",");
    result
}

fn accepted_migration_processing_failure_result(
    totals_before: &super::migration::PendingMigrationTotals,
    accepted_txids: Vec<String>,
    error: String,
    fallback_total_count: u32,
    fallback_migrated_zatoshi: u64,
) -> MigrationBroadcastAdvance {
    let accepted_txid_list = accepted_txids.join(",");
    let message = format!(
        "Migration transaction {accepted_txid_list} was accepted by lightwalletd, but local migration bookkeeping failed: {error}. Vizor will reconcile it on the next advance."
    );
    log::warn!("migration: {message}");
    MigrationBroadcastAdvance {
        result: IronwoodMigrationResult {
            txids: totals_before.txids.join(","),
            status: super::migration::PHASE_BROADCAST_SCHEDULED.to_string(),
            // This operation result represents network acceptance even when
            // the durable row could not yet be updated.
            broadcasted_count: totals_before
                .broadcasted_count
                .saturating_add(u32::try_from(accepted_txids.len()).unwrap_or(u32::MAX)),
            total_count: totals_before.total_count.max(fallback_total_count),
            message: Some(message),
            fee_zatoshi: totals_before.fee_zatoshi,
            migrated_zatoshi: totals_before.value_zatoshi.max(fallback_migrated_zatoshi),
        },
        accepted_txids,
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct OrchardMigrationImmediatePlan {
    pub total_input_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub migrated_zatoshi: u64,
    pub input_note_count: u32,
}

impl IronwoodMigrationResult {
    pub(crate) async fn prepare_outbox(
        db_path: &str,
        lightwalletd_url: &str,
        network: WalletNetwork,
        account_uuid: &str,
        pending_password: &[u8],
        pending_salt_base64: &str,
    ) -> Result<Self, String> {
        prepare_orchard_migration_outbox(
            db_path,
            lightwalletd_url,
            network,
            account_uuid,
            pending_password,
            pending_salt_base64,
        )
        .await
    }

    pub(crate) fn export_outbox(
        db_path: &str,
        network: WalletNetwork,
        account_uuid: &str,
        pending_password: &[u8],
        pending_salt_base64: &str,
    ) -> Result<Option<super::migration::MigrationOutboxBatch>, String> {
        super::migration::export_scheduled_migration_outbox(
            db_path,
            account_uuid,
            network,
            pending_password,
            pending_salt_base64,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn reconcile_outbox_receipt(
        db_path: &str,
        network: WalletNetwork,
        account_uuid: &str,
        run_id: &str,
        txid_hex: &str,
        outcome: &str,
        remote_height: u32,
        response_message: Option<&str>,
        schedule_updates: Vec<(String, u32, u32)>,
        accepted_raw_transaction: Option<Vec<u8>>,
    ) -> Result<(), String> {
        reconcile_orchard_migration_outbox_receipt(
            db_path,
            network,
            account_uuid,
            run_id,
            txid_hex,
            outcome,
            remote_height,
            response_message,
            schedule_updates,
            accepted_raw_transaction,
        )
    }
}

pub(crate) struct SendMaxEstimateResult {
    pub amount_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub needs_sapling_params: bool,
}

pub(crate) struct ShieldTransparentResult {
    pub txids: String,
    pub status: String,
    pub broadcasted_count: u32,
    pub total_count: u32,
    pub message: Option<String>,
    pub fee_zatoshi: u64,
    pub shielded_zatoshi: u64,
}

pub(crate) struct ShieldTransparentStatus {
    pub can_shield: bool,
    pub fee_zatoshi: u64,
    pub shielded_zatoshi: u64,
    pub reason: String,
    /// Shielding fails only because the coins have not yet been observed
    /// unspent through the wallet's latest block. A later sync restores it.
    pub catching_up: bool,
}

pub(crate) struct ShieldTransparentPcztResult {
    pub proposal_id: u64,
    pub pczt_bytes: Vec<u8>,
    pub fee_zatoshi: u64,
    pub shielded_zatoshi: u64,
    pub needs_sapling_params: bool,
}

pub(crate) struct OrchardMigrationPrivatePlan {
    pub target_values_zatoshi: Vec<u64>,
    pub total_input_zatoshi: u64,
    pub total_migratable_zatoshi: u64,
    pub orchard_change_zatoshi: Option<u64>,
    pub denomination_split_fee_zatoshi: u64,
    pub migration_fee_zatoshi: u64,
    pub estimated_total_fee_zatoshi: u64,
    pub planned_batch_count: u32,
    pub denomination_split_stage_count: u32,
    pub denomination_split_layer_count: u32,
    pub signing_batch_limit: u32,
    pub schedule_mean_delay_blocks: u32,
    pub schedule_max_delay_blocks: u32,
    /// Estimated preparation spacing plus the remaining blocks until every
    /// funding note can use a valid migration anchor.
    pub proof_readiness_delay_blocks: u32,
    /// Estimated absolute height at which the projected final prepared note
    /// can first use a valid migration anchor.
    pub estimated_proof_ready_height: Option<u32>,
    /// The latest that height can be, with every preparation delay drawn at
    /// its maximum; the upgrade gate uses it.
    pub latest_proof_ready_height: Option<u32>,
    pub scheduled_transfers: Vec<super::migration::MigrationScheduleEntry>,
    /// The wallet's next height when the plan was estimated.
    pub target_height: u32,
}

pub(crate) struct KeystoneMigrationMessage {
    pub id: String,
    pub redacted_pczt: Vec<u8>,
    /// Wallet-owned actions that still require external authorization.
    pub expected_signature_count: u32,
}

fn keystone_migration_message(
    id: &str,
    redacted_pczt: &[u8],
    expected_signature_count: usize,
) -> KeystoneMigrationMessage {
    KeystoneMigrationMessage {
        id: id.to_string(),
        redacted_pczt: redacted_pczt.to_vec(),
        // Any value that cannot fit in u32 is already far above the per-round
        // limit and will be rejected by the partitioner.
        expected_signature_count: u32::try_from(expected_signature_count).unwrap_or(u32::MAX),
    }
}

pub(crate) struct KeystoneMigrationSigningRequest {
    pub request_id: String,
    pub messages: Vec<KeystoneMigrationMessage>,
    pub signing_batch_limit: u32,
}

/// One signed message in the compact "signatures-only" response: the produced
/// spend-authorization signatures for the request message `id`, correlated to
/// the wallet's held proofs-PCZT for that id. Replaces the old full-signed-PCZT
/// payload; the wallet re-applies these via [`super::pczt::apply_sigs_and_extract`].
pub(crate) struct KeystoneSignedMigrationMessage {
    pub id: String,
    pub sigs: Vec<pczt::roles::signer::SpendAuthSignature>,
}

pub(crate) struct KeystoneMigrationProofStatus {
    pub ready_count: u32,
    pub total_count: u32,
    pub is_ready: bool,
    pub is_failed: bool,
    pub message: Option<String>,
}

const SHIELDING_THRESHOLD_ZATOSHI: u64 = 100_000;
const MIGRATION_ORCHARD_ACTION_COUNT: usize = 2;
const MIGRATION_IRONWOOD_ACTION_COUNT: usize = 1;
static ACTIVE_IRONWOOD_MIGRATIONS: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();
static KEYSTONE_DENOMINATION_REQUESTS: OnceLock<Mutex<HashMap<String, StoredDenominationPczt>>> =
    OnceLock::new();
static KEYSTONE_MIGRATION_REQUESTS: OnceLock<Mutex<HashMap<String, StoredMigrationPcztBatch>>> =
    OnceLock::new();
static KEYSTONE_SINGLE_QR_MIGRATION_REQUESTS: OnceLock<
    Mutex<HashMap<String, StoredSingleQrMigrationPczt>>,
> = OnceLock::new();
static KEYSTONE_IMMEDIATE_MIGRATION_REQUESTS: OnceLock<
    Mutex<HashMap<String, StoredImmediateMigrationPczt>>,
> = OnceLock::new();

pub(super) struct RetainAllNotes;

impl<NoteRef> NoteRetention<NoteRef> for RetainAllNotes {
    fn should_retain_sapling(&self, _: &ReceivedNote<NoteRef, sapling_crypto::Note>) -> bool {
        true
    }

    fn should_retain_orchard(&self, _: &ReceivedNote<NoteRef, orchard::note::Note>) -> bool {
        true
    }

    fn should_retain_ironwood(&self, _: &ReceivedNote<NoteRef, orchard::note::Note>) -> bool {
        true
    }
}

/// The fee is fixed when the proposal is created. Input selection, change and
/// transaction building must all use that same policy snapshot.
#[derive(Debug, Copy, Clone, PartialEq, Eq)]
pub(in crate::wallet) struct ConservativeZip317FeeRule {
    marginal_fee: u64,
}

impl ConservativeZip317FeeRule {
    pub(in crate::wallet) fn for_target<P: Parameters>(network: &P, target: BlockHeight) -> Self {
        Self {
            marginal_fee: crate::wallet::fees::marginal_fee(network, target),
        }
    }

    fn primitive(self) -> PrimitiveZip317FeeRule {
        PrimitiveZip317FeeRule::standard()
            .with_marginal_fee(Zatoshis::const_from_u64(self.marginal_fee))
    }
}

pub(crate) fn fee_policy_target(db_path: &str, network: WalletNetwork) -> Result<u32, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    wallet_target_height(&db)?
        .map(|height| u32::from(BlockHeight::from(height)))
        .ok_or_else(|| "Wallet must sync before estimating fees".to_string())
}

pub(in crate::wallet) type WalletFeeRule = ConservativeZip317FeeRule;

impl FeeRule for ConservativeZip317FeeRule {
    type Error = <PrimitiveZip317FeeRule as FeeRule>::Error;

    #[allow(clippy::too_many_arguments)]
    fn fee_required<P: consensus::Parameters>(
        &self,
        params: &P,
        target_height: zcash_protocol::consensus::BlockHeight,
        transparent_input_sizes: impl IntoIterator<Item = TransparentInputSize>,
        transparent_output_sizes: impl IntoIterator<Item = usize>,
        sapling_input_count: usize,
        sapling_output_count: usize,
        orchard_action_count: usize,
        ironwood: zcash_primitives::transaction::fees::IronwoodFeeInputs,
    ) -> Result<Zatoshis, Self::Error> {
        let transparent_input_sizes = transparent_input_sizes.into_iter().map(|size| match size {
            TransparentInputSize::Known(size) => {
                TransparentInputSize::Known(size.max(P2PKH_STANDARD_INPUT_SIZE))
            }
            TransparentInputSize::Unknown(outpoint) => TransparentInputSize::Unknown(outpoint),
        });

        self.primitive().fee_required(
            params,
            target_height,
            transparent_input_sizes,
            transparent_output_sizes,
            sapling_input_count,
            sapling_output_count,
            orchard_action_count,
            ironwood,
        )
    }
}

impl Zip317FeeRule for ConservativeZip317FeeRule {
    fn marginal_fee(&self) -> Zatoshis {
        self.primitive().marginal_fee()
    }

    fn grace_actions(&self) -> usize {
        self.primitive().grace_actions()
    }
}

pub(super) fn canonical_migration_fee_zatoshi(
    network: WalletNetwork,
    target_height: u32,
) -> Result<u64, String> {
    ConservativeZip317FeeRule::for_target(&network, BlockHeight::from_u32(target_height))
        .fee_required(
            &network,
            BlockHeight::from_u32(target_height),
            std::iter::empty::<TransparentInputSize>(),
            std::iter::empty::<usize>(),
            0,
            0,
            MIGRATION_ORCHARD_ACTION_COUNT,
            zcash_primitives::transaction::fees::IronwoodFeeInputs::without_payloads(
                MIGRATION_IRONWOOD_ACTION_COUNT,
            ),
        )
        .map(u64::from)
        .map_err(|e| format!("Calculate canonical migration fee: {e}"))
}

/// Prior releases signed the same three-action migration shape at 5,000
/// zatoshis/action even on NU7. Preserve those signatures; only new construction
/// must use the current canonical fee. Other fee amounts remain invalid.
pub(super) fn stored_migration_fee_is_supported(
    network: WalletNetwork,
    target_height: u32,
    fee_zatoshi: u64,
) -> Result<bool, String> {
    let canonical = canonical_migration_fee_zatoshi(network, target_height)?;
    let legacy = (MIGRATION_ORCHARD_ACTION_COUNT + MIGRATION_IRONWOOD_ACTION_COUNT) as u64
        * crate::wallet::fees::LEGACY_MARGINAL_FEE;
    Ok(fee_zatoshi == canonical || fee_zatoshi == legacy)
}

fn pending_migration_policy_rebuild_message(
    db_path: &str,
    network: WalletNetwork,
    run_id: &str,
    chain_tip_height: u32,
) -> Result<Option<String>, String> {
    // Signed parts keep the policy of their own target, even after the tip moves.
    let stale_fee_count =
        super::migration::noncanonical_unconfirmed_fee_count(db_path, run_id, network)?;
    // Old-branch parts held for an upgrade wait for the stop, even when they
    // already need signatures. Repricing them first would retire the run as a
    // generic fee failure before the scan can report stopped_by_upgrade.
    let stale_fee_count = if stale_fee_count == 0
        && !super::migration::network_upgrade_holds_broadcasts(
            db_path,
            network,
            run_id,
            chain_tip_height,
        )? {
        super::migration::resigning_parts_with_changed_fee_count(
            db_path,
            run_id,
            network,
            chain_tip_height,
        )?
    } else {
        stale_fee_count
    };
    if stale_fee_count > 0 {
        return Ok(Some(format!(
            "{stale_fee_count} migration transaction(s) use an outdated canonical fee. Review and approve a fresh schedule for the remaining Orchard balance."
        )));
    }

    let externally_spent =
        super::migration::scheduled_inputs_spent_by_mined_transactions(db_path, run_id)?;
    if !externally_spent.is_empty() {
        return Ok(Some(format!(
            "{} scheduled migration input(s) were spent outside this run. Review and approve a revised schedule for the remaining Orchard balance.",
            externally_spent.len()
        )));
    }
    Ok(None)
}

/// Persist accepted-but-unstored migration txs, reconcile confirmations, then
/// evaluate fee/input policy rebuild. Store must run before retirement so a
/// lightwalletd-accepted tx is recorded locally before the run goes terminal
/// and note locks are released. If store retry still leaves gaps, return Err so
/// callers cannot fall through to rebuild/expiry.
fn retry_store_then_pending_migration_policy_rebuild_message(
    db_path: &str,
    network: WalletNetwork,
    run_id: &str,
    chain_tip_height: u32,
    pending_password: &[u8],
    pending_salt_base64: &str,
) -> Result<Option<String>, String> {
    let _stored = retry_store_broadcasted_migration_txs_missing_local(
        db_path,
        network,
        run_id,
        pending_password,
        pending_salt_base64,
    )?;
    super::migration::reconcile_run_pending_confirmations(db_path, run_id)?;
    let still_missing = super::migration::broadcasted_pending_txs_missing_local_identity(
        db_path,
        run_id,
        pending_password,
        pending_salt_base64,
    )?
    .len();
    if still_missing > 0 {
        return Err(format!(
            "{still_missing} accepted migration transaction(s) are still missing from local wallet storage. Vizor will retry until local state is recorded."
        ));
    }
    pending_migration_policy_rebuild_message(db_path, network, run_id, chain_tip_height)
}

pub(crate) fn propose_send(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    to_address: &str,
    amount_zatoshi: u64,
    memo_str: Option<&str>,
) -> Result<ProposalResult, WalletFailure> {
    #[cfg(feature = "bonsai-regtest")]
    let _pq_network = crate::wallet::network::enter_pq_network(network);
    #[cfg(feature = "bonsai-regtest")]
    if super::bonsai::should_route(db_path, network, account_uuid, to_address)? {
        if memo_str.is_some_and(|m| !m.is_empty()) {
            return Err("Quantum-Safe recipients do not support memos".into());
        }
        return super::bonsai::propose(
            db_path,
            account_uuid,
            to_address,
            amount_zatoshi,
            send_flow_id,
        );
    }
    propose_send_for_purpose(
        db_path,
        network,
        account_uuid,
        send_flow_id,
        to_address,
        amount_zatoshi,
        memo_str,
        SendPurpose::Ordinary,
    )
    .map_err(Into::into)
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn propose_send_for_purpose(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    to_address: &str,
    amount_zatoshi: u64,
    memo_str: Option<&str>,
    purpose: SendPurpose,
) -> Result<ProposalResult, String> {
    propose_send_with_request(
        db_path,
        network,
        account_uuid,
        send_flow_id,
        SendRequest::Single {
            to_address,
            amount_zatoshi,
            memo_str,
        },
        purpose,
    )
    .map_err(String::from)
}

/// Proposes a swap deposit from Ironwood notes whose change carries refund key
/// `refund_index`'s recovery memo, so the memo is in the funding transaction and shares
/// its input locks (see `verify_refund_funding_proposal`).
pub(crate) fn propose_send_with_swap_refund(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    to_address: &str,
    amount_zatoshi: u64,
    refund_index: u64,
) -> Result<ProposalResult, String> {
    propose_send_with_request(
        db_path,
        network,
        account_uuid,
        send_flow_id,
        SendRequest::SwapFunding {
            to_address,
            amount_zatoshi,
            refund_index: Some(refund_index),
        },
        SendPurpose::Ordinary,
    )
    .map_err(String::from)
}

/// The fee [`propose_send_with_swap_refund`] would pay, from Ironwood notes alone. A
/// refund memo's content does not change the fee, so this needs no recorded refund
/// quote and also sizes a swap before one exists.
pub(crate) fn estimate_fee_with_swap_refund(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to_address: &str,
    amount_zatoshi: u64,
) -> Result<u64, String> {
    estimate_fee_with_request(
        db_path,
        network,
        account_uuid,
        SendRequest::SwapFunding {
            to_address,
            amount_zatoshi,
            refund_index: None,
        },
    )
    .map_err(String::from)
}

pub(crate) fn propose_payment_link_batch(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    payments: &[(String, u64)],
) -> Result<ProposalResult, WalletFailure> {
    propose_send_with_request(
        db_path,
        network,
        account_uuid,
        send_flow_id,
        SendRequest::PaymentLinkBatch(payments),
        SendPurpose::Ordinary,
    )
}

fn propose_send_with_request(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    request: SendRequest<'_>,
    purpose: SendPurpose,
) -> Result<ProposalResult, WalletFailure> {
    use zcash_protocol::{PoolType, ShieldedPool as SP};

    if send_flow_id.is_empty() {
        return Err("Send flow id is required".to_string().into());
    }
    if let Some((account, to_address, amount_zatoshi, memo)) =
        request.from_new_keys(db_path, network, account_uuid)?
    {
        return super::key_switch::propose_payment(
            db_path,
            network,
            account,
            send_flow_id,
            to_address,
            amount_zatoshi,
            memo,
        );
    }

    with_wallet_db_write_lock("send.propose_send", || {
        super::proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let account_id = parse_account_uuid(account_uuid)?;
        let (proposal, stored_tx_version) = propose_request(
            &db,
            db_path,
            network,
            account_uuid,
            account_id,
            request,
            purpose,
            "creating a send",
        )?;

        let limits = super::tx_limits::tx_limits_for_account(&db, account_id)?;
        let _step_byte_estimates =
            super::tx_limits::validate_proposal_limits(&proposal, network, limits)?;

        let needs_sapling = proposal
            .steps()
            .iter()
            .any(|step| step.involves(PoolType::Shielded(SP::Sapling)));

        let fee: u64 = proposal
            .steps()
            .iter()
            .map(|step| u64::from(step.balance().fee_required()))
            .sum();

        let id = lock_and_store_proposal(
            &mut db,
            db_path,
            network,
            account_id,
            send_flow_id,
            proposal,
            stored_tx_version,
            purpose.ovk_policy(),
        )?;

        Ok(ProposalResult {
            proposal_id: id,
            needs_sapling_params: needs_sapling,
            fee_zatoshi: fee,
        })
    })
}

#[allow(clippy::too_many_arguments)]
pub(super) fn lock_and_store_proposal(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account_id: AccountUuid,
    send_flow_id: &str,
    proposal: Proposal<WalletFeeRule, ReceivedNoteId>,
    stored_tx_version: Option<TxVersion>,
    ovk_policy: StoredOvkPolicy,
) -> Result<u64, String> {
    ensure_send_outside_upgrade_edge(&network, BlockHeight::from(proposal.min_target_height()))?;
    let input_refs = proposal_input_refs(&proposal);
    let lock_expiry_height =
        send_proposal_lock_expiry(&network, BlockHeight::from(proposal.min_target_height()));
    let (id, _) = super::reserve_proposal_inputs(
        db,
        db_path,
        network,
        input_refs,
        lock_expiry_height,
        send_flow_id,
    )?;
    let mut store = PROPOSAL_STORE
        .lock()
        .map_err(|e| format!("Lock proposal store: {e}"))?;
    store.proposals.insert(
        id,
        StoredProposal {
            proposal_id: id,
            proposal,
            proposed_tx_version: stored_tx_version,
            network,
            account_id,
            send_flow_id: send_flow_id.to_string(),
            ovk_policy,
        },
    );
    Ok(id)
}

/// Estimate the fee for a transfer without storing the proposal.
/// Used for validation only — does not consume resources in
/// `PROPOSAL_STORE`.
pub fn estimate_fee(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to_address: &str,
    amount_zatoshi: u64,
    memo_str: Option<&str>,
) -> Result<u64, WalletFailure> {
    #[cfg(feature = "bonsai-regtest")]
    let _pq_network = crate::wallet::network::enter_pq_network(network);
    #[cfg(feature = "bonsai-regtest")]
    if super::bonsai::should_route(db_path, network, account_uuid, to_address)? {
        if memo_str.is_some_and(|m| !m.is_empty()) {
            return Err("Quantum-Safe recipients do not support memos".into());
        }
        return super::bonsai::quote(db_path, account_uuid, to_address, Some(amount_zatoshi))
            .map(|(_, fee)| fee);
    }
    estimate_shielded_fee(
        db_path,
        network,
        account_uuid,
        to_address,
        amount_zatoshi,
        memo_str,
    )
    .map_err(Into::into)
}

/// Single-payment fee using the same shielded inputs as propose_send_for_purpose.
pub(crate) fn estimate_shielded_fee(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to_address: &str,
    amount_zatoshi: u64,
    memo_str: Option<&str>,
) -> Result<u64, WalletFailure> {
    estimate_fee_with_request(
        db_path,
        network,
        account_uuid,
        SendRequest::Single {
            to_address,
            amount_zatoshi,
            memo_str,
        },
    )
}

pub fn estimate_payment_link_batch_fee(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    payments: &[(String, u64)],
) -> Result<u64, WalletFailure> {
    estimate_fee_with_request(
        db_path,
        network,
        account_uuid,
        SendRequest::PaymentLinkBatch(payments),
    )
}

fn estimate_fee_with_request(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    request: SendRequest<'_>,
) -> Result<u64, WalletFailure> {
    if let Some((account, to_address, amount_zatoshi, _)) =
        request.from_new_keys(db_path, network, account_uuid)?
    {
        return super::key_switch::estimate_payment_fee(
            db_path,
            network,
            account,
            to_address,
            amount_zatoshi,
        );
    }
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let (proposal, _) = propose_request(
        &db,
        db_path,
        network,
        account_uuid,
        account_id,
        request,
        SendPurpose::Ordinary,
        "estimating a send fee",
    )?;
    Ok(proposal_fee_zatoshi(&proposal))
}

/// What an ordinary send pays: one recipient, or one shielded payment per
/// card of a Gift Card batch.
#[derive(Clone, Copy)]
enum SendRequest<'a> {
    /// A swap deposit whose change carries the recovery memo of refund key
    /// `refund_index`, or a placeholder memo for an estimate before the quote.
    SwapFunding {
        to_address: &'a str,
        amount_zatoshi: u64,
        refund_index: Option<u64>,
    },
    Single {
        to_address: &'a str,
        amount_zatoshi: u64,
        memo_str: Option<&'a str>,
    },
    PaymentLinkBatch(&'a [(String, u64)]),
}

impl<'a> SendRequest<'a> {
    /// The payment to make from the account's new keys: the account, recipient, amount and
    /// memo. `None` before NU9.
    fn from_new_keys(
        self,
        db_path: &str,
        network: WalletNetwork,
        account_uuid: &str,
    ) -> Result<Option<(AccountUuid, &'a str, u64, Option<&'a str>)>, String> {
        let account = parse_account_uuid(account_uuid)?;
        if !super::key_switch::pays_from_new_keys(db_path, network)? {
            return Ok(None);
        }
        match self {
            Self::Single {
                to_address,
                amount_zatoshi,
                memo_str,
            } => Ok(Some((account, to_address, amount_zatoshi, memo_str))),
            Self::SwapFunding { .. } => Err("Your new keys can't fund a swap yet".into()),
            Self::PaymentLinkBatch(_) => Err(format!(
                "{PAYMENT_LINK_BATCH_REJECTION_PREFIX}can't be funded from your new keys yet."
            )),
        }
    }

    fn build(self) -> Result<TransactionRequest, String> {
        match self {
            Self::SwapFunding {
                to_address,
                amount_zatoshi,
                ..
            } => build_send_request(to_address, amount_zatoshi, None),
            Self::Single {
                to_address,
                amount_zatoshi,
                memo_str,
            } => build_send_request(to_address, amount_zatoshi, memo_str),
            Self::PaymentLinkBatch(payments) => build_payment_link_batch_request(payments),
        }
    }

    /// The notes this request may spend. Swap funding spends only Ironwood notes,
    /// because its change carries the refund memo and must stay in Ironwood (see
    /// `verify_refund_funding_proposal`). A shortfall is [`SWAP_FUNDING_NEEDS_IRONWOOD`].
    fn spend_policy(self, orchard_reserved_for_migration: bool) -> SpendPolicy {
        match self {
            Self::SwapFunding { .. } => SpendPolicy::shielded_pools(vec![ShieldedPool::Ironwood])
                .with_note_selection(NoteSelection::PreferConsolidation),
            Self::Single { .. } | Self::PaymentLinkBatch(_) => {
                ordinary_send_spend_policy(orchard_reserved_for_migration)
            }
        }
    }
}

/// Starts the error for a swap deposit that Ironwood notes alone cannot fund. Dart's
/// swap failure policy matches it and asks the user to move funds to Ironwood.
const SWAP_FUNDING_NEEDS_IRONWOOD: &str = "Swap funding needs Ironwood funds";

/// Shared proposal step of [`propose_send`] and [`estimate_fee`]: pass 1 plus
/// the [`propose_with_note_version_downgrade`] pass 2, so the displayed
/// estimate equals the stored proposal's fee. Gift Card batches are also held
/// to one funding transaction and their signer's limits here, so a quote is
/// rejected exactly when the proposal would be.
#[allow(clippy::too_many_arguments)]
fn propose_request(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    account_id: AccountUuid,
    request: SendRequest<'_>,
    purpose: SendPurpose,
    context: &str,
) -> Result<(Proposal<WalletFeeRule, ReceivedNoteId>, Option<TxVersion>), WalletFailure> {
    if purpose == SendPurpose::PaymentLinkClaim {
        if let Some(source) = gift_card_input::CardInput::load(db, db_path, account_id)? {
            let proposal = source.propose(network, request.build()?)?;
            return Ok((proposal, Some(TxVersion::V6)));
        }
    }
    let proposed_tx_version = proposed_tx_version_for_wallet_db(db, network, context)?;
    if matches!(request, SendRequest::SwapFunding { .. }) {
        crate::wallet::one_time_ivk::require_private_swap_account(db, account_id)?;
    }
    let transaction_request = request.build()?;
    let change_memo = match request {
        SendRequest::SwapFunding {
            refund_index: None, ..
        } => Some(
            MemoBytes::from_bytes(&zakura_one_time_ivk::swap::RefundMemo::new(0).encode())
                .map_err(|e| e.to_string())?,
        ),
        SendRequest::SwapFunding {
            to_address,
            refund_index: Some(refund_index),
            ..
        } => Some(
            db.refund_funding_memo(account_id, refund_index, to_address)
                .map_err(|e| e.to_string())?,
        ),
        _ => None,
    };
    let migration_locks = super::migration::locked_migration_note_refs(db_path, account_uuid)?;
    let orchard_reserved_for_migration = orchard_is_reserved(db, db_path, account_uuid, network)?;
    let limits = super::tx_limits::tx_limits_for_account(db, account_id)?;
    let spend_policy = request.spend_policy(orchard_reserved_for_migration);
    let propose = |transaction_request: TransactionRequest, tx_version: Option<TxVersion>| {
        let proposal = propose_send_with_reserved_notes(
            db,
            network,
            account_id,
            transaction_request,
            &BTreeSet::new(),
            &migration_locks,
            &spend_policy,
            tx_version,
            purpose.confirmations_policy(),
            change_memo.clone(),
        )?;
        // Keep payment and recovery record atomic. TEX/multi-step proposals must
        // not silently move the marker into a different transaction.
        if let (SendRequest::SwapFunding { to_address, .. }, Some(memo)) = (request, &change_memo) {
            verify_refund_funding_proposal(&proposal, memo, to_address)
                .map_err(|e| e.to_string())?;
        }
        Ok(proposal)
    };
    let pass1_proposal =
        propose(transaction_request.clone(), proposed_tx_version).map_err(|error: String| {
            // The selector can hit the platform limit before a batch exists
            // for the Vault budget check. Keep the same split-group advice.
            if matches!(request, SendRequest::PaymentLinkBatch(_))
                && limits.hardware_signer == Some(crate::wallet::keys::HardwareSignerKind::Vault)
                && error.starts_with(super::tx_limits::TX_LIMIT_EXCEEDED_PREFIX)
            {
                vault_batch_too_large()
            } else {
                WalletFailure::from(error)
            }
        })?;
    let (proposal, tx_version) =
        propose_with_note_version_downgrade(pass1_proposal, proposed_tx_version, |tx_version| {
            propose(transaction_request, tx_version)
        });

    let signer = db
        .get_account(account_id)
        .map_err(|e| e.to_string())?
        .and_then(|account| crate::wallet::keys::hardware_signer_kind(account.source()));
    if let SendRequest::PaymentLinkBatch(_) = request {
        validate_payment_link_batch_proposal(&proposal, network, signer)?;
    } else if signer == Some(crate::wallet::keys::HardwareSignerKind::Vault) {
        validate_vault_ordinary_send(network, &proposal, db, account_id)?;
    }

    let _step_byte_estimates =
        super::tx_limits::validate_proposal_limits(&proposal, network, limits)?;

    Ok((proposal, tx_version))
}

/// Estimate the maximum recipient amount for the current destination and memo.
///
/// This uses librustzcash's max-spend proposal path instead of subtracting a
/// guessed fee from the aggregate balance. That keeps note selection, ZIP-317
/// fees, recipient pool choice, and ZIP-315 confirmation policy aligned with
/// the actual send flow.
pub(crate) fn estimate_send_max(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to_address: &str,
    memo_str: Option<&str>,
) -> Result<SendMaxEstimateResult, WalletFailure> {
    #[cfg(feature = "bonsai-regtest")]
    let _pq_network = crate::wallet::network::enter_pq_network(network);
    #[cfg(feature = "bonsai-regtest")]
    if super::bonsai::should_route(db_path, network, account_uuid, to_address)? {
        if memo_str.is_some_and(|m| !m.is_empty()) {
            return Err("Quantum-Safe recipients do not support memos".into());
        }
        return super::bonsai::quote(db_path, account_uuid, to_address, None).map(
            |(amount_zatoshi, fee_zatoshi)| SendMaxEstimateResult {
                amount_zatoshi,
                fee_zatoshi,
                needs_sapling_params: false,
            },
        );
    }
    estimate_send_max_for_purpose(
        db_path,
        network,
        account_uuid,
        to_address,
        memo_str,
        SendPurpose::Ordinary,
    )
}

pub(crate) fn estimate_send_max_for_purpose(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to_address: &str,
    memo_str: Option<&str>,
    purpose: SendPurpose,
) -> Result<SendMaxEstimateResult, WalletFailure> {
    let account_id = parse_account_uuid(account_uuid)?;
    if super::key_switch::pays_from_new_keys(db_path, network)? {
        return super::key_switch::estimate_largest_payment(
            db_path, network, account_id, to_address,
        );
    }
    let mut db = open_wallet_db_for_read(db_path, network)?;
    if purpose == SendPurpose::PaymentLinkClaim {
        if let Some(source) = gift_card_input::CardInput::load(&db, db_path, account_id)? {
            return Ok(source.estimate_max(network, to_address, memo_str)?);
        }
    }
    // librustzcash's max-spend proposal path no longer takes a proposed tx
    // version: the version (and its fee shape) is decided when the PCZT is
    // created, so the quote stays aligned with what `propose_send` can build.
    let orchard_reserved_for_migration = orchard_is_reserved(&db, db_path, account_uuid, network)?;
    let spend_pools = ordinary_send_spend_pools(orchard_reserved_for_migration);
    let proposal = build_send_max_proposal(
        &mut db,
        network,
        account_id,
        to_address,
        memo_str,
        &spend_pools,
        purpose.confirmations_policy(),
    )?;
    let limits = super::tx_limits::tx_limits_for_account(&db, account_id)?;
    let _step_byte_estimates =
        super::tx_limits::validate_proposal_limits(&proposal, network, limits)?;
    let quote = summarize_send_max_proposal(&proposal)?;

    // `propose_send` adds a change output that the quote does not count, so
    // hold the quote to the pass-1 proposal that `propose_send` makes for it.
    let proposed_tx_version =
        proposed_tx_version_for_wallet_db(&db, network, "estimating send-max")?;
    let migration_locks = super::migration::locked_migration_note_refs(db_path, account_uuid)?;
    let spend_policy = ordinary_send_spend_policy(orchard_reserved_for_migration);
    realizable_send_max(quote, |amount_zatoshi| {
        let proposed = select_send_proposal(
            &db,
            network,
            account_id,
            build_send_request(to_address, amount_zatoshi, memo_str)?,
            &BTreeSet::new(),
            &migration_locks,
            &spend_policy,
            proposed_tx_version,
            purpose.confirmations_policy(),
            None,
        )?;
        if let Ok(ref candidate_proposal) = proposed {
            let _step_byte_estimates =
                super::tx_limits::validate_proposal_limits(candidate_proposal, network, limits)?;
        }
        send_max_attempt(proposed)
    })
    .map_err(Into::into)
}

/// The selector's answer to a send-max amount: the estimate of the proposal,
/// or the zatoshis that the selected notes fall short by.
fn send_max_attempt<DbErrT, SelectorErrT, FeeErrT, NoteRef>(
    proposed: Result<
        Proposal<WalletFeeRule, NoteRef>,
        InputSelectorError<DbErrT, SelectorErrT, FeeErrT, NoteRef>,
    >,
) -> Result<Result<SendMaxEstimateResult, u64>, String>
where
    InputSelectorError<DbErrT, SelectorErrT, FeeErrT, NoteRef>: std::fmt::Display,
{
    match proposed {
        Ok(proposal) => Ok(Ok(summarize_send_max_proposal(&proposal)?)),
        Err(InputSelectorError::InsufficientFunds {
            available,
            required,
        }) => Ok(Err(u64::from(required).saturating_sub(u64::from(available)))),
        Err(e) => Err(format!("Propose max failed: {e}")),
    }
}

/// How many amounts [`realizable_send_max`] tries.
const SEND_MAX_QUOTE_ATTEMPTS: usize = 4;

/// Lowers a send-max `quote` until the send flow's selector accepts it, as
/// `CardInput::estimate_max` does for Gift Cards.
///
/// The quote counts no change output, but the change strategy always adds a
/// zero-valued one. From NU6.3 the Orchard builder gives it an action of its
/// own, so a quote that spends two or more legacy Orchard notes is one action
/// short. A quote that the selector accepts is returned unchanged.
fn realizable_send_max(
    quote: SendMaxEstimateResult,
    mut propose: impl FnMut(u64) -> Result<Result<SendMaxEstimateResult, u64>, String>,
) -> Result<SendMaxEstimateResult, String> {
    let mut amount_zatoshi = quote.amount_zatoshi;
    for _ in 0..SEND_MAX_QUOTE_ATTEMPTS {
        match propose(amount_zatoshi)? {
            Ok(_) if amount_zatoshi == quote.amount_zatoshi => return Ok(quote),
            Ok(estimate) => return Ok(estimate),
            Err(shortfall) if shortfall == 0 || shortfall >= amount_zatoshi => break,
            Err(shortfall) => amount_zatoshi -= shortfall,
        }
    }
    Err("Insufficient shielded balance to cover fee".to_string())
}

/// Dry-run the transparent shielding proposal path without creating or
/// broadcasting a transaction. This is used to decide whether the home screen
/// should offer the Shield Balance action.
pub(crate) fn get_shield_transparent_status(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<ShieldTransparentStatus, String> {
    let shielding_threshold = shielding_threshold()?;
    let mut db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;

    if !sync_engine::ledger_discovery::is_ready(db_path, network, account_id)? {
        return Ok(ShieldTransparentStatus {
            can_shield: false,
            fee_zatoshi: 0,
            shielded_zatoshi: 0,
            reason: "Ledger transparent recovery is incomplete".into(),
            catching_up: false,
        });
    }

    match quote_shielding(&mut db, db_path, network, account_id, shielding_threshold) {
        Ok((shielded_zatoshi, fee_zatoshi)) => Ok(ShieldTransparentStatus {
            can_shield: true,
            fee_zatoshi,
            shielded_zatoshi,
            reason: String::new(),
            catching_up: false,
        }),
        Err(reason) => Ok(ShieldTransparentStatus {
            can_shield: reason.code == Some(FailureCode::HardwareShieldingAfterNu9),
            fee_zatoshi: 0,
            shielded_zatoshi: 0,
            catching_up: reason.message == SHIELD_COINS_UNCHECKED,
            reason: reason.message,
        }),
    }
}

/// What shielding the account's transparent funds moves now, and its fee.
fn quote_shielding(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    threshold: Zatoshis,
) -> Result<(u64, u64), WalletFailure> {
    #[cfg(feature = "bonsai-regtest")]
    {
        let _pq_network = crate::wallet::network::enter_pq_network(network);
        let quote = shield::quote_transparent(db, db_path, network, account)?;
        if let Some(quote) = quote {
            return Ok(quote);
        }
    }
    let (proposal, _) = build_shielding_proposal(db, db_path, network, account, threshold)?;
    Ok((
        proposal_shielded_zatoshi(&proposal),
        proposal_fee_zatoshi(&proposal),
    ))
}

/// Local-only progress for a Ledger shielding session. Errors remain errors:
/// discovery/DB/proposal failures must never be interpreted as completion.
#[derive(Debug)]
pub(crate) struct LedgerShieldingProgress {
    pub input_count: u32,
    pub input_limit: u32,
    pub below_threshold: bool,
}

/// Reads the account's shielding progress after [`await_shieldable_coins`].
/// Coins that still wait for a check are an error, never none left.
pub(crate) async fn get_ledger_shielding_progress(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<LedgerShieldingProgress, WalletFailure> {
    await_shieldable_coins(db_path, network, account_uuid).await;
    let mut db = open_wallet_db_for_read(db_path, network)?;
    let id = parse_account_uuid(account_uuid)?;
    if !sync_engine::ledger_discovery::is_ready(db_path, network, id)? {
        return Err("Ledger transparent recovery is incomplete".into());
    }
    let progress = ledger_shielding_progress(&mut db, db_path, network, id)?;
    if progress.input_count == 0 && has_unchecked_coins(db_path, network, account_uuid)? {
        return Err(SHIELD_COINS_UNCHECKED.into());
    }
    Ok(progress)
}

fn ledger_shielding_progress(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    id: AccountUuid,
) -> Result<LedgerShieldingProgress, WalletFailure> {
    let account = db
        .get_account(id)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    if crate::wallet::keys::hardware_signer_kind(account.source())
        != Some(crate::wallet::keys::HardwareSignerKind::Ledger)
    {
        return Err("Shielding rounds require a Ledger account".into());
    }
    let tip = db
        .chain_height()
        .map_err(|e| e.to_string())?
        .ok_or("Wallet must sync before shielding")?;
    let balances = transparent_shielding_balances(db, db_path, network, id, (tip + 1).into())?;
    let mut progress = LedgerShieldingProgress {
        input_count: 0,
        input_limit: crate::wallet::ledger::limits::MAX_TRANSPARENT_INPUTS as u32,
        below_threshold: false,
    };
    if !balances
        .values()
        .any(|(_, balance)| balance.spendable_value() > Zatoshis::ZERO)
    {
        return Ok(progress);
    }
    let (addresses, _) = select_shielding_sources(balances, Zatoshis::ZERO)?;
    let outputs = shielding_outputs(db, &addresses)?;
    progress.input_count =
        u32::try_from(outputs.len()).map_err(|_| "Too many transparent inputs")?;
    if outputs.is_empty() {
        return Ok(progress);
    }
    let round_value = outputs
        .iter()
        .take(crate::wallet::ledger::limits::MAX_TRANSPARENT_INPUTS)
        .try_fold(Zatoshis::ZERO, |sum, output| sum + output.txout().value())
        .ok_or("Ledger shielding value overflow")?;
    progress.below_threshold = round_value < shielding_threshold()?;
    if !progress.below_threshold {
        // Use the real planner to detect fee, anchor and policy failures.
        build_shielding_proposal(db, db_path, network, id, shielding_threshold()?)?;
    }
    Ok(progress)
}

// Only read the wallet target for a pending public upgrade. The wallet can
// be ahead of the server, or advance again before we take the write lock.
fn shielding_precedes_upgrade(
    db_path: &str,
    network: WalletNetwork,
    pending: sync_engine::PendingUpgrade,
) -> bool {
    let target = open_wallet_db_for_read(db_path, network).and_then(|db| wallet_target_height(&db));
    let Ok(Some(target)) = target else {
        return false;
    };
    let target = BlockHeight::from(target);
    shielding_expiry_for_proposal(&network, target, pending.tip_height).is_ok_and(|expiry| {
        pending.allows(consensus::BranchId::for_height(&network, target), expiry)
    })
}

/// Shielding and software consolidation both resolve the branch before
/// building their proposal under the wallet write lock.
pub(super) async fn resolve_internal_transfer_network(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
) -> Result<sync_engine::ResolvedSendNetwork, sync_engine::SyncError> {
    sync_engine::resolve_send_network(lightwalletd_url, network, |pending| {
        shielding_precedes_upgrade(db_path, network, pending)
    })
    .await
}

pub(super) fn checked_internal_transfer_expiry(
    resolved: sync_engine::ResolvedSendNetwork,
    min_target: BlockHeight,
) -> Result<BlockHeight, String> {
    let expiry = shielding_expiry_for_proposal(&resolved.network, min_target, resolved.tip_height)?;
    if let Some(pending) = resolved.skipped_pending {
        if !pending.allows(
            consensus::BranchId::for_height(&resolved.network, min_target),
            expiry,
        ) {
            return Err(network_upgrade::SEND_HOLD_MESSAGE.to_string());
        }
    }
    resolved.checked_expiry(min_target, expiry)
}

/// Whether the account holds a mined transparent coin that a shield leaves out
/// only because it has not been observed unspent through the latest block.
fn has_unchecked_coins(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<bool, String> {
    if sync_engine::enhancement::transparent_ledger_mode_for(db_path, network)
        != TransparentLedgerMode::Public
    {
        return Ok(false);
    }
    let mut db = open_wallet_db_for_read(db_path, network)?;
    let account = parse_account_uuid(account_uuid)?;
    let Some(tip) = db.chain_height().map_err(|e| e.to_string())? else {
        return Ok(false);
    };
    let addresses: Vec<TransparentAddress> = db
        .get_transparent_receivers(account, true, true)
        .map_err(|e| e.to_string())?
        .into_keys()
        .collect();
    let mut mined_coins = |checked_only| {
        db.set_public_input_freshness(checked_only);
        db.get_spendable_transparent_outputs_for_addresses(
            &addresses,
            (tip + 1).into(),
            ConfirmationsPolicy::MIN,
            CoinbaseFilter::AllTransparentOutputs,
            LockFilter::Policy(&LockedInputPolicy::default()),
        )
        .map(|coins| coins.iter().filter(|c| c.mined_height().is_some()).count())
        .map_err(|e| e.to_string())
    };
    Ok(mined_coins(true)? < mined_coins(false)?)
}

/// Waits up to [`CATCH_UP_WAIT`] for a sync to check every coin, as when the
/// user taps Shield just after a block lands: building sooner could fail, or
/// shield less than the amount shown. After that the build uses the coins that
/// are checked, or reports why it can't. Holds no lock, so a sync can write.
pub(crate) async fn await_shieldable_coins(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) {
    let deadline = Instant::now() + CATCH_UP_WAIT;
    while Instant::now() < deadline
        && has_unchecked_coins(db_path, network, account_uuid).unwrap_or(false)
    {
        tokio::time::sleep(CATCH_UP_POLL).await;
    }
}

/// Store a one-step shield under the same reservation as ordinary Vault sends.
pub(crate) async fn propose_vault_shield(
    db_path: &str,
    network: WalletNetwork,
    uuid: &str,
    flow: &str,
) -> Result<u64, WalletFailure> {
    use crate::wallet::{
        keys,
        signer_capability::{self, SignerCapability},
    };
    await_shieldable_coins(db_path, network, uuid).await;
    with_wallet_db_write_lock("send.propose_vault_shield", || {
        super::proposal_locks::require_active_session()?;
        if flow.trim().is_empty()
            || keys::get_verified_vault_signing_account(db_path, network, uuid)?.is_none()
        {
            return Err("Expected a Vault account and signing flow".into());
        }
        signer_capability::require(
            Some(keys::HardwareSignerKind::Vault),
            SignerCapability::TransparentShielding,
        )?;
        let mut db = open_wallet_db(db_path, network)?;
        let account_id = parse_account_uuid(uuid)?;
        let (shield, _) = build_shielding_proposal(
            &mut db,
            db_path,
            network,
            account_id,
            shielding_threshold()?,
        )?;
        let step = &shield.steps().head;
        if shield.steps().len() != 1
            || !step.is_shielding()
            || step.shielded_inputs().is_some()
            || !(1..=vault_protocol::MAX_ACTION_SIGNATURES)
                .contains(&step.transparent_inputs().len())
        {
            return Err("Unsupported Vault shielding input count".into());
        }
        let target = shield.min_target_height();
        let height = BlockHeight::from(target);
        ensure_send_outside_upgrade_edge(&network, height)?;
        // Shield proposals use Infallible for note IDs. Keep their (possibly
        // absent) anchor while converting to the store's ReceivedNoteId.
        let step = zcash_client_backend::proposal::Step::from_parts(
            &[],
            step.transaction_request().clone(),
            step.payment_pools().clone(),
            step.transparent_inputs().to_vec(),
            None,
            step.anchor_height(),
            vec![],
            step.balance().clone(),
            true,
            network.is_nu_active(consensus::NetworkUpgrade::Nu6_3, height),
        )
        .map_err(|e| format!("Vault shield step: {e}"))?;
        let proposal = Proposal::multi_step(
            shield.fee_rule().clone(),
            target,
            shield.confirmations_policy(),
            nonempty::NonEmpty::singleton(step),
        )
        .map_err(|e| format!("Vault shield proposal: {e}"))?;
        let (id, _) = super::reserve_proposal_inputs(
            &mut db,
            db_path,
            network,
            proposal_input_refs(&proposal),
            send_proposal_lock_expiry(&network, height),
            flow,
        )?;
        PROPOSAL_STORE
            .lock()
            .map_err(|e| format!("Lock proposal store: {e}"))?
            .proposals
            .insert(
                id,
                StoredProposal {
                    proposal_id: id,
                    proposal,
                    proposed_tx_version: proposed_tx_version_for_send(network, target),
                    network,
                    account_id,
                    send_flow_id: flow.to_string(),
                    ovk_policy: StoredOvkPolicy::Sender,
                },
            );
        Ok(id)
    })
}

/// Create a height-appropriate transparent-shielding PCZT for hardware accounts.
pub(crate) async fn create_shield_transparent_pczt(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
) -> Result<ShieldTransparentPcztResult, WalletFailure> {
    await_shieldable_coins(db_path, network, account_uuid).await;
    let resolved = resolve_internal_transfer_network(db_path, lightwalletd_url, network)
        .await
        .map_err(|e| format!("Read live chain tip before shielding PCZT: {e}"))?;
    resolved
        .payment
        .require_device_support()
        .map_err(|e| e.to_string())?;
    create_shield_transparent_pczt_for_live_context(
        db_path,
        network,
        account_uuid,
        send_flow_id,
        Some(resolved),
    )
}

#[cfg(test)]
fn create_shield_transparent_pczt_for_live_tip(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    live_tip: Option<u32>,
) -> Result<ShieldTransparentPcztResult, WalletFailure> {
    create_shield_transparent_pczt_for_live_context(
        db_path,
        network,
        account_uuid,
        send_flow_id,
        live_tip.map(|tip_height| sync_engine::ResolvedSendNetwork {
            payment: consensus::BranchId::for_height(&network, tip_height.saturating_add(1).into())
                .into(),
            network: crate::wallet::network::RuntimeNetwork::from_base(network),
            tip_height,
            skipped_pending: None,
        }),
    )
}

fn create_shield_transparent_pczt_for_live_context(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    resolved: Option<sync_engine::ResolvedSendNetwork>,
) -> Result<ShieldTransparentPcztResult, WalletFailure> {
    use zcash_client_backend::data_api::wallet::create_pczt_from_proposal as zcb_create_pczt;

    let shielding_threshold = shielding_threshold()?;
    let mut reservation = None;
    let result = with_wallet_db_write_lock("send.create_shield_transparent_pczt", || {
        super::proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let account_id = parse_account_uuid(account_uuid)?;
        if !sync_engine::ledger_discovery::is_ready(db_path, network, account_id)? {
            return Err("Ledger transparent recovery is incomplete".into());
        }
        let (proposal, _) =
            build_shielding_proposal(&mut db, db_path, network, account_id, shielding_threshold)?;
        let limits = super::tx_limits::tx_limits_for_account(&db, account_id)?;
        let _step_byte_estimates =
            super::tx_limits::validate_proposal_limits(&proposal, network, limits)?;
        let fee_zatoshi = proposal_fee_zatoshi(&proposal);
        let shielded_zatoshi = proposal_shielded_zatoshi(&proposal);

        // The version-less creator pins V5; shielding must request V6
        // explicitly once NU6.3 is active so the shielded output lands in the
        // Ironwood pool (the fork derived this from the target height). Use
        // the proposal's own target height rather than the synced-wallet
        // probe: the shielding flow works from the chain tip alone.
        let ironwood_active_at_target = network.is_nu_active(
            consensus::NetworkUpgrade::Nu6_3,
            BlockHeight::from(proposal.min_target_height()),
        );
        let proposed_tx_version =
            proposed_tx_version_for_send(network, proposal.min_target_height());
        // The transaction version rides on the proposal. Expiry is raised to
        // at least the live-tip policy computed before entering the DB lock.
        let proposal = proposal.with_proposed_version(proposed_tx_version);
        let runtime_network = resolved.map_or_else(
            || crate::wallet::network::RuntimeNetwork::from_base(network),
            |live| live.network,
        );
        let expiry_height = resolved
            .map(|live| {
                checked_internal_transfer_expiry(live, BlockHeight::from(proposal.min_target_height()))
            })
            .transpose()?;
        let lock_expiry = expiry_height.unwrap_or_else(|| {
            send_proposal_lock_expiry(
                &runtime_network,
                BlockHeight::from(proposal.min_target_height()),
            )
        });
        let inputs = proposal
            .steps()
            .iter()
            .flat_map(|step| step.transparent_inputs().iter())
            .map(|utxo| {
                OutputRef::new(
                    TxId::from_bytes(*utxo.outpoint().hash()),
                    PoolType::TRANSPARENT,
                    utxo.outpoint().n(),
                )
            })
            .collect();
        let (proposal_id, owner) = super::reserve_proposal_inputs(
            &mut db,
            db_path,
            network,
            inputs,
            lock_expiry,
            send_flow_id,
        )?;
        reservation = Some(proposal_id);
        let pczt = zcb_create_pczt::<_, _, Infallible, _, Infallible, _>(
            &mut db,
            &runtime_network,
            account_id,
            OvkPolicy::Sender,
            &proposal,
            expiry_height,
            BundlePadding::DEFAULT,
        )
        .map_err(|e| format!("Create shielding PCZT failed: {e}"))?;
        let pczt_bytes = super::proposal_locks::bind_pczt(pczt, owner)
            .serialize()
            .map_err(|e| format!("Serialize shielding PCZT: {e:?}"))?;
        ensure_transparent_shielding_pczt_targets_expected_pool(
            &pczt_bytes,
            ironwood_active_at_target,
        )?;

        Ok(ShieldTransparentPcztResult {
            proposal_id,
            pczt_bytes,
            fee_zatoshi,
            shielded_zatoshi,
            needs_sapling_params: false,
        })
    });
    if result.is_err() {
        if let Some(id) = reservation {
            super::finish_stored_proposal(id, send_flow_id, true)
                .map_err(|e| format!("Shield PCZT failed; input cleanup failed: {e}"))?;
        }
    }
    result
}

/// Shield spendable transparent funds for a software account to its
/// internal shielded address. This is intentionally a one-shot API:
/// unlike normal sends there is no confirmation screen, proposal ID,
/// or hardware-wallet branch.
pub(crate) async fn shield_transparent_balance<F>(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    load_seed: F,
) -> Result<ShieldTransparentResult, WalletFailure>
where
    F: FnOnce() -> Result<SecretVec<u8>, String>,
{
    let shielding_threshold = shielding_threshold()?;
    await_shieldable_coins(db_path, network, account_uuid).await;
    #[cfg(feature = "bonsai-regtest")]
    if shield::has_nu9(network) {
        let account = parse_account_uuid(account_uuid)?;
        let db = open_wallet_db_for_read(db_path, network)?;
        if shield::shields_transparent(&db, network, account)? {
            drop(db);
            let _pq_network = crate::wallet::network::enter_pq_network(network);
            let seed = load_seed()?;
            let made =
                shield::shield_transparent(db_path, lightwalletd_url, network, account, seed);
            let (txid, shielded, fee) = made.await?;
            let sent = [txid];
            let sent =
                broadcast_created_transactions(db_path, lightwalletd_url, network, &sent, "shield");
            return Ok(sent.await.into_shield_transparent_result(fee, shielded));
        }
    }
    let resolved = resolve_internal_transfer_network(db_path, lightwalletd_url, network)
        .await
        .map_err(|e| format!("Read live chain tip before shielding: {e}"))?;
    let runtime_network = resolved.network;

    let seed = load_seed()?;

    let (txids, fee_zatoshi, shielded_zatoshi) = with_wallet_db_write_lock(
        "send.shield_transparent_balance.create_transactions",
        move || {
            let mut db = open_wallet_db(db_path, network)?;
            let account_id = parse_account_uuid(account_uuid)?;
            let account = db
                .get_account(account_id)
                .map_err(|e| format!("{e}"))?
                .ok_or("Account not found")?;

            let (proposal, _) = build_shielding_proposal(
                &mut db,
                db_path,
                network,
                account_id,
                shielding_threshold,
            )?;
            let limits = super::tx_limits::tx_limits_for_account(&db, account_id)?;
            let _step_byte_estimates =
                super::tx_limits::validate_proposal_limits(&proposal, network, limits)?;
            let proposal = proposal.with_tx_limits(Some(limits.backend));
            let fee_zatoshi = proposal_fee_zatoshi(&proposal);
            let shielded_zatoshi = proposal_shielded_zatoshi(&proposal);

            let expiry_height = checked_internal_transfer_expiry(
                resolved,
                BlockHeight::from(proposal.min_target_height()),
            )?;
            let zip32_index = account
                .source()
                .key_derivation()
                .ok_or("No key derivation")?
                .account_index();
            let usk = UnifiedSpendingKey::from_seed(&network, seed.expose_secret(), zip32_index)
                .map_err(|e| format!("USK derivation failed: {e:?}"))?;
            drop(seed);

            let spend_prover = NoOpSpendProver;
            let output_prover = NoOpOutputProver;

            let txids =
                create_proposed_transactions_on_branch::<_, _, Infallible, _, Infallible, _>(
                    &mut db,
                    &runtime_network,
                    resolved.payment,
                    &spend_prover,
                    &output_prover,
                    &wallet::SpendingKeys::from_unified_spending_key(usk),
                    OvkPolicy::Sender,
                    &proposal,
                    Some(expiry_height),
                )
                .map_err(|e| format!("Create shielding TX failed: {e}"))?;

            Ok::<_, String>((txids, fee_zatoshi, shielded_zatoshi))
        },
    )?;

    let txids: Vec<TxId> = txids.iter().cloned().collect();
    Ok(
        broadcast_created_transactions(db_path, lightwalletd_url, network, &txids, "shield")
            .await
            .into_shield_transparent_result(fee_zatoshi, shielded_zatoshi),
    )
}

/// Execute a previously proposed transfer, then broadcast to the
/// network.
///
/// PQ execution exclusively claims its request before seed access and can
/// retry a pre-signing tip race. Ordinary proposals are removed from `PROPOSAL_STORE`
/// before any fallible work, mirroring `create_pczt_from_proposal`
/// in `sync/pczt.rs`. A second call with the same id returns
/// "Proposal not found".
pub async fn execute_proposal_with_seed_loader<F>(
    db_path: &str,
    lightwalletd_url: &str,
    proposal_id: u64,
    send_flow_id: &str,
    load_seed: F,
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<ExecuteProposalResult, WalletFailure>
where
    F: FnOnce(WalletNetwork, AccountUuid) -> Result<SecretVec<u8>, String>,
{
    #[cfg(feature = "bonsai-regtest")]
    if let Some(claim) = super::bonsai::claim_execution(db_path, proposal_id, send_flow_id)? {
        return claim
            .execute(lightwalletd_url, load_seed)
            .await
            .map_err(Into::into);
    }
    if let Some(transfer) = super::key_switch::claim(proposal_id, send_flow_id)? {
        return transfer
            .execute(db_path, lightwalletd_url, proposal_id, load_seed)
            .await;
    }
    let stored = consume_stored_proposal(
        proposal_id,
        send_flow_id,
        "Proposal not found (expired or already executed)",
    )?;
    execute_stored_proposal(
        db_path,
        lightwalletd_url,
        stored,
        load_seed,
        spend_params_path,
        output_params_path,
    )
    .await
}

async fn execute_stored_proposal<F>(
    db_path: &str,
    lightwalletd_url: &str,
    stored: StoredProposal,
    load_seed: F,
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<ExecuteProposalResult, WalletFailure>
where
    F: FnOnce(WalletNetwork, AccountUuid) -> Result<SecretVec<u8>, String>,
{
    let network = stored.network;
    let proposal_id = stored.proposal_id;
    let send_flow_id = stored.send_flow_id.clone();
    let proposal_lock = match stored_proposal_lock(proposal_id, &send_flow_id) {
        Ok(proposal_lock) => proposal_lock,
        Err(error) => {
            return match finish_stored_proposal(proposal_id, &send_flow_id, true) {
                Ok(()) => Err(error.into()),
                Err(cleanup_error) => Err(format!(
                    "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                )
                .into()),
            };
        }
    };
    if proposal_lock.db_path != db_path {
        let error = "Proposal belongs to a different wallet database".to_string();
        return match finish_stored_proposal(proposal_id, &send_flow_id, true) {
            Ok(()) => Err(error.into()),
            Err(cleanup_error) => Err(format!(
                "{error}; additionally failed to release proposal inputs: {cleanup_error}"
            )
            .into()),
        };
    }

    let min_target_height = BlockHeight::from(stored.proposal.min_target_height());
    let live_send =
        match live_send_context(lightwalletd_url, network, &stored.proposal, false).await {
            Ok(live_send) => live_send,
            Err(error) => {
                return match finish_stored_proposal(proposal_id, &send_flow_id, true) {
                    Ok(()) => Err(error),
                    Err(cleanup_error) => Err(WalletFailure {
                        message: format!(
                        "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                    ),
                        ..error
                    }),
                };
            }
        };
    let runtime_network = live_send.network;
    let live_expiry_height = live_send.expiry_height;

    // A cancellation while the tip was in flight retires the capability before
    // the loader may read secrets. The DB-lock check below still protects the
    // interval between this check and transaction creation.
    let seed = match stored_proposal_lock(proposal_id, &send_flow_id).and_then(|current_lock| {
        if current_lock.owner != proposal_lock.owner
            || current_lock.db_path != proposal_lock.db_path
            || current_lock.network != proposal_lock.network
        {
            return Err("Send proposal input lock changed while refreshing chain tip".into());
        }
        load_seed(network, stored.account_id)
    }) {
        Ok(seed) => seed,
        Err(error) => {
            return match finish_stored_proposal(proposal_id, &send_flow_id, true) {
                Ok(()) => Err(error.into()),
                Err(cleanup_error) => Err(format!(
                    "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                )
                .into()),
            };
        }
    };

    // Scope DB writes and signing material so they are dropped before network I/O (broadcast).
    let send_flow_id_for_create = send_flow_id.clone();
    let create_result =
        with_wallet_db_write_lock("send.execute_proposal.create_transactions", move || {
            // The live-tip request above yields to Dart. A concurrent cancel
            // may have released this proposal while it was in flight, so
            // re-check the process-local capability after acquiring the
            // wallet write lock and before recreating any DB lock.
            let current_lock = stored_proposal_lock(proposal_id, &send_flow_id_for_create)?;
            if current_lock.owner != proposal_lock.owner
                || current_lock.db_path != proposal_lock.db_path
                || current_lock.network != proposal_lock.network
            {
                return Err("Send proposal input lock changed while refreshing chain tip".into());
            }
            let mut db = open_wallet_db(db_path, network)?;
            // The proposal already fixed its anchor; expiry needs only the tip.
            let target_height = wallet_target_height(&db)
                .map_err(|e| format!("Read wallet target height before send: {e}"))?
                .ok_or("Wallet must sync before executing a send proposal")?;
            let current_target_height = BlockHeight::from(target_height);
            if send_proposal_is_expired(&runtime_network, min_target_height, current_target_height)
            {
                return Err(expired_send_proposal_error(
                    &runtime_network,
                    current_target_height,
                    "Send proposal expired; review the payment and create a new proposal",
                ));
            }
            // Reassert ownership while holding the process-wide write lock.
            // If another flow acquired these inputs after this proposal's lock
            // expired, this fails before transaction construction.
            db.lock_outputs(
                &proposal_input_refs(&stored.proposal),
                current_lock.owner,
                live_expiry_height,
            )
            .map_err(|e| format!("Revalidate send proposal input locks: {e:?}"))?;
            super::proposal_locks::update_expiry(db_path, current_lock.owner, live_expiry_height)?;
            let account_id = stored.account_id;
            let ovk_policy = stored.ovk_policy.to_ovk_policy();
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
            // The transaction version rides on the proposal; expiry is pinned
            // to the live chain tip obtained before entering the DB lock.
            let proposal = stored
                .proposal
                .clone()
                .with_proposed_version(stored.proposed_tx_version);
            let limits = super::tx_limits::tx_limits_for_account(&db, account_id)?;
            let _step_byte_estimates =
                super::tx_limits::validate_proposal_limits(&proposal, network, limits)?;
            let proposal = proposal.with_tx_limits(Some(limits.backend));

            let txids = match (spend_params_path, output_params_path) {
                (Some(sp), Some(op)) if !sp.is_empty() && !op.is_empty() => {
                    let prover =
                        LocalTxProver::new(std::path::Path::new(sp), std::path::Path::new(op));
                    create_proposed_transactions_on_branch::<_, _, Infallible, _, Infallible, _>(
                        &mut db,
                        &runtime_network,
                        live_send.payment,
                        &prover,
                        &prover,
                        &wallet::SpendingKeys::from_unified_spending_key(usk),
                        ovk_policy.clone(),
                        &proposal,
                        Some(live_expiry_height),
                    )
                    .map_err(format_create_tx_error)?
                }
                _ => {
                    let spend_prover = NoOpSpendProver;
                    let output_prover = NoOpOutputProver;
                    create_proposed_transactions_on_branch::<_, _, Infallible, _, Infallible, _>(
                        &mut db,
                        &runtime_network,
                        live_send.payment,
                        &spend_prover,
                        &output_prover,
                        &wallet::SpendingKeys::from_unified_spending_key(usk),
                        ovk_policy.clone(),
                        &proposal,
                        Some(live_expiry_height),
                    )
                    .map_err(format_create_tx_error)?
                }
            };
            // USK and derived spending keys dropped here, before broadcast.
            Ok::<_, String>(txids)
        });
    let txids = match create_result {
        Ok(txids) => {
            // Successful wallet storage clears spent-input locks itself.
            if let Err(error) = finish_stored_proposal(proposal_id, &send_flow_id, false) {
                log::warn!(
                    "send: transaction stored but proposal lock bookkeeping failed: {error}"
                );
            }
            txids
        }
        Err(error) => {
            return match finish_stored_proposal(proposal_id, &send_flow_id, true) {
                Ok(()) => Err(error.into()),
                Err(cleanup_error) => Err(format!(
                    "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                )
                .into()),
            };
        }
    };

    let txids: Vec<TxId> = txids.iter().cloned().collect();
    Ok(
        broadcast_created_transactions(db_path, lightwalletd_url, network, &txids, "send")
            .await
            .into_execute_result(),
    )
}

pub(crate) async fn migrate_orchard_to_ironwood(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    seed: SecretVec<u8>,
    pending_password: zeroize::Zeroizing<Vec<u8>>,
    pending_salt_base64: &str,
    approved_schedule: Vec<super::migration::MigrationScheduleEntry>,
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
) -> Result<IronwoodMigrationResult, String> {
    let migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;

    let active_run = super::migration::active_migration_run(db_path, account_uuid, network)?;
    if active_run.is_none()
        && super::migration::migration_reserves_orchard_inputs(db_path, account_uuid, network)?
    {
        return Err("Ironwood migration recovery is still pending".to_string());
    }
    let draft_run = if let Some(run) = active_run {
        if run.phase == super::migration::PHASE_AWAITING_PREPARATION
            || run.phase == super::migration::PHASE_AWAITING_DENOMINATION_SIGNATURE
        {
            Some(run)
        } else {
            match advance_staged_denomination_run(
                db_path,
                lightwalletd_url,
                network,
                account_uuid,
                &run,
                pending_password.as_slice(),
                pending_salt_base64,
                MigrationBroadcastPolicy::FOREGROUND,
            )
            .await?
            {
                StagedDenominationAdvance::Waiting(result) => {
                    drop(seed);
                    drop(migration_guard);
                    return Ok(result);
                }
                StagedDenominationAdvance::Ready => {
                    let chain_tip_height =
                        u32::try_from(super::get_sync_progress(db_path, network)?.chain_tip_height)
                            .map_err(|_| "Migration chain tip exceeds u32".to_string())?;
                    if let Some(message) =
                        retry_store_then_pending_migration_policy_rebuild_message(
                            db_path,
                            network,
                            &run.run_id,
                            chain_tip_height,
                            pending_password.as_slice(),
                            pending_salt_base64,
                        )?
                    {
                        drop(seed);
                        super::migration::retire_run_for_rebuild(
                            db_path,
                            network,
                            &run.run_id,
                            &message,
                        )?;
                        let totals =
                            super::migration::pending_totals_for_run(db_path, &run.run_id)?;
                        let result = migration_result_from_pending_totals(
                            totals,
                            super::migration::PHASE_FAILED_TERMINAL,
                            Some(message),
                            run.target_values_zatoshi.len() as u32,
                            run.target_values_zatoshi.iter().sum(),
                        );
                        drop(migration_guard);
                        return Ok(result);
                    }
                    super::migration::mark_expired_pending_parts_for_resign(
                        db_path,
                        &run.run_id,
                        chain_tip_height,
                    )?;
                    let recoveries =
                        super::migration::pending_parts_needing_resign(db_path, &run.run_id)?;
                    if recoveries.is_empty() {
                        drop(seed);
                    } else {
                        let usk = derive_migration_usk(db_path, network, account_uuid, seed)?;
                        rebuild_expired_software_migration_parts(
                            db_path,
                            network,
                            account_uuid,
                            &run.run_id,
                            chain_tip_height,
                            recoveries,
                            &usk,
                            pending_password.as_slice(),
                            pending_salt_base64,
                        )?;
                    }
                    if super::migration::signed_child_pczt_count(db_path, &run.run_id)? > 0 {
                        let finalized = finalize_presigned_migration_children(
                            db_path,
                            network,
                            account_uuid,
                            &run.run_id,
                            pending_password.as_slice(),
                            pending_salt_base64,
                            MigrationBroadcastPolicy::FOREGROUND,
                        )?;
                        if finalized == 0 {
                            let result = prepared_notes_not_spendable_result(
                                run.target_values_zatoshi.len() as u32,
                                run.target_values_zatoshi.iter().sum(),
                            );
                            drop(migration_guard);
                            return Ok(result);
                        }
                    }
                    let result = broadcast_due_scheduled_migration_txs(
                        db_path,
                        lightwalletd_url,
                        network,
                        &run.run_id,
                        pending_password.as_slice(),
                        pending_salt_base64,
                        run.target_values_zatoshi.len() as u32,
                        run.target_values_zatoshi.iter().sum(),
                        MigrationBroadcastPolicy::FOREGROUND,
                    )
                    .await;
                    drop(migration_guard);
                    return result.map(|advance| advance.result);
                }
            }
        }
    } else {
        None
    };
    super::migration::ensure_migration_can_start_at_wallet_tip(db_path, network)?;
    if let Some(run) = &draft_run {
        super::migration::refresh_draft_schedule_for_upgrade(
            db_path,
            &run.run_id,
            network,
            &approved_schedule,
        )?;
    }

    let signing_schedule = match &draft_run {
        Some(run) => super::migration::approved_schedule_for_run(db_path, &run.run_id)?,
        None => approved_schedule.clone(),
    };
    let (preparation_policy_for_build, migration_policy_for_build) = match &draft_run {
        Some(run) => (
            super::migration::preparation_timing_policy_for_run(db_path, &run.run_id)?,
            super::migration::timing_policy_for_run(db_path, &run.run_id, network)?,
        ),
        None => (
            preparation_timing_policy,
            super::migration::configured_timing_policy(network),
        ),
    };
    ensure_first_part_precedes_upgrade_hold(
        db_path,
        network,
        account_uuid,
        preparation_policy_for_build,
        &signing_schedule,
    )?;
    let target_values_zatoshi =
        migration_target_values_for_request(draft_run.as_ref(), Some(&signing_schedule))?;
    let prepared = with_wallet_db_write_lock("send.migration.create_denominations", move || {
        prepare_software_migration_run(
            db_path,
            network,
            account_uuid,
            seed,
            &signing_schedule,
            target_values_zatoshi.as_deref(),
            preparation_policy_for_build,
            migration_policy_for_build,
        )
    })?;

    let Some(prepared) = prepared else {
        return Err(
            "Create migration denominations failed: insufficient spendable Orchard funds"
                .to_string(),
        );
    };

    let PreparedSoftwareMigrationRun {
        plan,
        prepared_refs,
        denomination_stages,
        signed_children,
        fee_zatoshi,
        total_migratable_zatoshi,
    } = prepared;
    let prepared_count = u32::try_from(prepared_refs.len())
        .map_err(|_| "Migration output count exceeds u32".to_string())?;
    let has_denomination_stages = !denomination_stages.is_empty();
    let run_id = if let Some(draft) = draft_run {
        super::migration::finalize_private_migration_draft(
            db_path,
            &draft.run_id,
            account_uuid,
            network,
            &plan,
            &prepared_refs,
            signed_children,
            denomination_stages,
            pending_password.as_slice(),
            pending_salt_base64,
        )?;
        draft.run_id
    } else {
        super::migration::create_run_with_staged_denominations_and_signed_children(
            db_path,
            account_uuid,
            network,
            &plan,
            &prepared_refs,
            signed_children,
            denomination_stages,
            Some(&approved_schedule),
            preparation_timing_policy,
            pending_password.as_slice(),
            pending_salt_base64,
        )?
    };

    if !has_denomination_stages {
        let finalized = finalize_presigned_migration_children(
            db_path,
            network,
            account_uuid,
            &run_id,
            pending_password.as_slice(),
            pending_salt_base64,
            MigrationBroadcastPolicy::FOREGROUND,
        )?;
        if finalized == 0 {
            drop(migration_guard);
            return Ok(prepared_notes_not_spendable_result(
                prepared_count,
                total_migratable_zatoshi,
            ));
        }
        let result = broadcast_due_scheduled_migration_txs(
            db_path,
            lightwalletd_url,
            network,
            &run_id,
            pending_password.as_slice(),
            pending_salt_base64,
            prepared_count,
            total_migratable_zatoshi,
            MigrationBroadcastPolicy::FOREGROUND,
        )
        .await;
        drop(migration_guard);
        return result.map(|advance| advance.result);
    }

    let Some(broadcast) = broadcast_pending_denomination_stages(
        db_path,
        lightwalletd_url,
        network,
        &run_id,
        pending_password.as_slice(),
        pending_salt_base64,
        MigrationBroadcastPolicy::FOREGROUND,
    )
    .await?
    else {
        return Err(
            "Migration denomination split has no broadcastable root transaction".to_string(),
        );
    };
    drop(migration_guard);

    Ok(migration_result_from_split_broadcast(
        broadcast,
        prepared_count,
        fee_zatoshi,
        total_migratable_zatoshi,
    ))
}

fn build_orchard_migration_immediate_pczt(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    approved_plan: OrchardMigrationImmediatePlan,
) -> Result<BuiltImmediateMigration, String> {
    let (
        base_pczt,
        target_height,
        orchard_spend_action_indices,
        fee_zatoshi,
        migrated_zatoshi,
        input_lock_owner,
        locked_outputs,
    ) = with_wallet_db_write_lock("send.immediate_migration.build", || {
        let mut db = open_wallet_db(db_path, network)?;
        let account_id = parse_account_uuid(account_uuid)?;
        let account = db
            .get_account(account_id)
            .map_err(|e| format!("{e}"))?
            .ok_or("Account not found")?;
        let ufvk = account
            .ufvk()
            .ok_or("Account cannot create an Immediate migration")?;
        let account_derivation = account.source().key_derivation();
        let orchard_fvk = ufvk
            .orchard()
            .cloned()
            .ok_or("Orchard viewing key not available")?;
        let recipient = orchard_fvk.address_at(0u32, orchard::keys::Scope::Internal);
        let internal_ovk = Some(orchard_fvk.to_ovk(orchard::keys::Scope::Internal));
        let (target_height, anchor_height) = db
            .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
            .map_err(|e| format!("Failed to read anchor height: {e}"))?
            .ok_or("Wallet must sync before migrating")?;
        let signed_target_height = u32::from(BlockHeight::from(target_height));
        // Held like scheduled parts: sent this close to an upgrade, it could
        // miss the last old-branch block and keep its inputs spent for weeks.
        network_upgrade::ensure_migration_can_start(&network, signed_target_height)?;
        let (plan, orchard_notes) = immediate_migration_batch(
            &db, network, account_id, target_height, anchor_height,
        )?
        .ok_or("No spendable Orchard notes are available for Immediate migration")?;
        if plan != approved_plan {
            return Err(
                "Immediate migration plan changed. Review the updated amount and fee.".to_string(),
            );
        }
        let locked_outputs = orchard_notes
            .iter()
            .map(|note| {
                OutputRef::new(
                    *note.txid(),
                    PoolType::Shielded(ShieldedPool::Orchard),
                    note.output_index() as u32,
                )
            })
            .collect::<Vec<_>>();
        let (orchard_anchor, orchard_inputs) =
            migration_orchard_witnesses(&mut db, network, anchor_height, &orchard_notes)?;
        let fee_rule =
            ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target_height));
        let make_builder = |amount: Zatoshis| {
            let mut builder = migration_child_builder(
                network,
                BlockHeight::from(target_height),
                BlockHeight::from(target_height),
                orchard_anchor,
            )?;
            for (note, merkle_path) in &orchard_inputs {
                builder
                    .add_orchard_spend::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                        orchard_fvk.clone(),
                        *note,
                        merkle_path.clone(),
                    )
                    .map_err(|e| format!("Add Immediate Orchard spend failed: {e}"))?;
            }
            builder
                .add_ironwood_output::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                    internal_ovk.clone(),
                    recipient,
                    amount,
                    MemoBytes::empty(),
                )
                .map_err(|e| format!("Add Immediate Ironwood output failed: {e}"))?;
            Ok::<_, String>(builder)
        };
        let minimum = Zatoshis::from_u64(MIN_IRONWOOD_MIGRATION_OUTPUT_ZATOSHI)
            .map_err(|_| "Bad Immediate migration minimum output")?;
        let fee = make_builder(minimum)?
            .get_fee(&fee_rule)
            .map_err(|e| format!("Estimate Immediate migration fee failed: {e}"))?;
        if u64::from(fee) != plan.fee_zatoshi {
            return Err("Immediate migration fee changed while building".to_string());
        }
        let amount = Zatoshis::from_u64(plan.migrated_zatoshi)
            .map_err(|_| "Bad Immediate migration output amount")?;
        let built = pczt_from_build_result(
            make_builder(amount)?
                .build_for_pczt(voting_crypto_deps::rand::rngs::OsRng, &fee_rule)
                .map_err(|e| format!("Build Immediate migration PCZT failed: {e}"))?,
            network,
            account_derivation,
            orchard_inputs.len(),
            0,
        )?;
        let input_lock_owner = LockOwner::random(&mut voting_crypto_deps::rand::rngs::OsRng);
        let lock_expiry_height =
            immediate_migration_lock_expiry(network, BlockHeight::from(target_height))?;
        // Persist the owner and output references before taking the DB locks,
        // exactly like ephemeral send-proposal locks. A Keystone Immediate
        // migration holds this lock across a QR signing session; if the
        // process dies before completion, the next process must release these
        // inputs instead of leaving them locked until the ZIP 318 canonical
        // expiry (weeks away).
        super::proposal_locks::persist(
            db_path,
            input_lock_owner,
            &locked_outputs,
            lock_expiry_height,
        )?;
        if let Err(error) = db.lock_outputs(&locked_outputs, input_lock_owner, lock_expiry_height) {
            let cleanup = super::proposal_locks::remove(db_path, input_lock_owner);
            return Err(match cleanup {
                Ok(()) => format!("Lock Immediate migration inputs: {error:?}"),
                Err(cleanup_error) => format!(
                    "Lock Immediate migration inputs: {error:?}; \
                     also failed to remove recovery rows: {cleanup_error}"
                ),
            });
        }
        Ok::<_, String>((
            built.bytes,
            signed_target_height,
            built.orchard_spend_action_indices,
            plan.fee_zatoshi,
            plan.migrated_zatoshi,
            input_lock_owner,
            locked_outputs,
        ))
    })?;
    Ok(BuiltImmediateMigration {
        base_pczt,
        target_height,
        orchard_spend_action_indices,
        fee_zatoshi,
        migrated_zatoshi,
        input_lock: ImmediateMigrationInputLock::new(
            db_path,
            network,
            input_lock_owner,
            locked_outputs,
        ),
    })
}

/// Performs the user-selected Immediate migration as one foreground
/// Orchard-to-Ironwood transaction. Unlike the privacy migration this does
/// not create denomination stages, a migration run, or scheduled children.
pub(crate) async fn migrate_orchard_to_ironwood_immediately(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    seed: SecretVec<u8>,
    approved_plan: OrchardMigrationImmediatePlan,
) -> Result<IronwoodMigrationResult, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    if super::migration::migration_reserves_orchard_inputs(db_path, account_uuid, network)? {
        return Err("An Ironwood migration is already in progress for this account".to_string());
    }
    let BuiltImmediateMigration {
        base_pczt,
        target_height,
        orchard_spend_action_indices,
        fee_zatoshi,
        migrated_zatoshi,
        mut input_lock,
    } = build_orchard_migration_immediate_pczt(db_path, network, account_uuid, approved_plan)?;
    let usk = derive_migration_usk(db_path, network, account_uuid, seed)?;
    let signed =
        sign_orchard_migration_pczt_with_usk(&base_pczt, &orchard_spend_action_indices, &usk)?;
    let sigs = super::pczt::extract_required_compact_sigs_from_signed_pczt(&base_pczt, &signed)?;
    super::pczt::preflight_orchard_spend_auth_signatures(&base_pczt, &sigs)?;
    let proofed = super::pczt::add_proofs_to_pczt(&base_pczt, None, None)?;
    let extracted = super::pczt::apply_sigs_and_extract(&proofed, &sigs, None, None)?;
    // The build judged the hold at the wallet's tip, which can trail the
    // server's. Dropping the input lock on refusal releases the inputs.
    if upgrade_holds_transaction_at_live_tip(db_path, lightwalletd_url, network, target_height)
        .await?
    {
        return Err(network_upgrade::START_HOLD_MESSAGE.to_string());
    }
    let mut client = crate::wallet::sync_engine::open_isolated_lwd_channel(lightwalletd_url)
        .await
        .map_err(|e| format!("Connect to lightwalletd for Immediate migration failed: {e}"))?;
    // From this point a cancelled future or terminated process cannot prove
    // that lightwalletd rejected the transaction. Persist the conservative
    // restart policy before starting SendTransaction.
    input_lock.mark_broadcast_started()?;
    let response = match crate::wallet::sync_engine::send_transaction_with_status(
        &mut client,
        &extracted.raw_tx,
    )
    .await
    {
        Ok(response) => response,
        // A gRPC status after SendTransaction starts is ambiguous: the server
        // may have accepted and relayed the transaction before the response
        // was lost. Preserve the transaction locally, or retain the generic
        // input lock when local storage also fails. Only an explicit
        // SendResponse rejection below is a definite failure.
        Err(status) => {
            let storage_message = match decrypt_and_store_migration_tx(
                db_path,
                network,
                &extracted.raw_tx,
            ) {
                Ok(()) => {
                    if let Err(error) = input_lock.release() {
                        log::warn!(
                            "Immediate migration stored after ambiguous broadcast but input \
                             unlock failed: {error}"
                        );
                    }
                    "The transaction was stored locally and will retry automatically during sync."
                        .to_string()
                }
                Err(error) => {
                    input_lock.retain_until_expiry();
                    format!("Local tracking also failed: {error}")
                }
            };
            return Ok(IronwoodMigrationResult {
                txids: extracted.txid.to_string(),
                status: CreatedBroadcastResult::PENDING_BROADCAST.to_string(),
                broadcasted_count: 0,
                total_count: 1,
                message: Some(format!(
                    "The Immediate migration broadcast response was unavailable ({status}) and \
                     may already be on the network. {storage_message}"
                )),
                fee_zatoshi,
                migrated_zatoshi,
            });
        }
    };
    if let Some(error) = super::broadcast::send_response_rejection_error(&response) {
        return match input_lock.release() {
            Ok(()) => Err(error),
            Err(release_error) => Err(format!(
                "{error}; additionally failed to release Immediate migration inputs: \
                 {release_error}"
            )),
        };
    }
    let storage_error = decrypt_and_store_migration_tx(db_path, network, &extracted.raw_tx).err();
    if storage_error.is_some() {
        input_lock.retain_until_expiry();
    } else if let Err(error) = input_lock.release() {
        log::warn!("Immediate migration stored but input unlock failed: {error}");
    }

    Ok(IronwoodMigrationResult {
        txids: extracted.txid.to_string(),
        status: super::migration::PHASE_BROADCASTING.to_string(),
        broadcasted_count: 1,
        total_count: 1,
        message: storage_error.map(|error| {
            format!(
                "The Immediate migration was accepted, but local tracking failed: {error}. Sync will recover the transaction."
            )
        }),
        fee_zatoshi,
        migrated_zatoshi,
    })
}

fn validate_unbroadcast_migration_recovery_candidates(
    candidates: &[super::migration::UnbroadcastMigrationRecoveryCandidate],
    chain_tip_height: u32,
) -> Result<(), String> {
    for candidate in candidates {
        if candidate.status != "scheduled" {
            return Err(format!(
                "Migration transaction {} was already marked as broadcasted",
                candidate.txid_hex
            ));
        }
        let safe_recovery_height = candidate
            .scheduled_height
            .checked_add(UNBROADCAST_MIGRATION_RECOVERY_SAFETY_BLOCKS)
            .ok_or("Migration recovery safety height overflow")?;
        if chain_tip_height < safe_recovery_height {
            return Err(format!(
                "Migration recovery must wait until block {safe_recovery_height}"
            ));
        }
    }
    Ok(())
}

pub(crate) async fn retire_unbroadcast_orchard_migration(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    expected_run_id: &str,
) -> Result<(), String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    super::migration::backfill_unbroadcast_migration_creation_evidence(
        db_path,
        account_uuid,
        network,
        expected_run_id,
    )?;
    let candidates = super::migration::unbroadcast_migration_recovery_candidates(
        db_path,
        account_uuid,
        network,
        expected_run_id,
    )?;
    let tip_scope = sync_engine::TipRequestScope::capture();
    let transport = sync_engine::open_lwd_transport(lightwalletd_url)
        .await
        .map_err(|e| format!("Open migration recovery endpoint: {e}"))?;
    let mut client = zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient::new(transport.clone());
    let chain_tip = sync_engine::get_latest_block_recorded(
        &mut client,
        lightwalletd_url,
        network,
        tip_scope,
        || false,
    )
    .await
    .map_err(|e| format!("Read migration recovery chain tip: {e}"))?;
    let chain_tip_height =
        u32::try_from(chain_tip.height).map_err(|_| "Migration recovery chain tip exceeds u32")?;
    validate_unbroadcast_migration_recovery_candidates(&candidates, chain_tip_height)?;

    let policy = sync_engine::enhancement::EnhancementPolicy::current(network);
    let mut status_db = super::open_wallet_db_for_read(db_path, network)?;
    policy.configure_db(&mut status_db);
    let gate = sync_engine::TransparentLookupGate::for_wallet(
        policy
            .public_transparent_lookups(&status_db)
            .map_err(|e| e.to_string())?,
        db_path,
        network,
    )
    .map_err(|e| e.to_string())?
    .with_transport(transport);
    let never_exit = || false;
    let public_source =
        sync_engine::enhancement::status::lightwalletd_source(client, gate.clone(), &never_exit);
    let mut reader =
        sync_engine::enhancement::status::reader(db_path, network, &never_exit, public_source);

    let txids = candidates
        .iter()
        .map(|candidate| parse_txid_hex(&candidate.txid_hex))
        .collect::<Result<Vec<_>, _>>()?;
    verify_unbroadcast_migration_txids_absent(
        &mut reader,
        &status_db,
        &gate,
        &candidates,
        &txids,
        chain_tip_height,
    )
    .await?;

    super::migration::retire_run_for_rebuild(
        db_path,
        network,
        expected_run_id,
        "The previous signed migration transactions were absent after their broadcast windows. Rebuilding with a new credential.",
    )
}

/// Confirms every unbroadcast migration transaction is absent before its run
/// is retired. A public observation discloses the txid, so the reader's public
/// source must be gated by `gate` (`status::lightwalletd_source`): a transition
/// withholds the rest, reported as `Cancelled`. `gate` is re-checked after each
/// public observation too, so an absence answered after a transition cannot
/// retire the run; either way the run is left unchanged.
/// Private observations are unaffected.
async fn verify_unbroadcast_migration_txids_absent<P, R>(
    reader: &mut sync_engine::enhancement::status::RoutedStatusReader<P, R>,
    status_db: &super::WalletDatabase,
    gate: &sync_engine::TransparentLookupGate,
    candidates: &[super::migration::UnbroadcastMigrationRecoveryCandidate],
    txids: &[TxId],
    chain_tip_height: u32,
) -> Result<(), String>
where
    P: zakura_pir_client::status::policy::StatusSource,
    R: zakura_pir_client::status::policy::StatusSource,
{
    use zakura_pir_client::status::policy::StatusObservation;
    use zcash_client_backend::data_api::status::{TransactionStatusRead, TransactionStatusWork};
    const WITHHELD: &str = "Migration recovery is unavailable under the private transparent policy; the run is unchanged";
    for (candidate, txid) in candidates.iter().zip(txids) {
        let work = status_db
            .transaction_status_work_for(*txid)
            .map_err(|e| e.to_string())?;
        let public = matches!(work, TransactionStatusWork::Public(_));
        let observation = reader.observe(work, Some(chain_tip_height)).await;
        // An absence answered after a transition must not retire the run.
        if public && !gate.permits().map_err(|e| e.to_string())? {
            return Err(WITHHELD.into());
        }
        match observation {
            Ok(StatusObservation::NotFound) => {}
            Ok(_) => {
                return Err(format!(
                    "Migration transaction {} is present in the mempool or chain",
                    candidate.txid_hex
                ));
            }
            // Recovery never exits early, so only the gate cancels.
            Err(zakura_pir_client::status::policy::StatusError::Cancelled) => {
                return Err(WITHHELD.into());
            }
            Err(zakura_pir_client::status::policy::StatusError::CoverageIncomplete) => {
                return Err("Migration recovery is pending sufficient private status coverage; the run is unchanged".into());
            }
            Err(status) => {
                return Err(format!(
                    "Could not verify migration transaction {}: {status}",
                    candidate.txid_hex
                ));
            }
        }
    }
    Ok(())
}

async fn reconcile_scheduled_migration_txs_before_abandon(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    expected_run_id: &str,
    native_attempted_txids: &[String],
) -> Result<super::migration::StopEvidence, String> {
    let mut chain = LightwalletdStopChain {
        url: lightwalletd_url,
        network,
        client: None,
    };
    reconcile_migration_stop_candidates(
        &mut chain,
        db_path,
        network,
        account_uuid,
        expected_run_id,
        native_attempted_txids,
    )
    .await
}

async fn reconcile_migration_stop_candidates(
    chain: &mut impl MigrationStopChain,
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    expected_run_id: &str,
    native_attempted_txids: &[String],
) -> Result<super::migration::StopEvidence, String> {
    let candidates = super::migration::scheduled_migration_stop_candidates(
        db_path,
        account_uuid,
        network,
        expected_run_id,
    )?;
    let native_attempted_txids = native_attempted_txids
        .iter()
        .map(|txid| txid.to_ascii_lowercase())
        .collect::<HashSet<_>>();
    let has_known_or_legacy_attempt = candidates.iter().any(|candidate| {
        native_attempted_txids.contains(&candidate.txid_hex.to_ascii_lowercase())
            || candidate.attempt_state
                != super::migration::MigrationBroadcastAttemptState::NotAttempted
    });
    // The caller has quiesced native work, while ActiveIronwoodMigration
    // excludes foreground work. A durable "never attempted" marker therefore
    // makes an item safe to discard without any network dependency.
    if !has_known_or_legacy_attempt {
        return Ok(super::migration::StopEvidence::default());
    }

    // Only a legacy row without a durable attempt marker needs the chain tip,
    // to tell whether its broadcast height was reached.
    let needs_chain_tip = candidates.iter().any(|candidate| {
        candidate.attempt_state == super::migration::MigrationBroadcastAttemptState::UnknownLegacy
            && !native_attempted_txids.contains(&candidate.txid_hex.to_ascii_lowercase())
    });
    let chain_tip_height = if needs_chain_tip {
        Some(chain.tip_height().await?)
    } else {
        None
    };

    let attempted_candidates = candidates
        .into_iter()
        .filter(|candidate| {
            migration_stop_candidate_requires_reconciliation(
                candidate,
                native_attempted_txids.contains(&candidate.txid_hex.to_ascii_lowercase()),
                chain_tip_height,
            )
        })
        .collect::<Vec<_>>();
    if attempted_candidates.is_empty() {
        return Ok(super::migration::StopEvidence::default());
    }

    // Stop never asks a server about these transaction IDs: they are the
    // Ironwood migration transactions private mode protects. Local wallet
    // state answers the only question stop has, which is whether abandoning
    // may release an attempted transaction's inputs. See
    // `classify_migration_stop_candidate`.
    let fully_scanned = wallet_fully_scanned_block(db_path, network)?;
    let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
    let chain_tip_height = super::migration::wallet_chain_tip(&conn)?;
    let mut decisions = Vec::with_capacity(attempted_candidates.len());
    for candidate in attempted_candidates {
        let holds_inputs = super::migration::stop_candidate_holds_inputs(
            &conn,
            &candidate.txid_hex,
            candidate.expiry_height,
            chain_tip_height,
        )?;
        match classify_migration_stop_candidate(
            holds_inputs,
            candidate.expiry_height,
            fully_scanned.map(|(height, _)| height),
        ) {
            MigrationStopDisposition::Block if candidate.expiry_height == 0 => {
                return Err(format!(
                    "Migration cannot stop until non-expiring transaction {} is confirmed",
                    candidate.txid_hex
                ));
            }
            MigrationStopDisposition::Block => {
                return Err(format!(
                    "Migration cannot stop until transaction {} is recorded locally or expires at block {}. \
                     Vizor records a submitted transaction after the wallet syncs.",
                    candidate.txid_hex, candidate.expiry_height
                ));
            }
            disposition => decisions.push((candidate, disposition)),
        }
    }

    // A scan proves absence only on the chain lightwalletd serves now. After
    // a reorg the wallet has not synced, the transaction may be mined on a
    // branch the scan never saw. The current chain's hash at the scanned
    // height commits to every block below it. The request names only that
    // height, which sync traffic already reveals.
    let mut evidence = super::migration::StopEvidence::default();
    if let Some((scanned_height, scanned_hash)) = fully_scanned {
        let discards = decisions
            .iter()
            .any(|(_, disposition)| *disposition == MigrationStopDisposition::Discard);
        if discards {
            if chain.block_hash(scanned_height).await? != scanned_hash {
                return Err(
                    "Migration cannot stop until the wallet syncs the current chain. \
                     A chain reorganization replaced blocks it scanned."
                        .to_string(),
                );
            }
            evidence.verified_scan = Some((scanned_height, scanned_hash.0));
        }
    }

    // abandon_run records these as broadcasted inside its own transaction,
    // after rechecking them, so a failed attempt leaves them for the retry.
    evidence.tracked = decisions
        .into_iter()
        .filter(|(_, disposition)| *disposition == MigrationStopDisposition::Tracked)
        .map(|(candidate, _)| super::migration::TrackedStopTransaction {
            kind: candidate.kind,
            txid_hex: candidate.txid_hex,
            expiry_height: candidate.expiry_height,
        })
        .collect();
    Ok(evidence)
}

/// The chain reads migration stop may need. Neither names a transaction.
trait MigrationStopChain {
    async fn tip_height(&mut self) -> Result<u32, String>;
    async fn block_hash(&mut self, height: u32) -> Result<BlockHash, String>;
}

/// Opens lightwalletd only when stop first needs the chain.
struct LightwalletdStopChain<'a> {
    url: &'a str,
    network: WalletNetwork,
    // A retained channel must never be relabelled with a later route's scope.
    client: Option<(
        zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<
            tonic::transport::Channel,
        >,
        sync_engine::TipRequestScope,
    )>,
}

impl LightwalletdStopChain<'_> {
    async fn client(
        &mut self,
    ) -> Result<
        (
            &mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<
                tonic::transport::Channel,
            >,
            sync_engine::TipRequestScope,
        ),
        String,
    >{
        if self.client.is_none() {
            let scope = sync_engine::TipRequestScope::capture();
            let client = sync_engine::open_lwd_channel(self.url)
                .await
                .map_err(|e| format!("Open migration stop reconciliation endpoint: {e}"))?;
            self.client = Some((client, scope));
        }
        let (client, scope) = self.client.as_mut().expect("client initialized above");
        Ok((client, *scope))
    }
}

impl MigrationStopChain for LightwalletdStopChain<'_> {
    async fn tip_height(&mut self) -> Result<u32, String> {
        let (url, network) = (self.url, self.network);
        let (client, scope) = self.client().await?;
        let chain_tip =
            sync_engine::get_latest_block_recorded(client, url, network, scope, || false)
                .await
                .map_err(|e| format!("Read migration stop reconciliation chain tip: {e}"))?;
        u32::try_from(chain_tip.height)
            .map_err(|_| "Migration stop reconciliation chain tip exceeds u32".to_string())
    }

    async fn block_hash(&mut self, height: u32) -> Result<BlockHash, String> {
        let (client, scope) = self.client().await?;
        scope.ensure_current(|| false).map_err(|e| e.to_string())?;
        let result = sync_engine::get_compact_block_hash(client, u64::from(height)).await;
        scope.ensure_current(|| false).map_err(|e| e.to_string())?;
        result.map_err(|e| format!("Read the current chain at scanned height {height}: {e}"))
    }
}

/// The hash the chain lightwalletd serves now has at `height`, read the way
/// migration stop reads it for its same-fork check: a match with a scanned
/// block's hash puts the wallet's scan through `height` on the current chain.
/// The request names only that height.
pub(crate) async fn current_chain_block_hash(
    lightwalletd_url: &str,
    network: WalletNetwork,
    height: u32,
) -> Result<BlockHash, String> {
    let mut chain = LightwalletdStopChain {
        url: lightwalletd_url,
        network,
        client: None,
    };
    chain.block_hash(height).await
}

/// What local wallet state proves about an attempted migration transaction
/// when the user stops its run.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum MigrationStopDisposition {
    /// The wallet's records already treat the transaction's inputs as spent
    /// (see `migration::stop_evidence_holds_inputs`), so abandoning the run
    /// cannot release them early. The abandon transaction rechecks this.
    Tracked,
    /// No local record holds the inputs, and the wallet has fully scanned
    /// through the expiry height without seeing the transaction, so it can
    /// never be mined. This holds only if the scanned blocks are still on the
    /// current chain, which the caller checks.
    Discard,
    /// Neither holds. The transaction may still be accepted and mined, so its
    /// inputs must stay locked.
    Block,
}

/// Decides a stop candidate from local evidence only.
///
/// Migration and denomination-split transactions spend wallet Orchard notes.
/// If one is mined, compact-block scanning matches its nullifiers, so a
/// wallet that has fully scanned through `expiry_height` would already have
/// seen it. After that height it can no longer be mined. Zero is the legacy
/// no-expiry sentinel and never proves this.
fn classify_migration_stop_candidate(
    holds_inputs: bool,
    expiry_height: u32,
    fully_scanned_height: Option<u32>,
) -> MigrationStopDisposition {
    if holds_inputs {
        MigrationStopDisposition::Tracked
    } else if expiry_height > 0
        && fully_scanned_height.is_some_and(|scanned| scanned >= expiry_height)
    {
        MigrationStopDisposition::Discard
    } else {
        MigrationStopDisposition::Block
    }
}

/// The last block of the contiguous scanned range that starts at the wallet
/// birthday, or `None` when no such range exists.
pub(crate) fn wallet_fully_scanned_block(
    db_path: &str,
    network: WalletNetwork,
) -> Result<Option<(u32, BlockHash)>, String> {
    use zcash_client_backend::data_api::WalletRead;
    let db = super::open_wallet_db_for_read(db_path, network)?;
    Ok(db
        .block_fully_scanned()
        .map_err(|e| format!("Read fully scanned height before migration stop: {e}"))?
        .map(|block| (u32::from(block.block_height()), block.block_hash())))
}

/// `chain_tip_height` is `None` when no legacy row needs it. A legacy row
/// without a tip is then treated as attempted, which fails closed.
fn migration_stop_candidate_requires_reconciliation(
    candidate: &super::migration::MigrationStopCandidate,
    native_attempted: bool,
    chain_tip_height: Option<u32>,
) -> bool {
    native_attempted
        || match candidate.attempt_state {
            super::migration::MigrationBroadcastAttemptState::NotAttempted => false,
            super::migration::MigrationBroadcastAttemptState::Attempted => true,
            super::migration::MigrationBroadcastAttemptState::UnknownLegacy => {
                chain_tip_height.is_none_or(|tip| candidate.broadcast_height <= tip)
            }
        }
}

pub(crate) async fn abandon_orchard_migration(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    expected_run_id: &str,
    native_attempted_txids: &[String],
) -> Result<(), String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    let evidence = reconcile_scheduled_migration_txs_before_abandon(
        db_path,
        lightwalletd_url,
        network,
        account_uuid,
        expected_run_id,
        native_attempted_txids,
    )
    .await?;
    super::migration::abandon_run(db_path, account_uuid, network, expected_run_id, &evidence)?;
    discard_keystone_migration_requests_for_run(account_uuid, network, expected_run_id)
}

async fn prepare_orchard_migration_outbox(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    pending_password: &[u8],
    pending_salt_base64: &str,
) -> Result<IronwoodMigrationResult, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    let Some(run) = super::migration::active_migration_run(db_path, account_uuid, network)? else {
        return Ok(IronwoodMigrationResult {
            txids: String::new(),
            status: super::migration::PHASE_COMPLETE.to_string(),
            broadcasted_count: 0,
            total_count: 0,
            message: None,
            fee_zatoshi: 0,
            migrated_zatoshi: 0,
        });
    };

    match advance_staged_denomination_run(
        db_path,
        lightwalletd_url,
        network,
        account_uuid,
        &run,
        pending_password,
        pending_salt_base64,
        MigrationBroadcastPolicy::FOREGROUND,
    )
    .await?
    {
        StagedDenominationAdvance::Waiting(result) => return Ok(result),
        StagedDenominationAdvance::Ready => {}
    }

    let chain_tip_height =
        u32::try_from(super::get_sync_progress(db_path, network)?.chain_tip_height)
            .map_err(|_| "Migration chain tip exceeds u32".to_string())?;
    if let Some(message) = retry_store_then_pending_migration_policy_rebuild_message(
        db_path,
        network,
        &run.run_id,
        chain_tip_height,
        pending_password,
        pending_salt_base64,
    )? {
        super::migration::retire_run_for_rebuild(db_path, network, &run.run_id, &message)?;
        let totals = super::migration::pending_totals_for_run(db_path, &run.run_id)?;
        return Ok(migration_result_from_pending_totals(
            totals,
            super::migration::PHASE_FAILED_TERMINAL,
            Some(message),
            run.target_values_zatoshi.len() as u32,
            run.target_values_zatoshi.iter().sum(),
        ));
    }
    let expired_count = super::migration::mark_expired_pending_parts_for_resign(
        db_path,
        &run.run_id,
        chain_tip_height,
    )?;
    if expired_count > 0 {
        let totals = super::migration::pending_totals_for_run(db_path, &run.run_id)?;
        return Ok(migration_result_from_pending_totals(
            totals,
            super::migration::PHASE_READY_TO_MIGRATE,
            Some(format!(
                "{expired_count} migration transaction(s) need fresh signatures before outbox export."
            )),
            run.target_values_zatoshi.len() as u32,
            run.target_values_zatoshi.iter().sum(),
        ));
    }

    if super::migration::signed_child_pczt_count(db_path, &run.run_id)? > 0
        && run_may_finalize_presigned_migration_children(&run)
    {
        finalize_presigned_migration_children(
            db_path,
            network,
            account_uuid,
            &run.run_id,
            pending_password,
            pending_salt_base64,
            MigrationBroadcastPolicy::FOREGROUND,
        )?;
    }

    let totals = super::migration::pending_totals_for_run(db_path, &run.run_id)?;
    let status = super::migration::run_phase(db_path, &run.run_id)?;
    let message = if super::migration::signed_child_pczt_count(db_path, &run.run_id)? > 0 {
        "Migration proofs will continue when the next anchor is ready."
    } else if totals.total_count > 0 {
        "Migration transactions are prepared for the Swift outbox."
    } else {
        "No migration transactions are ready for outbox export yet."
    };
    Ok(migration_result_from_pending_totals(
        totals,
        &status,
        Some(message.to_string()),
        run.target_values_zatoshi.len() as u32,
        run.target_values_zatoshi.iter().sum(),
    ))
}

pub(crate) fn orchard_migration_proof_readiness(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    status: &super::migration::MigrationStatus,
) -> Result<Option<bool>, String> {
    if !matches!(
        status.phase.as_str(),
        super::migration::PHASE_READY_TO_MIGRATE | super::migration::PHASE_BROADCAST_SCHEDULED
    ) || status.signed_child_pczt_count == 0
    {
        return Ok(None);
    }
    let run_id = status
        .active_run_id
        .as_deref()
        .ok_or("Signed migration proof status has no active run")?;
    let Some(next_proof_height) = super::migration::proof_retry_height(db_path, run_id)? else {
        return Ok(Some(false));
    };
    let scanned_height = current_migration_scanned_height(db_path, network)?;
    if next_proof_height > scanned_height {
        return Ok(Some(false));
    }
    orchard_migration_proof_readiness_at_scanned_height(
        db_path,
        network,
        account_uuid,
        status,
        scanned_height,
    )
}

pub(crate) fn orchard_migration_proof_readiness_at_scanned_height(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    status: &super::migration::MigrationStatus,
    scanned_height: u32,
) -> Result<Option<bool>, String> {
    if !matches!(
        status.phase.as_str(),
        super::migration::PHASE_READY_TO_MIGRATE | super::migration::PHASE_BROADCAST_SCHEDULED
    ) || status.signed_child_pczt_count == 0
    {
        return Ok(None);
    }
    let run_id = status
        .active_run_id
        .as_deref()
        .ok_or("Signed migration proof status has no active run")?;
    let Some(next_proof_height) = super::migration::proof_retry_height(db_path, run_id)? else {
        return Ok(Some(false));
    };
    if next_proof_height > scanned_height {
        return Ok(Some(false));
    }
    let timing_policy = super::migration::timing_policy_for_run(db_path, run_id, network)?;
    let candidates = super::migration::signed_child_proof_candidates_for_run(db_path, run_id)?;
    if candidates.is_empty() {
        return Ok(Some(false));
    }
    any_migration_proof_candidate_ready(&candidates, |candidate| {
        orchard_witness_is_available_for_prepared_note(
            db_path,
            network,
            account_uuid,
            &candidate.selected_note,
            candidate.anchor_boundary_height,
            timing_policy,
        )
    })
    .map(Some)
}

pub(crate) fn orchard_migration_proof_readiness_read_only(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    expected_run_id: &str,
) -> Result<bool, String> {
    let Some(snapshot) = super::migration::migration_proof_snapshot_read_only(
        db_path,
        account_uuid,
        network,
        expected_run_id,
    )?
    else {
        return Ok(false);
    };
    let Some(next_proof_height) = snapshot.next_proof_height else {
        return Ok(false);
    };
    let candidates =
        super::migration::signed_child_proof_candidates_for_run(db_path, expected_run_id)?;
    if candidates.is_empty() {
        return Ok(false);
    }
    let scanned_height = migration_scanned_height_read_only(db_path, network)?;
    if next_proof_height > scanned_height {
        return Ok(false);
    }
    any_migration_proof_candidate_ready(&candidates, |candidate| {
        orchard_witness_is_available_for_prepared_note(
            db_path,
            network,
            account_uuid,
            &candidate.selected_note,
            candidate.anchor_boundary_height,
            snapshot.timing_policy,
        )
    })
}

fn migration_scanned_height_read_only(
    db_path: &str,
    network: WalletNetwork,
) -> Result<u32, String> {
    // Height-only: do not pay for a full WalletSummary here.
    let mut db = open_wallet_db_readonly_with_timeout(db_path, network, READ_DB_BUSY_TIMEOUT)?;
    Ok(super::wallet_scan_heights(&mut db)?
        .map(|(scanned_height, _)| scanned_height as u32)
        .unwrap_or(0))
}

fn any_migration_proof_candidate_ready<T>(
    candidates: &[T],
    mut readiness: impl FnMut(&T) -> Result<bool, String>,
) -> Result<bool, String> {
    for candidate in candidates {
        if readiness(candidate)? {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Advances only the denomination preparation graph for an existing migration.
///
/// This deliberately stops at `ready_to_migrate`: child proof creation stays
/// in the foreground, while prepared migration transaction broadcast belongs
/// to the separate mobile outbox lane.
#[allow(clippy::too_many_arguments)]
pub(crate) async fn advance_orchard_migration_preparation_for_run(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    expected_run_id: &str,
    pending_password: zeroize::Zeroizing<Vec<u8>>,
    pending_salt_base64: &str,
    cancel: &AtomicBool,
) -> Result<IronwoodMigrationResult, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    let Some(run) = super::migration::active_migration_run(db_path, account_uuid, network)? else {
        return Err("Ironwood migration preparation has no active run".to_string());
    };
    if run.run_id != expected_run_id {
        return Err("Ironwood migration preparation run changed".to_string());
    }

    if run.phase != super::migration::PHASE_WAITING_DENOM_CONFIRMATIONS {
        return Ok(IronwoodMigrationResult {
            txids: String::new(),
            status: run.phase.clone(),
            broadcasted_count: 0,
            total_count: run.target_values_zatoshi.len() as u32,
            message: None,
            fee_zatoshi: 0,
            migrated_zatoshi: run.target_values_zatoshi.iter().sum(),
        });
    }

    match advance_staged_denomination_run(
        db_path,
        lightwalletd_url,
        network,
        account_uuid,
        &run,
        pending_password.as_slice(),
        pending_salt_base64,
        MigrationBroadcastPolicy::background_preparation(cancel),
    )
    .await?
    {
        StagedDenominationAdvance::Waiting(result) => Ok(result),
        StagedDenominationAdvance::Ready => {
            let timing_policy =
                super::migration::timing_policy_for_run(db_path, &run.run_id, network)?;
            let proof_ready_height = super::migration::prepared_notes_proof_ready_height(
                db_path,
                &run.run_id,
                network,
                timing_policy,
            )?
            .ok_or("Prepared denomination notes are missing their mined height")?;
            super::migration::set_proof_retry_height(db_path, &run.run_id, proof_ready_height)?;
            Ok(IronwoodMigrationResult {
                txids: String::new(),
                status: super::migration::PHASE_READY_TO_MIGRATE.to_string(),
                broadcasted_count: 0,
                total_count: run.target_values_zatoshi.len() as u32,
                message: None,
                fee_zatoshi: 0,
                migrated_zatoshi: run.target_values_zatoshi.iter().sum(),
            })
        }
    }
}

pub async fn broadcast_due_orchard_migration_transactions(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    pending_password: zeroize::Zeroizing<Vec<u8>>,
    pending_salt_base64: &str,
) -> Result<IronwoodMigrationResult, String> {
    broadcast_due_orchard_migration_transactions_inner(
        db_path,
        lightwalletd_url,
        network,
        account_uuid,
        pending_password,
        pending_salt_base64,
        MigrationBroadcastPolicy::FOREGROUND,
    )
    .await
    .map(|advance| advance.result)
}

pub async fn broadcast_one_due_orchard_migration_transaction(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    pending_password: zeroize::Zeroizing<Vec<u8>>,
    pending_salt_base64: &str,
    wallet_open_tip_height: Option<u32>,
) -> Result<IronwoodMigrationResult, String> {
    let advance = broadcast_due_orchard_migration_transactions_inner(
        db_path,
        lightwalletd_url,
        network,
        account_uuid,
        pending_password,
        pending_salt_base64,
        MigrationBroadcastPolicy::ONE_FOREGROUND
            .with_wallet_overdue_redraw_floor(wallet_open_tip_height),
    )
    .await?;
    Ok(one_due_migration_result(advance))
}

async fn broadcast_due_orchard_migration_transactions_inner(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    account_uuid: &str,
    pending_password: zeroize::Zeroizing<Vec<u8>>,
    pending_salt_base64: &str,
    policy: MigrationBroadcastPolicy<'_>,
) -> Result<MigrationBroadcastAdvance, String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    let Some(run) = super::migration::active_migration_run(db_path, account_uuid, network)? else {
        return Ok(MigrationBroadcastAdvance::without_acceptance(
            IronwoodMigrationResult {
                txids: String::new(),
                status: super::migration::PHASE_COMPLETE.to_string(),
                broadcasted_count: 0,
                total_count: 0,
                message: None,
                fee_zatoshi: 0,
                migrated_zatoshi: 0,
            },
        ));
    };
    if policy.is_cancelled() {
        return Ok(MigrationBroadcastAdvance::without_acceptance(
            cancelled_migration_result(&run),
        ));
    }

    // Reconcile chain changes before deciding whether an already-scheduled
    // child is still valid. Independent due children should not miss their
    // broadcast height while another denomination branch is still advancing.
    // `due_scheduled_pending_count` / `due_pending_txs` also reconcile pending
    // confirmations so a mined-but-still-scheduled head cannot block later parts.
    super::migration::reconcile_denomination_stage_chain_state(db_path, &run.run_id)?;
    let chain_tip_height =
        u32::try_from(super::get_sync_progress(db_path, network)?.chain_tip_height)
            .map_err(|_| "Migration chain tip exceeds u32".to_string())?;
    if super::migration::due_scheduled_pending_count(db_path, &run.run_id, chain_tip_height)? > 0 {
        return broadcast_due_scheduled_migration_txs(
            db_path,
            lightwalletd_url,
            network,
            &run.run_id,
            pending_password.as_slice(),
            pending_salt_base64,
            run.target_values_zatoshi.len() as u32,
            run.target_values_zatoshi.iter().sum(),
            policy,
        )
        .await;
    }

    match advance_staged_denomination_run(
        db_path,
        lightwalletd_url,
        network,
        account_uuid,
        &run,
        pending_password.as_slice(),
        pending_salt_base64,
        policy,
    )
    .await?
    {
        StagedDenominationAdvance::Waiting(result) => {
            return Ok(MigrationBroadcastAdvance::without_acceptance(result));
        }
        StagedDenominationAdvance::Ready => {}
    }

    let signed_child_count = super::migration::signed_child_pczt_count(db_path, &run.run_id)?;
    if signed_child_count > 0 {
        if !run_may_finalize_presigned_migration_children(&run) {
            return Ok(MigrationBroadcastAdvance::without_acceptance(
                prepared_notes_not_spendable_result(
                    run.target_values_zatoshi.len() as u32,
                    run.target_values_zatoshi.iter().sum(),
                ),
            ));
        }
        let finalized = finalize_presigned_migration_children(
            db_path,
            network,
            account_uuid,
            &run.run_id,
            pending_password.as_slice(),
            pending_salt_base64,
            policy,
        )?;
        if finalized == 0 || policy.should_defer_broadcast(finalized) {
            return Ok(MigrationBroadcastAdvance::without_acceptance(
                prepared_notes_not_spendable_result(
                    run.target_values_zatoshi.len() as u32,
                    run.target_values_zatoshi.iter().sum(),
                ),
            ));
        }
    }

    broadcast_due_scheduled_migration_txs(
        db_path,
        lightwalletd_url,
        network,
        &run.run_id,
        pending_password.as_slice(),
        pending_salt_base64,
        run.target_values_zatoshi.len() as u32,
        run.target_values_zatoshi.iter().sum(),
        policy,
    )
    .await
}

include!("send/ironwood_migration.rs");

pub(super) fn parse_txid_hex(txid_hex: &str) -> Result<TxId, String> {
    let bytes = hex::decode(txid_hex).map_err(|e| format!("Bad migration txid hex: {e}"))?;
    let mut bytes: [u8; 32] = bytes
        .try_into()
        .map_err(|_| "Migration txid must be 32 bytes".to_string())?;
    bytes.reverse();
    Ok(TxId::from_bytes(bytes))
}

fn nu6_3_activation_height_u32(network: WalletNetwork) -> Result<u32, String> {
    network
        .activation_height(consensus::NetworkUpgrade::Nu6_3)
        .map(u32::from)
        .ok_or("NU6.3 activation height unavailable".to_string())
}

fn orchard_witnesses(
    db: &mut WalletDatabase,
    anchor_height: BlockHeight,
    orchard_notes: &[ReceivedNote<ReceivedNoteId, orchard::Note>],
) -> Result<
    (
        orchard::Anchor,
        Vec<(orchard::Note, orchard::tree::MerklePath)>,
    ),
    String,
> {
    type WitnessError = WalletError<
        (),
        commitment_tree::Error,
        (),
        <ConservativeZip317FeeRule as FeeRule>::Error,
        (),
        ReceivedNoteId,
    >;

    let result: Result<_, WitnessError> = db.with_orchard_tree_mut(|orchard_tree| {
        let anchor = orchard_tree
            .root_at_checkpoint_id(&anchor_height)?
            .ok_or(ProposalError::AnchorNotFound(anchor_height))?
            .into();

        let inputs = orchard_notes
            .iter()
            .map(|selected| {
                orchard_tree
                    .witness_at_checkpoint_id_caching(
                        selected.note_commitment_tree_position(),
                        &anchor_height,
                    )
                    .and_then(|witness| {
                        witness.ok_or(ShardTreeError::Query(QueryError::CheckpointPruned))
                    })
                    .map(|merkle_path| (*selected.note(), merkle_path.into()))
                    .map_err(WalletError::from)
            })
            .collect::<Result<Vec<_>, _>>()?;

        Ok((anchor, inputs))
    });
    result.map_err(|e| format!("Read Orchard witnesses: {e:?}"))
}

fn orchard_witness_is_available(
    db: &mut WalletDatabase,
    anchor_height: BlockHeight,
    orchard_note: &ReceivedNote<ReceivedNoteId, orchard::Note>,
) -> Result<bool, String> {
    type WitnessError = WalletError<
        (),
        commitment_tree::Error,
        (),
        <ConservativeZip317FeeRule as FeeRule>::Error,
        (),
        ReceivedNoteId,
    >;

    let result: Result<bool, WitnessError> = db.with_orchard_tree_mut(|orchard_tree| {
        if orchard_tree
            .root_at_checkpoint_id(&anchor_height)?
            .is_none()
        {
            return Ok(false);
        }
        orchard_tree
            .witness_at_checkpoint_id(orchard_note.note_commitment_tree_position(), &anchor_height)
            .map(|witness| witness.is_some())
            .map_err(WalletError::from)
    });
    result.map_err(|e| format!("Read Orchard witnesses: {e:?}"))
}

fn migration_orchard_witnesses(
    db: &mut WalletDatabase,
    network: WalletNetwork,
    anchor_boundary_height: BlockHeight,
    orchard_notes: &[ReceivedNote<ReceivedNoteId, orchard::Note>],
) -> Result<
    (
        orchard::Anchor,
        Vec<(orchard::Note, orchard::tree::MerklePath)>,
    ),
    String,
> {
    if network != WalletNetwork::Regtest {
        return orchard_witnesses(db, anchor_boundary_height, orchard_notes);
    }

    let newest_note_height = orchard_notes
        .iter()
        .filter_map(|note| note.mined_height())
        .map(u32::from)
        .max()
        .ok_or("Prepared migration note mined height unavailable")?;
    let boundary = u32::from(anchor_boundary_height);
    let oldest_candidate = boundary
        .saturating_sub(super::migration::ZIP318_ANCHOR_AGE_CAP)
        .max(newest_note_height);
    let mut last_error = None;

    for checkpoint in (oldest_candidate..=boundary).rev() {
        match orchard_witnesses(db, BlockHeight::from(checkpoint), orchard_notes) {
            Ok(result) => return Ok(result),
            Err(error) if is_orchard_witness_not_ready_error(&error) => {
                last_error = Some(error);
            }
            Err(error) => return Err(error),
        }
    }

    Err(last_error.unwrap_or_else(|| {
        "Read Orchard witnesses: no regtest checkpoint at or before anchor boundary".to_string()
    }))
}

fn orchard_checkpoint_heights(db: &mut WalletDatabase) -> Result<Vec<u32>, String> {
    let result: Result<Vec<u32>, ShardTreeError<commitment_tree::Error>> = db
        .with_orchard_tree_mut(|tree| {
            let checkpoint_count = tree
                .store()
                .checkpoint_count()
                .map_err(ShardTreeError::Storage)?;
            let mut heights = Vec::with_capacity(checkpoint_count);
            tree.store()
                .for_each_checkpoint(checkpoint_count, |height, _| {
                    heights.push(u32::from(*height));
                    Ok(())
                })
                .map_err(ShardTreeError::Storage)?;
            Ok(heights)
        });
    result.map_err(|e| format!("Read Orchard checkpoint heights: {e:?}"))
}

fn representative_orchard_checkpoint(
    checkpoint_heights: &[u32],
    logical_boundary_height: u32,
    note_mined_height: u32,
) -> Option<u32> {
    checkpoint_heights
        .iter()
        .copied()
        .filter(|height| *height >= note_mined_height && *height <= logical_boundary_height)
        .max()
}

fn migration_anchor_retention_boundary(
    network: WalletNetwork,
    timing_policy: super::migration::MigrationTimingPolicy,
    anchor_height: u32,
    note_mined_height: u32,
) -> Option<u32> {
    super::migration::zip318_anchor_boundary_at_or_before_with_policy(
        network,
        timing_policy,
        anchor_height,
    )
    .filter(|boundary| *boundary >= note_mined_height)
}

fn migration_anchor_checkpoints_to_retain(
    network: WalletNetwork,
    timing_policy: super::migration::MigrationTimingPolicy,
    anchor_height: u32,
    note_mined_height: u32,
    nu6_3_activation_height: u32,
    checkpoint_heights: &[u32],
) -> BTreeSet<u32> {
    let Some(latest_boundary) = migration_anchor_retention_boundary(
        network,
        timing_policy,
        anchor_height,
        note_mined_height,
    ) else {
        return BTreeSet::new();
    };
    let first_eligible_boundary = super::migration::zip318_anchor_candidate_boundaries_with_policy(
        network,
        timing_policy,
        anchor_height,
        note_mined_height,
        nu6_3_activation_height,
    )
    .into_iter()
    .next();

    std::iter::once(latest_boundary)
        .chain(first_eligible_boundary)
        .filter_map(|boundary| {
            representative_orchard_checkpoint(checkpoint_heights, boundary, note_mined_height)
        })
        .collect()
}

fn available_orchard_anchor_candidates(
    logical_boundaries: &[u32],
    checkpoint_heights: &[u32],
    note_mined_height: u32,
) -> Vec<(u32, u32)> {
    let mut seen_checkpoints = BTreeSet::new();
    logical_boundaries
        .iter()
        .filter_map(|boundary| {
            let checkpoint = representative_orchard_checkpoint(
                checkpoint_heights,
                *boundary,
                note_mined_height,
            )?;
            // Several empty ZIP 318 buckets can share one Orchard root. Treat
            // that root as one cohort instead of multiplying its draw weight
            // and per-cohort allowance under different logical heights.
            seen_checkpoints
                .insert(checkpoint)
                .then_some((*boundary, checkpoint))
        })
        .collect()
}

fn retain_orchard_checkpoint(
    db: &mut WalletDatabase,
    checkpoint_height: u32,
) -> Result<(), String> {
    let result: Result<(), ShardTreeError<commitment_tree::Error>> =
        db.with_orchard_tree_mut(|tree| tree.ensure_retained(BlockHeight::from(checkpoint_height)));
    result.map_err(|e| format!("Retain Orchard migration checkpoint: {e:?}"))
}

fn retained_orchard_checkpoint_heights(db: &mut WalletDatabase) -> Result<BTreeSet<u32>, String> {
    let result: Result<BTreeSet<u32>, ShardTreeError<commitment_tree::Error>> = db
        .with_orchard_tree_mut(|tree| {
            tree.store()
                .retained_checkpoints()
                .map(|heights| heights.into_iter().map(u32::from).collect())
                .map_err(ShardTreeError::Storage)
        });
    result.map_err(|e| format!("Read retained Orchard checkpoints: {e:?}"))
}

fn release_orchard_checkpoint(
    db: &mut WalletDatabase,
    checkpoint_height: u32,
) -> Result<(), String> {
    let result: Result<(), ShardTreeError<commitment_tree::Error>> =
        db.with_orchard_tree_mut(|tree| {
            tree.remove_retained_checkpoint(&BlockHeight::from(checkpoint_height))
        });
    result.map_err(|e| format!("Release Orchard migration checkpoint: {e:?}"))
}

fn checkpoint_representatives_for_scan(
    checkpoint_heights: &[u32],
    activation_height: u32,
    frontier_height: u32,
    batch_end: u32,
    grid: zcash_protocol::zip318::AnchorGrid,
) -> BTreeSet<u32> {
    if frontier_height >= batch_end {
        return BTreeSet::new();
    }

    let first_eligible_height = frontier_height.max(activation_height.saturating_add(1));
    let mut representatives = BTreeSet::new();
    let mut boundary = grid.boundary_at_or_above(BlockHeight::from_u32(first_eligible_height));
    while u32::from(boundary) < batch_end {
        representatives.extend(representative_orchard_checkpoint(
            checkpoint_heights,
            u32::from(boundary),
            0,
        ));
        boundary = grid.boundary_after(boundary);
    }
    representatives
}

pub(crate) fn retain_migration_anchor_checkpoints_before_scan(
    db_path: &str,
    network: WalletNetwork,
    db: &mut WalletDatabase,
    frontier_height: u32,
    batch_end: u32,
    incoming_checkpoint_heights: &BTreeSet<u32>,
) -> Result<usize, String> {
    let candidates = super::migration::prepared_anchor_retention_candidates(db_path, network)?;
    if candidates.is_empty() {
        return Ok(0);
    }

    let mut run_policies = BTreeMap::new();
    for candidate in candidates {
        run_policies
            .entry(candidate.run_id)
            .or_insert(candidate.timing_policy);
    }

    let mut checkpoint_heights = orchard_checkpoint_heights(db)?
        .into_iter()
        .collect::<BTreeSet<_>>();
    // `update_tree` inserts the downloaded tree state as a checkpoint before
    // adding the batch. It can become the representative of an otherwise
    // empty migration boundary and must be protected from the same batch's
    // pruning.
    checkpoint_heights.insert(frontier_height);
    checkpoint_heights.extend(incoming_checkpoint_heights);
    let checkpoint_heights = checkpoint_heights.into_iter().collect::<Vec<_>>();
    let activation_height = nu6_3_activation_height_u32(network)?;
    let retained_before_maintenance = retained_orchard_checkpoint_heights(db)?;
    let mut desired_references =
        super::migration::migration_anchor_retention_references(db_path, network)?;

    for (run_id, timing_policy) in run_policies {
        for checkpoint_height in checkpoint_representatives_for_scan(
            &checkpoint_heights,
            activation_height,
            frontier_height,
            batch_end,
            super::migration::anchor_grid(network, timing_policy),
        ) {
            desired_references.insert((run_id.clone(), checkpoint_height));
        }
    }

    // Keep the current owners alongside the speculative batch references. A
    // crash before the scan commits can therefore only leave extra pins; the
    // next post-scan reconciliation releases anything no longer needed.
    let released = super::migration::stage_migration_anchor_retention_references(
        db_path,
        network,
        &desired_references,
        &retained_before_maintenance,
    )?;
    // Reapply every ledger-backed pin, not only the ones projected for this
    // batch. This repairs a process interruption after ownership was staged
    // but before `ensure_retained` reached the tree store.
    let desired_heights = desired_references
        .iter()
        .map(|(_, checkpoint_height)| *checkpoint_height)
        .collect::<BTreeSet<_>>();
    for checkpoint_height in &desired_heights {
        retain_orchard_checkpoint(db, *checkpoint_height)?;
    }
    for checkpoint_height in &released {
        release_orchard_checkpoint(db, *checkpoint_height)?;
    }
    super::migration::finish_migration_anchor_retention_releases(db_path, network, &released)?;
    Ok(desired_heights.len())
}

pub(crate) fn migration_anchor_retention_required(
    db_path: &str,
    network: WalletNetwork,
) -> Result<bool, String> {
    let has_candidates =
        !super::migration::prepared_anchor_retention_candidates(db_path, network)?.is_empty();
    Ok(has_candidates
        || super::migration::migration_anchor_retention_references_exist(db_path, network)?)
}

pub(crate) fn retain_prepared_note_anchor_checkpoints_after_scan(
    db_path: &str,
    network: WalletNetwork,
    db: &mut WalletDatabase,
) -> Result<usize, String> {
    // This is deliberately a sync maintenance operation rather than part of a
    // migration status read. Keep both the newest observed bucket and the first
    // bucket currently eligible for ZIP 318 selection. The newest bucket ages
    // into eligibility on the next boundary; retaining only that bucket would
    // release the non-boundary checkpoint the current proof path still needs.
    let candidates = super::migration::prepared_anchor_retention_candidates(db_path, network)?;
    let retained_before_maintenance = retained_orchard_checkpoint_heights(db)?;
    let mut desired_references = BTreeSet::new();
    if candidates.is_empty() {
        let released = super::migration::stage_migration_anchor_retention_references(
            db_path,
            network,
            &desired_references,
            &retained_before_maintenance,
        )?;
        for checkpoint_height in &released {
            release_orchard_checkpoint(db, *checkpoint_height)?;
        }
        super::migration::finish_migration_anchor_retention_releases(db_path, network, &released)?;
        return Ok(0);
    }
    let Some((_, anchor_height)) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Read migration anchor retention height: {e}"))?
    else {
        return Ok(0);
    };
    let anchor_height = u32::from(anchor_height);
    let checkpoint_heights = orchard_checkpoint_heights(db)?;
    let nu6_3_activation_height = nu6_3_activation_height_u32(network)?;
    let mut candidates_by_account = HashMap::<String, Vec<_>>::new();
    for candidate in candidates {
        candidates_by_account
            .entry(candidate.account_uuid.clone())
            .or_default()
            .push(candidate);
    }

    let mut checkpoints_to_retain = BTreeSet::new();
    for (account_uuid, candidates) in candidates_by_account {
        let account_id = parse_account_uuid(&account_uuid)?;
        db.get_account(account_id)
            .map_err(|e| format!("{e}"))?
            .ok_or("Migration anchor retention account not found")?;
        let available_notes =
            select_spendable_orchard_v2_notes(db, account_id, BlockHeight::from(anchor_height))?;
        for candidate in candidates {
            let Some(selected) = available_notes.iter().find(|selected| {
                format!("{}", selected.txid()).eq_ignore_ascii_case(&candidate.note.txid_hex)
                    && selected.output_index() as u32 == candidate.note.output_index
            }) else {
                continue;
            };
            if selected.note().version() != orchard::note::NoteVersion::V2 {
                return Err("Prepared note revalidated as non-V2 Orchard".to_string());
            }
            let selected_value: Zatoshis = selected
                .note()
                .value()
                .inner()
                .try_into()
                .map_err(|e| format!("Prepared note value invalid: {e}"))?;
            if u64::from(selected_value) != candidate.note.value_zatoshi {
                return Err("Prepared note value changed during anchor retention".to_string());
            }
            let mined_height = selected
                .mined_height()
                .map(u32::from)
                .ok_or("Prepared migration note mined height unavailable")?;
            let checkpoints = migration_anchor_checkpoints_to_retain(
                network,
                candidate.timing_policy,
                anchor_height,
                mined_height,
                nu6_3_activation_height,
                &checkpoint_heights,
            );
            for checkpoint_height in checkpoints {
                checkpoints_to_retain.insert(checkpoint_height);
                desired_references.insert((candidate.run_id.clone(), checkpoint_height));
            }
        }
    }

    // Stage ownership before mutating the tree. If the process is interrupted,
    // the next sync can finish both newly requested retention and stale release
    // without losing track of either checkpoint.
    let released = super::migration::stage_migration_anchor_retention_references(
        db_path,
        network,
        &desired_references,
        &retained_before_maintenance,
    )?;
    for checkpoint_height in &checkpoints_to_retain {
        retain_orchard_checkpoint(db, *checkpoint_height)?;
    }
    for checkpoint_height in &released {
        release_orchard_checkpoint(db, *checkpoint_height)?;
    }
    super::migration::finish_migration_anchor_retention_releases(db_path, network, &released)?;
    Ok(checkpoints_to_retain.len())
}

#[allow(clippy::too_many_arguments)]
fn make_orchard_split_builder_with_padding(
    network: WalletNetwork,
    target_height: u32,
    expiry_height: u32,
    orchard_anchor: orchard::Anchor,
    orchard_inputs: &[(orchard::Note, orchard::tree::MerklePath)],
    orchard_fvk: &orchard::keys::FullViewingKey,
    internal_ovk: Option<orchard::keys::OutgoingViewingKey>,
    recipient: orchard::Address,
    outputs: &[u64],
    memo: &MemoBytes,
    bundle_padding: BundlePadding,
) -> Result<Builder<WalletNetwork, ()>, String> {
    let mut builder = Builder::new(
        network,
        BlockHeight::from(target_height),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: Some(orchard_anchor),
            ironwood_anchor: Some(orchard::Anchor::empty_tree()),
            // A denomination stage is an ordinary private Orchard-to-Orchard split;
            // keep it padded like regular sends.
            orchard_padding: bundle_padding,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    )
    .with_expiry_height(BlockHeight::from(expiry_height));

    if network.is_nu_active(
        zcash_protocol::consensus::NetworkUpgrade::Nu6_3,
        BlockHeight::from(target_height),
    ) {
        builder
            .propose_version::<<ConservativeZip317FeeRule as FeeRule>::Error>(TxVersion::V6)
            .map_err(|e| format!("Use V6 for Orchard denomination split PCZT: {e:?}"))?;
    }

    for (note, merkle_path) in orchard_inputs {
        builder
            .add_orchard_spend::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                orchard_fvk.clone(),
                *note,
                merkle_path.clone(),
            )
            .map_err(|e| format!("Add Orchard denomination spend failed: {e}"))?;
    }

    for value in outputs {
        builder
            .add_orchard_change_output::<<ConservativeZip317FeeRule as FeeRule>::Error>(
                orchard_fvk.clone(),
                internal_ovk.clone(),
                recipient,
                Zatoshis::from_u64(*value).map_err(|_| "Bad denomination output value")?,
                memo.clone(),
            )
            .map_err(|e| format!("Add Orchard denomination output failed: {e}"))?;
    }

    Ok(builder)
}

struct ActiveIronwoodMigration {
    key: String,
}

impl ActiveIronwoodMigration {
    fn acquire(db_path: &str, account_uuid: &str) -> Result<Self, String> {
        let key = format!("{db_path}:{account_uuid}");
        let mut active = active_ironwood_migrations()
            .lock()
            .map_err(|_| "Ironwood migration lock poisoned".to_string())?;

        if !active.insert(key.clone()) {
            log::warn!("migration finalizer: active migration guard already held");
            return Err("An Ironwood migration is already running for this account".to_string());
        }

        Ok(Self { key })
    }
}

impl Drop for ActiveIronwoodMigration {
    fn drop(&mut self) {
        if let Ok(mut active) = active_ironwood_migrations().lock() {
            active.remove(&self.key);
        }
    }
}

fn active_ironwood_migrations() -> &'static Mutex<HashSet<String>> {
    ACTIVE_IRONWOOD_MIGRATIONS.get_or_init(|| Mutex::new(HashSet::new()))
}

/// Why shielding is unavailable while an account's private transparent
/// ledger holds no current authority. Shielded-funded operations stay
/// available.
pub(crate) const TRANSPARENT_RECOVERY_INCOMPLETE: &str =
    "Transparent recovery is incomplete; transparent funds are unavailable until it completes";

/// Why shielding is unavailable for a wallet that durably requires private
/// transparent recovery while private queries are off: turning them off did
/// not finish, so no recovery will complete, and only turning them off again
/// restores public lookups. Shares no phrase with
/// [`TRANSPARENT_RECOVERY_INCOMPLETE`], so the app tells the two apart.
pub(crate) const PRIVATE_QUERIES_OPT_OUT_UNFINISHED: &str =
    "Turning off private queries did not finish; turn private queries off again to use transparent funds";

/// Spendable transparent balances by receiver for shielding at `target`, in
/// the wallet at `db_path`.
///
/// Under public authority these are the wallet's transparent balances. Under
/// a private ledger mode the library withholds that per-address read, so the
/// balances are summed from the library's gated selector, which admits only
/// outputs its private authority covers. With no current authority, shielding
/// reports recovery as incomplete rather than a zero balance, or as not
/// unfinished when private queries are off and no recovery will run.
fn transparent_shielding_balances(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    target: TargetHeight,
) -> Result<TransparentBalances, WalletFailure> {
    let confirmations = ConfirmationsPolicy::MIN;
    match db.get_transparent_balances(account, target, confirmations) {
        Ok(balances) => return Ok(balances),
        // Only a handle configured for the private ledger reads it; any other
        // handle keeps the library's refusal.
        Err(SqliteClientError::TransparentAuthorityUnavailable(_))
            if matches!(
                db.transparent_ledger_mode(),
                Ok(TransparentLedgerMode::PrivateRequired)
            ) => {}
        Err(e) => return Err(format!("Failed to get transparent balances: {e}").into()),
    }
    let snapshot = db
        .transparent_ledger_snapshot(account, confirmations)
        .map_err(|e| format!("Failed to read transparent ledger: {e}"))?;
    if snapshot.authority != TransparentAuthority::Private {
        // A private handle here comes from private queries being on, or from
        // the wallet's durable `PrivateRequired`, which reads honor.
        return Err(if private_queries_active(db_path, network) {
            WalletFailure::coded(
                FailureCode::RecoveryIncomplete,
                TRANSPARENT_RECOVERY_INCOMPLETE,
            )
        } else {
            WalletFailure::coded(
                FailureCode::OptOutUnfinished,
                PRIVATE_QUERIES_OPT_OUT_UNFINISHED,
            )
        });
    }
    let receivers = db
        .get_transparent_receivers(account, true, true)
        .map_err(|e| e.to_string())?;
    let addresses: Vec<TransparentAddress> = receivers.keys().copied().collect();
    let outputs = db
        .get_spendable_transparent_outputs_for_addresses(
            &addresses,
            target,
            confirmations,
            CoinbaseFilter::AllTransparentOutputs,
            LockFilter::Policy(&LockedInputPolicy::default()),
        )
        .map_err(|e| e.to_string())?;
    let mut balances = TransparentBalances::new();
    for output in outputs {
        let address = *output.recipient_address();
        let Some(metadata) = receivers.get(&address) else {
            continue;
        };
        let origin = metadata
            .scope()
            .map_or(TransparentKeyOrigin::Imported, |scope| {
                TransparentKeyOrigin::Derived { scope }
            });
        balances
            .entry(address)
            .or_insert((origin, Balance::ZERO))
            .1
            .add_spendable_value(output.value())
            .map_err(|e| e.to_string())?;
    }
    Ok(balances)
}

fn shielding_threshold() -> Result<Zatoshis, String> {
    Zatoshis::from_u64(SHIELDING_THRESHOLD_ZATOSHI)
        .map_err(|_| "Bad shielding threshold".to_string())
}

/// Why shielding is unavailable while the coins have not been observed unspent
/// through the wallet's latest block. The app shows its sync-first copy for
/// messages that contain "sync".
const SHIELD_COINS_UNCHECKED: &str =
    "Wallet must sync before shielding: transparent funds are not checked through the latest block";

/// Builds the account's shielding proposal, reporting
/// [`SHIELD_COINS_UNCHECKED`] when stale coins are all that blocks it.
fn build_shielding_proposal(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account_id: AccountUuid,
    shielding_threshold: Zatoshis,
) -> Result<(Proposal<WalletFeeRule, Infallible>, Zatoshis), WalletFailure> {
    with_checked_coins(db, db_path, network, |db| {
        shielding_proposal_from_admitted(db, db_path, network, account_id, shielding_threshold)
    })
}

/// Runs `build`, reporting [`SHIELD_COINS_UNCHECKED`] when stale coins are all that fails it.
pub(super) fn with_checked_coins<T>(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    build: impl Fn(&mut WalletDatabase) -> Result<T, WalletFailure>,
) -> Result<T, WalletFailure> {
    let result = build(db);
    // Only a public handle reads freshness, so there a build without it
    // succeeds only when stale coins were the whole reason.
    if result.is_err()
        && sync_engine::enhancement::transparent_ledger_mode_for(db_path, network)
            == TransparentLedgerMode::Public
    {
        db.set_public_input_freshness(false);
        let coins_unchecked = build(db).is_ok();
        db.set_public_input_freshness(true);
        if coins_unchecked {
            return Err(SHIELD_COINS_UNCHECKED.into());
        }
    }
    result
}

/// The coins that the Shield action takes in a transaction at `target` after NU9: the same as
/// before, see [`select_shielding_sources`].
#[cfg(feature = "bonsai-regtest")]
pub(super) fn transparent_coins_to_shield(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    target: BlockHeight,
) -> Result<super::bonsai::Inputs, WalletFailure> {
    let balances = transparent_shielding_balances(db, db_path, network, account, target.into())?;
    let (addresses, _) = select_shielding_sources(balances, shielding_threshold()?)?;
    let mut receivers = HashMap::new();
    for address in &addresses {
        let known = db.get_transparent_address_metadata(account, address);
        if let Some(known) = known.map_err(|e| e.to_string())? {
            receivers.insert(*address, known);
        }
    }
    let outputs = shielding_outputs(db, &addresses)?;
    let mut coins = super::bonsai::Inputs::default();
    super::bonsai::add_transparent(&mut coins, db, account, outputs, &receivers, true)?;
    Ok(coins)
}

/// Proposes shielding the coins `db`'s transparent authority admits.
fn shielding_proposal_from_admitted(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account_id: AccountUuid,
    shielding_threshold: Zatoshis,
) -> Result<(Proposal<WalletFeeRule, Infallible>, Zatoshis), WalletFailure> {
    let chain_height = db
        .chain_height()
        .map_err(|e| format!("Failed to read chain height: {e}"))?
        .ok_or("Wallet must sync before shielding transparent funds")?;
    let balances = transparent_shielding_balances(
        db,
        db_path,
        network,
        account_id,
        (chain_height + 1).into(),
    )?;
    let (from_addrs, selected_value) = select_shielding_sources(balances, shielding_threshold)?;

    let account = db
        .get_account(account_id)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    let nu9 = network.is_nu_active(consensus::NetworkUpgrade::Nu9, chain_height + 1);
    if nu9 && crate::wallet::keys::hardware_signer_kind(account.source()).is_some() {
        return Err(super::key_switch::hardware_shielding_refusal());
    }
    // A hardware signer approves a bounded number of transparent inputs. Each
    // Shield action takes one round of the largest UTXOs; the rest stay
    // spendable for the next one.
    // Ledger also keeps its single-change split.
    let round_limit = match crate::wallet::keys::hardware_signer_kind(account.source()) {
        Some(crate::wallet::keys::HardwareSignerKind::Ledger) => {
            Some((crate::wallet::ledger::limits::MAX_TRANSPARENT_INPUTS, true))
        }
        Some(crate::wallet::keys::HardwareSignerKind::Vault) => {
            Some((vault_protocol::MAX_ACTION_SIGNATURES, false))
        }
        _ => None,
    };
    if let Some((max_inputs, is_ledger)) = round_limit {
        return Ok(build_bounded_shielding_round(
            db,
            network,
            account_id,
            shielding_threshold,
            &from_addrs,
            max_inputs,
            is_ledger,
        )?);
    }

    let limits = super::tx_limits::tx_limits_for_account(db, account_id)?;
    let (change_strategy, input_selector) = zip317_helper::<WalletDatabase>(
        ConservativeZip317FeeRule::for_target(&network, chain_height + 1),
        None,
        false,
    );
    let proposal = propose_shielding_with_limits::<_, _, _, _, Infallible>(
        db,
        &network,
        &input_selector,
        &change_strategy,
        shielding_threshold,
        &from_addrs,
        account_id,
        ConfirmationsPolicy::MIN,
        CoinbaseFilter::AllTransparentOutputs,
        None,
        Some(limits.backend),
    )
    .map_err(|e| match e {
        WalletError::Proposal(ProposalError::TxLimitExceeded {
            actions_required,
            actions_max,
            bytes_estimated,
            bytes_max,
        }) => super::tx_limits::format_tx_limit_exceeded_error(
            actions_required,
            actions_max,
            bytes_estimated,
            bytes_max,
            false,
        ),
        other => format!("Shield proposal failed: {other}"),
    })?;

    Ok((proposal, selected_value))
}

/// The spendable outputs at `addresses`, largest first.
fn shielding_outputs(
    db: &WalletDatabase,
    addresses: &[TransparentAddress],
) -> Result<Vec<WalletTransparentOutput<AccountUuid>>, String> {
    let confirmations = ConfirmationsPolicy::MIN;
    let (target, _) = db
        .get_target_and_anchor_heights(confirmations.trusted())
        .map_err(|e| e.to_string())?
        .ok_or("Wallet must sync before shielding")?;
    let mut outputs = Vec::new();
    for address in addresses {
        outputs.extend(
            db.get_spendable_transparent_outputs(
                address,
                target,
                confirmations,
                CoinbaseFilter::AllTransparentOutputs,
                LockFilter::Policy(&LockedInputPolicy::default()),
            )
            .map_err(|e| e.to_string())?,
        );
    }
    outputs.sort_by(|a, b| {
        b.txout()
            .value()
            .cmp(&a.txout().value())
            .then_with(|| a.outpoint().hash().cmp(b.outpoint().hash()))
            .then_with(|| a.outpoint().n().cmp(&b.outpoint().n()))
    });
    outputs.dedup_by(|a, b| a.outpoint() == b.outpoint());
    Ok(outputs)
}

/// Bound each hardware approval to the signer's supported input count (Ledger's
/// serializer, Vault's per-round signatures). Remaining UTXOs stay spendable for
/// the next Shield action; signed-operation recovery is unchanged.
fn build_bounded_shielding_round(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
    threshold: Zatoshis,
    addresses: &[TransparentAddress],
    max_inputs: usize,
    is_ledger: bool,
) -> Result<(Proposal<WalletFeeRule, Infallible>, Zatoshis), String> {
    let confirmations = ConfirmationsPolicy::MIN;
    let (target, anchor) = db
        .get_target_and_anchor_heights(confirmations.trusted())
        .map_err(|e| e.to_string())?
        .ok_or("Wallet must sync before shielding")?;
    let mut outputs = shielding_outputs(db, addresses)?;
    outputs.truncate(max_inputs);
    let selected = outputs
        .iter()
        .try_fold(Zatoshis::ZERO, |sum, o| sum + o.txout().value())
        .ok_or("Shielding value overflow")?;
    let allowed = outputs
        .into_iter()
        .map(|o| o.outpoint().clone())
        .collect::<HashSet<_>>();
    let source = ReservedInputSource {
        inner: db,
        reserved: &BTreeSet::new(),
        migration_locks: &BTreeSet::new(),
        transparent_allowlist: Some(&allowed),
    };
    let (change_strategy, selector) = zip317_helper::<ReservedInputSource<'_, WalletDatabase>>(
        ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target)),
        None,
        is_ledger,
    );
    let proposal = selector
        .propose_shielding(
            &network,
            &source,
            &change_strategy,
            threshold,
            addresses,
            account,
            target,
            anchor,
            confirmations,
            CoinbaseFilter::AllTransparentOutputs,
        )
        .map_err(|e| format!("Shield proposal failed: {e}"))?;
    Ok((proposal, selected))
}

fn build_send_request(
    to_address: &str,
    amount_zatoshi: u64,
    memo_str: Option<&str>,
) -> Result<TransactionRequest, String> {
    let to: zcash_address::ZcashAddress = to_address
        .parse()
        .map_err(|e| format!("Bad address: {e}"))?;
    let value = Zatoshis::from_u64(amount_zatoshi).map_err(|_| "Bad amount")?;
    let memo_bytes = match memo_str {
        Some(m) => {
            let bytes = MemoBytes::from(
                Memo::from_bytes(m.as_bytes()).map_err(|e| format!("Bad memo: {e}"))?,
            );
            Some(bytes)
        }
        None => None,
    };

    let payment = Payment::new(to, Some(value), memo_bytes, None, None, vec![])
        .map_err(|e| format!("Cannot create payment: {e:?}"))?;
    TransactionRequest::new(vec![payment]).map_err(|e| format!("{e:?}"))
}

/// Dart shows any error containing this prefix as a final, user-facing batch
/// message, so every user-facing batch rejection starts with it. Errors only a
/// programming error can reach must not use it.
const PAYMENT_LINK_BATCH_REJECTION_PREFIX: &str = "This group ";
/// What every group rejection asks for: a smaller transaction avoids both
/// the signer limits and the older funds a signer cannot spend.
const PAYMENT_LINK_BATCH_ADVICE: &str = "Try fewer cards or a smaller amount per card.";

/// A user-facing batch rejection: `code` picks the app's translated copy and
/// the English message stays for logs and older builds.
fn payment_link_batch_rejection(
    code: FailureCode,
    reason: impl std::fmt::Display,
) -> WalletFailure {
    WalletFailure::coded(
        code,
        format!("{PAYMENT_LINK_BATCH_REJECTION_PREFIX}{reason} {PAYMENT_LINK_BATCH_ADVICE}"),
    )
}

/// The most cards one Gift Card group funds, with every signer: one
/// transaction, and for Vizor Vault one signing request. Dart's
/// `kPaymentLinkBatchMaxCount` matches it.
pub(crate) const PAYMENT_LINK_BATCH_MAX_CARDS: usize = 50;

fn build_payment_link_batch_request(
    payments: &[(String, u64)],
) -> Result<TransactionRequest, String> {
    if !(2..=PAYMENT_LINK_BATCH_MAX_CARDS).contains(&payments.len()) {
        return Err(format!(
            "Gift Card batch must contain 2 to {PAYMENT_LINK_BATCH_MAX_CARDS} cards"
        ));
    }
    let mut seen = HashSet::with_capacity(payments.len());
    let mut outputs = Vec::with_capacity(payments.len());
    for (address, amount) in payments {
        if !seen.insert(address.as_str()) {
            return Err("Gift Card batch addresses must be distinct".to_string());
        }
        if *amount == 0 {
            return Err("Gift Card batch amounts must be positive".to_string());
        }
        let to: zcash_address::ZcashAddress = address
            .parse()
            .map_err(|e| format!("Bad Gift Card address: {e}"))?;
        // Card addresses are generated shielded, so this is an internal error.
        if !(to.can_receive_as(PoolType::ORCHARD) || to.can_receive_as(PoolType::SAPLING)) {
            return Err("Gift Card batch address has no shielded receiver".to_string());
        }
        let value = Zatoshis::from_u64(*amount).map_err(|_| "Bad Gift Card amount")?;
        outputs.push(
            Payment::new(to, Some(value), None, None, None, vec![])
                .map_err(|e| format!("Cannot create Gift Card payment: {e:?}"))?,
        );
    }
    TransactionRequest::new(outputs).map_err(|e| format!("{e:?}"))
}

/// Rejects a Gift Card batch proposal that is not one funding transaction the
/// account's signer can sign. The request admits only shielded recipients and
/// ordinary sends spend shielded notes with shielded change, so the step has
/// no transparent inputs or outputs to check.
fn validate_payment_link_batch_proposal<NoteRef>(
    proposal: &Proposal<WalletFeeRule, NoteRef>,
    network: WalletNetwork,
    signer: Option<crate::wallet::keys::HardwareSignerKind>,
) -> Result<(), WalletFailure> {
    use crate::wallet::keys::HardwareSignerKind;
    use orchard::ValuePool;

    if proposal.steps().len() != 1 {
        return Err(payment_link_batch_rejection(
            FailureCode::PaymentLinkBatchNotOneTransaction,
            format_args!("can’t be funded in one transaction."),
        ));
    }
    crate::wallet::signer_capability::require(
        signer,
        crate::wallet::signer_capability::SignerCapability::GiftCardBatch,
    )?;
    let Some(signer) = signer else { return Ok(()) };
    let step = proposal.steps().first();
    match signer {
        // A signer the table admits still needs its own limits here.
        HardwareSignerKind::Unavailable => {
            return Err("This signer has no Gift Card batch limits".into());
        }
        HardwareSignerKind::Vault => validate_vault_payment_link_batch(step, network, proposal)?,
        HardwareSignerKind::Keystone => {
            if step.input_count_in_pool(PoolType::SAPLING) > 0 {
                return Err(payment_link_batch_rejection(
                    FailureCode::PaymentLinkBatchKeystoneSapling,
                    format_args!(
                        "would spend older Sapling funds, which your Keystone can’t sign."
                    ),
                ));
            }
            let signatures = step.input_count_in_pool(PoolType::ORCHARD)
                + step.input_count_in_pool(PoolType::IRONWOOD);
            let max = crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_SIGNATURES;
            if signatures > max {
                return Err(payment_link_batch_rejection(
                    FailureCode::PaymentLinkBatchKeystoneSignatureLimit,
                    format_args!("needs more inputs than your Keystone can sign at once."),
                ));
            }
        }
        HardwareSignerKind::Ledger => {
            // Review slots are shared across shielded pools, independent of
            // the per-pool action budget. Internal change does not use a slot.
            if crate::wallet::ledger::limits::validate_external_shielded_outputs(
                step.output_count_in_pool(PoolType::ORCHARD),
                step.output_count_in_pool(PoolType::IRONWOOD),
            )
            .is_err()
            {
                let max = crate::wallet::ledger::limits::MAX_EXTERNAL_SHIELDED_OUTPUTS;
                return Err(payment_link_batch_rejection(
                    FailureCode::PaymentLinkBatchLedgerRecipientLimit,
                    format_args!("has more shielded recipients than your Ledger can display (maximum {max})."),
                ));
            }
            if step.input_count_in_pool(PoolType::SAPLING) > 0 {
                return Err(payment_link_batch_rejection(
                    FailureCode::PaymentLinkBatchLedgerSapling,
                    format_args!("would spend older Sapling funds, which your Ledger can’t sign."),
                ));
            }
            let branch = consensus::BranchId::for_height(
                &network,
                BlockHeight::from(proposal.min_target_height()),
            );
            for (pool, value_pool) in [
                (PoolType::ORCHARD, ValuePool::Orchard),
                (PoolType::IRONWOOD, ValuePool::Ironwood),
            ] {
                let spends = step.input_count_in_pool(pool);
                let outputs = step.output_count_in_pool(pool) + step.change_count_in_pool(pool);
                if spends + outputs == 0 {
                    continue;
                }
                let actions = payment_link_action_count(branch, value_pool, spends, outputs)?;
                let max = crate::wallet::ledger::limits::MAX_SHIELDED_ACTIONS_PER_POOL;
                if actions > max {
                    return Err(payment_link_batch_rejection(
                        FailureCode::PaymentLinkBatchLedgerTooLarge,
                        format_args!("is too large for your Ledger to sign."),
                    ));
                }
            }
        }
    }
    Ok(())
}

/// Refuses a Vault payment that Vault itself would refuse while it is still a
/// draft, so a refusal never waits for the signing request. Gift Card groups
/// and ordinary sends both count each transaction as Vault will count its PCZT
/// ([`vault_core::spend::SpendShape`] and
/// [`vault_core::spend::CompactSignerView`]) and leave every limit to the SDK:
/// its spend policy, then the request's signature and byte budgets.
///
/// Sapling spends are refused for Gift Card groups as for the other hardware
/// signers, so a group never depends on Vault's Sapling padding. Only immediate
/// migration spends Sapling notes.
fn validate_vault_payment_link_batch<NoteRef>(
    step: &zcash_client_backend::proposal::Step<NoteRef>,
    network: WalletNetwork,
    proposal: &Proposal<WalletFeeRule, NoteRef>,
) -> Result<(), WalletFailure> {
    if step.input_count_in_pool(PoolType::SAPLING) > 0 {
        return Err(payment_link_batch_rejection(
            FailureCode::PaymentLinkBatchVaultSapling,
            format_args!(
                "would spend older Sapling funds, which Vizor Vault can’t sign in a group."
            ),
        ));
    }
    let (protocol_network, vault_branch, branch) =
        vault_payment_limit(network, proposal.min_target_height().into())?;
    let (shape, view) = vault_payment_link_batch_counts(proposal, branch)?;
    if !crate::wallet::vault::signing::policy::admits_one_payment(
        protocol_network,
        vault_branch,
        shape,
        view,
    ) {
        return Err(vault_batch_too_large());
    }
    Ok(())
}

fn vault_batch_too_large() -> WalletFailure {
    payment_link_batch_rejection(
        FailureCode::PaymentLinkBatchVaultTooLarge,
        "is too large for Vizor Vault to sign at once.",
    )
}

/// The SDK's policy for the target branch, plus the branch for counting actions.
fn vault_payment_limit(
    network: WalletNetwork,
    target_height: BlockHeight,
) -> Result<
    (
        vault_protocol::NetworkId,
        vault_core::SupportedConsensusBranch,
        consensus::BranchId,
    ),
    String,
> {
    let protocol_network = match network {
        WalletNetwork::Main => vault_protocol::NetworkId::Mainnet,
        WalletNetwork::Test => vault_protocol::NetworkId::Testnet,
        WalletNetwork::Regtest => return Err("Vizor Vault does not sign on regtest".into()),
    };
    let branch = consensus::BranchId::for_height(&network, target_height);
    let vault_branch = vault_core::SupportedConsensusBranch::try_from(u32::from(branch))
        .map_err(|_| format!("Vizor Vault cannot sign for consensus branch {branch:?}"))?;
    Ok((protocol_network, vault_branch, branch))
}

/// Refuses an ordinary Vault send that Vault itself would refuse, while it is
/// still a draft. Each transaction is one member of a request; a two-step TEX
/// pair whose members fit separately can be split into two requests.
pub(super) fn validate_vault_ordinary_send<NoteRef>(
    network: WalletNetwork,
    proposal: &Proposal<WalletFeeRule, NoteRef>,
    db: &WalletDatabase,
    account_id: AccountUuid,
) -> Result<(), WalletFailure> {
    let (protocol_network, vault_branch, branch) =
        vault_payment_limit(network, proposal.min_target_height().into())?;
    for step_index in 0..proposal.steps().len() {
        let (shape, view) = vault_payment_counts(proposal, step_index, branch, &mut |address| {
            crate::wallet::sync::vault_send::transparent_keys::own_key(
                db, network, account_id, address,
            )
            .map(|key| key.is_some())
        })?;
        if !crate::wallet::vault::signing::policy::admits_one_payment(
            protocol_network,
            vault_branch,
            shape,
            view,
        ) {
            return Err(WalletFailure::from(
                "This payment is too large for one Vizor Vault request. Try a smaller amount.",
            ));
        }
    }
    Ok(())
}

/// The one-step Gift Card group as Vault will count its PCZT.
pub(super) fn vault_payment_link_batch_counts<NoteRef>(
    proposal: &Proposal<WalletFeeRule, NoteRef>,
    branch: consensus::BranchId,
) -> Result<
    (
        vault_core::spend::SpendShape,
        vault_core::spend::CompactSignerView,
    ),
    String,
> {
    vault_payment_counts(proposal, 0, branch, &mut |_| Ok(false))
}

/// One transaction of a proposal as Vault will count its PCZT: the actions,
/// spends and outputs its spend policy bounds, and the compact signer view
/// its byte budgets bound. Orchard, Ironwood and Sapling actions include the
/// builder's padding. Transparent outputs are classified the way Wallet
/// describes them before Vault sees the original.
fn vault_payment_counts<NoteRef>(
    proposal: &Proposal<WalletFeeRule, NoteRef>,
    step_index: usize,
    branch: consensus::BranchId,
    is_own_transparent: &mut dyn FnMut(&TransparentAddress) -> Result<bool, String>,
) -> Result<
    (
        vault_core::spend::SpendShape,
        vault_core::spend::CompactSignerView,
    ),
    String,
> {
    use orchard::ValuePool;

    let steps = proposal.steps();
    let step = steps
        .iter()
        .nth(step_index)
        .ok_or("Vault proposal step is missing")?;
    let step_count = steps.len();
    let mut shape = vault_core::spend::SpendShape::default();
    let mut view = vault_core::spend::CompactSignerView {
        // `payment_signer_view` removes them.
        spend_key_paths_cleared: true,
        ..Default::default()
    };
    let notes = || step.shielded_inputs().into_iter().flat_map(|i| i.notes());
    for (pool, value_pool) in [
        (PoolType::ORCHARD, ValuePool::Orchard),
        (PoolType::IRONWOOD, ValuePool::Ironwood),
    ] {
        let spends = step.input_count_in_pool(pool);
        let outputs = step.output_count_in_pool(pool) + step.change_count_in_pool(pool);
        if spends + outputs == 0 {
            continue;
        }
        let actions = payment_link_action_count(branch, value_pool, spends, outputs)?;
        match value_pool {
            ValuePool::Orchard => shape.orchard_actions = actions,
            ValuePool::Ironwood => shape.ironwood_actions = actions,
        }
        // A bundle without cross-address transfers pairs each output with a
        // zero-value spend that the account signs too, and each spend with a
        // zero-value output, sealed beside an external-scope note.
        let (signed, sealed) =
            if payment_link_bundle_flags(branch, value_pool)?.cross_address_enabled() {
                (spends, 0)
            } else {
                let external = notes()
                    .filter(|note| PoolType::Shielded(note.note().pool()) == pool)
                    .filter(|note| note.spending_key_scope() == zip32::Scope::External)
                    .count();
                (spends + outputs, external)
            };
        shape.required_signatures += signed;
        view.actions += actions;
        view.recoverable_outputs += actions - sealed;
        view.signed_spends += signed;
    }

    let sapling_spends = sapling_crypto::builder::BundleType::DEFAULT
        .num_spends(step.input_count_in_pool(PoolType::SAPLING))
        .map_err(|e| format!("Count Sapling spends for Vault payment: {e:?}"))?;
    let requested_sapling_outputs =
        step.output_count_in_pool(PoolType::SAPLING) + step.change_count_in_pool(PoolType::SAPLING);
    let sapling_outputs = sapling_crypto::builder::BundleType::DEFAULT
        .num_outputs(sapling_spends, requested_sapling_outputs)
        .map_err(|e| format!("Count Sapling outputs for Vault payment: {e:?}"))?;
    shape.sapling_spends = sapling_spends;
    shape.sapling_outputs = sapling_outputs;
    shape.required_signatures += sapling_spends;
    view.sapling_spends = sapling_spends;
    view.sapling_outputs = sapling_outputs;
    view.signed_spends += sapling_spends;

    let payments = step.transaction_request().payments();
    let step_payments: Vec<_> = step
        .payment_pools()
        .iter()
        .filter_map(|(index, pool)| payments.get(index).map(|payment| (*pool, payment)))
        .collect();
    let mut transparent_input_values = Vec::new();
    let mut coin_output_indices = Vec::new();
    for input in step.transparent_inputs() {
        transparent_input_values.push(u64::from(input.value()));
        coin_output_indices.push(u64::from(input.outpoint().n()));
    }
    for input in step.prior_step_inputs() {
        let (value, index) = prior_transparent_input(proposal, step_index, input)?;
        transparent_input_values.push(value);
        coin_output_indices.push(index);
    }
    let transparent_inputs = transparent_input_values.len();
    let transparent_outputs = step.output_count_in_pool(PoolType::Transparent)
        + step.change_count_in_pool(PoolType::Transparent);
    shape.transparent_inputs = transparent_inputs;
    shape.transparent_outputs = transparent_outputs;
    shape.transparent_actions = transparent_inputs.max(transparent_outputs);
    view.transparent_inputs = transparent_inputs;
    view.transparent_outputs = transparent_outputs;

    // Only a one-step proposal runs `describe_payment`, which gives every own
    // transparent output its key derivation. A TEX pair's build gives only the
    // ephemeral outputs one; every other transparent output is external.
    let mut external_outputs = 0;
    if step_count == 1 {
        for (pool, payment) in &step_payments {
            if *pool == PoolType::Transparent {
                let own = match transparent_payment_address(payment.recipient_address())? {
                    Some(address) => is_own_transparent(&address)?,
                    None => false,
                };
                if !own {
                    external_outputs += 1;
                }
            }
        }
    } else {
        external_outputs += step_payments
            .iter()
            .filter(|(pool, _)| *pool == PoolType::Transparent)
            .count();
        external_outputs += step
            .balance()
            .proposed_change()
            .iter()
            .filter(|change| {
                change.output_pool() == PoolType::Transparent && !change.is_ephemeral()
            })
            .count();
    }
    if external_outputs > transparent_outputs {
        return Err("Vault transparent output count is inconsistent".into());
    }
    view.external_outputs = external_outputs;
    view.coin_output_indices = vault_core::spend::VarintBytes::of(coin_output_indices);

    view.user_address_bytes = step_payments
        .iter()
        .map(|(_, payment)| payment.recipient_address().to_string().len())
        .sum();
    let change = step.balance().proposed_change();
    view.memo_bytes = step_payments
        .iter()
        .filter(|(pool, _)| {
            matches!(
                pool,
                PoolType::Shielded(ShieldedPool::Orchard | ShieldedPool::Ironwood)
            )
        })
        .filter_map(|(_, payment)| payment.memo())
        .chain(change.iter().filter_map(|change| {
            matches!(
                change.output_pool(),
                PoolType::Shielded(ShieldedPool::Orchard | ShieldedPool::Ironwood)
            )
            .then(|| change.memo())
            .flatten()
        }))
        .filter(|memo| **memo != MemoBytes::empty())
        .map(|memo| memo.as_slice().len())
        .sum();

    // Dummy spends and outputs, and padding, have no value. Each amount field
    // gets the value the step actually carries, then zeros for the rest.
    let amount_fields = 2 * view.actions
        + view.sapling_spends
        + view.sapling_outputs
        + view.transparent_inputs
        + view.transparent_outputs;
    let mut amounts = Vec::with_capacity(amount_fields);
    amounts.extend(notes().map(|note| u64::from(note.note().value())));
    amounts.extend(
        step_payments
            .iter()
            .filter_map(|(_, payment)| payment.amount())
            .map(u64::from),
    );
    amounts.extend(change.iter().map(|change| u64::from(change.value())));
    amounts.extend(transparent_input_values);
    if amounts.len() > amount_fields {
        return Err("Vault payment amount count exceeds its shape".into());
    }
    amounts.extend(std::iter::repeat_n(0, amount_fields - amounts.len()));
    view.amounts = vault_core::spend::VarintBytes::of(amounts);
    Ok((shape, view))
}

/// The value and output index of a prior-step transparent input, as the TEX
/// builder adds it to the second transaction.
fn prior_transparent_input<NoteRef>(
    proposal: &Proposal<WalletFeeRule, NoteRef>,
    step_index: usize,
    input: &zcash_client_backend::proposal::StepOutput,
) -> Result<(u64, u64), String> {
    use zcash_client_backend::proposal::StepOutputIndex;
    if input.step_index() >= step_index {
        return Err("Vault prior step input order is invalid".into());
    }
    let prior = proposal
        .steps()
        .iter()
        .nth(input.step_index())
        .ok_or("Vault prior step is missing")?;
    match input.output_index() {
        StepOutputIndex::Change(index) => {
            let change = prior
                .balance()
                .proposed_change()
                .get(index)
                .ok_or("Vault prior change output is missing")?;
            let ephemeral_before = prior
                .balance()
                .proposed_change()
                .iter()
                .take(index)
                .filter(|change| {
                    change.is_ephemeral() && change.output_pool() == PoolType::Transparent
                })
                .count();
            let output_index = prior.output_count_in_pool(PoolType::Transparent) + ephemeral_before;
            Ok((
                u64::from(change.value()),
                u64::try_from(output_index)
                    .map_err(|_| "Vault transparent output index is too large")?,
            ))
        }
        StepOutputIndex::Payment(_) => {
            Err("Vault TEX input spends an unsupported prior payment".into())
        }
    }
}

/// The transparent address a payment produces, when it has one.
fn transparent_payment_address(
    address: &zcash_address::ZcashAddress,
) -> Result<Option<TransparentAddress>, String> {
    let parsed: Address = address
        .clone()
        .convert()
        .map_err(|e| format!("Bad payment address: {e}"))?;
    Ok(match parsed {
        Address::Transparent(address) => Some(address),
        Address::Tex(data) => Some(TransparentAddress::PublicKeyHash(data)),
        Address::Unified(address) => address.transparent().copied(),
        Address::Sapling(_) => None,
    })
}

fn payment_link_bundle_flags(
    branch: consensus::BranchId,
    pool: orchard::ValuePool,
) -> Result<orchard::bundle::Flags, String> {
    use zcash_primitives::transaction::components::orchard::bundle_version_for_branch;

    bundle_version_for_branch(branch, pool)
        .map(|version| version.default_flags())
        .ok_or_else(|| format!("Vault payment has no {pool:?} bundle at this height"))
}

fn payment_link_action_count(
    branch: consensus::BranchId,
    pool: orchard::ValuePool,
    spends: usize,
    outputs: usize,
) -> Result<usize, String> {
    ::orchard::builder::BundleType::DEFAULT
        .num_actions(payment_link_bundle_flags(branch, pool)?, spends, outputs)
        .map_err(|e| format!("Count {pool:?} actions for Vault payment: {e}"))
}

fn propose_send_with_reserved_notes(
    db: &WalletDatabase,
    network: WalletNetwork,
    account_id: AccountUuid,
    request: TransactionRequest,
    reserved: &BTreeSet<ReceivedNoteId>,
    migration_locks: &BTreeSet<(String, u32)>,
    spend_policy: &SpendPolicy,
    proposed_tx_version: Option<TxVersion>,
    confirmations_policy: ConfirmationsPolicy,
    change_memo: Option<MemoBytes>,
) -> Result<Proposal<WalletFeeRule, ReceivedNoteId>, String> {
    // Only swap funding sets a change memo (see `zip317_helper`).
    let swap_funding = change_memo.is_some();
    select_send_proposal(
        db,
        network,
        account_id,
        request,
        reserved,
        migration_locks,
        spend_policy,
        proposed_tx_version,
        confirmations_policy,
        change_memo,
    )?
    .map_err(|e| match e {
        InputSelectorError::InsufficientFunds { .. } if swap_funding => {
            format!("{SWAP_FUNDING_NEEDS_IRONWOOD}: {e}")
        }
        e => format!("Propose failed: {e}"),
    })
}

fn format_create_tx_error<DbErrT, TreeErrT, SelectorErrT, FeeErrT, ChangeErrT, NoteRef>(
    error: WalletError<DbErrT, TreeErrT, SelectorErrT, FeeErrT, ChangeErrT, NoteRef>,
) -> String
where
    WalletError<DbErrT, TreeErrT, SelectorErrT, FeeErrT, ChangeErrT, NoteRef>: std::fmt::Display,
{
    if let WalletError::Proposal(ProposalError::TxLimitExceeded {
        actions_required,
        actions_max,
        bytes_estimated,
        bytes_max,
    }) = error
    {
        return super::tx_limits::format_tx_limit_exceeded_error(
            actions_required,
            actions_max,
            bytes_estimated,
            bytes_max,
            false,
        );
    }
    format!("Create TX failed: {error}")
}

/// The selector's error for a send proposal over the wallet's notes.
type SendProposalError = InputSelectorError<
    <WalletDatabase as InputSource>::Error,
    zcash_client_backend::data_api::wallet::input_selection::GreedyInputSelectorError,
    <WalletFeeRule as FeeRule>::Error,
    ReceivedNoteId,
>;

/// [`propose_send_with_reserved_notes`] with the selector's own error, so a
/// caller can read an `InsufficientFunds` shortfall. The outer error is a
/// wallet read failure.
#[allow(clippy::too_many_arguments)]
fn select_send_proposal(
    db: &WalletDatabase,
    network: WalletNetwork,
    account_id: AccountUuid,
    request: TransactionRequest,
    reserved: &BTreeSet<ReceivedNoteId>,
    migration_locks: &BTreeSet<(String, u32)>,
    spend_policy: &SpendPolicy,
    proposed_tx_version: Option<TxVersion>,
    confirmations_policy: ConfirmationsPolicy,
    change_memo: Option<MemoBytes>,
) -> Result<Result<Proposal<WalletFeeRule, ReceivedNoteId>, SendProposalError>, String> {
    let (target_height, anchor_height) = db
        .get_target_and_anchor_heights(confirmations_policy.trusted())
        .map_err(|e| format!("Read chain state for proposal: {e}"))?
        .ok_or("Wallet must sync before creating a reserved batch")?;
    let reserved_db = ReservedInputSource {
        inner: db,
        reserved,
        migration_locks,
        transparent_allowlist: None,
    };
    let account = db
        .get_account(account_id)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    let signer = crate::wallet::keys::hardware_signer_kind(account.source());
    let is_ledger = signer == Some(crate::wallet::keys::HardwareSignerKind::Ledger);
    let limits = super::tx_limits::TxLimits::for_current_platform(signer);
    let (change_strategy, input_selector) = zip317_helper::<ReservedInputSource<'_, WalletDatabase>>(
        ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target_height)),
        change_memo,
        is_ledger,
    );

    let select = |request, policy: &SpendPolicy| {
        input_selector.propose_transaction(
            &network,
            &reserved_db,
            target_height,
            anchor_height,
            confirmations_policy,
            account_id,
            request,
            &change_strategy,
            policy,
            proposed_tx_version,
        )
    };
    let bounded = spend_policy.clone().with_tx_limits(limits.backend);
    let result = select(request.clone(), &bounded);
    if let Err(InputSelectorError::Proposal(ProposalError::TxLimitExceeded {
        actions_required,
        actions_max,
        bytes_estimated,
        bytes_max,
    })) = &result
    {
        // Diagnose the same payment with the same reservations, migration
        // exclusions, version and memo. The unbounded proposal must never
        // escape this branch, even if selection finds an alternate pool.
        if let Ok(proposal) = select(request, spend_policy) {
            super::tx_limits::validate_proposal_limits(&proposal, network, limits)?;
        }
        return Err(super::tx_limits::format_tx_limit_exceeded_error(
            *actions_required,
            *actions_max,
            *bytes_estimated,
            *bytes_max,
            false,
        ));
    }
    Ok(result)
}

/// Whether ordinary transactions must leave the account's Orchard notes alone: a migration
/// has them, or only a key switch can spend them since NU9.
pub(super) fn orchard_is_reserved(
    db: &WalletDatabase,
    db_path: &str,
    account_uuid: &str,
    network: WalletNetwork,
) -> Result<bool, String> {
    Ok(super::key_switch::target_height(db, network)?.is_some()
        || super::migration::migration_reserves_orchard_inputs(db_path, account_uuid, network)?)
}

/// Never Sapling: the pool is closing, so its notes leave only through
/// [`super::pool_migration`], and no shown balance counts them.
pub(super) fn ordinary_send_spend_pools(
    orchard_reserved_for_migration: bool,
) -> Vec<ShieldedPool> {
    if orchard_reserved_for_migration {
        vec![ShieldedPool::Ironwood]
    } else {
        vec![ShieldedPool::Orchard, ShieldedPool::Ironwood]
    }
}

fn ordinary_send_spend_policy(orchard_reserved_for_migration: bool) -> SpendPolicy {
    SpendPolicy::shielded_pools(ordinary_send_spend_pools(orchard_reserved_for_migration))
        .with_note_selection(NoteSelection::ProactiveConsolidation(
            ConsolidationOptions::proactive_default(),
        ))
}

pub(super) fn proposal_input_refs(
    proposal: &Proposal<WalletFeeRule, ReceivedNoteId>,
) -> Vec<OutputRef> {
    proposal
        .steps()
        .iter()
        .flat_map(|step| {
            step.shielded_inputs()
                .into_iter()
                .flat_map(|inputs| {
                    inputs.notes().iter().map(|note| {
                        OutputRef::new(
                            *note.txid(),
                            PoolType::Shielded(note.note().pool()),
                            u32::from(note.output_index()),
                        )
                    })
                })
                .chain(step.transparent_inputs().iter().map(|utxo| {
                    let outpoint = utxo.outpoint();
                    OutputRef::new(
                        TxId::from_bytes(*outpoint.hash()),
                        PoolType::TRANSPARENT,
                        outpoint.n(),
                    )
                }))
        })
        .collect()
}

#[derive(Default)]
pub(super) struct SelectedOrchardNoteVersions {
    pub(super) has_v2: bool,
    pub(super) has_v3: bool,
}

pub(super) fn proposal_selected_orchard_note_versions<NoteRef>(
    proposal: &Proposal<WalletFeeRule, NoteRef>,
) -> SelectedOrchardNoteVersions {
    let mut versions = SelectedOrchardNoteVersions::default();
    for note in proposal.steps().iter().flat_map(|step| {
        step.shielded_inputs()
            .into_iter()
            .flat_map(|inputs| inputs.notes().iter())
    }) {
        if let Note::Orchard { note, .. } = note.note() {
            match note.version() {
                orchard::note::NoteVersion::V2 => versions.has_v2 = true,
                orchard::note::NoteVersion::V3 => versions.has_v3 = true,
            }
        }
    }
    versions
}

/// Whether any proposal step pays a shielded-**Orchard** recipient.
///
/// Only *payment* outputs are considered: `payment_pools()` maps the request's
/// payment indices to their pool, and change is not represented there. This is
/// what makes the legacy-V5 downgrade safe — a legacy `orchard_v3` bundle at
/// NU6.3 has cross-address transfers disabled, so it can carry a self-address
/// Orchard *change* output but not an Orchard *payment* to another party;
/// building such a payment as V5 fails with `CrossAddressDisabled`. If this
/// returns true the send must stay V6.
pub(super) fn proposal_has_orchard_payment<NoteRef>(
    proposal: &Proposal<WalletFeeRule, NoteRef>,
) -> bool {
    proposal.steps().iter().any(|step| {
        step.payment_pools()
            .values()
            .any(|pool| *pool == PoolType::Shielded(ShieldedPool::Orchard))
    })
}

/// Pass-2 decision for the ordinary send/estimate paths: a pass-1 V6 proposal
/// is downgraded to a legacy V5 transaction iff every selected Orchard note is
/// legacy (V2) — so the change note stays V2 — and no step pays a
/// shielded-Orchard recipient. V3-only and mixed V2+V3 selections keep V6 with
/// an Ironwood (V3) change note — splitting mixed change per spent-note version
/// is a deliberate future item — and pre-activation proposals (`initial` of
/// `None`) are never rewritten.
///
/// `has_orchard_payment` gates out sends whose recipient is a shielded-Orchard
/// address: the V5 proposal would build fine but fail at execution with
/// `CrossAddressDisabled`, and that failure is past the point
/// [`propose_with_note_version_downgrade`]'s re-proposal fallback can catch it,
/// so such sends must stay V6. Orchard *change* is unaffected (it is not a
/// payment pool), so an Orchard→transparent V2 send still downgrades.
pub(super) fn should_downgrade_send_to_legacy_v5(
    initial: Option<TxVersion>,
    versions: &SelectedOrchardNoteVersions,
    has_orchard_payment: bool,
) -> bool {
    matches!(initial, Some(TxVersion::V6))
        && versions.has_v2
        && !versions.has_v3
        && !has_orchard_payment
}

/// Shared pass-2 of [`propose_send`] and [`estimate_fee`]: when
/// [`should_downgrade_send_to_legacy_v5`]
/// holds for the pass-1 proposal, re-propose as legacy V5 via `repropose` and
/// return that proposal with `Some(TxVersion::V5)`. Any re-proposal error keeps
/// the pass-1 (V6) proposal and version instead of failing the send;
/// `repropose` is a closure so tests can exercise that fallback directly.
///
/// (`estimate_send_max` deliberately does NOT funnel through here — see the
/// note there for why the quoted max stays at the V6 ceiling.)
///
/// Callers must build with the *returned* version (applied to the proposal
/// via `with_proposed_version` at PCZT/transaction construction) so the
/// built transaction matches the downgrade decision made here.
fn propose_with_note_version_downgrade<NoteRef, F>(
    pass1_proposal: Proposal<WalletFeeRule, NoteRef>,
    pass1_tx_version: Option<TxVersion>,
    repropose: F,
) -> (Proposal<WalletFeeRule, NoteRef>, Option<TxVersion>)
where
    F: FnOnce(Option<TxVersion>) -> Result<Proposal<WalletFeeRule, NoteRef>, String>,
{
    if !should_downgrade_send_to_legacy_v5(
        pass1_tx_version,
        &proposal_selected_orchard_note_versions(&pass1_proposal),
        proposal_has_orchard_payment(&pass1_proposal),
    ) {
        return (pass1_proposal, pass1_tx_version);
    }
    match repropose(Some(TxVersion::V5)) {
        Ok(proposal) => (proposal, Some(TxVersion::V5)),
        Err(e) => {
            log::warn!("Legacy-V5 re-proposal failed; keeping the pass-1 V6 proposal: {e}");
            (pass1_proposal, pass1_tx_version)
        }
    }
}

pub(super) struct ReservedInputSource<'a, I: InputSource> {
    pub(super) inner: &'a I,
    pub(super) reserved: &'a BTreeSet<I::NoteRef>,
    pub(super) migration_locks: &'a BTreeSet<(String, u32)>,
    pub(super) transparent_allowlist: Option<&'a HashSet<OutPoint>>,
}

impl<I: InputSource> ReservedInputSource<'_, I> {
    fn merged_excludes(&self, exclude: &[I::NoteRef]) -> Vec<I::NoteRef> {
        let mut merged = exclude.to_vec();
        merged.extend(self.reserved.iter().copied());
        merged.sort_unstable();
        merged.dedup();
        merged
    }

    fn note_is_locked<N>(&self, note: &ReceivedNote<I::NoteRef, N>) -> bool {
        let key = (
            format!("{}", note.txid()).to_lowercase(),
            note.output_index() as u32,
        );
        self.migration_locks.contains(&key)
    }

    fn append_migration_locked_note_ids<N>(
        &self,
        notes: &[ReceivedNote<I::NoteRef, N>],
        locked: &mut Vec<I::NoteRef>,
    ) {
        locked.extend(
            notes
                .iter()
                .filter(|note| self.note_is_locked(note))
                .map(|note| *note.internal_note_id()),
        );
    }

    fn migration_locked_note_ids(&self, notes: &ReceivedNotes<I::NoteRef>) -> Vec<I::NoteRef> {
        let mut locked = vec![];
        self.append_migration_locked_note_ids(notes.orchard(), &mut locked);
        self.append_migration_locked_note_ids(notes.ironwood(), &mut locked);
        locked
    }
}

impl<I: InputSource> InputSource for ReservedInputSource<'_, I> {
    type Error = I::Error;
    type AccountId = I::AccountId;
    type NoteRef = I::NoteRef;

    fn anchor_retention_interval(
        &self,
    ) -> zcash_client_backend::data_api::anchor_retention::AnchorRetentionInterval {
        self.inner.anchor_retention_interval()
    }

    fn get_spendable_note(
        &self,
        txid: &TxId,
        protocol: ShieldedPool,
        index: u32,
        target_height: wallet::TargetHeight,
        lock_filter: LockFilter<'_>,
    ) -> Result<Option<ReceivedNote<Self::NoteRef, Note>>, Self::Error> {
        Ok(self
            .inner
            .get_spendable_note(txid, protocol, index, target_height, lock_filter)?
            .filter(|note| !self.reserved.contains(note.internal_note_id()))
            .filter(|note| !self.note_is_locked(note)))
    }

    fn select_spendable_notes(
        &self,
        account: Self::AccountId,
        target_value: TargetValue,
        sources: &[ShieldedPool],
        target_height: wallet::TargetHeight,
        confirmations_policy: ConfirmationsPolicy,
        exclude: &[Self::NoteRef],
        lock_filter: LockFilter<'_>,
    ) -> Result<ReceivedNotes<Self::NoteRef>, Self::Error> {
        let selected = self.inner.select_spendable_notes(
            account,
            target_value,
            sources,
            target_height,
            confirmations_policy,
            &self.merged_excludes(exclude),
            lock_filter,
        )?;
        Ok(ReceivedNotes::new(
            selected.sapling().to_vec(),
            selected
                .orchard()
                .iter()
                .filter(|note| !self.note_is_locked(note))
                .cloned()
                .collect(),
            selected
                .ironwood()
                .iter()
                .filter(|note| !self.note_is_locked(note))
                .cloned()
                .collect(),
        ))
    }

    fn select_spendable_notes_for_consolidation(
        &self,
        account: Self::AccountId,
        value: Zatoshis,
        source: ShieldedPool,
        target_height: wallet::TargetHeight,
        confirmations_policy: ConfirmationsPolicy,
        exclude: &[Self::NoteRef],
        lock_filter: LockFilter<'_>,
        max_additional_notes: usize,
    ) -> Result<ConsolidationNotes<Self::NoteRef>, Self::Error> {
        let mut merged_excludes = self.merged_excludes(exclude);
        loop {
            let selected = self.inner.select_spendable_notes_for_consolidation(
                account,
                value,
                source,
                target_height,
                confirmations_policy,
                &merged_excludes,
                lock_filter,
                max_additional_notes,
            )?;
            let (funding, additional) = selected.into_parts();
            let mut newly_excluded = self.migration_locked_note_ids(&funding);
            newly_excluded.extend(self.migration_locked_note_ids(&additional));
            if newly_excluded.is_empty() {
                return Ok(ConsolidationNotes::from_parts(funding, additional));
            }

            merged_excludes.extend(newly_excluded);
            merged_excludes.sort_unstable();
            merged_excludes.dedup();
        }
    }

    fn select_unspent_notes(
        &self,
        account: Self::AccountId,
        sources: &[ShieldedPool],
        target_height: wallet::TargetHeight,
        exclude: &[Self::NoteRef],
        lock_filter: LockFilter<'_>,
    ) -> Result<ReceivedNotes<Self::NoteRef>, Self::Error> {
        let selected = self.inner.select_unspent_notes(
            account,
            sources,
            target_height,
            &self.merged_excludes(exclude),
            lock_filter,
        )?;
        Ok(ReceivedNotes::new(
            selected.sapling().to_vec(),
            selected
                .orchard()
                .iter()
                .filter(|note| !self.note_is_locked(note))
                .cloned()
                .collect(),
            selected
                .ironwood()
                .iter()
                .filter(|note| !self.note_is_locked(note))
                .cloned()
                .collect(),
        ))
    }

    fn get_account_metadata(
        &self,
        account: Self::AccountId,
        selector: &NoteFilter,
        target_height: wallet::TargetHeight,
        exclude: &[Self::NoteRef],
        lock_filter: LockFilter<'_>,
    ) -> Result<AccountMeta, Self::Error> {
        self.inner.get_account_metadata(
            account,
            selector,
            target_height,
            &self.merged_excludes(exclude),
            lock_filter,
        )
    }

    fn get_unspent_transparent_output(
        &self,
        outpoint: &OutPoint,
        target_height: wallet::TargetHeight,
    ) -> Result<Option<WalletTransparentOutput<Self::AccountId>>, Self::Error> {
        self.inner
            .get_unspent_transparent_output(outpoint, target_height)
    }

    fn get_spendable_transparent_outputs(
        &self,
        address: &TransparentAddress,
        target_height: wallet::TargetHeight,
        confirmations_policy: ConfirmationsPolicy,
        output_filter: CoinbaseFilter,
        lock_filter: LockFilter<'_>,
    ) -> Result<Vec<WalletTransparentOutput<Self::AccountId>>, Self::Error> {
        let mut outputs = self.inner.get_spendable_transparent_outputs(
            address,
            target_height,
            confirmations_policy,
            output_filter,
            lock_filter,
        )?;
        if let Some(allowed) = self.transparent_allowlist {
            outputs.retain(|output| allowed.contains(output.outpoint()));
        }
        Ok(outputs)
    }
}

fn build_send_max_proposal(
    db: &mut WalletDatabase,
    network: WalletNetwork,
    account_id: AccountUuid,
    to_address: &str,
    memo_str: Option<&str>,
    spend_pools: &[ShieldedPool],
    confirmations_policy: ConfirmationsPolicy,
) -> Result<Proposal<WalletFeeRule, <WalletDatabase as InputSource>::NoteRef>, String> {
    let to: zcash_address::ZcashAddress = to_address
        .parse()
        .map_err(|e| format!("Bad address: {e}"))?;
    let recipient_address: Address = to
        .clone()
        .convert_if_network(network.network_type())
        .map_err(|e| format!("Bad address: {e:?}"))?;
    let memo_bytes = match memo_str {
        Some(m) => {
            let bytes = MemoBytes::from(
                Memo::from_bytes(m.as_bytes()).map_err(|e| format!("Bad memo: {e}"))?,
            );
            Some(bytes)
        }
        None => None,
    };
    let target_height =
        wallet_target_height(db)?.ok_or("Wallet must sync before estimating send-max")?;
    let fee_rule =
        ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target_height));

    if matches!(recipient_address, Address::Transparent(_)) {
        return build_transparent_recipient_send_max_proposal(
            db,
            network,
            account_id,
            to,
            memo_bytes,
            fee_rule,
            spend_pools,
        );
    }

    let limits = super::tx_limits::tx_limits_for_account(db, account_id)?;
    match propose_send_max_transfer_with_limits::<_, _, _, Infallible>(
        db,
        &network,
        account_id,
        spend_pools,
        &fee_rule,
        to.clone(),
        memo_bytes.clone(),
        MaxSpendMode::MaxSpendable,
        confirmations_policy,
        &LockedInputPolicy::Exclude,
        None,
        Some(limits.backend),
    ) {
        Ok(proposal) => Ok(proposal),
        Err(WalletError::Proposal(ProposalError::TxLimitExceeded {
            actions_required,
            actions_max,
            bytes_estimated,
            bytes_max,
        })) => {
            // Re-run unconstrained only to inspect the oversized proposal and
            // compute the exact `consolidatable` flag for Dart's UX. If the
            // wallet also exceeds the NU7 consensus budget (`ShieldedBudget`),
            // we cannot establish that consolidation would fix this payment.
            if let Ok(unconstrained) = propose_send_max_transfer_with_limits::<_, _, _, Infallible>(
                db,
                &network,
                account_id,
                spend_pools,
                &fee_rule,
                to,
                memo_bytes,
                MaxSpendMode::MaxSpendable,
                confirmations_policy,
                &LockedInputPolicy::Exclude,
                None,
                None,
            ) {
                super::tx_limits::validate_proposal_limits(&unconstrained, network, limits)?;
            }
            Err(super::tx_limits::format_tx_limit_exceeded_error(
                actions_required,
                actions_max,
                bytes_estimated,
                bytes_max,
                false,
            ))
        }
        Err(e) => Err(format!("Propose max failed: {e}")),
    }
}

/// Pass-1 "ceiling" tx version for the wallet's current target height (see
/// [`proposed_tx_version_for_send`]); the ordinary send paths may still
/// downgrade it per [`should_downgrade_send_to_legacy_v5`].
fn proposed_tx_version_for_wallet_db(
    db: &WalletDatabase,
    network: WalletNetwork,
    context: &str,
) -> Result<Option<TxVersion>, String> {
    // The version depends only on the target height. Reading it through an
    // anchor query would fail before the send's own confirmation policy runs.
    let target_height = wallet_target_height(db)
        .map_err(|e| format!("Read chain state for {context}: {e}"))?
        .ok_or_else(|| format!("Wallet must sync before {context}"))?;
    Ok(proposed_tx_version_for_send(network, target_height))
}

/// Pass-1 "ceiling" tx version: `Some(V6)` once NU6.3 is active at the target
/// height, before [`should_downgrade_send_to_legacy_v5`] is applied to the
/// selected notes.
pub(super) fn proposed_tx_version_for_send(
    network: WalletNetwork,
    target_height: wallet::TargetHeight,
) -> Option<TxVersion> {
    if network.is_nu_active(
        consensus::NetworkUpgrade::Nu6_3,
        BlockHeight::from(target_height),
    ) {
        return Some(TxVersion::V6);
    }

    None
}

fn build_transparent_recipient_send_max_proposal(
    db: &mut WalletDatabase,
    network: WalletNetwork,
    account_id: AccountUuid,
    to: zcash_address::ZcashAddress,
    memo_bytes: Option<MemoBytes>,
    fee_rule: WalletFeeRule,
    spend_pools: &[ShieldedPool],
) -> Result<Proposal<WalletFeeRule, <WalletDatabase as InputSource>::NoteRef>, String> {
    let confirmations_policy = confirmations_policy();
    let (target_height, anchor_height) = db
        .get_target_and_anchor_heights(confirmations_policy.trusted())
        .map_err(|e| format!("Failed to read target height: {e}"))?
        .ok_or("Wallet must sync before sending max")?;

    let spendable_notes = db
        .select_spendable_notes(
            account_id,
            TargetValue::AllFunds(MaxSpendMode::MaxSpendable),
            spend_pools,
            target_height,
            confirmations_policy,
            &[],
            LockFilter::Policy(&LockedInputPolicy::Exclude),
        )
        .map_err(|e| format!("Select max inputs failed: {e}"))?;

    build_transparent_recipient_send_max_proposal_from_notes(
        network,
        target_height,
        anchor_height,
        to,
        memo_bytes,
        spendable_notes,
        fee_rule,
    )
}

fn build_transparent_recipient_send_max_proposal_from_notes<NoteRef>(
    network: WalletNetwork,
    target_height: TargetHeight,
    anchor_height: BlockHeight,
    to: zcash_address::ZcashAddress,
    memo_bytes: Option<MemoBytes>,
    spendable_notes: ReceivedNotes<NoteRef>,
    fee_rule: WalletFeeRule,
) -> Result<Proposal<WalletFeeRule, NoteRef>, String> {
    let input_total = spendable_notes
        .total_value()
        .map_err(|e| format!("Max input calculation failed: {e}"))?;
    let sapling_input_count = spendable_notes.sapling().len();
    let orchard_input_count = spendable_notes.orchard().len();
    let ironwood_input_count = spendable_notes.ironwood().len();

    let sapling_output_count = sapling_crypto::builder::BundleType::DEFAULT
        .num_outputs(sapling_input_count, 0)
        .map_err(|e| format!("Max Sapling bundle size failed: {e:?}"))?;
    // Count the two Orchard-family pools independently because V6 carries
    // legacy Orchard and Ironwood in separate bundles.
    let orchard_action_count = ::orchard::builder::BundleType::DEFAULT
        .num_actions(
            ::orchard::bundle::BundleVersion::orchard_v2().default_flags(),
            orchard_input_count,
            0,
        )
        .map_err(|e| format!("Max Orchard bundle size failed: {e:?}"))?;
    let ironwood_action_count = ::orchard::builder::BundleType::DEFAULT
        .num_actions(
            ::orchard::bundle::BundleVersion::ironwood_v3().default_flags(),
            ironwood_input_count,
            0,
        )
        .map_err(|e| format!("Max Ironwood bundle size failed: {e:?}"))?;

    let fee = fee_rule
        .fee_required(
            &network,
            BlockHeight::from(target_height),
            std::iter::empty::<TransparentInputSize>(),
            [P2PKH_STANDARD_OUTPUT_SIZE],
            sapling_input_count,
            sapling_output_count,
            orchard_action_count,
            zcash_primitives::transaction::fees::IronwoodFeeInputs::without_payloads(
                ironwood_action_count,
            ),
        )
        .map_err(|e| format!("Max fee calculation failed: {e}"))?;

    let total_to_recipient =
        (input_total - fee).ok_or("Insufficient shielded balance to cover fee")?;
    if total_to_recipient == Zatoshis::ZERO {
        return Err("Insufficient shielded balance to cover fee".to_string());
    }

    let payment = Payment::new(to, Some(total_to_recipient), memo_bytes, None, None, vec![])
        .map_err(|e| format!("Cannot create payment: {e:?}"))?;
    let request = TransactionRequest::new(vec![payment]).map_err(|e| format!("{e:?}"))?;

    let shielded_inputs = nonempty::NonEmpty::from_vec(spendable_notes.into_vec(&RetainAllNotes))
        .map(ShieldedInputs::from_parts)
        .ok_or("No shielded funds available to send")?;

    let balance = TransactionBalance::new(vec![], fee)
        .map_err(|e| format!("Max balance calculation failed: {e}"))?;

    Proposal::single_step(
        request,
        BTreeMap::from([(0usize, PoolType::TRANSPARENT)]),
        vec![],
        Some(shielded_inputs),
        anchor_height,
        balance,
        fee_rule,
        target_height,
        // Matches the flow's proposal policy (see zip317_helper callers).
        confirmations_policy(),
        false,
        network.is_nu_active(
            zcash_protocol::consensus::NetworkUpgrade::Nu6_3,
            BlockHeight::from(target_height),
        ),
    )
    .map_err(|e| format!("Propose transparent max failed: {e}"))
}

fn summarize_send_max_proposal<NoteRef>(
    proposal: &Proposal<WalletFeeRule, NoteRef>,
) -> Result<SendMaxEstimateResult, String> {
    let amount_zatoshi = proposal.steps().iter().try_fold(0u64, |acc, step| {
        let step_total = step
            .transaction_request()
            .total()
            .map_err(|e| format!("Max amount calculation failed: {e}"))?;
        let step_total = step_total.ok_or("Max amount calculation missing payment amount")?;
        acc.checked_add(u64::from(step_total))
            .ok_or_else(|| "Max amount overflow".to_string())
    })?;
    let needs_sapling_params = proposal
        .steps()
        .iter()
        .any(|step| step.involves(PoolType::Shielded(ShieldedPool::Sapling)));

    Ok(SendMaxEstimateResult {
        amount_zatoshi,
        fee_zatoshi: proposal_fee_zatoshi(proposal),
        needs_sapling_params,
    })
}

fn select_shielding_sources(
    account_receivers: HashMap<TransparentAddress, (TransparentKeyOrigin, Balance)>,
    shielding_threshold: Zatoshis,
) -> Result<(Vec<TransparentAddress>, Zatoshis), String> {
    let mut ephemeral = Vec::new();
    let mut non_ephemeral = Vec::new();

    for (address, (origin, balance)) in account_receivers {
        let spendable = balance.spendable_value();
        if spendable > Zatoshis::ZERO {
            if matches!(
                origin,
                TransparentKeyOrigin::Derived {
                    scope: TransparentKeyScope::EPHEMERAL
                }
            ) {
                ephemeral.push((address, spendable));
            } else {
                non_ephemeral.push((address, spendable));
            }
        }
    }

    // Match the SDK policy: spend all non-ephemeral transparent receivers
    // together, but never link more than one ephemeral receiver in a single
    // shielding transaction.
    let selected = if non_ephemeral.is_empty() {
        ephemeral
            .into_iter()
            .max_by_key(|(_, value)| u64::from(*value))
            .into_iter()
            .collect()
    } else {
        non_ephemeral
    };

    let mut total = Zatoshis::ZERO;
    let mut addresses = Vec::with_capacity(selected.len());
    for (address, value) in selected {
        total = (total + value).ok_or("Selected transparent balance overflow")?;
        addresses.push(address);
    }

    if addresses.is_empty() || total < shielding_threshold {
        return Err("No transparent funds available to shield above the fee threshold".to_string());
    }

    Ok((addresses, total))
}

fn proposal_fee_zatoshi<NoteRef>(proposal: &Proposal<WalletFeeRule, NoteRef>) -> u64 {
    proposal
        .steps()
        .iter()
        .map(|step| u64::from(step.balance().fee_required()))
        .sum()
}

fn proposal_shielded_zatoshi(proposal: &Proposal<WalletFeeRule, Infallible>) -> u64 {
    proposal
        .steps()
        .iter()
        .flat_map(|step| step.balance().proposed_change().iter())
        .map(|change| u64::from(change.value()))
        .sum()
}

fn ensure_transparent_shielding_pczt_targets_expected_pool(
    pczt_bytes: &[u8],
    ironwood_active_at_target: bool,
) -> Result<(), String> {
    let pczt = pczt::Pczt::parse(pczt_bytes)
        .map_err(|e| format!("Parse transparent shielding PCZT: {e:?}"))?;

    if ironwood_active_at_target {
        if *pczt.global().tx_version() != zcash_protocol::constants::V6_TX_VERSION {
            return Err(
                "Transparent shielding PCZT must use transaction v6 after NU6.3.".to_string(),
            );
        }
        if pczt.ironwood().actions().is_empty() {
            return Err("Transparent shielding PCZT did not target Ironwood.".to_string());
        }
        if !pczt.orchard().actions().is_empty() {
            return Err(
                "Transparent shielding PCZT unexpectedly contains legacy Orchard actions."
                    .to_string(),
            );
        }
    } else {
        if *pczt.global().tx_version() != zcash_protocol::constants::V5_TX_VERSION {
            return Err(
                "Transparent shielding PCZT must use transaction v5 before NU6.3.".to_string(),
            );
        }
        if pczt.orchard().actions().is_empty() {
            return Err("Transparent shielding PCZT did not target Orchard.".to_string());
        }
        if !pczt.ironwood().actions().is_empty() {
            return Err(
                "Pre-NU6.3 transparent shielding PCZT unexpectedly contains Ironwood actions."
                    .to_string(),
            );
        }
    }

    Ok(())
}

fn same_prepared_note_without_nullifier(
    lhs: &super::migration::PreparedOrchardNoteRef,
    rhs: &super::migration::PreparedOrchardNoteRef,
) -> bool {
    lhs.txid_hex.eq_ignore_ascii_case(&rhs.txid_hex)
        && lhs.output_index == rhs.output_index
        && lhs.value_zatoshi == rhs.value_zatoshi
        && lhs.note_version == rhs.note_version
}

fn orchard_anchor_and_witnesses_for_denomination_inputs(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    inputs: &[super::migration::DenominationStageInputRef],
) -> Result<Option<(orchard::Anchor, Vec<(String, orchard::tree::MerklePath)>)>, String> {
    if inputs.is_empty() {
        return Err("Denomination stage has no inputs".to_string());
    }

    let mut db = open_wallet_db(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let account = db
        .get_account(account_id)
        .map_err(|e| format!("{e}"))?
        .ok_or("Account not found")?;
    let orchard_fvk = account
        .ufvk()
        .and_then(|ufvk| ufvk.orchard().cloned())
        .ok_or("Orchard viewing key not available")?;
    let (_, anchor_height) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read anchor height: {e}"))?
        .ok_or("Wallet must sync before finalizing a denomination stage")?;
    // Select at the trusted anchor rather than through `get_spendable_note`.
    // The latter intentionally hides a note once any unexpired local
    // transaction spends it. After a reorg we need to reprove the same signed
    // effecting data, so the old unmined authorization must not hide the
    // stage-owned input from recovery.
    let available_notes = select_spendable_orchard_v2_notes(&db, account_id, anchor_height)?;

    let mut selected_notes = Vec::with_capacity(inputs.len());
    let mut nullifiers = Vec::with_capacity(inputs.len());
    for input in inputs {
        if input.note_version != 2 {
            return Err("Denomination stage input is not an Orchard V2 note".to_string());
        }
        let Some(selected) = available_notes.iter().find(|selected| {
            format!("{}", selected.txid()).eq_ignore_ascii_case(&input.txid_hex)
                && selected.output_index() as u32 == input.output_index
        }) else {
            return Ok(None);
        };
        let orchard_note = *selected.note();
        if orchard_note.version() != orchard::note::NoteVersion::V2 {
            return Err("Denomination stage input revalidated as non-V2 Orchard".to_string());
        }
        let selected_value: Zatoshis = orchard_note
            .value()
            .inner()
            .try_into()
            .map_err(|e| format!("Denomination stage input value invalid: {e}"))?;
        if u64::from(selected_value) != input.value_zatoshi {
            return Err("Denomination stage input value changed during revalidation".to_string());
        }
        let nullifier_hex = hex::encode(orchard_note.nullifier(&orchard_fvk).to_bytes());
        let expected_nullifier = input
            .nullifier_hex
            .as_deref()
            .ok_or("Denomination stage input nullifier is missing")?;
        if !nullifier_hex.eq_ignore_ascii_case(expected_nullifier) {
            return Err(
                "Denomination stage input nullifier changed during revalidation".to_string(),
            );
        }
        nullifiers.push(nullifier_hex);
        selected_notes.push(ReceivedNote::from_parts(
            *selected.internal_note_id(),
            *selected.txid(),
            selected.output_index(),
            orchard_note,
            selected.spending_key_scope(),
            selected.note_commitment_tree_position(),
            selected.mined_height(),
            selected.max_shielding_input_height(),
        ));
    }

    let (anchor, witnesses) = orchard_witnesses(&mut db, anchor_height, &selected_notes)?;
    if witnesses.len() != nullifiers.len() {
        return Err("Denomination stage witness count changed".to_string());
    }
    Ok(Some((
        anchor,
        nullifiers
            .into_iter()
            .zip(witnesses.into_iter().map(|(_, witness)| witness))
            .collect(),
    )))
}

fn orchard_anchor_and_witness_for_prepared_note(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    note_ref: &super::migration::PreparedOrchardNoteRef,
    preferred_anchor_boundary_height: Option<u32>,
    timing_policy: super::migration::MigrationTimingPolicy,
) -> Result<Option<(u32, orchard::Anchor, orchard::tree::MerklePath)>, String> {
    if note_ref.note_version != 2 {
        return Err("Prepared migration note is not an Orchard V2 note".to_string());
    }

    let mut db = open_wallet_db(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    db.get_account(account_id)
        .map_err(|e| format!("{e}"))?
        .ok_or("Account not found")?;

    let (_, anchor_height) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read anchor height: {e}"))?
        .ok_or("Wallet must sync before finalizing migration")?;
    let available_notes = select_spendable_orchard_v2_notes(&db, account_id, anchor_height)?;
    let Some(selected) = available_notes.iter().find(|selected| {
        format!("{}", selected.txid()).eq_ignore_ascii_case(&note_ref.txid_hex)
            && selected.output_index() as u32 == note_ref.output_index
    }) else {
        return Ok(None);
    };
    let orchard_note = *selected.note();
    if orchard_note.version() != orchard::note::NoteVersion::V2 {
        return Err("Prepared note revalidated as non-V2 Orchard".to_string());
    }
    let selected_value: Zatoshis = orchard_note
        .value()
        .inner()
        .try_into()
        .map_err(|e| format!("Prepared note value invalid: {e}"))?;
    if u64::from(selected_value) != note_ref.value_zatoshi {
        return Err("Prepared note value changed during revalidation".to_string());
    }
    let anchor_height_u32 = u32::from(anchor_height);
    let nu6_3_activation_height = nu6_3_activation_height_u32(network)?;
    let mined_height = selected
        .mined_height()
        .ok_or("Prepared migration note mined height unavailable")?;
    let mined_height = u32::from(mined_height);
    let checkpoint_heights = orchard_checkpoint_heights(&mut db)?;
    let policy_candidates = super::migration::zip318_anchor_candidate_boundaries_with_policy(
        network,
        timing_policy,
        anchor_height_u32,
        mined_height,
        nu6_3_activation_height,
    );
    let available_anchor_candidates =
        available_orchard_anchor_candidates(&policy_candidates, &checkpoint_heights, mined_height);
    let orchard_selected = ReceivedNote::from_parts(
        *selected.internal_note_id(),
        *selected.txid(),
        selected.output_index(),
        orchard_note,
        selected.spending_key_scope(),
        selected.note_commitment_tree_position(),
        selected.mined_height(),
        selected.max_shielding_input_height(),
    );
    let preferred = preferred_anchor_boundary_height.filter(|boundary| {
        super::migration::zip318_anchor_boundary_is_candidate_with_policy(
            network,
            timing_policy,
            *boundary,
            anchor_height_u32,
            mined_height,
            nu6_3_activation_height,
        ) && available_anchor_candidates
            .iter()
            .any(|(candidate, _)| candidate == boundary)
    });
    let mut witnessable_candidates = Vec::new();
    for (anchor_boundary_height, checkpoint_height) in available_anchor_candidates {
        let (orchard_anchor, mut orchard_inputs) = match migration_orchard_witnesses(
            &mut db,
            network,
            BlockHeight::from(checkpoint_height),
            std::slice::from_ref(&orchard_selected),
        ) {
            Ok(result) => result,
            Err(error) if is_orchard_witness_not_ready_error(&error) => continue,
            Err(error) => return Err(error),
        };
        let (_, witness) = orchard_inputs
            .pop()
            .ok_or("Prepared migration note witness missing")?;
        witnessable_candidates.push((anchor_boundary_height, orchard_anchor, witness));
    }
    let witnessable_boundaries = witnessable_candidates
        .iter()
        .map(|(boundary, _, _)| *boundary)
        .collect::<Vec<_>>();
    let selected_boundary = preferred
        .filter(|boundary| witnessable_boundaries.contains(boundary))
        .or_else(|| {
            super::migration::zip318_draw_anchor_boundary_from_available_with_policy(
                network,
                timing_policy,
                anchor_height_u32,
                &witnessable_boundaries,
            )
        });
    let Some(selected_boundary) = selected_boundary else {
        return Ok(None);
    };
    let selected_index = witnessable_candidates
        .iter()
        .position(|(boundary, _, _)| *boundary == selected_boundary)
        .ok_or("Selected Orchard migration witness disappeared")?;
    Ok(Some(witnessable_candidates.swap_remove(selected_index)))
}

fn orchard_witness_is_available_for_prepared_note(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    note_ref: &super::migration::PreparedOrchardNoteRef,
    preferred_anchor_boundary_height: Option<u32>,
    timing_policy: super::migration::MigrationTimingPolicy,
) -> Result<bool, String> {
    if note_ref.note_version != 2 {
        return Err("Prepared migration note is not an Orchard V2 note".to_string());
    }

    // Status polling must stay read-only: unlike proof finalization this path
    // neither retains checkpoints nor caches witness nodes.
    let mut db = open_wallet_db_readonly_with_timeout(db_path, network, READ_DB_BUSY_TIMEOUT)?;
    let account_id = parse_account_uuid(account_uuid)?;
    db.get_account(account_id)
        .map_err(|e| format!("{e}"))?
        .ok_or("Account not found")?;

    let Some((_, anchor_height)) = db
        .get_target_and_anchor_heights(super::migration::trusted_anchor_confirmations())
        .map_err(|e| format!("Failed to read anchor height: {e}"))?
    else {
        return Ok(false);
    };
    let available_notes = select_spendable_orchard_v2_notes(&db, account_id, anchor_height)?;
    let Some(selected) = available_notes.iter().find(|selected| {
        format!("{}", selected.txid()).eq_ignore_ascii_case(&note_ref.txid_hex)
            && selected.output_index() as u32 == note_ref.output_index
    }) else {
        return Ok(false);
    };
    let orchard_note = *selected.note();
    if orchard_note.version() != orchard::note::NoteVersion::V2 {
        return Err("Prepared note revalidated as non-V2 Orchard".to_string());
    }
    let selected_value: Zatoshis = orchard_note
        .value()
        .inner()
        .try_into()
        .map_err(|e| format!("Prepared note value invalid: {e}"))?;
    if u64::from(selected_value) != note_ref.value_zatoshi {
        return Err("Prepared note value changed during revalidation".to_string());
    }

    let anchor_height_u32 = u32::from(anchor_height);
    let mined_height = selected
        .mined_height()
        .ok_or("Prepared migration note mined height unavailable")?;
    let mined_height = u32::from(mined_height);
    let checkpoint_heights = orchard_checkpoint_heights(&mut db)?;
    let policy_candidates = super::migration::zip318_anchor_candidate_boundaries_with_policy(
        network,
        timing_policy,
        anchor_height_u32,
        mined_height,
        nu6_3_activation_height_u32(network)?,
    );
    let mut available_anchor_candidates =
        available_orchard_anchor_candidates(&policy_candidates, &checkpoint_heights, mined_height);
    if let Some(preferred) = preferred_anchor_boundary_height {
        if let Some(index) = available_anchor_candidates
            .iter()
            .position(|(boundary, _)| *boundary == preferred)
        {
            available_anchor_candidates.swap(0, index);
        }
    }

    for (_, checkpoint_height) in available_anchor_candidates {
        match orchard_witness_is_available(&mut db, BlockHeight::from(checkpoint_height), selected)
        {
            Ok(true) => return Ok(true),
            Ok(false) => {}
            Err(error) if is_orchard_witness_not_ready_error(&error) => {}
            Err(error) => return Err(error),
        }
    }
    Ok(false)
}

#[allow(clippy::too_many_arguments)]
fn rebuild_expired_software_migration_parts(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    run_id: &str,
    chain_tip_height: u32,
    recoveries: Vec<super::migration::PendingMigrationPartRecovery>,
    usk: &UnifiedSpendingKey,
    pending_password: &[u8],
    pending_salt_base64: &str,
) -> Result<(), String> {
    let retained_message_ids = super::migration::signed_child_message_ids_by_part(db_path, run_id)?;
    let timing_policy = super::migration::timing_policy_for_run(db_path, run_id, network)?;
    let generation = super::migration::ensure_rebuild_schedule_generation(
        db_path,
        run_id,
        network,
        chain_tip_height,
    )?
    .ok_or("Migration rebuild schedule generation is missing its recovery parts")?;
    let mut replacements = Vec::with_capacity(recoveries.len());
    let mut replacement_children = Vec::with_capacity(recoveries.len());

    for (index, recovery) in recoveries.into_iter().enumerate() {
        let schedule_block_offset = generation
            .offsets_by_txid
            .get(&recovery.old_txid_hex.to_ascii_lowercase())
            .copied()
            .ok_or("Migration rebuild schedule omitted a recovery part")?;
        let created = create_orchard_to_ironwood_pczt_from_note(
            db_path,
            network,
            account_uuid,
            run_id,
            &recovery.selected_note,
            (index + 1) as u32,
            schedule_block_offset,
            Some(generation.origin_height),
            timing_policy,
            true,
        )?
        .ok_or("Expired migration funding note is not spendable at a canonical anchor")?;
        if created.migrated_zatoshi != recovery.value_zatoshi {
            return Err("Expired migration denomination changed during rebuild".to_string());
        }
        if created.fee_zatoshi != recovery.fee_zatoshi {
            return Err(
                "Canonical migration fee changed while rebuilding an expired part".to_string(),
            );
        }

        let signed_pczt = sign_orchard_migration_pczt_with_usk(
            &created.base_pczt,
            &created.orchard_spend_action_indices,
            usk,
        )?;
        let sigs = super::pczt::extract_required_compact_sigs_from_signed_pczt(
            &created.base_pczt,
            &signed_pczt,
        )?;
        super::pczt::preflight_orchard_spend_auth_signatures(&created.base_pczt, &sigs)?;
        let proofed = super::pczt::add_proofs_to_pczt(&created.base_pczt, None, None)?;
        let extracted = super::pczt::apply_sigs_and_extract(&proofed, &sigs, None, None)?;
        let retained_message_id = retained_message_ids
            .get(&recovery.part_index)
            .ok_or("Retained migration signature record is missing for expired part")?;
        let metadata = super::migration::PendingMigrationTxMetadata {
            tx_kind: "migration".to_string(),
            funding_account_uuid: account_uuid.to_string(),
            selected_note: recovery.selected_note.clone(),
        };

        replacements.push(super::migration::PendingMigrationTxReplacement {
            old_txid_hex: recovery.old_txid_hex,
            replacement: super::migration::PendingMigrationTxInsert {
                part_index: recovery.part_index,
                txid_hex: extracted.txid.to_string(),
                raw_tx: extracted.raw_tx,
                target_height: created.target_height,
                anchor_boundary_height: created.anchor_boundary_height,
                expiry_height: created.expiry_height,
                scheduled_height: created.scheduled_height,
                value_zatoshi: created.migrated_zatoshi,
                fee_zatoshi: created.fee_zatoshi,
                selected_note: recovery.selected_note.clone(),
                metadata: metadata.clone(),
            },
        });
        replacement_children.push(super::migration::SignedMigrationPcztInsert {
            message_id: retained_message_id.clone(),
            child_index: recovery.part_index,
            base_pczt: created.base_pczt,
            sigs,
            target_height: created.target_height,
            anchor_boundary_height: created.anchor_boundary_height,
            expiry_height: created.expiry_height,
            scheduled_height: created.scheduled_height,
            value_zatoshi: created.migrated_zatoshi,
            fee_zatoshi: created.fee_zatoshi,
            selected_note: recovery.selected_note,
            metadata,
        });
    }

    super::migration::replace_resigned_pending_parts(
        db_path,
        run_id,
        network,
        chain_tip_height,
        replacements,
        replacement_children,
        pending_password,
        pending_salt_base64,
    )
}

fn finalize_presigned_migration_children(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    run_id: &str,
    pending_password: &[u8],
    pending_salt_base64: &str,
    policy: MigrationBroadcastPolicy<'_>,
) -> Result<usize, String> {
    if super::migration::signed_child_pczt_count(db_path, run_id)? == 0 {
        return Ok(0);
    }
    let next_height = u32::try_from(super::get_sync_progress(db_path, network)?.chain_tip_height)
        .map_err(|_| "Migration chain tip exceeds u32".to_string())?
        .saturating_add(1);
    let legacy_count =
        super::migration::legacy_expiry_signed_child_count(db_path, network, run_id, next_height)?;
    if legacy_count > 0 {
        let message = format!(
            "{legacy_count} migration transaction(s) were signed by an earlier version of Vizor with an outdated expiry. Review and approve a fresh schedule for the remaining Orchard balance."
        );
        super::migration::retire_run_for_rebuild(db_path, network, run_id, &message)?;
        return Err(message);
    }
    // Keystone persists one bounded QR batch at a time while the run remains
    // ready_to_migrate. Do not promote the first batch and move the run to
    // broadcast_scheduled before every remaining batch has been signed.
    if !super::migration::migration_part_assignment_complete(db_path, run_id)? {
        return Ok(0);
    }
    if !prepared_note_spend_metadata_is_available(db_path, run_id)? {
        let timing_policy = super::migration::timing_policy_for_run(db_path, run_id, network)?;
        if let Some(retry_height) = super::migration::prepared_notes_proof_ready_height(
            db_path,
            run_id,
            network,
            timing_policy,
        )? {
            super::migration::set_proof_retry_height(db_path, run_id, retry_height)?;
        }
        return Ok(0);
    }

    let timing_policy = super::migration::timing_policy_for_run(db_path, run_id, network)?;
    // Persist the first proof-ready height only when unset so later
    // next-anchor retries are not rewritten before the one-time rebase.
    if super::migration::proof_retry_height(db_path, run_id)?.is_none() {
        if let Some(ready_height) = super::migration::prepared_notes_proof_ready_height(
            db_path,
            run_id,
            network,
            timing_policy,
        )? {
            super::migration::set_proof_retry_height(db_path, run_id, ready_height)?;
        }
    }
    let current_scanned_height = current_migration_scanned_height(db_path, network)?;

    let signed_children = super::migration::signed_child_pczts_for_run(
        db_path,
        run_id,
        pending_password,
        pending_salt_base64,
    )?;
    if signed_children.is_empty() {
        return Ok(0);
    }
    let current_prepared = super::migration::prepared_notes_for_run(db_path, run_id)?;
    let already_pending = super::migration::pending_migration_note_outpoints(db_path, run_id)?;
    let signed_child_count = signed_children.len();
    let mut durable_retry_height = super::migration::next_anchor_retry_height_after(
        network,
        timing_policy,
        current_scanned_height,
    )?;
    if let Some(ready_height) = super::migration::prepared_notes_proof_ready_height(
        db_path,
        run_id,
        network,
        timing_policy,
    )? {
        durable_retry_height = durable_retry_height.max(ready_height);
    }
    let proof_limit = policy.proof_limit(signed_child_count);
    let mut finalized_count = 0usize;
    let mut deferred_child_seen = false;
    let mut stopped_at_proof_limit = false;
    for (child_index, child) in signed_children.into_iter().enumerate() {
        if policy.is_cancelled() {
            break;
        }
        if finalized_count >= proof_limit {
            stopped_at_proof_limit = true;
            break;
        }
        if already_pending.contains(&(
            child.selected_note.txid_hex.to_ascii_lowercase(),
            child.selected_note.output_index,
        )) {
            continue;
        }
        let current_note = current_prepared
            .iter()
            .find(|note| same_prepared_note_without_nullifier(note, &child.selected_note))
            .ok_or("Prepared migration notes changed before child finalization")?;
        let Some((anchor_boundary_height, orchard_anchor, orchard_witness)) =
            (match orchard_anchor_and_witness_for_prepared_note(
                db_path,
                network,
                account_uuid,
                current_note,
                child.anchor_boundary_height,
                timing_policy,
            ) {
                Ok(result) => result,
                Err(e) if is_orchard_witness_not_ready_error(&e) => {
                    deferred_child_seen = true;
                    continue;
                }
                Err(e) => return Err(e),
            })
        else {
            deferred_child_seen = true;
            continue;
        };
        let current_note_nullifier_hex = current_note
            .nullifier_hex
            .as_deref()
            .ok_or("Prepared migration note nullifier unavailable")?;

        // Set the real anchor/witness on the base before proving — Orchard
        // proofs depend on the real anchor. The stored spend-authorization
        // signatures are anchor-independent (the ZIP-244 spend-auth sighash does
        // not commit to the anchor), so we apply them directly onto the proofed
        // base via the compact path instead of re-anchoring a full signed PCZT.
        let base_pczt = super::pczt::set_orchard_anchor_and_witness(
            &child.base_pczt,
            orchard_anchor,
            &orchard_witness,
            current_note_nullifier_hex,
        )?;
        log::debug!(
            "migration: proving child {}/{} for run {}",
            child_index + 1,
            signed_child_count,
            run_id,
        );
        let pczt_with_proofs = super::pczt::add_proofs_to_pczt(&base_pczt, None, None)?;
        let extracted =
            super::pczt::apply_sigs_and_extract(&pczt_with_proofs, &child.sigs, None, None)?;
        log::debug!(
            "migration: proved child {}/{} for run {} as {} from {}:{}",
            child_index + 1,
            signed_child_count,
            run_id,
            extracted.txid,
            current_note.txid_hex,
            current_note.output_index,
        );
        let pending_insert = super::migration::PendingMigrationTxInsert {
            part_index: child.child_index,
            txid_hex: extracted.txid.to_string(),
            raw_tx: extracted.raw_tx,
            target_height: child.target_height,
            anchor_boundary_height: Some(anchor_boundary_height),
            expiry_height: child.expiry_height,
            scheduled_height: child.scheduled_height,
            value_zatoshi: child.value_zatoshi,
            fee_zatoshi: child.fee_zatoshi,
            selected_note: current_note.clone(),
            metadata: super::migration::PendingMigrationTxMetadata {
                tx_kind: child.metadata.tx_kind,
                funding_account_uuid: child.metadata.funding_account_uuid,
                selected_note: current_note.clone(),
            },
        };
        let next_finalized_count = finalized_count
            .checked_add(1)
            .ok_or("Finalized migration proof count overflow")?;
        let remaining_child_retry_height = if next_finalized_count >= proof_limit {
            durable_retry_height
        } else {
            // If this foreground attempt is interrupted within its approved
            // k-max batch, the remaining children are still eligible at the
            // current anchor. Do not make the user wait for a new bucket.
            current_scanned_height
        };
        // Persist each completed proof independently so an OS expiration loses
        // at most the proof that is currently in flight. At the batch boundary,
        // advance the retry height atomically with the final persisted proof.
        super::migration::promote_signed_child_pczts_to_pending_txs(
            db_path,
            run_id,
            vec![pending_insert],
            current_scanned_height,
            remaining_child_retry_height,
            pending_password,
            pending_salt_base64,
        )?;
        finalized_count = next_finalized_count;
    }

    let remaining_signed_child_count = super::migration::signed_child_pczt_count(db_path, run_id)?;
    if remaining_signed_child_count > 0 && !policy.is_cancelled() {
        let mut retry_height = super::migration::next_anchor_retry_height_after(
            network,
            timing_policy,
            current_migration_scanned_height(db_path, network)?,
        )?;
        if let Some(ready_height) = super::migration::prepared_notes_proof_ready_height(
            db_path,
            run_id,
            network,
            timing_policy,
        )? {
            retry_height = retry_height.max(ready_height);
        }
        if deferred_child_seen && !stopped_at_proof_limit {
            defer_presigned_proof_until(db_path, run_id, retry_height)?;
        } else if finalized_count > 0 || stopped_at_proof_limit {
            super::migration::set_proof_retry_height(db_path, run_id, retry_height)?;
        }
    }

    Ok(finalized_count)
}

fn finalize_ready_denomination_stages(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    run_id: &str,
    pending_password: &[u8],
    pending_salt_base64: &str,
    policy: MigrationBroadcastPolicy<'_>,
) -> Result<usize, String> {
    let stages = {
        let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
        super::migration::denomination_stages_for_run(
            &conn,
            run_id,
            pending_password,
            pending_salt_base64,
        )?
    };
    if stages.is_empty() {
        return Ok(0);
    }

    let awaiting_count = stages
        .iter()
        .filter(|stage| stage.status == super::migration::DenominationStageStatus::AwaitingInputs)
        .count();
    let proof_limit = policy.proof_limit(awaiting_count);
    let mut promoted_count = 0usize;
    for stage in stages
        .iter()
        .filter(|stage| stage.status == super::migration::DenominationStageStatus::AwaitingInputs)
    {
        if policy.is_cancelled() || promoted_count >= proof_limit {
            break;
        }
        let Some((anchor, witnesses)) = (match orchard_anchor_and_witnesses_for_denomination_inputs(
            db_path,
            network,
            account_uuid,
            &stage.inputs,
        ) {
            Ok(result) => result,
            Err(e) if is_orchard_witness_not_ready_error(&e) => return Ok(promoted_count),
            Err(e) => return Err(e),
        }) else {
            continue;
        };
        let base_pczt = super::pczt::set_orchard_anchor_and_witnesses(
            &stage.base_pczt,
            anchor,
            witnesses
                .iter()
                .map(|(nullifier, witness)| (nullifier.as_str(), witness)),
        )?;
        let pczt_with_proofs = super::pczt::add_proofs_to_pczt(&base_pczt, None, None)?;
        let extracted =
            super::pczt::apply_sigs_and_extract(&pczt_with_proofs, &stage.sigs, None, None)?;
        if !extracted
            .txid
            .to_string()
            .eq_ignore_ascii_case(&stage.expected_txid_hex)
        {
            return Err(format!(
                "Denomination stage {} extracted an unexpected txid",
                stage.stage_index
            ));
        }

        let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
        super::migration::promote_awaiting_denomination_stage(
            &conn,
            run_id,
            stage.stage_index,
            &stage.expected_txid_hex,
            extracted.raw_tx,
            pending_password,
            pending_salt_base64,
        )?;
        promoted_count = promoted_count
            .checked_add(1)
            .ok_or("Finalized denomination proof count overflow")?;
    }
    Ok(promoted_count)
}

fn expired_denomination_stage_count(
    conn: &rusqlite::Connection,
    run_id: &str,
    observed_height: u32,
) -> Result<u32, String> {
    let expired_unbroadcast = super::migration::expired_unbroadcast_denomination_stage_count(
        conn,
        run_id,
        observed_height,
    )?;
    let expired_broadcasted = super::migration::expired_broadcasted_denomination_stage_count(
        conn,
        run_id,
        observed_height,
    )?;
    let expired_count = expired_unbroadcast
        .checked_add(expired_broadcasted)
        .ok_or("Expired migration preparation count overflow")?;
    Ok(expired_count)
}

/// Retires a run only after wallet scanning reaches a stage expiry. Retirement
/// unlocks inputs, so an unscanned chain tip cannot be used here.
fn retire_expired_denomination_run(
    db_path: &str,
    network: WalletNetwork,
    run_id: &str,
    scanned_height: u32,
) -> Result<Option<CreatedBroadcastResult>, String> {
    let expired_count = {
        let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
        expired_denomination_stage_count(&conn, run_id, scanned_height)?
    };
    if expired_count == 0 {
        return Ok(None);
    }

    let message = format!(
        "{expired_count} migration preparation transaction(s) expired before confirmation. Restart migration to rebuild the preparation schedule with fresh expiry heights."
    );
    super::migration::retire_run_for_rebuild(db_path, network, run_id, &message)?;
    Ok(Some(CreatedBroadcastResult {
        broadcast_failure_kind: None,
        txids: String::new(),
        status: super::migration::PHASE_FAILED_TERMINAL,
        broadcasted_count: 0,
        total_count: expired_count,
        message: Some(message),
        notices: Vec::new(),
    }))
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum DenominationStageBroadcastReadiness {
    AwaitingHeight,
    AwaitingExpiryScan,
    Ready,
}

fn denomination_stage_broadcast_readiness(
    preparation_timing_policy: super::migration::PreparationTimingPolicy,
    stage: &super::migration::PendingRawDenominationStage,
    chain_tip_height: u32,
) -> DenominationStageBroadcastReadiness {
    // Preparation stages created before canonical expiries were introduced
    // persist zero as the transaction's no-expiry sentinel. Preserve that
    // meaning so an in-flight legacy run can finish instead of waiting forever
    // for an expiry scan that deliberately excludes zero-expiry stages.
    if stage.expiry_height > 0 && stage.expiry_height <= chain_tip_height {
        DenominationStageBroadcastReadiness::AwaitingExpiryScan
    } else if preparation_timing_policy == super::migration::PreparationTimingPolicy::Immediate
        || stage.effective_broadcast_height() <= chain_tip_height
    {
        DenominationStageBroadcastReadiness::Ready
    } else {
        DenominationStageBroadcastReadiness::AwaitingHeight
    }
}

fn denomination_expiry_scan_wait_result(txids: &str, total_count: u32) -> CreatedBroadcastResult {
    CreatedBroadcastResult {
        broadcast_failure_kind: None,
        txids: txids.to_string(),
        status: CreatedBroadcastResult::PENDING_BROADCAST,
        broadcasted_count: 0,
        total_count,
        message: Some(
            "Migration preparation reached its expiry height. Waiting for wallet sync to determine whether the preparation schedule must be rebuilt."
                .to_string(),
        ),
        notices: Vec::new(),
    }
}

async fn broadcast_pending_denomination_stages(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    run_id: &str,
    pending_password: &[u8],
    pending_salt_base64: &str,
    policy: MigrationBroadcastPolicy<'_>,
) -> Result<Option<CreatedBroadcastResult>, String> {
    let progress = super::get_sync_progress(db_path, network)?;
    let scanned_height = u32::try_from(progress.scanned_height)
        .map_err(|_| "Migration scanned height exceeds u32".to_string())?;
    let known_chain_tip_height = u32::try_from(progress.chain_tip_height)
        .map_err(|_| "Migration chain tip exceeds u32".to_string())?;
    if let Some(result) = retire_expired_denomination_run(db_path, network, run_id, scanned_height)?
    {
        return Ok(Some(result));
    }
    let (pending, expired_at_known_tip, stage_count) = {
        let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
        let pending = super::migration::pending_raw_denomination_stages(
            &conn,
            run_id,
            pending_password,
            pending_salt_base64,
        )?;
        let expired_at_known_tip =
            expired_denomination_stage_count(&conn, run_id, known_chain_tip_height)?;
        let stage_count = super::migration::denomination_stage_status_counts(&conn, run_id)?.total;
        (pending, expired_at_known_tip, stage_count)
    };
    let txids = pending
        .iter()
        .map(|stage| stage.expected_txid_hex.as_str())
        .collect::<Vec<_>>()
        .join(",");
    if expired_at_known_tip > 0 {
        return Ok(Some(denomination_expiry_scan_wait_result(
            &txids,
            stage_count,
        )));
    }
    if pending.is_empty() {
        return Ok(None);
    }
    let preparation_timing_policy =
        super::migration::preparation_timing_policy_for_run(db_path, run_id)?;
    let total_count = u32::try_from(pending.len())
        .map_err(|_| "Pending denomination stage count exceeds u32".to_string())?;
    if !pending.iter().any(|stage| {
        denomination_stage_broadcast_readiness(
            preparation_timing_policy,
            stage,
            known_chain_tip_height,
        ) == DenominationStageBroadcastReadiness::Ready
    }) {
        return Ok(None);
    }
    if policy.is_cancelled() {
        return Ok(Some(CreatedBroadcastResult {
            broadcast_failure_kind: None,
            txids,
            status: CreatedBroadcastResult::PENDING_BROADCAST,
            broadcasted_count: 0,
            total_count,
            message: Some(
                "Background migration stopped before denomination broadcast.".to_string(),
            ),
            notices: Vec::new(),
        }));
    }
    let live_chain_tip_height = match live_chain_tip_height(lightwalletd_url).await {
        Ok(height) => height,
        Err(e) => {
            return Ok(Some(CreatedBroadcastResult {
                broadcast_failure_kind: None,
                txids,
                status: CreatedBroadcastResult::PENDING_BROADCAST,
                broadcasted_count: 0,
                total_count,
                message: Some(e),
                notices: Vec::new(),
            }));
        }
    };
    let chain_tip_height = known_chain_tip_height.max(live_chain_tip_height);
    let expired_at_live_tip = {
        let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
        expired_denomination_stage_count(&conn, run_id, chain_tip_height)?
    };
    if expired_at_live_tip > 0 {
        return Ok(Some(denomination_expiry_scan_wait_result(
            &txids,
            stage_count,
        )));
    }
    if super::migration::network_upgrade_holds_broadcasts(
        db_path,
        network,
        run_id,
        chain_tip_height,
    )? {
        return Ok(Some(CreatedBroadcastResult {
            broadcast_failure_kind: None,
            txids,
            status: CreatedBroadcastResult::PENDING_BROADCAST,
            broadcasted_count: 0,
            total_count,
            message: Some(network_upgrade::MIGRATION_HOLD_MESSAGE.to_string()),
            notices: Vec::new(),
        }));
    }
    let due = pending
        .iter()
        .filter(|stage| {
            denomination_stage_broadcast_readiness(
                preparation_timing_policy,
                stage,
                chain_tip_height,
            ) == DenominationStageBroadcastReadiness::Ready
        })
        .collect::<Vec<_>>();

    let mut broadcasted_count = 0u32;
    let broadcast_limit =
        if preparation_timing_policy == super::migration::PreparationTimingPolicy::Zip318Spaced {
            1
        } else {
            policy.limit(due.len())
        };
    for stage in due.into_iter().take(broadcast_limit) {
        let stage_was_overdue = stage.effective_broadcast_height() < chain_tip_height;
        let result =
            submit_migration_transaction(lightwalletd_url, network, &stage.raw_tx, policy, || {
                super::migration::mark_denomination_broadcast_attempted(
                    db_path,
                    run_id,
                    &stage.expected_txid_hex,
                )
            })
            .await?;
        let failure = match result {
            MigrationSubmission::Cancelled => break,
            MigrationSubmission::Accepted => None,
            // Nothing was sent, but an earlier attempt may have been, so
            // its marker stays until that attempt is reconciled.
            MigrationSubmission::BranchChanged(e) => Some(e),
            MigrationSubmission::Failed(e) => {
                if migration_broadcast_failure_requires_rebuild(&e) {
                    super::migration::clear_denomination_broadcast_attempted(
                        db_path,
                        run_id,
                        &stage.expected_txid_hex,
                    )?;
                }
                Some(e)
            }
        };
        if let Some(e) = failure {
            return Ok(Some(CreatedBroadcastResult {
                broadcast_failure_kind: None,
                txids,
                status: if broadcasted_count == 0 {
                    CreatedBroadcastResult::PENDING_BROADCAST
                } else {
                    CreatedBroadcastResult::PARTIAL_BROADCAST
                },
                broadcasted_count,
                total_count,
                message: Some(format!(
                    "Denomination split broadcast failed for {}: {e}",
                    stage.expected_txid_hex
                )),
                notices: Vec::new(),
            }));
        }

        if let Err(e) = decrypt_and_store_migration_tx(db_path, network, &stage.raw_tx) {
            let message =
                migration_storage_retry_message("Denomination split", &stage.expected_txid_hex, &e);
            log::warn!("migration: {message}");
            return Ok(Some(CreatedBroadcastResult {
                broadcast_failure_kind: None,
                txids,
                status: if broadcasted_count == 0 {
                    CreatedBroadcastResult::PENDING_BROADCAST
                } else {
                    CreatedBroadcastResult::PARTIAL_BROADCAST
                },
                broadcasted_count,
                total_count,
                message: Some(message),
                notices: Vec::new(),
            }));
        }

        let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
        let tx = conn
            .unchecked_transaction()
            .map_err(|e| format!("Begin migration denomination broadcast transition: {e}"))?;
        super::migration::mark_denomination_stage_broadcasted(
            &tx,
            run_id,
            &stage.expected_txid_hex,
        )?;
        if preparation_timing_policy == super::migration::PreparationTimingPolicy::Zip318Spaced
            && stage_was_overdue
        {
            super::migration::rerandomize_remaining_preparation_broadcast_heights(
                &tx,
                run_id,
                network,
                chain_tip_height,
                &mut OsRng,
            )?;
        }
        tx.commit()
            .map_err(|e| format!("Commit migration denomination broadcast transition: {e}"))?;
        broadcasted_count = broadcasted_count
            .checked_add(1)
            .ok_or("Broadcasted denomination stage count overflow")?;
        log::info!(
            "migration: broadcast denomination stage {} ({})",
            stage.stage_index,
            stage.expected_txid_hex
        );
    }
    Ok(Some(CreatedBroadcastResult {
        broadcast_failure_kind: None,
        txids,
        status: if broadcasted_count == 0 {
            CreatedBroadcastResult::PENDING_BROADCAST
        } else {
            super::migration::PHASE_WAITING_DENOM_CONFIRMATIONS
        },
        broadcasted_count,
        total_count,
        message: Some(if policy.is_cancelled() {
            "Background migration stopped before the next denomination broadcast.".to_string()
        } else if broadcasted_count < total_count
            && (policy.max_per_step.is_some()
                || preparation_timing_policy
                    == super::migration::PreparationTimingPolicy::Zip318Spaced)
        {
            "One denomination stage was submitted. Remaining stages will continue on later migration advances."
                .to_string()
        } else if total_count == 1 {
            "Denomination split stage was created. Migration will continue after confirmation."
                .to_string()
        } else {
            format!(
                "{total_count} independent denomination split stages were created. Migration will continue after confirmation."
            )
        }),
        notices: Vec::new(),
    }))
}

async fn broadcast_due_scheduled_migration_txs(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    run_id: &str,
    pending_password: &[u8],
    pending_salt_base64: &str,
    fallback_total_count: u32,
    fallback_migrated_zatoshi: u64,
    policy: MigrationBroadcastPolicy<'_>,
) -> Result<MigrationBroadcastAdvance, String> {
    let totals_before = super::migration::pending_totals_for_run(db_path, run_id)?;
    if totals_before.total_count == 0 {
        return Ok(MigrationBroadcastAdvance::without_acceptance(
            migration_result_from_pending_totals(
                totals_before,
                super::migration::PHASE_READY_TO_MIGRATE,
                Some("No signed migration transactions are scheduled yet.".to_string()),
                fallback_total_count,
                fallback_migrated_zatoshi,
            ),
        ));
    }

    let chain_tip_height =
        u32::try_from(super::get_sync_progress(db_path, network)?.chain_tip_height)
            .map_err(|_| "Migration chain tip exceeds u32".to_string())?;
    // Store accepted-but-unstored rows before fee-policy retirement and before
    // expiry handling. Policy rebuild would otherwise go terminal and release
    // locks without recording network-accepted state; expiry flips
    // `broadcasted` → `needs_resign` and would drop rows out of store-retry.
    // Unresolved store gaps return Err so callers cannot fall through.
    if let Some(message) = retry_store_then_pending_migration_policy_rebuild_message(
        db_path,
        network,
        run_id,
        chain_tip_height,
        pending_password,
        pending_salt_base64,
    )? {
        super::migration::retire_run_for_rebuild(db_path, network, run_id, &message)?;
        return Ok(MigrationBroadcastAdvance::without_acceptance(
            migration_result_from_pending_totals(
                totals_before,
                super::migration::PHASE_FAILED_TERMINAL,
                Some(message),
                fallback_total_count,
                fallback_migrated_zatoshi,
            ),
        ));
    }

    // Before expiry and broadcast-height recovery: parts the upgrade holds
    // wait for its stop rather than new signatures. After sleep the wallet's
    // tip can trail the server's by more than the hold window, so hold on
    // whichever is later, and send nothing while the server's is unknown.
    let hold_tip_height = match live_chain_tip_height(lightwalletd_url).await {
        Ok(live) => chain_tip_height.max(live),
        Err(e) => {
            let status = super::migration::run_phase(db_path, run_id)?;
            return Ok(MigrationBroadcastAdvance::without_acceptance(
                migration_result_from_pending_totals(
                    totals_before,
                    &status,
                    Some(e),
                    fallback_total_count,
                    fallback_migrated_zatoshi,
                ),
            ));
        }
    };
    if super::migration::network_upgrade_holds_broadcasts(
        db_path,
        network,
        run_id,
        hold_tip_height,
    )? {
        let status = super::migration::run_phase(db_path, run_id)?;
        return Ok(MigrationBroadcastAdvance::without_acceptance(
            migration_result_from_pending_totals(
                totals_before,
                &status,
                Some(network_upgrade::MIGRATION_HOLD_MESSAGE.to_string()),
                fallback_total_count,
                fallback_migrated_zatoshi,
            ),
        ));
    }
    let expired_count =
        super::migration::expired_unconfirmed_pending_count(db_path, run_id, chain_tip_height)?;
    if expired_count > 0 {
        let message = format!(
            "{expired_count} migration transaction(s) expired before confirmation. Re-sign the affected denomination(s) with fresh anchors and expiry heights."
        );
        super::migration::mark_expired_pending_parts_for_resign(db_path, run_id, chain_tip_height)?;
        return Ok(MigrationBroadcastAdvance::without_acceptance(
            migration_result_from_pending_totals(
                totals_before,
                super::migration::PHASE_READY_TO_MIGRATE,
                Some(message),
                fallback_total_count,
                fallback_migrated_zatoshi,
            ),
        ));
    }
    let noncanonical_due_count =
        super::migration::mark_due_parts_with_noncanonical_broadcast_height_for_resign(
            db_path,
            run_id,
            chain_tip_height,
        )?;
    if noncanonical_due_count > 0 {
        let totals = super::migration::pending_totals_for_run(db_path, run_id)?;
        return Ok(MigrationBroadcastAdvance::without_acceptance(
            migration_result_from_pending_totals(
                totals,
                super::migration::PHASE_READY_TO_MIGRATE,
                Some(format!(
                    "{noncanonical_due_count} migration transaction(s) crossed a ZIP 318 expiry boundary and need fresh signatures."
                )),
                fallback_total_count,
                fallback_migrated_zatoshi,
            ),
        ));
    }
    let due = super::migration::due_pending_txs(
        db_path,
        run_id,
        chain_tip_height,
        pending_password,
        pending_salt_base64,
    )?;
    if due.is_empty() {
        let status = super::migration::run_phase(db_path, run_id)?;
        let message = if status == super::migration::PHASE_BROADCAST_SCHEDULED
            && super::migration::next_scheduled_height(db_path, run_id)?.is_none()
        {
            "Migration is waiting to prepare the next transaction."
        } else {
            "Migration transactions are scheduled for delayed broadcast."
        };
        return Ok(MigrationBroadcastAdvance::without_acceptance(
            migration_result_from_pending_totals(
                totals_before,
                &status,
                Some(message.to_string()),
                fallback_total_count,
                fallback_migrated_zatoshi,
            ),
        ));
    }
    if policy.is_cancelled() {
        return Ok(MigrationBroadcastAdvance::without_acceptance(
            migration_result_from_pending_totals(
                totals_before,
                super::migration::PHASE_BROADCAST_SCHEDULED,
                Some(MIGRATION_BROADCAST_STOPPED.to_string()),
                fallback_total_count,
                fallback_migrated_zatoshi,
            ),
        ));
    }

    super::migration::mark_run_phase(db_path, run_id, super::migration::PHASE_BROADCASTING, None)?;
    let mut accepted_txids = Vec::new();
    let mut cancelled = false;
    for pending in due.into_iter().take(policy.limit(usize::MAX)) {
        let result = submit_migration_transaction(
            lightwalletd_url,
            network,
            &pending.raw_tx,
            policy,
            || {
                super::migration::mark_pending_broadcast_attempted(
                    db_path,
                    run_id,
                    &pending.txid_hex,
                )
            },
        )
        .await?;
        if matches!(result, MigrationSubmission::Cancelled) {
            super::migration::mark_run_phase(
                db_path,
                run_id,
                super::migration::PHASE_BROADCAST_SCHEDULED,
                Some(MIGRATION_BROADCAST_STOPPED),
            )?;
            cancelled = true;
            break;
        }
        let rebuild_tip = match &result {
            MigrationSubmission::BranchChanged(_) => {
                confirmed_migration_branch_change(
                    lightwalletd_url,
                    network,
                    chain_tip_height,
                    &pending.raw_tx,
                )
                .await
            }
            MigrationSubmission::Failed(e) if migration_broadcast_failure_requires_rebuild(e) => {
                Some(live_chain_tip_height(lightwalletd_url).await?)
            }
            _ => None,
        };
        let branch_changed = matches!(result, MigrationSubmission::BranchChanged(_));
        if let MigrationSubmission::Failed(e) | MigrationSubmission::BranchChanged(e) = result {
            log::error!(
                "migration: broadcast failed for {}: {}",
                pending.txid_hex,
                e,
            );
            let message = format!(
                "Migration broadcast failed for {}. Error: {e}",
                pending.txid_hex
            );
            if let Some(live_tip) = rebuild_tip {
                if super::migration::stop_run_if_network_upgrade_invalidated(
                    db_path, network, run_id, live_tip,
                )? {
                    let totals = super::migration::pending_totals_for_run(db_path, run_id)?;
                    return Ok(MigrationBroadcastAdvance::without_acceptance(
                        migration_result_from_pending_totals(
                            totals,
                            super::migration::PHASE_STOPPED_BY_UPGRADE,
                            Some(network_upgrade::MIGRATION_STOP_MESSAGE.to_string()),
                            fallback_total_count,
                            fallback_migrated_zatoshi,
                        ),
                    ));
                }
                let reason = if branch_changed {
                    "was signed for a different network branch"
                } else {
                    "was rejected by the network"
                };
                let rebuild_message = format!(
                    "Migration transaction {} {reason}. Review and approve a fresh schedule for the remaining Orchard balance. Error: {e}",
                    pending.txid_hex
                );
                super::migration::retire_run_for_rebuild(
                    db_path,
                    network,
                    run_id,
                    &rebuild_message,
                )?;
                let totals = super::migration::pending_totals_for_run(db_path, run_id)?;
                return Ok(MigrationBroadcastAdvance::without_acceptance(
                    migration_result_from_pending_totals(
                        totals,
                        super::migration::PHASE_FAILED_TERMINAL,
                        Some(rebuild_message),
                        fallback_total_count,
                        fallback_migrated_zatoshi,
                    ),
                ));
            }
            super::migration::mark_run_phase(
                db_path,
                run_id,
                super::migration::PHASE_FAILED_RECOVERABLE,
                Some(&message),
            )?;
            let totals = super::migration::pending_totals_for_run(db_path, run_id)?;
            return Ok(MigrationBroadcastAdvance::without_acceptance(
                migration_result_from_pending_totals(
                    totals,
                    super::migration::PHASE_FAILED_RECOVERABLE,
                    Some(message),
                    fallback_total_count,
                    fallback_migrated_zatoshi,
                ),
            ));
        }

        let recorded = match record_accepted_scheduled_migration_tx(
            db_path,
            network,
            run_id,
            &pending,
            fallback_total_count,
            fallback_migrated_zatoshi,
            decrypt_and_store_migration_tx,
        ) {
            Ok(recorded) => recorded,
            Err(error) => {
                return Ok(accepted_migration_processing_failure_result(
                    &totals_before,
                    vec![pending.txid_hex.clone()],
                    error,
                    fallback_total_count,
                    fallback_migrated_zatoshi,
                ));
            }
        };
        let wallet_overdue_redraw_tip = policy
            .wallet_overdue_redraw_floor
            .map_or(chain_tip_height, |floor| chain_tip_height.max(floor));
        if let Some(mut result) = recorded {
            if policy.reschedule_wallet_overdue {
                if let Err(error) =
                    super::migration::reschedule_wallet_overdue_pending_txs_after_accepted(
                        db_path,
                        network,
                        wallet_overdue_redraw_tip,
                        run_id,
                        &pending.txid_hex,
                    )
                {
                    let message = format!(
                        "{} Additionally failed to reschedule other overdue transfers: {error}",
                        result.message.take().unwrap_or_default()
                    );
                    log::warn!("migration: {message}");
                    result.message = Some(message);
                }
            }
            return Ok(MigrationBroadcastAdvance {
                result,
                accepted_txids: vec![pending.txid_hex.clone()],
            });
        }
        let reschedule_result = if policy.reschedule_wallet_overdue {
            super::migration::reschedule_wallet_overdue_pending_txs(
                db_path,
                network,
                wallet_overdue_redraw_tip,
            )
        } else {
            super::migration::reschedule_overdue_pending_txs(
                db_path,
                run_id,
                network,
                chain_tip_height,
            )
        };
        if let Err(error) = reschedule_result {
            return Ok(accepted_migration_processing_failure_result(
                &totals_before,
                vec![pending.txid_hex.clone()],
                error,
                fallback_total_count,
                fallback_migrated_zatoshi,
            ));
        }
        accepted_txids.push(pending.txid_hex.clone());
        log::info!("migration: broadcast scheduled tx {}", pending.txid_hex);
    }

    let post_broadcast_state = (|| {
        Ok::<_, String>((
            super::migration::pending_totals_for_run(db_path, run_id)?,
            super::migration::scheduled_pending_count(db_path, run_id)?,
            super::migration::run_phase(db_path, run_id)?,
        ))
    })();
    let (totals, scheduled_remaining, status) = match post_broadcast_state {
        Ok(state) => state,
        Err(error) if !accepted_txids.is_empty() => {
            return Ok(accepted_migration_processing_failure_result(
                &totals_before,
                accepted_txids,
                error,
                fallback_total_count,
                fallback_migrated_zatoshi,
            ));
        }
        Err(error) => return Err(error),
    };
    let message = scheduled_broadcast_message(cancelled, scheduled_remaining > 0, &status);
    Ok(MigrationBroadcastAdvance {
        result: migration_result_from_pending_totals(
            totals,
            &status,
            Some(message.to_string()),
            fallback_total_count,
            fallback_migrated_zatoshi,
        ),
        accepted_txids,
    })
}

const MIGRATION_BROADCAST_STOPPED: &str = "Background migration stopped before the next broadcast.";

/// The summary after a pass over the due transactions. A cancelled pass
/// reports the stop even when some transactions were submitted before it:
/// their IDs are returned separately.
fn scheduled_broadcast_message(
    cancelled: bool,
    more_scheduled: bool,
    status: &str,
) -> &'static str {
    if cancelled {
        MIGRATION_BROADCAST_STOPPED
    } else if more_scheduled {
        "Due migration transactions were submitted. More are scheduled."
    } else if status == super::migration::PHASE_BROADCAST_SCHEDULED {
        "Due migration transactions were submitted. More proofs remain to prepare."
    } else {
        "Migration transactions were broadcast on the saved schedule."
    }
}

fn migration_broadcast_failure_requires_rebuild(error: &str) -> bool {
    error.starts_with("Broadcast rejected:")
}

/// Whether the upgrade holds a transaction for `signed_target_height`, judged
/// just before sending at the later of the wallet's and the server's tip.
/// Fails closed while the server's tip cannot be read.
async fn upgrade_holds_transaction_at_live_tip(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    signed_target_height: u32,
) -> Result<bool, String> {
    let server_tip_height = live_chain_tip_height(lightwalletd_url).await?;
    super::migration::network_upgrade_holds_transaction_at(
        db_path,
        network,
        signed_target_height,
        server_tip_height,
    )
}

/// The server's tip, read fresh for an upgrade hold: a cached tip can predate
/// a sleep, which is when a desktop most often wakes near an upgrade.
async fn live_chain_tip_height(lightwalletd_url: &str) -> Result<u32, String> {
    let refresh_failed = |e: &dyn std::fmt::Display| {
        format!("Migration broadcast could not refresh the chain tip: {e}")
    };
    let mut client = crate::wallet::sync_engine::open_lwd_channel(lightwalletd_url)
        .await
        .map_err(|e| refresh_failed(&e))?;
    let tip = crate::wallet::sync_engine::get_latest_block(&mut client)
        .await
        .map_err(|e| refresh_failed(&e))?;
    u32::try_from(tip.height).map_err(|_| "Live migration chain tip exceeds u32".to_string())
}

/// A preflight mismatch can mean the server is behind. Before retiring a
/// signed schedule, confirm the mismatch at a tip at least as recent as the
/// wallet's. If the server catches up or the check fails, keep the schedule.
async fn confirmed_migration_branch_change(
    lightwalletd_url: &str,
    network: WalletNetwork,
    wallet_tip: u32,
    raw: &[u8],
) -> Option<u32> {
    let signed =
        zcash_client_backend::data_api::read_history_transaction(raw, consensus::BranchId::Sprout)
            .ok()?
            .transaction_branch();
    let mut client = sync_engine::open_lwd_channel(lightwalletd_url).await.ok()?;
    let target = sync_engine::fresh_payment_target(&mut client, network)
        .await
        .ok()?;
    let tip = u32::try_from(target.tip().height).ok()?;
    if tip < wallet_tip
        || target.branch() == signed
        || crate::wallet::network::branch_precedes(target.branch().rules(), signed.rules())
    {
        return None;
    }
    Some(tip)
}

fn decrypt_and_store_migration_tx(
    db_path: &str,
    network: WalletNetwork,
    raw_tx: &[u8],
) -> Result<(), String> {
    super::transactions::decrypt_and_store_transaction(db_path, network, raw_tx, None)
}

#[allow(clippy::too_many_arguments)]
fn reconcile_orchard_migration_outbox_receipt(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    run_id: &str,
    txid_hex: &str,
    outcome: &str,
    remote_height: u32,
    response_message: Option<&str>,
    schedule_updates: Vec<(String, u32, u32)>,
    accepted_raw_transaction: Option<Vec<u8>>,
) -> Result<(), String> {
    let _migration_guard = ActiveIronwoodMigration::acquire(db_path, account_uuid)?;
    let state = super::migration::migration_outbox_tx_state(
        db_path,
        account_uuid,
        network,
        run_id,
        txid_hex,
    )?;
    // The upgrade already ended this run. Stored accepted bytes that were
    // never mined would keep their input spent until expiry; a mined part
    // reaches the wallet through the scan instead.
    if state.run_phase == super::migration::PHASE_STOPPED_BY_UPGRADE {
        return Ok(());
    }
    match outcome {
        "accepted" | "acceptedEquivalent" => {
            if state.run_phase == super::migration::PHASE_FAILED_TERMINAL
                || state.run_phase == super::migration::PHASE_ABANDONED
            {
                return Err(
                    "Migration outbox receipt cannot accept a retired migration run".to_string(),
                );
            }
            let raw_tx = accepted_raw_transaction.ok_or_else(|| {
                "Accepted migration outbox receipt is missing its raw transaction".to_string()
            })?;
            let actual_txid = {
                use zcash_primitives::transaction::Transaction;
                use zcash_protocol::consensus::BranchId;

                let tx = Transaction::read(&raw_tx[..], BranchId::Sapling)
                    .map_err(|e| format!("Failed to read accepted migration transaction: {e}"))?;
                tx.txid().to_string()
            };
            if !actual_txid.eq_ignore_ascii_case(txid_hex) {
                return Err(format!(
                    "Accepted migration outbox transaction ID mismatch: expected {txid_hex}, got {actual_txid}"
                ));
            }
            decrypt_and_store_migration_tx(db_path, network, &raw_tx)?;
            let schedule_updates = schedule_updates
                .into_iter()
                .map(|(item_id, scheduled_height, schedule_start_height)| {
                    super::migration::MigrationOutboxScheduleUpdate {
                        item_id,
                        scheduled_height,
                        schedule_start_height,
                    }
                })
                .collect::<Vec<_>>();
            super::migration::apply_accepted_migration_outbox_receipt(
                db_path,
                account_uuid,
                network,
                run_id,
                txid_hex,
                remote_height,
                &schedule_updates,
            )
        }
        "rejected" => {
            if !schedule_updates.is_empty() {
                return Err("Rejected migration outbox receipt cannot update schedules".to_string());
            }
            if state.run_phase == super::migration::PHASE_FAILED_TERMINAL {
                return Ok(());
            }
            if super::migration::stop_run_if_network_upgrade_invalidated(
                db_path,
                network,
                run_id,
                remote_height,
            )? {
                return Ok(());
            }
            let message = response_message
                .filter(|message| !message.is_empty())
                .map(|message| {
                    format!("Swift outbox rejected migration transaction {txid_hex}: {message}")
                })
                .unwrap_or_else(|| {
                    format!("Swift outbox rejected migration transaction {txid_hex}")
                });
            super::migration::retire_run_for_rebuild(db_path, network, run_id, &message)
        }
        "expired" => {
            if !schedule_updates.is_empty() {
                return Err("Expired migration outbox receipt cannot update schedules".to_string());
            }
            if state.expiry_height == 0 || state.expiry_height > remote_height {
                return Err(
                    "Migration outbox receipt expired before the transaction expiry height"
                        .to_string(),
                );
            }
            if state.status == "needs_resign" {
                return Ok(());
            }
            if !matches!(state.status.as_str(), "scheduled" | "broadcasted") {
                return Err(format!(
                    "Migration outbox receipt cannot expire a transaction in status {}",
                    state.status
                ));
            }
            let updated = super::migration::mark_expired_pending_parts_for_resign(
                db_path,
                run_id,
                remote_height,
            )?;
            if updated == 0 {
                return Err(
                    "Migration outbox expiry receipt did not find an expired transaction"
                        .to_string(),
                );
            }
            Ok(())
        }
        "needsResign" => {
            if !schedule_updates.is_empty() {
                return Err("Migration outbox re-sign receipt cannot update schedules".to_string());
            }
            let canonical_expiry = super::migration::zip318_canonical_migration_expiry_height(
                &network,
                remote_height,
            )?;
            if state.expiry_height == canonical_expiry {
                return Err(
                    "Migration outbox re-sign receipt still has canonical expiry at the broadcast height"
                        .to_string(),
                );
            }
            if state.status == "needs_resign" {
                return Ok(());
            }
            if state.status != "scheduled" {
                return Err(format!(
                    "Migration outbox receipt cannot re-sign a transaction in status {}",
                    state.status
                ));
            }
            let updated =
                super::migration::mark_due_parts_with_noncanonical_broadcast_height_for_resign(
                    db_path,
                    run_id,
                    remote_height,
                )?;
            if updated == 0 {
                return Err(
                    "Migration outbox re-sign receipt did not find a due noncanonical transaction"
                        .to_string(),
                );
            }
            Ok(())
        }
        _ => Err(format!(
            "Unsupported migration outbox receipt outcome: {outcome}"
        )),
    }
}

fn migration_storage_retry_message(tx_label: &str, txid_hex: &str, error: &str) -> String {
    format!(
        "{tx_label} {txid_hex} was accepted by lightwalletd, but local wallet storage failed: {error}. Vizor will retry until local state is recorded."
    )
}

fn record_accepted_scheduled_migration_tx<F>(
    db_path: &str,
    network: WalletNetwork,
    run_id: &str,
    pending: &super::migration::DuePendingMigrationTx,
    fallback_total_count: u32,
    fallback_migrated_zatoshi: u64,
    store_tx: F,
) -> Result<Option<IronwoodMigrationResult>, String>
where
    F: FnOnce(&str, WalletNetwork, &[u8]) -> Result<(), String>,
{
    if let Err(e) = store_tx(db_path, network, &pending.raw_tx) {
        let message =
            migration_storage_retry_message("Migration transaction", &pending.txid_hex, &e);
        log::warn!("migration: {message}");
        // Network accepted: promote out of `scheduled` so due selection cannot
        // HOL-block later parts as "Due now". Local store is retried separately
        // from the encrypted pending raw (see retry_store_broadcasted…).
        super::migration::mark_pending_broadcasted(db_path, run_id, &pending.txid_hex)?;
        let phase = super::migration::run_phase(db_path, run_id)?;
        super::migration::mark_run_phase(db_path, run_id, &phase, Some(&message))?;
        let totals = super::migration::pending_totals_for_run(db_path, run_id)?;
        let result = migration_result_from_pending_totals(
            totals,
            &phase,
            Some(message),
            fallback_total_count,
            fallback_migrated_zatoshi,
        );
        // Callers can still enforce one accepted transfer per wallet-open epoch
        // from the accepted txid / broadcasted_count without parsing the message.
        return Ok(Some(result));
    }

    super::migration::mark_pending_broadcasted(db_path, run_id, &pending.txid_hex)?;
    Ok(None)
}

/// Retry local wallet storage for network-accepted (`broadcasted`) rows that
/// still lack `transactions.raw`. Returns how many rows were newly stored.
///
/// On any successful store, clears the run's durable storage-retry
/// `last_error` so `MigrationStatus.message` changes even though the row
/// remains `broadcasted`. The coordinator uses that message diff to refresh
/// home balances after an otherwise status-stable store. Remaining failures
/// re-stamp `last_error` afterward.
fn retry_store_broadcasted_migration_txs_missing_local(
    db_path: &str,
    network: WalletNetwork,
    run_id: &str,
    pending_password: &[u8],
    pending_salt_base64: &str,
) -> Result<u32, String> {
    let missing = super::migration::broadcasted_pending_txs_missing_local_identity(
        db_path,
        run_id,
        pending_password,
        pending_salt_base64,
    )?;
    let mut stored = 0u32;
    let mut last_failure: Option<String> = None;
    for pending in missing {
        match decrypt_and_store_migration_tx(db_path, network, &pending.raw_tx) {
            Ok(()) => {
                stored = stored.saturating_add(1);
                log::info!(
                    "migration: recorded previously accepted tx {} after local store retry",
                    pending.txid_hex
                );
            }
            Err(error) => {
                let message = migration_storage_retry_message(
                    "Migration transaction",
                    &pending.txid_hex,
                    &error,
                );
                log::warn!("migration: {message}");
                last_failure = Some(message);
            }
        }
    }
    if stored > 0 {
        let phase = super::migration::run_phase(db_path, run_id)?;
        super::migration::mark_run_phase(db_path, run_id, &phase, None)?;
    }
    if let Some(message) = last_failure.as_deref() {
        let phase = super::migration::run_phase(db_path, run_id)?;
        super::migration::mark_run_phase(db_path, run_id, &phase, Some(message))?;
    }
    Ok(stored)
}

fn migration_result_from_pending_totals(
    totals: super::migration::PendingMigrationTotals,
    status: &str,
    message: Option<String>,
    fallback_total_count: u32,
    fallback_migrated_zatoshi: u64,
) -> IronwoodMigrationResult {
    IronwoodMigrationResult {
        txids: totals.txids.join(","),
        status: status.to_string(),
        broadcasted_count: totals.broadcasted_count,
        total_count: totals.total_count.max(fallback_total_count),
        message,
        fee_zatoshi: totals.fee_zatoshi,
        migrated_zatoshi: totals.value_zatoshi.max(fallback_migrated_zatoshi),
    }
}

fn migration_result_from_split_broadcast(
    result: CreatedBroadcastResult,
    fallback_total_count: u32,
    fee_zatoshi: u64,
    migrated_zatoshi: u64,
) -> IronwoodMigrationResult {
    IronwoodMigrationResult {
        txids: result.txids,
        status: result.status.to_string(),
        broadcasted_count: result.broadcasted_count,
        total_count: fallback_total_count,
        message: result.message,
        fee_zatoshi,
        migrated_zatoshi,
    }
}

#[derive(Debug)]
pub(super) struct CreatedBroadcastResult {
    broadcast_failure_kind: Option<&'static str>,
    txids: String,
    pub(super) status: &'static str,
    broadcasted_count: u32,
    total_count: u32,
    pub(super) message: Option<String>,
    notices: Vec<BroadcastNotice>,
}

impl CreatedBroadcastResult {
    const BROADCASTED: &'static str = "broadcasted";
    const PENDING_BROADCAST: &'static str = "pending_broadcast";
    const PARTIAL_BROADCAST: &'static str = "partial_broadcast";
    pub(super) fn into_execute_result(self) -> ExecuteProposalResult {
        let frozen_pool = self
            .message
            .as_deref()
            .and_then(super::broadcast::frozen_pool);
        let failure_kind = self
            .broadcast_failure_kind
            .or_else(|| (self.status != Self::BROADCASTED).then_some("unknown"));
        ExecuteProposalResult {
            txids: self.txids,
            status: self.status.to_string(),
            broadcasted_count: self.broadcasted_count,
            total_count: self.total_count,
            message: self.message,
            notices: self.notices,
            broadcast_failure_kind: failure_kind.map(str::to_owned),
            frozen_pool: frozen_pool.map(str::to_owned),
        }
    }

    fn into_shield_transparent_result(
        self,
        fee_zatoshi: u64,
        shielded_zatoshi: u64,
    ) -> ShieldTransparentResult {
        ShieldTransparentResult {
            txids: self.txids,
            status: self.status.to_string(),
            broadcasted_count: self.broadcasted_count,
            total_count: self.total_count,
            message: self.message,
            fee_zatoshi,
            shielded_zatoshi,
        }
    }
}

pub(super) async fn broadcast_created_transactions(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    txids: &[TxId],
    log_label: &str,
) -> CreatedBroadcastResult {
    let txid_strings: Vec<String> = txids.iter().map(|id| format!("{id}")).collect();
    let txids_joined = txid_strings.join(",");
    let total_count = txids.len() as u32;

    let read_conn = match open_readonly_conn(db_path) {
        Ok(conn) => conn,
        Err(e) => {
            let notice = BroadcastNotice::database_unavailable(e.to_string());
            let message = notice.sentence();
            log::warn!("{log_label}: {message}");
            return CreatedBroadcastResult {
                broadcast_failure_kind: None,
                txids: txids_joined,
                status: CreatedBroadcastResult::PENDING_BROADCAST,
                broadcasted_count: 0,
                total_count,
                message: Some(message),
                notices: vec![notice],
            };
        }
    };

    let mut broadcast_ok: Vec<String> = Vec::new();
    for txid in txids.iter() {
        let raw_tx = match read_conn.query_row(
            "SELECT raw FROM transactions WHERE txid = ?1",
            rusqlite::params![txid.as_ref()],
            |row| row.get::<_, Vec<u8>>(0),
        ) {
            Ok(raw_tx) => raw_tx,
            Err(e) => {
                let notice =
                    BroadcastNotice::raw_transaction_unavailable(txid.to_string(), e.to_string());
                let message = notice.sentence();
                log::warn!("{log_label}: {message}");
                return CreatedBroadcastResult {
                    broadcast_failure_kind: None,
                    txids: txids_joined,
                    status: if broadcast_ok.is_empty() {
                        CreatedBroadcastResult::PENDING_BROADCAST
                    } else {
                        CreatedBroadcastResult::PARTIAL_BROADCAST
                    },
                    broadcasted_count: broadcast_ok.len() as u32,
                    total_count,
                    message: Some(message),
                    notices: vec![notice],
                };
            }
        };

        if let Err(size_error) = validate_raw_tx_bytes_for_broadcast(&raw_tx) {
            log::error!("{log_label}: refusing to broadcast oversized tx {txid}: {size_error}");
            let notice = BroadcastNotice::text(size_error.clone());
            return CreatedBroadcastResult {
                broadcast_failure_kind: Some("rejected"),
                txids: txids_joined,
                status: if broadcast_ok.is_empty() {
                    CreatedBroadcastResult::PENDING_BROADCAST
                } else {
                    CreatedBroadcastResult::PARTIAL_BROADCAST
                },
                broadcasted_count: broadcast_ok.len() as u32,
                total_count,
                message: Some(size_error),
                notices: vec![notice],
            };
        }

        match broadcast_raw_transaction_isolated(lightwalletd_url, network, &raw_tx).await {
            Ok(()) => {
                broadcast_ok.push(format!("{txid}"));
                log::info!("{log_label}: broadcast {txid} ({} bytes)", raw_tx.len());
            }
            Err(e) => {
                let notice = BroadcastNotice::broadcast_failed(
                    broadcast_ok.len() as u32,
                    total_count,
                    broadcast_ok.join(","),
                    e.clone(),
                );
                let message = notice.sentence();
                log::warn!("{log_label}: {message}");
                return CreatedBroadcastResult {
                    broadcast_failure_kind: Some(if e.starts_with("Broadcast rejected:") {
                        "rejected"
                    } else {
                        "unknown"
                    }),
                    txids: txids_joined,
                    status: if broadcast_ok.is_empty() {
                        CreatedBroadcastResult::PENDING_BROADCAST
                    } else {
                        CreatedBroadcastResult::PARTIAL_BROADCAST
                    },
                    broadcasted_count: broadcast_ok.len() as u32,
                    total_count,
                    message: Some(message),
                    notices: vec![notice],
                };
            }
        }
    }

    CreatedBroadcastResult {
        broadcast_failure_kind: None,
        txids: txids_joined,
        status: CreatedBroadcastResult::BROADCASTED,
        broadcasted_count: total_count,
        total_count,
        message: None,
        notices: Vec::new(),
    }
}

/// Enforces the hard serialized-transaction byte ceiling before any network
/// broadcast. Local size violations are returned as terminal policy rejections
/// (`"Broadcast rejected: ..."`) so callers classify them as `"rejected"` and
/// never retry them indefinitely.
fn validate_raw_tx_bytes_for_broadcast(raw_tx: &[u8]) -> Result<(), String> {
    super::tx_limits::validate_serialized_tx_bytes(
        raw_tx.len(),
        super::key_switch::relay_limit(raw_tx).unwrap_or(super::tx_limits::TX_SIZE_BYTES_MAX),
    )
    .map_err(|size_error| format!("Broadcast rejected: {size_error}"))
}

type BroadcastClient =
    zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<
        tonic::transport::Channel,
    >;

/// Resubmission needs the target as well as the branch ID. Use one live
/// observation for both, retaining the SDK's local transaction checks.
async fn check_resubmission(
    client: &mut BroadcastClient,
    network: WalletNetwork,
    raw: &[u8],
    wallet_tip: u32,
) -> Result<(), sync_engine::BroadcastCheckError> {
    use sync_engine::BroadcastCheckError::{BranchChanged, Other};
    let tx =
        zcash_client_backend::data_api::read_history_transaction(raw, consensus::BranchId::Sprout)
            .map_err(|e| Other(format!("Invalid transaction: {e}")))?;
    match tx.version() {
        TxVersion::V5 | TxVersion::V6 | TxVersion::V7 => {}
        // Legacy encodings have no signed branch ID. Keep their SDK policy.
        _ => return sync_engine::check_broadcast_branch(client, network, raw).await,
    }
    let branch = tx.transaction_branch();
    if !tx.version().valid_in_branch(branch.rules()) || tx.check_v7_transaction_rules().is_err() {
        return Err(Other("Invalid transaction for its signed branch".into()));
    }
    let payment = sync_engine::fresh_payment_target(client, network)
        .await
        .map_err(|e| Other(e.to_string()))?;
    if branch != payment.branch() {
        return Err(BranchChanged("Payment branch changed".into()));
    }
    let target = payment
        .target_height()
        .max(wallet_tip.saturating_add(1).into());
    let expiry = payment
        .selection()
        .checked_expiry(target, tx.expiry_height())
        .map_err(|e| Other(e.to_string()))?;
    if expiry != tx.expiry_height() {
        return Err(Other("Signed expiry exceeds the payment branch".into()));
    }
    Ok(())
}

/// Keep the checked bytes and the connection that checked them together.
/// The caller can still cancel or record a durable attempt before sending.
struct CheckedBroadcast<'a> {
    client: BroadcastClient,
    raw_tx: &'a [u8],
}

impl<'a> CheckedBroadcast<'a> {
    async fn prepare(
        url: &str,
        network: WalletNetwork,
        raw_tx: &'a [u8],
        resubmission: Option<(&BroadcastClient, u32)>,
    ) -> Result<Self, sync_engine::BroadcastCheckError> {
        // Reject before any RPC, including on migration and isolated routes.
        validate_raw_tx_bytes_for_broadcast(raw_tx)
            .map_err(sync_engine::BroadcastCheckError::Other)?;
        // Never share a Tor circuit across independent payments, including retries.
        let mut client = match resubmission {
            Some((client, _)) if !crate::network_privacy::is_tor_desired() => client.clone(),
            _ => sync_engine::open_isolated_lwd_channel(url)
                .await
                .map_err(|e| {
                    sync_engine::BroadcastCheckError::Other(format!(
                        "Open isolated broadcast route: {e}"
                    ))
                })?,
        };
        match resubmission {
            Some((_, tip)) => check_resubmission(&mut client, network, raw_tx, tip).await,
            None => sync_engine::check_broadcast_branch(&mut client, network, raw_tx).await,
        }
        .map_err(|e| e.context("Check transaction before broadcast"))?;
        Ok(Self { client, raw_tx })
    }

    async fn send(mut self) -> Result<(), String> {
        let resp = sync_engine::send_transaction(&mut self.client, self.raw_tx)
            .await
            .map_err(|e| format!("SendTransaction gRPC failed: {e}"))?;
        if let Some(error) = super::broadcast::send_response_rejection_error(&resp) {
            return Err(error);
        }
        Ok(())
    }
}

enum MigrationSubmission {
    Cancelled,
    /// The server's next block is on a different branch from the signed
    /// bytes. Nothing was sent.
    BranchChanged(String),
    Failed(String),
    Accepted,
}

/// A failed route or branch check is safe to abandon. Once the attempt is
/// recorded, a lost response must keep the inputs reserved until reconciled.
async fn submit_migration_transaction(
    url: &str,
    network: WalletNetwork,
    raw_tx: &[u8],
    policy: MigrationBroadcastPolicy<'_>,
    record_attempt: impl FnOnce() -> Result<(), String>,
) -> Result<MigrationSubmission, String> {
    if policy.is_cancelled() {
        return Ok(MigrationSubmission::Cancelled);
    }
    let checked = CheckedBroadcast::prepare(url, network, raw_tx, None).await;
    if policy.is_cancelled() {
        return Ok(MigrationSubmission::Cancelled);
    }
    let tx = match checked {
        Ok(tx) => tx,
        Err(sync_engine::BroadcastCheckError::BranchChanged(e)) => {
            return Ok(MigrationSubmission::BranchChanged(e));
        }
        Err(e) => return Ok(MigrationSubmission::Failed(e.into())),
    };
    record_attempt()?;
    Ok(match tx.send().await {
        Ok(()) => MigrationSubmission::Accepted,
        Err(e) => MigrationSubmission::Failed(e),
    })
}

async fn broadcast_raw_transaction_isolated(
    lightwalletd_url: &str,
    network: WalletNetwork,
    raw_tx: &[u8],
) -> Result<(), String> {
    CheckedBroadcast::prepare(lightwalletd_url, network, raw_tx, None)
        .await?
        .send()
        .await
}

// ======================== Auto-Resubmit ========================

/// Summary of a single [`resubmit_pending_transactions`] pass.
///
/// `attempted` counts the candidates pulled from the DB — one entry
/// per unmined, unexpired, outbound wallet transaction visible at
/// the requested height. `succeeded` is the subset where
/// lightwalletd accepted the broadcast (either on the first try or
/// the single retry). `failed` is everything else; per-tx failures
/// are always logged before being counted and never propagated up.
#[derive(Debug, Default, Clone, Copy)]
pub(crate) struct ResubmitStats {
    pub attempted: usize,
    pub succeeded: usize,
    pub failed: usize,
}

/// Auto-resubmit every wallet-created unmined, unexpired,
/// outbound transaction we still have bytes for.
///
/// Mirrors zcash-android-wallet-sdk's `resubmitUnminedTransactions`
/// behaviour:
///
///   * The candidate list comes from
///     [`crate::wallet::sync::transactions::get_resubmittable_txs`]
///     — the same SQL predicate the SDK uses
///     (`mined_height IS NULL AND (expiry_height = 0 OR expiry_height
///     > current_tip) AND account_balance_delta < 0`).
///   * Each failed broadcast retries exactly **once**, matching
///     `TRANSACTION_RESUBMIT_RETRIES = 1` in the SDK. After that we
///     log and move on rather than aborting the whole pass — a
///     single flaky tx must not stop us from retrying the others,
///     and the main sync loop is expected to call this helper
///     again at the next batch boundary.
///   * Errors from `get_resubmittable_txs` itself (DB open or
///     query failure) are logged and returned as an all-zero
///     `ResubmitStats`; resubmit is a best-effort background job,
///     never a fatal-to-sync operation.
///
/// # Cancellation
///
/// The helper takes a `should_exit` closure that reflects the
/// sync loop's cancel / mode-change condition. It is consulted:
///
///   * Before iterating the candidate list at all (so a cancel arriving during
///     the enhancement checkpoint aborts the resubmit pass entirely
///     without opening a single rebroadcast RPC).
///   * Before every individual candidate's first broadcast.
///   * Before the retry call for any candidate that failed on
///     its first attempt.
///
/// Codex adversarial-review finding 3: rebroadcast is an
/// irreversible network side effect, so the window between
/// "user pressed cancel" and "observer stops calling
/// `send_transaction`" needs to be as tight as we can make it
/// without introducing an extra await point between the RPC
/// response and the stats bump.
///
/// The caller owns the gRPC client. In the sync loop the same
/// client that downloaded the compact blocks is threaded straight
/// through, so auto-resubmit reuses the same connection.
/// `excluded_txids` are filtered before their raw bytes are loaded.
/// Recovery uses this to avoid rebroadcasting transactions that
/// compact scanning can restore as mined.
///
/// Logging uses `log::info!` for the "broadcasting N txs" entry
/// and `log::warn!` for per-tx failures / retries so an operator
/// can grep the live-stream log for `resubmit:` and see what the
/// wallet is doing without enabling DEBUG everywhere.
pub(crate) async fn resubmit_pending_transactions<ShouldExit>(
    network: WalletNetwork,
    db_path: &str,
    lightwalletd_url: &str,
    client: &mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
    current_height: u32,
    excluded_txids: &HashSet<Vec<u8>>,
    should_exit: ShouldExit,
) -> ResubmitStats
where
    ShouldExit: Fn() -> bool,
{
    if should_exit() {
        log::info!("resubmit: cancel observed before candidate query, skipping pass");
        return ResubmitStats::default();
    }

    let candidates = match super::transactions::get_resubmittable_txs_excluding(
        db_path,
        current_height,
        excluded_txids,
    ) {
        Ok(c) => c,
        Err(e) => {
            log::warn!(
                "resubmit: failed to query resubmittable txs at height {current_height}: {e}",
            );
            return ResubmitStats::default();
        }
    };
    resubmit_transactions(
        network,
        lightwalletd_url,
        client,
        current_height,
        candidates,
        should_exit,
    )
    .await
}

/// Relay an already validated candidate set. Gift Card inspection supplies its
/// own chain-authoritative candidates; ordinary sync keeps its existing query.
pub(crate) async fn resubmit_transactions<ShouldExit>(
    network: WalletNetwork,
    lightwalletd_url: &str,
    client: &mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
    current_height: u32,
    candidates: Vec<super::transactions::ResubmittableTx>,
    should_exit: ShouldExit,
) -> ResubmitStats
where
    ShouldExit: Fn() -> bool,
{
    let candidates = order_resubmittable_transactions(candidates);

    if candidates.is_empty() {
        return ResubmitStats::default();
    }

    log::info!(
        "resubmit: broadcasting {} unmined tx(s) at height {current_height}",
        candidates.len(),
    );

    let mut stats = ResubmitStats {
        attempted: candidates.len(),
        succeeded: 0,
        failed: 0,
    };

    let mut succeeded_txids = HashSet::<Vec<u8>>::new();
    for candidate in &candidates {
        let tx = &candidate.tx;
        // Avoid opening another route after cancellation. Check again after
        // branch discovery on both attempts, just before submission.
        if should_exit() {
            log::info!(
                "resubmit: cancel observed mid-pass, stopping at {}/{} attempted",
                stats.succeeded + stats.failed,
                stats.attempted,
            );
            break;
        }
        if !resubmit_dependencies_succeeded(candidate, &succeeded_txids) {
            log::warn!(
                "resubmit: deferring {} because an in-set parent was not accepted in this pass",
                hex::encode(&tx.txid_bytes),
            );
            stats.failed += 1;
            continue;
        }

        let txid_hex = hex::encode(&tx.txid_bytes);
        if let Err(size_error) = validate_raw_tx_bytes_for_broadcast(&tx.raw_tx) {
            // Terminal local policy rejection: never transmit or retry an
            // oversized transaction on either the direct or Tor resubmit path.
            log::error!(
                "resubmit: refusing oversized tx {txid_hex} ({} bytes): {size_error}",
                tx.raw_tx.len(),
            );
            stats.failed += 1;
            continue;
        }
        let submit = async || {
            let checked = CheckedBroadcast::prepare(
                lightwalletd_url,
                network,
                &tx.raw_tx,
                Some((client, current_height)),
            )
            .await;
            if should_exit() {
                return None;
            }
            Some(match checked {
                Ok(tx) => tx.send().await,
                Err(e) => Err(e.into()),
            })
        };
        let Some(first_attempt) = submit().await else {
            break;
        };
        match first_attempt {
            Ok(()) => {
                log::info!(
                    "resubmit: {txid_hex} ok (expiry={}, bytes={})",
                    tx.expiry_height,
                    tx.raw_tx.len(),
                );
                stats.succeeded += 1;
                succeeded_txids.insert(tx.txid_bytes.clone());
            }
            Err(first_err) => {
                // One retry, matching zcash-android-wallet-sdk's
                // `TRANSACTION_RESUBMIT_RETRIES = 1`. Check
                // cancel *before* the retry too — a user who hit
                // stop during the first-attempt gRPC round-trip
                // shouldn't see us immediately fire a second
                // round-trip for the same tx.
                log::warn!("resubmit: {txid_hex} first attempt failed: {first_err}");
                if should_exit() {
                    log::info!(
                        "resubmit: cancel observed before {txid_hex} retry; \
                         counting as failure and stopping pass",
                    );
                    stats.failed += 1;
                    break;
                }
                let Some(retry) = submit().await else {
                    stats.failed += 1;
                    break;
                };
                match retry {
                    Ok(()) => {
                        log::info!("resubmit: {txid_hex} ok on retry");
                        stats.succeeded += 1;
                        succeeded_txids.insert(tx.txid_bytes.clone());
                    }
                    Err(retry_err) => {
                        log::warn!(
                            "resubmit: {txid_hex} retry failed: {retry_err} \
                             (will try again next scan batch)",
                        );
                        stats.failed += 1;
                    }
                }
            }
        }
    }

    log::info!(
        "resubmit: pass complete — {} succeeded, {} failed of {} attempted",
        stats.succeeded,
        stats.failed,
        stats.attempted,
    );

    stats
}

/// Orders pending transactions so every in-set transparent parent is sent
/// before its child. The DB query intentionally has no ordering contract, so
/// unrelated ready transactions are selected by txid for deterministic passes.
struct OrderedResubmittableTx {
    tx: super::transactions::ResubmittableTx,
    parent_txids: Vec<Vec<u8>>,
}

fn resubmit_dependencies_succeeded(
    candidate: &OrderedResubmittableTx,
    succeeded_txids: &HashSet<Vec<u8>>,
) -> bool {
    candidate
        .parent_txids
        .iter()
        .all(|txid| succeeded_txids.contains(txid))
}

fn order_resubmittable_transactions(
    candidates: Vec<super::transactions::ResubmittableTx>,
) -> Vec<OrderedResubmittableTx> {
    use zcash_protocol::consensus::BranchId;

    let mut by_txid = HashMap::<Vec<u8>, usize>::new();
    let mut parsed = Vec::with_capacity(candidates.len());
    for (index, candidate) in candidates.iter().enumerate() {
        if by_txid.contains_key(&candidate.txid_bytes) {
            log::warn!(
                "resubmit: duplicate candidate txid while dependency-ordering: {}",
                hex::encode(&candidate.txid_bytes),
            );
        } else {
            by_txid.insert(candidate.txid_bytes.clone(), index);
        }
        let transaction = match zcash_client_backend::data_api::read_history_transaction(
            candidate.raw_tx.as_slice(),
            BranchId::Sapling,
        ) {
            Ok(transaction) => transaction,
            Err(error) => {
                log::warn!(
                    "resubmit: cannot dependency-order candidate {}: {error}",
                    hex::encode(&candidate.txid_bytes),
                );
                parsed.push(None);
                continue;
            }
        };
        if transaction.txid().as_ref() != candidate.txid_bytes.as_slice() {
            log::warn!(
                "resubmit: candidate txid does not match raw transaction: {}",
                hex::encode(&candidate.txid_bytes)
            );
            parsed.push(None);
            continue;
        }
        parsed.push(Some(transaction));
    }

    let mut indegree = vec![0usize; candidates.len()];
    let mut parent_txids = vec![Vec::<Vec<u8>>::new(); candidates.len()];
    let mut children = vec![Vec::<usize>::new(); candidates.len()];
    for (child_index, transaction) in parsed.iter().enumerate() {
        let mut parents = HashSet::new();
        let Some(transaction) = transaction else {
            continue;
        };
        if let Some(bundle) = transaction.transparent_bundle() {
            for input in &bundle.vin {
                if let Some(parent_index) = by_txid.get(input.prevout().hash().as_slice()) {
                    if *parent_index == child_index {
                        log::warn!(
                            "resubmit: pending transaction appears to spend itself: {}",
                            hex::encode(&candidates[child_index].txid_bytes),
                        );
                    }
                    parents.insert(*parent_index);
                }
            }
        }
        indegree[child_index] = parents.len();
        for parent_index in parents {
            parent_txids[child_index].push(candidates[parent_index].txid_bytes.clone());
            children[parent_index].push(child_index);
        }
        parent_txids[child_index].sort();
    }

    let mut ready = BTreeSet::<(Vec<u8>, usize)>::new();
    for (index, candidate) in candidates.iter().enumerate() {
        if indegree[index] == 0 {
            ready.insert((candidate.txid_bytes.clone(), index));
        }
    }
    let mut order = Vec::with_capacity(candidates.len());
    while let Some((_, index)) = ready.pop_first() {
        order.push(index);
        for child_index in &children[index] {
            indegree[*child_index] -= 1;
            if indegree[*child_index] == 0 {
                ready.insert((candidates[*child_index].txid_bytes.clone(), *child_index));
            }
        }
    }
    if order.len() != candidates.len() {
        log::warn!(
            "resubmit: pending transaction dependency cycle detected; deferring the cyclic set"
        );
        let emitted = order.iter().copied().collect::<HashSet<_>>();
        let mut unresolved = (0..candidates.len())
            .filter(|index| !emitted.contains(index))
            .collect::<Vec<_>>();
        unresolved.sort_by(|left, right| {
            candidates[*left]
                .txid_bytes
                .cmp(&candidates[*right].txid_bytes)
        });
        order.extend(unresolved);
    }

    let mut candidates = candidates.into_iter().map(Some).collect::<Vec<_>>();
    order
        .into_iter()
        .map(|index| OrderedResubmittableTx {
            tx: candidates[index].take().expect("unique topological index"),
            parent_txids: std::mem::take(&mut parent_txids[index]),
        })
        .collect()
}

/// ZIP-317 change-strategy / input-selector factory used by both
/// `propose_send` and `estimate_fee`. Keeps the configuration in one place so
/// the two entry points can't drift (see [`change_split_policy`] for the split).
/// Change goes to Orchard, or with a swap's `refund_memo`, to Ironwood with the memo on
/// each change output, split as an ordinary send's change is so a deposit doesn't merge
/// the account's notes.
///
/// Every account's strategy pads a Sapling bundle that spends Sapling notes with
/// zero-value change to the account rather than random-address dummies (see
/// [`OwnedSaplingPadding`]). Ledger accounts never spend Sapling, and
/// Keystone's batch signing refuses Sapling spends, so software and Vault
/// sends are the ones it changes. Keystone's full-PCZT TEX path does not
/// refuse Sapling inputs; a step there gets the same owned padding.
fn zip317_helper<DbT: InputSource>(
    fee_rule: WalletFeeRule,
    refund_memo: Option<MemoBytes>,
    is_ledger: bool,
) -> (
    OwnedSaplingPadding<MultiOutputChangeStrategy<WalletFeeRule, DbT>>,
    GreedyInputSelector<DbT>,
) {
    let pool = match refund_memo {
        Some(_) => ShieldedPool::Ironwood,
        None => ShieldedPool::Orchard,
    };
    let change_strategy = MultiOutputChangeStrategy::new(
        fee_rule,
        refund_memo,
        pool,
        DustOutputPolicy::default(),
        change_split_policy(is_ledger),
    );
    (
        OwnedSaplingPadding(change_strategy),
        GreedyInputSelector::new(),
    )
}

/// The change split of every send. A Ledger account gets one change output. Other
/// accounts get up to four outputs of at least 0.1 ZEC each, so the account keeps
/// about four spendable notes. Private swap funding shares this policy.
fn change_split_policy(is_ledger: bool) -> SplitPolicy {
    if is_ledger {
        // The Ledger app rejects a second shielded change output during PCZT validation.
        SplitPolicy::single_output()
    } else {
        SplitPolicy::with_min_output_value(
            NonZeroUsize::new(4).unwrap(),
            Zatoshis::const_from_u64(1000_0000),
        )
    }
}

// ======================== No-op Sapling Provers ========================
// Used for Orchard-only transactions where Sapling params are not
// available. `create_proposed_transactions` only invokes the
// Sapling prover methods for proposals that actually contain a
// Sapling bundle, so for an Orchard-only proposal these methods
// should never be called. If they are called we log and fail noisily
// rather than producing a silently-invalid all-zero proof.

use sapling_crypto::{
    bundle::GrothProofBytes,
    circuit,
    keys::EphemeralSecretKey,
    prover::{OutputProver, SpendProver},
    value::{NoteValue, ValueCommitTrapdoor},
    Diversifier, MerklePath, PaymentAddress, ProofGenerationKey, Rseed,
};

const GROTH_PROOF_SIZE: usize = 192;

pub(super) struct NoOpSpendProver;

impl SpendProver for NoOpSpendProver {
    type Proof = GrothProofBytes;

    fn prepare_circuit(
        _proof_generation_key: ProofGenerationKey,
        _diversifier: Diversifier,
        _rseed: Rseed,
        _value: NoteValue,
        _alpha: jubjub::Fr,
        _rcv: ValueCommitTrapdoor,
        _anchor: bls12_381::Scalar,
        _merkle_path: MerklePath,
    ) -> Option<circuit::Spend> {
        log::error!(
            "NoOpSpendProver::prepare_circuit called — proposal contains unexpected Sapling spend"
        );
        None
    }

    fn create_proof<R: voting_crypto_deps::rand::Rng>(
        &self,
        _circuit: circuit::Spend,
        _rng: &mut R,
    ) -> Self::Proof {
        log::error!("NoOpSpendProver::create_proof called — should never happen");
        [0u8; GROTH_PROOF_SIZE]
    }

    fn encode_proof(_proof: Self::Proof) -> GrothProofBytes {
        [0u8; GROTH_PROOF_SIZE]
    }
}

pub(super) struct NoOpOutputProver;

impl OutputProver for NoOpOutputProver {
    type Proof = GrothProofBytes;

    fn prepare_circuit(
        _esk: &EphemeralSecretKey,
        _payment_address: PaymentAddress,
        _rcm: jubjub::Fr,
        _value: NoteValue,
        _rcv: ValueCommitTrapdoor,
    ) -> circuit::Output {
        log::error!(
            "NoOpOutputProver::prepare_circuit called — proposal contains unexpected Sapling output"
        );
        circuit::Output {
            value_commitment_opening: None,
            payment_address: None,
            commitment_randomness: None,
            esk: None,
        }
    }

    fn create_proof<R: voting_crypto_deps::rand::Rng>(
        &self,
        _circuit: circuit::Output,
        _rng: &mut R,
    ) -> Self::Proof {
        log::error!("NoOpOutputProver::create_proof called — should never happen");
        [0u8; GROTH_PROOF_SIZE]
    }

    fn encode_proof(_proof: Self::Proof) -> GrothProofBytes {
        [0u8; GROTH_PROOF_SIZE]
    }
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod tip_request_scope_tests {
    use super::*;
    use crate::network_privacy;

    use crate::wallet::sync_engine::test_lwd::v5_payment;

    #[tokio::test]
    async fn unsupported_transaction_formats_never_reach_submission() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let server = sync_engine::test_lwd::CapturingLwd::start_for_broadcast(3_685_010).await;
        let valid = v5_payment(consensus::BranchId::Nu8.into());
        let mut future = valid.clone();
        future[0] = 8;
        let mut wrong_group = valid.clone();
        wrong_group[4] ^= 1;
        let mut trailing = valid.clone();
        trailing.push(0);
        for raw in [future, wrong_group, valid[..12].to_vec(), trailing] {
            assert!(
                broadcast_raw_transaction_isolated(&server.url, WalletNetwork::Main, &raw)
                    .await
                    .is_err()
            );
        }
        assert_eq!(server.count("/GetLightdInfo"), 0);
        assert_eq!(server.count("/SendTransaction"), 0);
        broadcast_raw_transaction_isolated(&server.url, WalletNetwork::Main, &valid)
            .await
            .unwrap();
        assert_eq!(server.count("/SendTransaction"), 1);
    }

    #[tokio::test]
    async fn branch_change_stops_submission_on_the_broadcast_route() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let server = sync_engine::test_lwd::CapturingLwd::start_for_broadcast(3_685_010).await;
        let raw = v5_payment(0x12345678);
        assert!(
            broadcast_raw_transaction_isolated(&server.url, WalletNetwork::Main, &raw)
                .await
                .is_err()
        );
        assert_eq!(server.count("/GetLightdInfo"), 1);
        assert_eq!(server.count("/SendTransaction"), 0);
    }

    #[tokio::test]
    async fn migration_records_only_after_branch_check_and_before_submission() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let server = sync_engine::test_lwd::CapturingLwd::start_for_broadcast(3_685_010).await;
        let raw = v5_payment(0x12345678);
        let policy = MigrationBroadcastPolicy::FOREGROUND;
        let submit = |bytes, mark: fn() -> Result<(), String>| {
            submit_migration_transaction(&server.url, WalletNetwork::Main, bytes, policy, mark)
        };
        let failed = submit(&raw, || panic!("recorded an unsubmitted transaction"))
            .await
            .unwrap();
        assert!(
            matches!(failed, MigrationSubmission::BranchChanged(ref e) if e.contains("Check branch"))
        );
        let valid = v5_payment(consensus::BranchId::Nu8.into());
        let blocked = submit(&valid, || Err("cannot record attempt".into())).await;
        assert_eq!(blocked.err().as_deref(), Some("cannot record attempt"));
        assert_eq!(server.count("/SendTransaction"), 0);
        let result =
            submit_migration_transaction(&server.url, WalletNetwork::Main, &valid, policy, || {
                assert_eq!(server.count("/GetLightdInfo"), 3);
                assert_eq!(server.count("/SendTransaction"), 0);
                Ok(())
            })
            .await
            .unwrap();
        assert!(matches!(result, MigrationSubmission::Accepted));
        assert_eq!(server.count("/SendTransaction"), 1);
    }

    /// A route that cannot be reached says nothing about the signed bytes,
    /// so the run retries them.
    #[tokio::test]
    async fn migration_route_failure_keeps_the_signed_bytes() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let closed = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", closed.local_addr().unwrap());
        drop(closed);
        let raw = v5_payment(consensus::BranchId::Nu8.into());
        let result = submit_migration_transaction(
            &url,
            WalletNetwork::Main,
            &raw,
            MigrationBroadcastPolicy::FOREGROUND,
            || panic!("recorded an unsubmitted transaction"),
        )
        .await
        .unwrap();
        assert!(matches!(result, MigrationSubmission::Failed(_)));
    }

    #[tokio::test]
    async fn migration_keeps_the_schedule_when_the_server_is_behind_or_catches_up() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let network = WalletNetwork::Main;
        let signed = v5_payment(consensus::BranchId::Nu8.into());
        let lagging = sync_engine::test_lwd::CapturingLwd::start_for_broadcast(3_684_990).await;
        let result = submit_migration_transaction(
            &lagging.url,
            network,
            &signed,
            MigrationBroadcastPolicy::FOREGROUND,
            || panic!("recorded an attempt on the wrong branch"),
        )
        .await
        .unwrap();
        assert!(matches!(result, MigrationSubmission::BranchChanged(_)));
        assert_eq!(
            confirmed_migration_branch_change(&lagging.url, network, 3_685_010, &signed).await,
            None
        );
        assert_eq!(lagging.count("/SendTransaction"), 0);

        let current = sync_engine::test_lwd::CapturingLwd::start_for_broadcast(3_685_010).await;
        assert_eq!(
            confirmed_migration_branch_change(&current.url, network, 3_685_010, &signed).await,
            None
        );
        let old = v5_payment(consensus::BranchId::Nu7.into());
        assert_eq!(
            confirmed_migration_branch_change(&current.url, network, 3_684_990, &old).await,
            Some(3_685_010)
        );
        assert_eq!(current.count("/SendTransaction"), 0);
    }

    #[test]
    fn cancelled_scheduled_broadcast_reports_the_stop() {
        let scheduled = super::super::migration::PHASE_BROADCAST_SCHEDULED;
        for more_scheduled in [false, true] {
            assert_eq!(
                scheduled_broadcast_message(true, more_scheduled, scheduled),
                MIGRATION_BROADCAST_STOPPED
            );
        }
        assert_eq!(
            scheduled_broadcast_message(false, true, scheduled),
            "Due migration transactions were submitted. More are scheduled."
        );
        assert_eq!(
            scheduled_broadcast_message(false, false, scheduled),
            "Due migration transactions were submitted. More proofs remain to prepare."
        );
    }

    #[tokio::test]
    async fn migration_cancellation_during_branch_lookup_skips_attempt_and_submission() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let stop = std::sync::Arc::new(AtomicBool::new(false));
        let flag = stop.clone();
        let server =
            sync_engine::test_lwd::CapturingLwd::start_with(vec![], 3_685_010, move |rpc| {
                if rpc.ends_with("/GetLightdInfo") {
                    flag.store(true, Ordering::SeqCst);
                }
            })
            .await;
        let raw = v5_payment(consensus::BranchId::Nu8.into());
        let result = submit_migration_transaction(
            &server.url,
            WalletNetwork::Main,
            &raw,
            MigrationBroadcastPolicy::background_preparation(&stop),
            || panic!("attempt after cancellation"),
        )
        .await
        .unwrap();
        assert!(matches!(result, MigrationSubmission::Cancelled));
        assert_eq!(server.count("/GetLightdInfo"), 1);
        assert_eq!(server.count("/SendTransaction"), 0);
    }

    #[tokio::test]
    async fn shielding_seed_loading_follows_tip_and_skips_invalid_tip() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("wallet.db");
        // A valid tip must be checked against the branch before loading the seed.
        for tip in [3_000_000, u64::from(u32::MAX) + 1] {
            let server =
                sync_engine::test_lwd::CapturingLwd::start_with(Vec::new(), tip, |_| {}).await;
            let loaded = std::cell::Cell::new(false);
            let result = shield_transparent_balance(
                db_path.to_str().unwrap(),
                &server.url,
                WalletNetwork::Main,
                "unused-account",
                || {
                    loaded.set(true);
                    assert_eq!(server.count("/GetLatestBlock"), 1);
                    Err("synthetic seed loading failure".into())
                },
            )
            .await;
            assert!(result.is_err());
            assert_eq!(loaded.get(), tip <= u64::from(u32::MAX));
            assert_eq!(server.count("/GetLatestBlock"), 1);
            assert_eq!(server.count("/GetLightdInfo"), usize::from(loaded.get()));
            assert_eq!(server.count("/SendTransaction"), 0);
        }
    }

    #[tokio::test]
    async fn migration_stop_retained_client_keeps_its_original_route_scope() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let server =
            sync_engine::test_lwd::CapturingLwd::start_with(Vec::new(), 3_000_000, |_| {}).await;
        let mut chain = LightwalletdStopChain {
            url: &server.url,
            network: WalletNetwork::Main,
            client: None,
        };
        assert_eq!(chain.tip_height().await.unwrap(), 3_000_000);
        assert_eq!(server.count("/GetLatestBlock"), 1);

        // Returning to the same direct URL does not make its old channel part
        // of the new route generation.
        network_privacy::begin_tor_enable();
        network_privacy::disable_tor();
        let error = chain.tip_height().await.unwrap_err();
        assert!(error.contains("tip request route changed"), "{error}");
        let error = chain.block_hash(3_000_000).await.unwrap_err();
        assert!(error.contains("tip request route changed"), "{error}");
        assert_eq!(server.count("/GetLatestBlock"), 1);
        assert_eq!(server.requests().len(), 1);
    }
}
