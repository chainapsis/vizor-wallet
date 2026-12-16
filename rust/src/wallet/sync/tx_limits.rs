//! Explicit transaction action and byte limits with paired pre/post validation.
//!
//! Control plane: [`validate_proposal_limits`] rejects oversized proposals
//! before input locking, Halo 2 proving, or SQLite storage.
//! Data plane: [`validate_serialized_tx_bytes`] verifies the exact serialized
//! transaction bytes before broadcast or PCZT persistence.

use transparent::address::TransparentAddress;
use zcash_client_backend::{
    data_api::{Account as _, WalletRead},
    proposal::{Proposal, Step},
};
use zcash_client_sqlite::AccountUuid;
use zcash_primitives::transaction::{
    builder::BundlePadding, components::orchard::bundle_version_for_branch, TxVersion,
};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkUpgrade, Parameters},
    memo::MemoBytes,
    PoolType,
};

use crate::wallet::{
    keys::HardwareSignerKind,
    keystone::{
        ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES, ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES,
        ZCASH_SIGN_BATCH_MAX_SIGNATURES,
    },
    network::WalletNetwork,
};

use super::WalletDatabase;

/// Hard upper bound on serialized transaction size (bytes), safely below the
/// legacy 250 KB mempool ceiling.
pub const TX_SIZE_BYTES_MAX: u32 = 240_000;

/// Legacy Zcash mempool transaction size ceiling (bytes).
pub const MEMPOOL_TX_BYTES_LIMIT_LEGACY: u32 = 250_000;

/// Maximum total shielded actions per transaction on mobile software wallets.
pub const TX_ACTIONS_COUNT_MAX_MOBILE: u32 = 32;

/// Maximum total shielded actions per transaction on desktop software wallets.
pub const TX_ACTIONS_COUNT_MAX_DESKTOP: u32 = 64;

/// Maximum shielded actions per transaction (and per pool) on Ledger devices.
pub const TX_ACTIONS_COUNT_MAX_LEDGER: u32 = 32;

/// Maximum shielded actions per legacy V5 (`pczt::v1::Pczt`, uncompacted)
/// transaction on Keystone firmware 3.1.4+ so the `zcash-sign-batch` compact
/// CBOR envelope stays below the 32 KiB UR budget (`ur_budget.rs`) with room
/// for request framing, outputs, and a 512-byte memo.
///
/// Measured real V5 redacted PCZT compact CBOR: `30,022 B` at 24 actions,
/// `31,263 B` at 25 actions, `32,504 B` at 26 actions, `39,950 B` at 32 actions.
pub const TX_ACTIONS_COUNT_MAX_KEYSTONE_V5: u32 = 24;

/// Maximum inputs per consolidation batch for pools where spends and outputs
/// share actions (`Orchard V2` pre-NU6.3 and `Ironwood V3` post-NU6.3).
pub const CONSOLIDATION_BATCH_INPUTS_MAX_SHARED: u32 = 16;

/// Maximum inputs per consolidation batch for `Orchard V3` post-NU6.3, where
/// spends and outputs cannot share actions (`15 inputs + 1 change = 16 actions`).
pub const CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3: u32 = 15;

/// Deterministic error prefix parsed by Dart when a transaction exceeds limits.
pub const TX_LIMIT_EXCEEDED_PREFIX: &str = "TX_LIMIT_EXCEEDED:";

const TX_HEADER_FRAMING_BYTES_UPPER: u32 = 256;
const TRANSPARENT_P2PKH_INPUT_BYTES_UPPER: u32 = 150;
// 36 (outpoint) + 3 (CompactSize) + 1_650 (MAX_STANDARD_SCRIPTSIG_SIZE) + 4 (sequence) = 1_693;
// rounded up to 1_700 B to match wallet-libraries.
const TRANSPARENT_UNKNOWN_INPUT_BYTES_UPPER: u32 = 1_700;
const TRANSPARENT_OUTPUT_BYTES_UPPER: u32 = 48;
const SAPLING_BUNDLE_FRAMING_BYTES_UPPER: u32 = 128;
const SAPLING_SPEND_BYTES_UPPER: u32 = 384;
const SAPLING_OUTPUT_BYTES_UPPER: u32 = 948;
const ORCHARD_BUNDLE_FRAMING_BYTES_UPPER: u32 = 128;
const ORCHARD_ACTION_BYTES_UPPER: u32 = 884;

// Conservative Keystone `zcash-sign-batch` compact CBOR & resolved byte bounds
// verified against real V5 (`pczt::v1::Pczt`) and V6 (`redact_pczt_for_batch_signer`)
// PCZTs in `consolidation::tests::measure_keystone_v5_and_v6_batch_pczt_sizes`:
// - V5 Orchard action: ~1,241 B/action (uncompacted PCZT v1)
// - V6 Orchard action: ~1,081 B/action (V3 spend actions keep 580 B ciphertext)
// - V6 Ironwood action: ~500 B/action (compacted PCZT v2)
// - Resolved request: ~1,146 B/action (V6) / ~1,246 B/action (V5)
const KEYSTONE_BATCH_CBOR_FRAMING_BYTES_UPPER: u32 = 384;
const KEYSTONE_V5_ORCHARD_ACTION_CBOR_BYTES_UPPER: u32 = 1_260;
const KEYSTONE_V6_ORCHARD_ACTION_CBOR_BYTES_UPPER: u32 = 1_100;
const KEYSTONE_V6_IRONWOOD_ACTION_CBOR_BYTES_UPPER: u32 = 502;
const KEYSTONE_SAPLING_SPEND_CBOR_BYTES_UPPER: u32 = 420;
const KEYSTONE_SAPLING_OUTPUT_CBOR_BYTES_UPPER: u32 = 1_050;
const KEYSTONE_TRANSPARENT_INPUT_CBOR_BYTES_UPPER: u32 = 256;
const KEYSTONE_TRANSPARENT_OUTPUT_CBOR_BYTES_UPPER: u32 = 160;
const KEYSTONE_SHIELDED_PAYMENT_ADDRESS_CBOR_BYTES_UPPER: u32 = 256;
const KEYSTONE_SHIELDED_MEMO_CBOR_BYTES_UPPER: u32 = 512;
const KEYSTONE_RESOLVED_FRAMING_BYTES_UPPER: u32 = 512;
const KEYSTONE_RESOLVED_ORCHARD_ACTION_BYTES_UPPER: u32 = 1_260;
const KEYSTONE_RESOLVED_SAPLING_BYTES_UPPER: u32 = 1_050;
const KEYSTONE_RESOLVED_TRANSPARENT_BYTES_UPPER: u32 = 256;

const _: () = {
    assert!(TX_SIZE_BYTES_MAX < MEMPOOL_TX_BYTES_LIMIT_LEGACY);
    assert!(TX_ACTIONS_COUNT_MAX_MOBILE <= TX_ACTIONS_COUNT_MAX_DESKTOP);
    assert!(TX_ACTIONS_COUNT_MAX_LEDGER <= TX_ACTIONS_COUNT_MAX_DESKTOP);
    assert!(
        TX_ACTIONS_COUNT_MAX_LEDGER
            == crate::wallet::ledger::limits::MAX_SHIELDED_ACTIONS_PER_POOL as u32
    );
    assert!(CONSOLIDATION_BATCH_INPUTS_MAX_SHARED >= 2);
    assert!(CONSOLIDATION_BATCH_INPUTS_MAX_SHARED <= TX_ACTIONS_COUNT_MAX_MOBILE);
    assert!(CONSOLIDATION_BATCH_INPUTS_MAX_SHARED <= TX_ACTIONS_COUNT_MAX_LEDGER);
    assert!(CONSOLIDATION_BATCH_INPUTS_MAX_SHARED <= TX_ACTIONS_COUNT_MAX_KEYSTONE_V5);
    assert!(TX_ACTIONS_COUNT_MAX_KEYSTONE_V5 <= TX_ACTIONS_COUNT_MAX_MOBILE);
    assert!(TX_ACTIONS_COUNT_MAX_KEYSTONE_V5 <= ZCASH_SIGN_BATCH_MAX_SIGNATURES as u32);
    assert!(TX_ACTIONS_COUNT_MAX_DESKTOP <= ZCASH_SIGN_BATCH_MAX_SIGNATURES as u32);
    assert!(CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3 >= 2);
    assert!(CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3 + 1 == CONSOLIDATION_BATCH_INPUTS_MAX_SHARED);
    let desktop_max_orchard_bytes = TX_HEADER_FRAMING_BYTES_UPPER
        + ORCHARD_BUNDLE_FRAMING_BYTES_UPPER
        + orchard::Proof::expected_proof_size(TX_ACTIONS_COUNT_MAX_DESKTOP as usize) as u32
        + TX_ACTIONS_COUNT_MAX_DESKTOP * ORCHARD_ACTION_BYTES_UPPER;
    assert!(desktop_max_orchard_bytes <= TX_SIZE_BYTES_MAX);

    let keystone_v5_max_cbor = KEYSTONE_BATCH_CBOR_FRAMING_BYTES_UPPER
        + TX_ACTIONS_COUNT_MAX_KEYSTONE_V5 * KEYSTONE_V5_ORCHARD_ACTION_CBOR_BYTES_UPPER
        + KEYSTONE_SHIELDED_PAYMENT_ADDRESS_CBOR_BYTES_UPPER
        + KEYSTONE_SHIELDED_MEMO_CBOR_BYTES_UPPER;
    assert!(keystone_v5_max_cbor <= ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES as u32);

    let keystone_v6_desktop_ironwood_cbor = KEYSTONE_BATCH_CBOR_FRAMING_BYTES_UPPER
        + TX_ACTIONS_COUNT_MAX_DESKTOP * KEYSTONE_V6_IRONWOOD_ACTION_CBOR_BYTES_UPPER;
    assert!(keystone_v6_desktop_ironwood_cbor <= ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES as u32);

    let keystone_v6_desktop_resolved = KEYSTONE_RESOLVED_FRAMING_BYTES_UPPER
        + TX_ACTIONS_COUNT_MAX_DESKTOP * KEYSTONE_RESOLVED_ORCHARD_ACTION_BYTES_UPPER;
    assert!(keystone_v6_desktop_resolved <= ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES as u32);
};

/// Active per-transaction limits for a platform and signer combination.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct TxLimits {
    pub tx_size_bytes_max: u32,
    pub tx_actions_count_max: u32,
    pub per_pool_actions_count_max: Option<u32>,
    pub hardware_signer: Option<HardwareSignerKind>,
    pub keystone_v5_actions_count_max: Option<u32>,
    pub keystone_compact_cbor_bytes_max: Option<u32>,
    pub keystone_resolved_bytes_max: Option<u32>,
    pub keystone_signatures_max: Option<u32>,
}

impl TxLimits {
    pub const fn for_platform(
        is_mobile: bool,
        hardware_signer: Option<HardwareSignerKind>,
    ) -> Self {
        let platform_actions_max = if is_mobile {
            TX_ACTIONS_COUNT_MAX_MOBILE
        } else {
            TX_ACTIONS_COUNT_MAX_DESKTOP
        };
        match hardware_signer {
            Some(HardwareSignerKind::Ledger) => Self {
                tx_size_bytes_max: TX_SIZE_BYTES_MAX,
                tx_actions_count_max: TX_ACTIONS_COUNT_MAX_LEDGER,
                per_pool_actions_count_max: Some(TX_ACTIONS_COUNT_MAX_LEDGER),
                hardware_signer,
                keystone_v5_actions_count_max: None,
                keystone_compact_cbor_bytes_max: None,
                keystone_resolved_bytes_max: None,
                keystone_signatures_max: None,
            },
            Some(HardwareSignerKind::Keystone) => Self {
                tx_size_bytes_max: TX_SIZE_BYTES_MAX,
                tx_actions_count_max: platform_actions_max,
                per_pool_actions_count_max: None,
                hardware_signer,
                keystone_v5_actions_count_max: Some(TX_ACTIONS_COUNT_MAX_KEYSTONE_V5),
                keystone_compact_cbor_bytes_max: Some(
                    ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES as u32,
                ),
                keystone_resolved_bytes_max: Some(
                    ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES as u32,
                ),
                keystone_signatures_max: Some(ZCASH_SIGN_BATCH_MAX_SIGNATURES as u32),
            },
            None => Self {
                tx_size_bytes_max: TX_SIZE_BYTES_MAX,
                tx_actions_count_max: platform_actions_max,
                per_pool_actions_count_max: None,
                hardware_signer: None,
                keystone_v5_actions_count_max: None,
                keystone_compact_cbor_bytes_max: None,
                keystone_resolved_bytes_max: None,
                keystone_signatures_max: None,
            },
        }
    }

    pub const fn for_current_platform(hardware_signer: Option<HardwareSignerKind>) -> Self {
        let is_mobile = cfg!(any(target_os = "ios", target_os = "android"));
        Self::for_platform(is_mobile, hardware_signer)
    }

    pub const fn is_keystone(self) -> bool {
        matches!(self.hardware_signer, Some(HardwareSignerKind::Keystone))
    }

    pub const fn effective_actions_count_max(self, is_legacy_v5: bool) -> u32 {
        let mut max_actions = self.tx_actions_count_max;
        if is_legacy_v5 {
            if let Some(v5_max) = self.keystone_v5_actions_count_max {
                if v5_max < max_actions {
                    max_actions = v5_max;
                }
            }
        }
        if let Some(sig_max) = self.keystone_signatures_max {
            if sig_max < max_actions {
                max_actions = sig_max;
            }
        }
        max_actions
    }
}

/// Deterministic action counts and conservative serialized byte estimate for one
/// proposal step.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct StepLimitMetrics {
    pub orchard_actions_count: u32,
    pub ironwood_actions_count: u32,
    pub sapling_spends_count: u32,
    pub sapling_outputs_count: u32,
    pub total_shielded_actions_count: u32,
    pub estimated_tx_bytes: u32,
}

/// Structured detail for a transaction limit violation.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct TxLimitExceeded {
    pub actions_required: u32,
    pub actions_max: u32,
    pub bytes_estimated: u32,
    pub bytes_max: u32,
    pub consolidatable: bool,
}

impl TxLimitExceeded {
    pub fn to_error_string(self) -> String {
        let suffix = if self.consolidatable {
            " Consolidate notes first and try again."
        } else {
            ""
        };
        format!(
            "{TX_LIMIT_EXCEEDED_PREFIX}actions_required={}:actions_max={}:bytes_estimated={}:bytes_max={}:consolidatable={} \
             This transaction requires {} shielded actions (~{} bytes), exceeding the limit of {} actions / {} bytes.{suffix}",
            self.actions_required,
            self.actions_max,
            self.bytes_estimated,
            self.bytes_max,
            self.consolidatable,
            self.actions_required,
            self.bytes_estimated,
            self.actions_max,
            self.bytes_max,
        )
    }
}

/// Resolves the active [`TxLimits`] for `account_id` on the current platform.
pub(crate) fn tx_limits_for_account(
    db: &WalletDatabase,
    account_id: AccountUuid,
) -> Result<TxLimits, String> {
    let account = db
        .get_account(account_id)
        .map_err(|e| format!("Read account metadata for transaction limits: {e}"))?
        .ok_or_else(|| "Account not found".to_string())?;
    let hardware_signer = crate::wallet::keys::hardware_signer_kind(account.source());
    Ok(TxLimits::for_current_platform(hardware_signer))
}

/// Conservative Keystone firmware 3.1.4+ `zcash-sign-batch` budget metrics for
/// one proposal step.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct KeystoneStepBudget {
    pub compact_cbor_bytes: u32,
    pub resolved_request_bytes: u32,
    pub expected_signatures: u32,
}

/// Returns whether `proposal` will be serialized as a legacy V5 transaction
/// (`pczt::v1::Pczt`, uncompacted on Keystone).
pub(crate) fn proposal_uses_legacy_v5<FeeRuleT, NoteRef>(
    proposal: &Proposal<FeeRuleT, NoteRef>,
    network: WalletNetwork,
    target_height: BlockHeight,
) -> bool {
    if let Some(version) = proposal.proposed_version() {
        return version == TxVersion::V5;
    }
    if !network.is_nu_active(NetworkUpgrade::Nu6_3, target_height) {
        return true;
    }
    let mut has_v2_orchard = false;
    let mut has_v3_or_ironwood = false;
    let mut has_orchard_payment = false;
    for step in proposal.steps() {
        if step.input_count_in_pool(PoolType::IRONWOOD) > 0
            || step.output_count_in_pool(PoolType::IRONWOOD) > 0
            || step.change_count_in_pool(PoolType::IRONWOOD) > 0
        {
            has_v3_or_ironwood = true;
        }
        if step
            .payment_pools()
            .values()
            .any(|pool| *pool == PoolType::ORCHARD)
        {
            has_orchard_payment = true;
        }
        if let Some(shielded) = step.shielded_inputs() {
            for note in shielded.notes() {
                if let zcash_client_backend::wallet::Note::Orchard { note, .. } = note.note() {
                    match note.version() {
                        orchard::note::NoteVersion::V2 => has_v2_orchard = true,
                        orchard::note::NoteVersion::V3 => has_v3_or_ironwood = true,
                    }
                }
            }
        }
    }
    has_v2_orchard && !has_v3_or_ironwood && !has_orchard_payment
}

/// Validates every step of `proposal` against `limits` and returns the
/// per-step upper-bound serialized byte estimates.
pub(crate) fn validate_proposal_limits<FeeRuleT, NoteRef>(
    proposal: &Proposal<FeeRuleT, NoteRef>,
    network: WalletNetwork,
    limits: TxLimits,
) -> Result<Vec<u32>, String> {
    let target_height = BlockHeight::from(proposal.min_target_height());
    let is_legacy_v5 = proposal_uses_legacy_v5(proposal, network, target_height);
    let mut step_byte_estimates = Vec::with_capacity(proposal.steps().len());

    for step in proposal.steps() {
        let metrics = estimate_step_limit_metrics(step, network, target_height)?;
        let keystone_budget = limits
            .is_keystone()
            .then(|| estimate_keystone_step_budget(step, metrics, is_legacy_v5))
            .transpose()?;
        if !step_fits_within_limits(metrics, keystone_budget, limits, is_legacy_v5) {
            let consolidatable =
                step_is_consolidatable(step, network, target_height, limits, is_legacy_v5)?;
            let exceeded = build_tx_limit_exceeded(
                step,
                metrics,
                keystone_budget,
                limits,
                is_legacy_v5,
                consolidatable,
            );
            return Err(exceeded.to_error_string());
        }
        step_byte_estimates.push(metrics.estimated_tx_bytes);
    }

    assert_eq!(step_byte_estimates.len(), proposal.steps().len());
    Ok(step_byte_estimates)
}

/// Paired data-plane check run on serialized transaction bytes before broadcast
/// or PCZT storage.
pub(crate) fn validate_serialized_tx_bytes(
    raw_tx_len: usize,
    estimated_bytes: Option<u32>,
    tx_size_bytes_max: u32,
) -> Result<(), String> {
    assert!(tx_size_bytes_max <= TX_SIZE_BYTES_MAX);
    if let Some(estimated) = estimated_bytes {
        if raw_tx_len > estimated as usize {
            return Err(format!(
                "TX_SIZE_ESTIMATE_EXCEEDED:actual_bytes={raw_tx_len}:estimated_bytes={estimated} \
                 Serialized transaction ({raw_tx_len} bytes) exceeded the upper-bound estimate ({estimated} bytes)."
            ));
        }
    }
    if raw_tx_len > tx_size_bytes_max as usize {
        let raw_tx_bytes = u32::try_from(raw_tx_len).unwrap_or(u32::MAX);
        let exceeded = TxLimitExceeded {
            actions_required: 0,
            actions_max: 0,
            bytes_estimated: raw_tx_bytes,
            bytes_max: tx_size_bytes_max,
            consolidatable: false,
        };
        return Err(exceeded.to_error_string());
    }
    Ok(())
}

/// Computes the deterministic serialized-transaction byte upper bound directly
/// from an IO-finalized PCZT so [`validate_serialized_tx_bytes`] can verify
/// the paired pre/post estimate invariant during PCZT extraction.
pub(crate) fn estimate_pczt_tx_size_bytes_upper_bound(pczt: &pczt::Pczt) -> Result<u32, String> {
    let mut transparent_bytes = 0u32;
    for input in pczt.transparent().inputs() {
        let is_p2pkh = zcash_script::script::PubKey::parse(&zcash_script::script::Code(
            input.script_pubkey().clone(),
        ))
        .ok()
        .and_then(|script| TransparentAddress::from_script_pubkey(&script))
        .is_some_and(|addr| matches!(addr, TransparentAddress::PublicKeyHash(_)));
        let input_bytes = if is_p2pkh {
            TRANSPARENT_P2PKH_INPUT_BYTES_UPPER
        } else {
            TRANSPARENT_UNKNOWN_INPUT_BYTES_UPPER
        };
        transparent_bytes = transparent_bytes
            .checked_add(input_bytes)
            .ok_or("PCZT transparent input byte estimate overflow")?;
    }
    let transparent_outputs = to_u32(
        pczt.transparent().outputs().len(),
        "PCZT transparent output count",
    )?;
    let transparent_outputs_bytes = transparent_outputs
        .checked_mul(TRANSPARENT_OUTPUT_BYTES_UPPER)
        .ok_or("PCZT transparent output byte estimate overflow")?;
    transparent_bytes = transparent_bytes
        .checked_add(transparent_outputs_bytes)
        .ok_or("PCZT transparent byte estimate overflow")?;

    let sapling_spends = to_u32(pczt.sapling().spends().len(), "PCZT Sapling spend count")?;
    let sapling_outputs = to_u32(pczt.sapling().outputs().len(), "PCZT Sapling output count")?;
    let orchard_actions = to_u32(pczt.orchard().actions().len(), "PCZT Orchard action count")?;
    let ironwood_actions = to_u32(
        pczt.ironwood().actions().len(),
        "PCZT Ironwood action count",
    )?;

    estimate_tx_size_bytes_upper_bound(
        transparent_bytes,
        sapling_spends,
        sapling_outputs,
        orchard_actions,
        ironwood_actions,
    )
}

/// Computes deterministic action counts and byte upper bound for one step.
pub(crate) fn estimate_step_limit_metrics<NoteRef>(
    step: &Step<NoteRef>,
    network: WalletNetwork,
    target_height: BlockHeight,
) -> Result<StepLimitMetrics, String> {
    let branch_id = BranchId::for_height(&network, target_height);
    let orchard_version = bundle_version_for_branch(branch_id, orchard::ValuePool::Orchard)
        .unwrap_or_else(orchard::bundle::BundleVersion::orchard_v2);
    let ironwood_version = bundle_version_for_branch(branch_id, orchard::ValuePool::Ironwood)
        .unwrap_or_else(orchard::bundle::BundleVersion::ironwood_v3);

    let orchard_actions = to_u32(
        step.orchard_action_count(BundlePadding::DEFAULT, orchard_version)
            .map_err(|e| format!("Calculate Orchard action count: {e}"))?,
        "Orchard action count",
    )?;
    let ironwood_actions = to_u32(
        step.ironwood_action_count(step.ironwood_bundle_padding(), ironwood_version)
            .map_err(|e| format!("Calculate Ironwood action count: {e}"))?,
        "Ironwood action count",
    )?;
    let sapling_raw_spends = step.input_count_in_pool(PoolType::SAPLING);
    let sapling_raw_outputs = step
        .output_count_in_pool(PoolType::SAPLING)
        .checked_add(step.change_count_in_pool(PoolType::SAPLING))
        .ok_or("Sapling output count overflow")?;
    let sapling_spends = to_u32(
        sapling_crypto::builder::BundleType::DEFAULT
            .num_spends(sapling_raw_spends)
            .map_err(|e| format!("Calculate Sapling spend count: {e}"))?,
        "Sapling spend count",
    )?;
    let sapling_outputs = to_u32(
        sapling_crypto::builder::BundleType::DEFAULT
            .num_outputs(sapling_raw_spends, sapling_raw_outputs)
            .map_err(|e| format!("Calculate Sapling output count: {e}"))?,
        "Sapling output count",
    )?;

    let transparent_bytes = estimate_step_transparent_bytes(step)?;
    build_step_metrics(
        orchard_actions,
        ironwood_actions,
        sapling_spends,
        sapling_outputs,
        transparent_bytes,
    )
}

/// Deterministic upper bound on serialized transaction size (bytes) from bundle
/// counts and transparent byte contribution.
pub(crate) fn estimate_tx_size_bytes_upper_bound(
    transparent_bytes: u32,
    sapling_spends: u32,
    sapling_outputs: u32,
    orchard_actions: u32,
    ironwood_actions: u32,
) -> Result<u32, String> {
    let mut bytes = TX_HEADER_FRAMING_BYTES_UPPER
        .checked_add(transparent_bytes)
        .ok_or("Transaction byte estimate overflow (transparent)")?;

    if sapling_spends > 0 || sapling_outputs > 0 {
        let spends_bytes = sapling_spends
            .checked_mul(SAPLING_SPEND_BYTES_UPPER)
            .ok_or("Transaction byte estimate overflow (Sapling spends)")?;
        let outputs_bytes = sapling_outputs
            .checked_mul(SAPLING_OUTPUT_BYTES_UPPER)
            .ok_or("Transaction byte estimate overflow (Sapling outputs)")?;
        bytes = bytes
            .checked_add(SAPLING_BUNDLE_FRAMING_BYTES_UPPER)
            .and_then(|v| v.checked_add(spends_bytes))
            .and_then(|v| v.checked_add(outputs_bytes))
            .ok_or("Transaction byte estimate overflow (Sapling bundle)")?;
    }

    bytes = add_orchard_family_bundle_bytes(bytes, orchard_actions)?;
    add_orchard_family_bundle_bytes(bytes, ironwood_actions)
}

fn add_orchard_family_bundle_bytes(base_bytes: u32, actions: u32) -> Result<u32, String> {
    if actions == 0 {
        return Ok(base_bytes);
    }
    let proof_bytes = to_u32(
        orchard::Proof::expected_proof_size(actions as usize),
        "Orchard proof byte size",
    )?;
    let actions_bytes = actions
        .checked_mul(ORCHARD_ACTION_BYTES_UPPER)
        .ok_or("Transaction byte estimate overflow (Orchard actions)")?;
    base_bytes
        .checked_add(ORCHARD_BUNDLE_FRAMING_BYTES_UPPER)
        .and_then(|v| v.checked_add(proof_bytes))
        .and_then(|v| v.checked_add(actions_bytes))
        .ok_or_else(|| "Transaction byte estimate overflow (Orchard bundle)".to_string())
}

fn estimate_step_transparent_bytes<NoteRef>(step: &Step<NoteRef>) -> Result<u32, String> {
    let mut bytes = 0u32;
    for utxo in step.transparent_inputs() {
        let input_bytes = match utxo.txout().recipient_address() {
            Some(TransparentAddress::PublicKeyHash(_)) => TRANSPARENT_P2PKH_INPUT_BYTES_UPPER,
            _ => TRANSPARENT_UNKNOWN_INPUT_BYTES_UPPER,
        };
        bytes = bytes
            .checked_add(input_bytes)
            .ok_or("Transparent input byte estimate overflow")?;
    }
    let prior_inputs_count = to_u32(step.prior_step_inputs().len(), "Prior-step input count")?;
    let prior_inputs_bytes = prior_inputs_count
        .checked_mul(TRANSPARENT_P2PKH_INPUT_BYTES_UPPER)
        .ok_or("Prior-step input byte estimate overflow")?;
    bytes = bytes
        .checked_add(prior_inputs_bytes)
        .ok_or("Transparent input byte estimate overflow")?;

    let transparent_outputs = step
        .output_count_in_pool(PoolType::TRANSPARENT)
        .checked_add(step.change_count_in_pool(PoolType::TRANSPARENT))
        .ok_or("Transparent output count overflow")?;
    let outputs_bytes = to_u32(transparent_outputs, "Transparent output count")?
        .checked_mul(TRANSPARENT_OUTPUT_BYTES_UPPER)
        .ok_or("Transparent output byte estimate overflow")?;
    bytes
        .checked_add(outputs_bytes)
        .ok_or_else(|| "Transparent byte estimate overflow".to_string())
}

fn build_step_metrics(
    orchard_actions_count: u32,
    ironwood_actions_count: u32,
    sapling_spends_count: u32,
    sapling_outputs_count: u32,
    transparent_bytes: u32,
) -> Result<StepLimitMetrics, String> {
    let total_shielded_actions_count = orchard_actions_count
        .checked_add(ironwood_actions_count)
        .and_then(|v| v.checked_add(sapling_spends_count))
        .and_then(|v| v.checked_add(sapling_outputs_count))
        .ok_or("Total shielded action count overflow")?;
    let estimated_tx_bytes = estimate_tx_size_bytes_upper_bound(
        transparent_bytes,
        sapling_spends_count,
        sapling_outputs_count,
        orchard_actions_count,
        ironwood_actions_count,
    )?;
    Ok(StepLimitMetrics {
        orchard_actions_count,
        ironwood_actions_count,
        sapling_spends_count,
        sapling_outputs_count,
        total_shielded_actions_count,
        estimated_tx_bytes,
    })
}

fn estimate_keystone_step_budget<NoteRef>(
    step: &Step<NoteRef>,
    metrics: StepLimitMetrics,
    is_legacy_v5: bool,
) -> Result<KeystoneStepBudget, String> {
    let transparent_inputs = to_u32(
        step.transparent_inputs()
            .len()
            .checked_add(step.prior_step_inputs().len())
            .ok_or("Keystone transparent input count overflow")?,
        "Keystone transparent input count",
    )?;
    let transparent_outputs = to_u32(
        step.output_count_in_pool(PoolType::TRANSPARENT)
            .checked_add(step.change_count_in_pool(PoolType::TRANSPARENT))
            .ok_or("Keystone transparent output count overflow")?,
        "Keystone transparent output count",
    )?;
    let mut shielded_payment_outputs = 0u32;
    let mut non_empty_shielded_memos = 0u32;
    let empty_memo = MemoBytes::empty();
    for (&payment_idx, &pool) in step.payment_pools() {
        if matches!(pool, PoolType::Shielded(_)) {
            shielded_payment_outputs = shielded_payment_outputs
                .checked_add(1)
                .ok_or("Keystone shielded payment count overflow")?;
            if let Some(payment) = step.transaction_request().payments().get(&payment_idx) {
                if payment.memo().is_some_and(|memo| memo != &empty_memo) {
                    non_empty_shielded_memos = non_empty_shielded_memos
                        .checked_add(1)
                        .ok_or("Keystone shielded memo count overflow")?;
                }
            }
        }
    }

    let orchard_per_action = if is_legacy_v5 {
        KEYSTONE_V5_ORCHARD_ACTION_CBOR_BYTES_UPPER
    } else {
        KEYSTONE_V6_ORCHARD_ACTION_CBOR_BYTES_UPPER
    };
    let compact_cbor_bytes = KEYSTONE_BATCH_CBOR_FRAMING_BYTES_UPPER
        .checked_add(
            metrics
                .orchard_actions_count
                .checked_mul(orchard_per_action)
                .ok_or("Keystone Orchard CBOR byte estimate overflow")?,
        )
        .and_then(|v| {
            v.checked_add(
                metrics
                    .ironwood_actions_count
                    .checked_mul(KEYSTONE_V6_IRONWOOD_ACTION_CBOR_BYTES_UPPER)?,
            )
        })
        .and_then(|v| {
            v.checked_add(
                metrics
                    .sapling_spends_count
                    .checked_mul(KEYSTONE_SAPLING_SPEND_CBOR_BYTES_UPPER)?,
            )
        })
        .and_then(|v| {
            v.checked_add(
                metrics
                    .sapling_outputs_count
                    .checked_mul(KEYSTONE_SAPLING_OUTPUT_CBOR_BYTES_UPPER)?,
            )
        })
        .and_then(|v| {
            v.checked_add(
                transparent_inputs.checked_mul(KEYSTONE_TRANSPARENT_INPUT_CBOR_BYTES_UPPER)?,
            )
        })
        .and_then(|v| {
            v.checked_add(
                transparent_outputs.checked_mul(KEYSTONE_TRANSPARENT_OUTPUT_CBOR_BYTES_UPPER)?,
            )
        })
        .and_then(|v| {
            v.checked_add(
                shielded_payment_outputs
                    .checked_mul(KEYSTONE_SHIELDED_PAYMENT_ADDRESS_CBOR_BYTES_UPPER)?,
            )
        })
        .and_then(|v| {
            v.checked_add(
                non_empty_shielded_memos.checked_mul(KEYSTONE_SHIELDED_MEMO_CBOR_BYTES_UPPER)?,
            )
        })
        .ok_or_else(|| "Keystone compact CBOR byte estimate overflow".to_string())?;

    let orchard_family_actions = metrics
        .orchard_actions_count
        .checked_add(metrics.ironwood_actions_count)
        .ok_or("Keystone Orchard-family action count overflow")?;
    let sapling_total = metrics
        .sapling_spends_count
        .checked_add(metrics.sapling_outputs_count)
        .ok_or("Keystone Sapling count overflow")?;
    let transparent_total = transparent_inputs
        .checked_add(transparent_outputs)
        .ok_or("Keystone transparent count overflow")?;
    let resolved_request_bytes = KEYSTONE_RESOLVED_FRAMING_BYTES_UPPER
        .checked_add(
            orchard_family_actions
                .checked_mul(KEYSTONE_RESOLVED_ORCHARD_ACTION_BYTES_UPPER)
                .ok_or("Keystone resolved Orchard byte estimate overflow")?,
        )
        .and_then(|v| v.checked_add(sapling_total.checked_mul(KEYSTONE_RESOLVED_SAPLING_BYTES_UPPER)?))
        .and_then(|v| {
            v.checked_add(transparent_total.checked_mul(KEYSTONE_RESOLVED_TRANSPARENT_BYTES_UPPER)?)
        })
        .and_then(|v| {
            v.checked_add(
                shielded_payment_outputs
                    .checked_mul(KEYSTONE_SHIELDED_PAYMENT_ADDRESS_CBOR_BYTES_UPPER)?,
            )
        })
        .and_then(|v| {
            v.checked_add(
                non_empty_shielded_memos.checked_mul(KEYSTONE_SHIELDED_MEMO_CBOR_BYTES_UPPER)?,
            )
        })
        .ok_or_else(|| "Keystone resolved byte estimate overflow".to_string())?;

    Ok(KeystoneStepBudget {
        compact_cbor_bytes,
        resolved_request_bytes,
        expected_signatures: orchard_family_actions,
    })
}

fn step_fits_within_limits(
    metrics: StepLimitMetrics,
    keystone_budget: Option<KeystoneStepBudget>,
    limits: TxLimits,
    is_legacy_v5: bool,
) -> bool {
    let effective_actions_max = limits.effective_actions_count_max(is_legacy_v5);
    if metrics.total_shielded_actions_count > effective_actions_max {
        return false;
    }
    if metrics.estimated_tx_bytes > limits.tx_size_bytes_max {
        return false;
    }
    if let Some(per_pool_max) = limits.per_pool_actions_count_max {
        let sapling_total = metrics
            .sapling_spends_count
            .saturating_add(metrics.sapling_outputs_count);
        if metrics.orchard_actions_count > per_pool_max
            || metrics.ironwood_actions_count > per_pool_max
            || sapling_total > per_pool_max
        {
            return false;
        }
    }
    if let Some(budget) = keystone_budget {
        if let Some(cbor_max) = limits.keystone_compact_cbor_bytes_max {
            if budget.compact_cbor_bytes > cbor_max {
                return false;
            }
        }
        if let Some(resolved_max) = limits.keystone_resolved_bytes_max {
            if budget.resolved_request_bytes > resolved_max {
                return false;
            }
        }
        if let Some(sigs_max) = limits.keystone_signatures_max {
            if budget.expected_signatures > sigs_max {
                return false;
            }
        }
    }
    true
}

fn build_tx_limit_exceeded<NoteRef>(
    step: &Step<NoteRef>,
    metrics: StepLimitMetrics,
    keystone_budget: Option<KeystoneStepBudget>,
    limits: TxLimits,
    is_legacy_v5: bool,
    consolidatable: bool,
) -> TxLimitExceeded {
    let mut actions_max = limits.effective_actions_count_max(is_legacy_v5);
    let mut bytes_estimated = metrics.estimated_tx_bytes;
    let mut bytes_max = limits.tx_size_bytes_max;

    if let Some(budget) = keystone_budget {
        if let Some(cbor_max) = limits.keystone_compact_cbor_bytes_max {
            if budget.compact_cbor_bytes > cbor_max {
                bytes_estimated = budget.compact_cbor_bytes;
                bytes_max = cbor_max;
                // Use the smallest per-action CBOR byte saving among pools that
                // have >= 2 consolidatable inputs so reducing actions down to
                // `actions_max` guarantees enough CBOR byte reduction regardless
                // of which pool `pick_next_pool` consolidates first.
                let orchard_inputs = step.input_count_in_pool(PoolType::ORCHARD);
                let ironwood_inputs = step.input_count_in_pool(PoolType::IRONWOOD);
                let bytes_per_reduced_action = if is_legacy_v5 {
                    KEYSTONE_V5_ORCHARD_ACTION_CBOR_BYTES_UPPER
                } else if ironwood_inputs >= 2 {
                    KEYSTONE_V6_IRONWOOD_ACTION_CBOR_BYTES_UPPER
                } else if orchard_inputs >= 2 {
                    KEYSTONE_V6_ORCHARD_ACTION_CBOR_BYTES_UPPER
                } else if metrics.ironwood_actions_count > 0 {
                    KEYSTONE_V6_IRONWOOD_ACTION_CBOR_BYTES_UPPER
                } else {
                    KEYSTONE_V6_ORCHARD_ACTION_CBOR_BYTES_UPPER
                };
                let excess_bytes = budget.compact_cbor_bytes - cbor_max;
                let excess_actions = excess_bytes.div_ceil(bytes_per_reduced_action).max(1);
                let cbor_actions_cap = metrics
                    .total_shielded_actions_count
                    .saturating_sub(excess_actions)
                    .max(1);
                actions_max = actions_max.min(cbor_actions_cap);
            }
        }
        if bytes_estimated <= bytes_max {
            if let Some(resolved_max) = limits.keystone_resolved_bytes_max {
                if budget.resolved_request_bytes > resolved_max {
                    bytes_estimated = budget.resolved_request_bytes;
                    bytes_max = resolved_max;
                }
            }
        }
    }

    TxLimitExceeded {
        actions_required: metrics.total_shielded_actions_count,
        actions_max,
        bytes_estimated,
        bytes_max,
        consolidatable,
    }
}

/// Returns `true` when consolidating Orchard and/or Ironwood notes down to one
/// note per pool would bring this step within `limits`.
fn step_is_consolidatable<NoteRef>(
    step: &Step<NoteRef>,
    network: WalletNetwork,
    target_height: BlockHeight,
    limits: TxLimits,
    is_legacy_v5: bool,
) -> Result<bool, String> {
    let orchard_inputs = step.input_count_in_pool(PoolType::ORCHARD);
    let ironwood_inputs = step.input_count_in_pool(PoolType::IRONWOOD);
    if orchard_inputs < 2 && ironwood_inputs < 2 {
        return Ok(false);
    }

    let branch_id = BranchId::for_height(&network, target_height);
    let orchard_version = bundle_version_for_branch(branch_id, orchard::ValuePool::Orchard)
        .unwrap_or_else(orchard::bundle::BundleVersion::orchard_v2);
    let ironwood_version = bundle_version_for_branch(branch_id, orchard::ValuePool::Ironwood)
        .unwrap_or_else(orchard::bundle::BundleVersion::ironwood_v3);

    let orchard_outputs = step
        .output_count_in_pool(PoolType::ORCHARD)
        .checked_add(step.change_count_in_pool(PoolType::ORCHARD))
        .ok_or("Orchard output count overflow")?;
    let ironwood_outputs = step
        .output_count_in_pool(PoolType::IRONWOOD)
        .checked_add(step.change_count_in_pool(PoolType::IRONWOOD))
        .ok_or("Ironwood output count overflow")?;

    let reduced_orchard_actions = to_u32(
        orchard_action_count_for_counts(
            BundlePadding::DEFAULT,
            orchard_version,
            orchard_inputs.min(1),
            orchard_outputs,
        )?,
        "Reduced Orchard action count",
    )?;
    let reduced_ironwood_actions = to_u32(
        orchard_action_count_for_counts(
            BundlePadding::DEFAULT,
            ironwood_version,
            ironwood_inputs.min(1),
            ironwood_outputs,
        )?,
        "Reduced Ironwood action count",
    )?;

    let sapling_raw_spends = step.input_count_in_pool(PoolType::SAPLING);
    let sapling_raw_outputs = step
        .output_count_in_pool(PoolType::SAPLING)
        .checked_add(step.change_count_in_pool(PoolType::SAPLING))
        .ok_or("Sapling output count overflow")?;
    let sapling_spends = to_u32(
        sapling_crypto::builder::BundleType::DEFAULT
            .num_spends(sapling_raw_spends)
            .map_err(|e| format!("Calculate Sapling spend count: {e}"))?,
        "Sapling spend count",
    )?;
    let sapling_outputs = to_u32(
        sapling_crypto::builder::BundleType::DEFAULT
            .num_outputs(sapling_raw_spends, sapling_raw_outputs)
            .map_err(|e| format!("Calculate Sapling output count: {e}"))?,
        "Sapling output count",
    )?;

    let transparent_bytes = estimate_step_transparent_bytes(step)?;
    let reduced_metrics = build_step_metrics(
        reduced_orchard_actions,
        reduced_ironwood_actions,
        sapling_spends,
        sapling_outputs,
        transparent_bytes,
    )?;
    let reduced_keystone_budget = limits
        .is_keystone()
        .then(|| estimate_keystone_step_budget(step, reduced_metrics, is_legacy_v5))
        .transpose()?;
    Ok(step_fits_within_limits(
        reduced_metrics,
        reduced_keystone_budget,
        limits,
        is_legacy_v5,
    ))
}

fn orchard_action_count_for_counts(
    padding: BundlePadding,
    bundle_version: orchard::bundle::BundleVersion,
    spends: usize,
    outputs: usize,
) -> Result<usize, String> {
    padding
        .bundle_type()
        .num_actions(bundle_version.default_flags(), spends, outputs)
        .map_err(|e| format!("Calculate Orchard-family action count: {e:?}"))
}

fn to_u32(value: usize, label: &str) -> Result<u32, String> {
    u32::try_from(value).map_err(|_| format!("{label} exceeds u32"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    use incrementalmerkletree::Position;
    use zcash_address::{ToAddress, ZcashAddress};
    use zcash_client_backend::{
        data_api::wallet::{ConfirmationsPolicy, TargetHeight},
        fees::{ChangeValue, TransactionBalance},
        proposal::ShieldedInputs,
        wallet::{Note, ReceivedNote},
        zip321::{Payment, TransactionRequest},
    };
    use zcash_primitives::transaction::TxId;
    use zcash_protocol::{consensus::NetworkUpgrade, value::Zatoshis, ShieldedPool};

    use crate::wallet::sync::send::WalletFeeRule;

    fn test_orchard_note(index: u32, value: u64, version: orchard::note::NoteVersion) -> orchard::Note {
        let sk = orchard::keys::SpendingKey::from_bytes([11u8.wrapping_add(index as u8); 32]).unwrap();
        let recipient = orchard::keys::FullViewingKey::from(&sk).address_at(0u32, orchard::keys::Scope::External);
        let mut rho_bytes = [0u8; 32];
        rho_bytes[..4].copy_from_slice(&(index + 1).to_le_bytes());
        let rho = orchard::note::Rho::from_bytes(&rho_bytes).unwrap();
        let rseed = (0u8..=255)
            .find_map(|b| orchard::note::RandomSeed::from_bytes([b; 32], &rho).into_option())
            .expect("test rseed");
        orchard::Note::from_parts(recipient, orchard::value::NoteValue::from_raw(value), rho, rseed, version).unwrap()
    }

    fn received_shielded_note(index: u32, pool: ShieldedPool, value: u64) -> ReceivedNote<u32, Note> {
        let note = match pool {
            ShieldedPool::Orchard => Note::Orchard {
                note: test_orchard_note(index, value, orchard::note::NoteVersion::V2),
                pool: orchard::ValuePool::Orchard,
            },
            ShieldedPool::Ironwood => Note::Orchard {
                note: test_orchard_note(index, value, orchard::note::NoteVersion::V3),
                pool: orchard::ValuePool::Ironwood,
            },
            ShieldedPool::Sapling => {
                let (_, recipient) = sapling_crypto::zip32::ExtendedSpendingKey::master(&[19u8; 32]).default_address();
                Note::Sapling(sapling_crypto::Note::from_parts(
                    recipient,
                    sapling_crypto::value::NoteValue::from_raw(value),
                    sapling_crypto::Rseed::AfterZip212([index as u8; 32]),
                ))
            }
        };
        ReceivedNote::from_parts(
            index, TxId::from_bytes([index as u8; 32]), 0, note,
            zip32::Scope::External, Position::from(index as u64), Some(BlockHeight::from_u32(10)), None,
        )
    }

    fn proposal(
        network: WalletNetwork,
        height: u32,
        orchard: u32,
        ironwood: u32,
        sapling: u32,
        orchard_change: bool,
    ) -> Proposal<WalletFeeRule, u32> {
        let mut notes = Vec::new();
        for (count, pool) in [(orchard, ShieldedPool::Orchard), (ironwood, ShieldedPool::Ironwood), (sapling, ShieldedPool::Sapling)] {
            for _ in 0..count {
                notes.push(received_shielded_note(notes.len() as u32, pool, 100_000));
            }
        }
        let change_zats = if orchard_change { 10_000u64 } else { 0 };
        let pay_zats = notes.len() as u64 * 100_000 - 50_000 - change_zats;
        let to = ZcashAddress::from_transparent_p2pkh(zcash_protocol::consensus::NetworkType::Regtest, [0x42; 20]);
        let req = TransactionRequest::new(vec![
            Payment::new(to, Some(Zatoshis::from_u64(pay_zats).unwrap()), None, None, None, vec![]).unwrap(),
        ]).unwrap();
        let change = orchard_change.then(|| ChangeValue::shielded(ShieldedPool::Orchard, Zatoshis::from_u64(change_zats).unwrap(), None)).into_iter().collect();
        let balance = TransactionBalance::new(change, Zatoshis::from_u64(50_000).unwrap()).unwrap();
        let target = TargetHeight::from(height);
        let ironwood_active = zcash_protocol::consensus::Parameters::is_nu_active(&network, NetworkUpgrade::Nu6_3, BlockHeight::from(target));
        Proposal::single_step(
            req, BTreeMap::from([(0usize, PoolType::TRANSPARENT)]), vec![],
            Some(ShieldedInputs::from_parts(nonempty::NonEmpty::from_vec(notes).unwrap())),
            BlockHeight::from_u32(height - 3), balance,
            crate::wallet::sync::send::ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target)), target, ConfirmationsPolicy::MIN, false, ironwood_active,
        ).unwrap()
    }

    #[test]
    fn proposal_limits_boundaries_mixed_pools_orchard_v3_and_sapling() {
        crate::wallet::network::configure_regtest_nu6_3_activation_height(50).unwrap();
        let net = WalletNetwork::Regtest;
        let mobile = TxLimits::for_platform(true, None);
        let desktop = TxLimits::for_platform(false, None);
        let ledger = TxLimits::for_platform(false, Some(HardwareSignerKind::Ledger));
        let keystone_mobile = TxLimits::for_platform(true, Some(HardwareSignerKind::Keystone));
        let keystone_desktop = TxLimits::for_platform(false, Some(HardwareSignerKind::Keystone));
        assert_eq!(
            (
                mobile.tx_actions_count_max,
                desktop.tx_actions_count_max,
                ledger.tx_actions_count_max,
                ledger.per_pool_actions_count_max,
                keystone_mobile.tx_actions_count_max,
                keystone_desktop.tx_actions_count_max,
                keystone_desktop.keystone_v5_actions_count_max,
                keystone_desktop.keystone_compact_cbor_bytes_max,
                keystone_desktop.keystone_resolved_bytes_max,
                keystone_desktop.keystone_signatures_max,
            ),
            (
                32,
                64,
                32,
                Some(32),
                32,
                64,
                Some(TX_ACTIONS_COUNT_MAX_KEYSTONE_V5),
                Some(ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES as u32),
                Some(ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES as u32),
                Some(ZCASH_SIGN_BATCH_MAX_SIGNATURES as u32),
            )
        );

        // Mobile / Ledger 32 and Desktop 64 exact boundaries.
        let p32 = proposal(net, 100, 0, 32, 0, false);
        assert!(validate_proposal_limits(&p32, net, mobile).is_ok());
        assert!(validate_proposal_limits(&p32, net, ledger).is_ok());
        assert!(validate_proposal_limits(&p32, net, keystone_mobile).is_ok());
        let p33 = proposal(net, 100, 0, 33, 0, false);
        let err = validate_proposal_limits(&p33, net, mobile).unwrap_err();
        assert!(err.starts_with("TX_LIMIT_EXCEEDED:actions_required=33:actions_max=32:") && err.contains(":consolidatable=true "));
        assert!(validate_proposal_limits(&p33, net, ledger).is_err());
        assert!(validate_proposal_limits(&p33, net, keystone_mobile).is_err());
        assert!(validate_proposal_limits(&p33, net, desktop).is_ok());
        assert!(validate_proposal_limits(&p33, net, keystone_desktop).is_ok());
        let p64 = proposal(net, 100, 0, 64, 0, false);
        assert!(validate_proposal_limits(&p64, net, desktop).is_ok());
        assert!(validate_proposal_limits(&p64, net, keystone_desktop).is_ok());
        let err = validate_proposal_limits(&proposal(net, 100, 0, 65, 0, false), net, desktop).unwrap_err();
        assert!(err.starts_with("TX_LIMIT_EXCEEDED:actions_required=65:actions_max=64:") && err.contains(":consolidatable=true "));
        let err = validate_proposal_limits(&proposal(net, 100, 0, 65, 0, false), net, keystone_desktop).unwrap_err();
        assert!(err.starts_with("TX_LIMIT_EXCEEDED:actions_required=65:actions_max=64:") && err.contains(":consolidatable=true "));

        // Keystone legacy V5 Orchard (pre-NU6.3 and post-NU6.3 downgrade) enforces 24-action cap (< 32 KiB compact CBOR).
        assert!(validate_proposal_limits(&proposal(net, 100, 23, 0, 0, true), net, keystone_desktop).is_ok());
        assert!(validate_proposal_limits(&proposal(net, 40, 24, 0, 0, true), net, keystone_desktop).is_ok());
        let v5_err = validate_proposal_limits(&proposal(net, 100, 24, 0, 0, true), net, keystone_desktop).unwrap_err();
        assert!(v5_err.starts_with("TX_LIMIT_EXCEEDED:actions_required=25:actions_max=24:") && v5_err.contains(":consolidatable=true "));
        let v5_32_err = validate_proposal_limits(&proposal(net, 100, 31, 0, 0, true), net, keystone_mobile).unwrap_err();
        assert!(v5_32_err.starts_with("TX_LIMIT_EXCEEDED:actions_required=32:actions_max=24:") && v5_32_err.contains(":consolidatable=true "));

        // Keystone V6 mixed Orchard + Ironwood enforces 32 KiB compact CBOR even when total actions <= 64.
        assert!(validate_proposal_limits(&proposal(net, 100, 20, 20, 0, false), net, keystone_desktop).is_ok());
        let mixed_ks_err = validate_proposal_limits(&proposal(net, 100, 24, 24, 0, false), net, keystone_desktop).unwrap_err();
        assert!(
            mixed_ks_err.starts_with("TX_LIMIT_EXCEEDED:actions_required=48:")
                && mixed_ks_err.contains(":bytes_max=32768:consolidatable=true "),
            "unexpected error: {mixed_ks_err}"
        );

        // Mixed 24 Orchard (1,100 B/action) + 30 Ironwood (502 B/action) on desktop Keystone:
        // consolidation picks Ironwood first (30 > 24), so `actions_max` must use Ironwood's
        // smaller per-action CBOR saving (502 B) rather than Orchard's (1,100 B). Otherwise
        // reducing 16 Ironwood -> 1 (15 actions, saving 7,530 B) would leave > 32,768 B while
        // reporting done (`actions_max = 35`, so `54 - 15 = 39 > 35` still requires more).
        let mixed_24_30 = proposal(net, 100, 24, 30, 0, false);
        let mixed_24_30_err = validate_proposal_limits(&mixed_24_30, net, keystone_desktop).unwrap_err();
        assert!(
            mixed_24_30_err.starts_with("TX_LIMIT_EXCEEDED:actions_required=54:actions_max=35:")
                && mixed_24_30_err.contains(":bytes_max=32768:consolidatable=true "),
            "unexpected error: {mixed_24_30_err}"
        );
        // After consolidating 16 Ironwood notes -> 1 (leaving 24 Orchard + 15 Ironwood = 39),
        // the proposal still exceeds 32,768 B and must still fail limits.
        assert!(validate_proposal_limits(&proposal(net, 100, 24, 15, 0, false), net, keystone_desktop).is_err());
        // After reaching the computed actions_max (35) even via Ironwood-only reductions
        // (24 Orchard + 11 Ironwood = 35), the proposal fits within 32,768 B.
        assert!(validate_proposal_limits(&proposal(net, 100, 24, 11, 0, false), net, keystone_desktop).is_ok());

        // Mixed Orchard + Ironwood combined action cap (17+16=33 mobile, 32+33=65 desktop).
        let err = validate_proposal_limits(&proposal(net, 100, 17, 16, 0, false), net, mobile).unwrap_err();
        assert!(err.starts_with("TX_LIMIT_EXCEEDED:actions_required=33:actions_max=32:") && err.contains(":consolidatable=true "));
        let err = validate_proposal_limits(&proposal(net, 100, 32, 33, 0, false), net, desktop).unwrap_err();
        assert!(err.starts_with("TX_LIMIT_EXCEEDED:actions_required=65:actions_max=64:") && err.contains(":consolidatable=true "));

        // Orchard V3 post-NU6.3 counts spends + outputs separately (32+1=33 > 32); V2 pre-NU6.3 shares (max(32,1)=32).
        let err = validate_proposal_limits(&proposal(net, 100, 32, 0, 0, true), net, mobile).unwrap_err();
        assert!(err.starts_with("TX_LIMIT_EXCEEDED:actions_required=33:actions_max=32:"));
        assert!(validate_proposal_limits(&proposal(net, 40, 32, 0, 0, true), net, mobile).is_ok());

        // Sapling-only limit violation (31 spends + 2 padded outputs = 33) is non-consolidatable in v1.
        let err = validate_proposal_limits(&proposal(net, 100, 0, 0, 31, false), net, mobile).unwrap_err();
        assert!(err.starts_with("TX_LIMIT_EXCEEDED:actions_required=33:actions_max=32:") && err.contains(":consolidatable=false "));
    }

    #[test]
    fn serialized_tx_byte_check_enforces_max_and_estimate_upper_bound() {
        assert!(validate_serialized_tx_bytes(TX_SIZE_BYTES_MAX as usize, None, TX_SIZE_BYTES_MAX).is_ok());
        assert!(validate_serialized_tx_bytes(1_000, Some(1_000), TX_SIZE_BYTES_MAX).is_ok());
        assert!(validate_serialized_tx_bytes(TX_SIZE_BYTES_MAX as usize + 1, None, TX_SIZE_BYTES_MAX)
            .unwrap_err().starts_with("TX_LIMIT_EXCEEDED:"));
        assert!(validate_serialized_tx_bytes(1_001, Some(1_000), TX_SIZE_BYTES_MAX)
            .unwrap_err().starts_with("TX_SIZE_ESTIMATE_EXCEEDED:"));
    }

    #[test]
    fn real_orchard_bundles_fit_within_byte_upper_bound() {
        use orchard::builder::Builder as OrchardBuilder;
        use zcash_primitives::transaction::builder::cached_orchard_proving_key;
        use zcash_protocol::memo::MemoBytes;

        crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
        let fvk = orchard::keys::FullViewingKey::from(&orchard::keys::SpendingKey::from_bytes([21u8; 32]).unwrap());
        let recipient = fvk.address_at(0u32, orchard::keys::Scope::Internal);
        let ovk = Some(fvk.to_ovk(orchard::keys::Scope::Internal));
        let pk = cached_orchard_proving_key(orchard::circuit::OrchardCircuitVersion::PostNu6_3).unwrap();

        for actions_count in [2u32, 16u32] {
            let bv = orchard::bundle::BundleVersion::ironwood_v3();
            let mut b = OrchardBuilder::new(orchard::builder::BundleType::DEFAULT, bv, bv.default_flags(), orchard::Anchor::empty_tree()).unwrap();
            for _ in 0..actions_count {
                b.add_output(ovk.clone(), recipient, orchard::value::NoteValue::from_raw(10_000), *MemoBytes::empty().as_array()).unwrap();
            }
            let (unauth, _) = b.build::<zcash_protocol::value::ZatBalance>(&mut voting_crypto_deps::rand::rngs::OsRng).unwrap().unwrap();
            let auth = unauth.create_proof(pk, &mut voting_crypto_deps::rand::rngs::OsRng).unwrap()
                .apply_signatures(voting_crypto_deps::rand::rngs::OsRng, [0x33u8; 32], &[]).unwrap();
            let tx = zcash_primitives::transaction::TransactionData::from_parts_v6(
                BranchId::Nu6_3, 0, BlockHeight::from_u32(160), None, None, None, Some(auth),
            ).freeze().unwrap();
            let mut raw_tx = Vec::new();
            tx.write(&mut raw_tx).unwrap();

            let estimated = estimate_tx_size_bytes_upper_bound(0, 0, 0, 0, actions_count).unwrap();
            assert!(raw_tx.len() <= estimated as usize);
            assert!(validate_serialized_tx_bytes(raw_tx.len(), Some(estimated), TX_SIZE_BYTES_MAX).is_ok());
        }
    }
}
