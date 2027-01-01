use std::collections::HashMap;
use std::panic;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::{Arc, Mutex, RwLock};

use flutter_rust_bridge::frb;
use zeroize::Zeroizing;

use crate::frb_generated::StreamSink;
use crate::wallet::failure::{FailureCode, WalletFailure};
use crate::wallet::{keys, network::WalletNetwork, secret_store, sync as wallet_sync, sync_engine};

// ======================== Sync Mode ========================
// 0 = None, 1 = Foreground, 2 = Background
pub(crate) static DESIRED_SYNC_MODE: AtomicU8 = AtomicU8::new(0);
static ENHANCE_PIR_ENABLED: AtomicBool = AtomicBool::new(false);
static NEAR_SWAP_PRIVACY: AtomicBool = AtomicBool::new(false);
static ACTIVE_SYNC_ACCOUNT: std::sync::LazyLock<sync_engine::ActiveSyncAccountTarget> =
    std::sync::LazyLock::new(|| Arc::new(RwLock::new(None)));
static PAYMENT_LINK_CLAIM_SYNCS: std::sync::LazyLock<Mutex<HashMap<String, Arc<AtomicBool>>>> =
    std::sync::LazyLock::new(|| Mutex::new(HashMap::new()));

/// Set the desired sync mode. 0=none, 1=foreground, 2=background.
/// The running sync loop checks this each batch and exits if mismatched.
#[frb(sync)]
pub fn set_sync_mode(mode: u8) {
    DESIRED_SYNC_MODE.store(mode, Ordering::SeqCst);
    if mode == 0 {
        wallet_sync::history_pages::clear();
    }
}

/// Get the current desired sync mode.
#[frb(sync)]
pub fn get_sync_mode() -> u8 {
    DESIRED_SYNC_MODE.load(Ordering::SeqCst)
}

/// Set how much of the device sync scans may use, from the device's thermal
/// state and power mode: 0 scans on every core at the default priority, 1 (or
/// any other value) on half the cores at a lower priority (the efficiency
/// cores on Apple devices). A running sync applies it from its next batch;
/// later syncs start with it.
#[frb(sync)]
pub fn set_sync_scan_power(level: u8) {
    use crate::wallet::sync_engine::scan_power;
    scan_power::set(scan_power::ScanPower::from_level(level));
}

/// Update the foreground sync account whose pending transparent refreshes
/// should be scheduled first. Requests already in flight are not interrupted.
#[frb(sync)]
pub fn set_active_sync_account(account_uuid: Option<String>) {
    *ACTIVE_SYNC_ACCOUNT
        .write()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = account_uuid;
}

/// Enable private Ironwood transaction enhancement for future sync work.
#[frb(sync)]
pub fn set_enhance_pir_enabled(enabled: bool) {
    ENHANCE_PIR_ENABLED.store(enabled, Ordering::SeqCst);
}

/// The account [`set_active_sync_account`] last named, whose swap recovery work goes first.
pub(crate) fn active_sync_account() -> Option<String> {
    ACTIVE_SYNC_ACCOUNT
        .read()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .clone()
}

pub(crate) fn enhance_pir_enabled() -> bool {
    ENHANCE_PIR_ENABLED.load(Ordering::SeqCst)
}

/// Record whether the private queries setting in effect was read from
/// storage. An unreadable setting is private for the launch but unconfirmed:
/// it withholds public transparent lookups and never raises a wallet's
/// transparent policy.
#[frb(sync)]
pub fn set_enhance_pir_preference_confirmed(confirmed: bool) {
    sync_engine::enhancement::set_preference_confirmed(confirmed);
}

/// What the app should do about a failure, beyond showing its message.
///
/// Decisions such as keeping a signed transaction for a retry read this code,
/// never the message, so rewording a message cannot change them.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiWalletErrorCode {
    /// Nothing more than the message.
    Other,
    /// Nothing was sent and the signed transaction is kept: private recovery
    /// is catching up, or the wallet was busy. Offer to send the same
    /// signatures again after sync.
    RetryAfterRecovery,
    /// Transparent broadcast authority refused the transaction for good
    /// before anything was sent.
    AuthorityRefused,
    /// The Ledger operation can never go through; do not offer a retry.
    /// After a broadcast it has been discarded. After a checkpoint, a
    /// different signed transaction is already saved under its ID.
    LedgerOperationTerminal,
    /// Private recovery has not yet covered the transparent funds.
    RecoveryIncomplete,
    /// The wallet still requires private recovery while Private queries is
    /// off: turning it off did not finish.
    OptOutUnfinished,
    /// A scanned QR is not a UR. Skip the frame.
    InvalidUr,
    /// A scanned UR has a different type from the one expected: the device
    /// is showing another QR.
    UnexpectedUrType,
    /// The multi-part UR decoder rejected a fragment and was reset; restart
    /// the scan session.
    UrSessionReset,
    /// More spend signatures than one Keystone batch round can return.
    KeystoneBatchSignatureLimit,
    /// Transparent or Sapling inputs, which Keystone batch signing cannot
    /// sign.
    KeystoneBatchUnsupportedInput,
    /// A Gift Card group that needs more than one funding transaction.
    PaymentLinkBatchNotOneTransaction,
    /// A Gift Card group spending Sapling funds a Keystone cannot sign.
    PaymentLinkBatchKeystoneSapling,
    /// A Gift Card group needing more signatures than one Keystone batch.
    PaymentLinkBatchKeystoneSignatureLimit,
    /// A Gift Card group with more shielded recipients than a Ledger shows.
    PaymentLinkBatchLedgerRecipientLimit,
    /// A Gift Card group spending Sapling funds a Ledger cannot sign.
    PaymentLinkBatchLedgerSapling,
    /// A Gift Card group too large for a Ledger to sign.
    PaymentLinkBatchLedgerTooLarge,
    /// A Gift Card group spending Sapling funds Vizor Vault does not sign.
    PaymentLinkBatchVaultSapling,
    /// A Gift Card group too large for one Vizor Vault request.
    PaymentLinkBatchVaultTooLarge,
    /// A payment into Sapling after NU8, which consensus refuses. Retrying
    /// cannot help; the recipient needs another address.
    SaplingDepositAfterNu8,
    /// A payment from an account's new keys to a Sapling or TEX address. The
    /// recipient needs another address.
    NewKeysCantPayAddress,
    /// A payment from vault or transparent funds to a PQ shielded address. The
    /// funds have to move to the account's own shielded address first.
    PqShieldedNeedsShieldedFunds,
    /// A move of vault or transparent funds to a shielded address after NU9
    /// with a hardware wallet that can't approve it. Retrying cannot help.
    HardwareShieldingAfterNu9,
    /// The same with a Keystone whose new keys the wallet lacks. The user
    /// scans them from the device first.
    KeystoneNewKeysMissing,
    /// A Quantum-Safe payment needing more coins than the account's hardware
    /// wallet signs in one payment. `ApiWalletError.signer_limit` says how
    /// many fit and how much the account can send now.
    QuantumSafeSignerLimit,
    /// The reviewed payment uses a different network branch.
    PaymentBranchChanged,
    /// The reviewed payment is outside the relay window.
    PaymentExpired,
}

/// How far a hardware wallet's limit on coins per Quantum-Safe payment falls
/// short. It comes with [`ApiWalletErrorCode::QuantumSafeSignerLimit`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiSignerLimit {
    /// The device's name, such as "Keystone".
    pub device: String,
    /// The most coins of the account the device signs in one payment.
    pub coins: u32,
    /// The coins the refused payment needs.
    pub needed: u32,
    /// The most the account can send now, in zatoshis.
    pub sendable_zatoshi: u64,
}

/// An error from a call whose failures the app acts on. Its Dart
/// `toString()` is the message, so existing message handling still works.
#[frb(dart_code = "
  @override
  String toString() => message;
")]
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiWalletError {
    pub code: ApiWalletErrorCode,
    pub message: String,
    /// Set with [`ApiWalletErrorCode::QuantumSafeSignerLimit`].
    pub signer_limit: Option<ApiSignerLimit>,
}

impl From<WalletFailure> for ApiWalletError {
    fn from(failure: WalletFailure) -> Self {
        Self {
            code: match failure.code {
                None => ApiWalletErrorCode::Other,
                Some(FailureCode::PaymentBranchChanged) => ApiWalletErrorCode::PaymentBranchChanged,
                Some(FailureCode::PaymentExpired) => ApiWalletErrorCode::PaymentExpired,
                Some(FailureCode::RetryAfterRecovery) => ApiWalletErrorCode::RetryAfterRecovery,
                Some(FailureCode::AuthorityRefused) => ApiWalletErrorCode::AuthorityRefused,
                Some(FailureCode::LedgerOperationTerminal) => {
                    ApiWalletErrorCode::LedgerOperationTerminal
                }
                Some(FailureCode::RecoveryIncomplete) => ApiWalletErrorCode::RecoveryIncomplete,
                Some(FailureCode::OptOutUnfinished) => ApiWalletErrorCode::OptOutUnfinished,
                Some(FailureCode::InvalidUr) => ApiWalletErrorCode::InvalidUr,
                Some(FailureCode::UnexpectedUrType) => ApiWalletErrorCode::UnexpectedUrType,
                Some(FailureCode::UrSessionReset) => ApiWalletErrorCode::UrSessionReset,
                Some(FailureCode::KeystoneBatchSignatureLimit) => {
                    ApiWalletErrorCode::KeystoneBatchSignatureLimit
                }
                Some(FailureCode::KeystoneBatchUnsupportedInput) => {
                    ApiWalletErrorCode::KeystoneBatchUnsupportedInput
                }
                Some(FailureCode::PaymentLinkBatchNotOneTransaction) => {
                    ApiWalletErrorCode::PaymentLinkBatchNotOneTransaction
                }
                Some(FailureCode::PaymentLinkBatchKeystoneSapling) => {
                    ApiWalletErrorCode::PaymentLinkBatchKeystoneSapling
                }
                Some(FailureCode::PaymentLinkBatchKeystoneSignatureLimit) => {
                    ApiWalletErrorCode::PaymentLinkBatchKeystoneSignatureLimit
                }
                Some(FailureCode::PaymentLinkBatchLedgerRecipientLimit) => {
                    ApiWalletErrorCode::PaymentLinkBatchLedgerRecipientLimit
                }
                Some(FailureCode::PaymentLinkBatchLedgerSapling) => {
                    ApiWalletErrorCode::PaymentLinkBatchLedgerSapling
                }
                Some(FailureCode::PaymentLinkBatchLedgerTooLarge) => {
                    ApiWalletErrorCode::PaymentLinkBatchLedgerTooLarge
                }
                Some(FailureCode::PaymentLinkBatchVaultSapling) => {
                    ApiWalletErrorCode::PaymentLinkBatchVaultSapling
                }
                Some(FailureCode::PaymentLinkBatchVaultTooLarge) => {
                    ApiWalletErrorCode::PaymentLinkBatchVaultTooLarge
                }
                Some(FailureCode::QuantumSafeSignerLimit(_)) => {
                    ApiWalletErrorCode::QuantumSafeSignerLimit
                }
                Some(FailureCode::SaplingDepositAfterNu8) => {
                    ApiWalletErrorCode::SaplingDepositAfterNu8
                }
                Some(FailureCode::NewKeysCantPayAddress) => {
                    ApiWalletErrorCode::NewKeysCantPayAddress
                }
                Some(FailureCode::PqShieldedNeedsShieldedFunds) => {
                    ApiWalletErrorCode::PqShieldedNeedsShieldedFunds
                }
                Some(FailureCode::HardwareShieldingAfterNu9) => {
                    ApiWalletErrorCode::HardwareShieldingAfterNu9
                }
                Some(FailureCode::KeystoneNewKeysMissing) => {
                    ApiWalletErrorCode::KeystoneNewKeysMissing
                }
            },
            message: failure.message,
            signer_limit: match failure.code {
                Some(FailureCode::QuantumSafeSignerLimit(limit)) => Some(ApiSignerLimit {
                    device: limit.device.into(),
                    coins: limit.coins,
                    needed: limit.needed,
                    sendable_zatoshi: limit.sendable_zatoshi,
                }),
                _ => None,
            },
        }
    }
}

impl From<String> for ApiWalletError {
    fn from(message: String) -> Self {
        WalletFailure::from(message).into()
    }
}

/// A wallet's durable transparent ledger mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiTransparentLedgerMode {
    /// Public transparent lookups are authoritative.
    Public,
    /// Public transparent lookups are forbidden.
    PrivateRequired,
}

/// The durable transparent policy a reconciliation applied.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ApiAppliedTransparentPolicy {
    pub mode: ApiTransparentLedgerMode,
    /// Advances on every mode transition. Anything read under an earlier
    /// generation was authorized by a policy that no longer holds.
    pub generation: u64,
}

impl From<zcash_client_backend::data_api::transparent_ledger::AppliedTransparentPolicy>
    for ApiAppliedTransparentPolicy
{
    fn from(
        applied: zcash_client_backend::data_api::transparent_ledger::AppliedTransparentPolicy,
    ) -> Self {
        use zcash_client_backend::data_api::transparent_ledger::TransparentLedgerMode;
        Self {
            mode: match applied.mode {
                TransparentLedgerMode::Public => ApiTransparentLedgerMode::Public,
                TransparentLedgerMode::PrivateRequired => ApiTransparentLedgerMode::PrivateRequired,
            },
            generation: applied.generation,
        }
    }
}

/// Reconcile the wallet's durable transparent policy with the private queries
/// setting. `true` raises it to private recovery when this build selects that
/// mode; `false` lowers it to public in every build. Returns the wallet's
/// resulting durable policy, mode and generation, whether this call changed it
/// or found it already so (another connection may have changed it meanwhile),
/// so the caller always adopts what holds now; `None` only when there is no
/// wallet. Waits up to 30 s for public lookups already in flight, and changes
/// nothing on failure. A missing wallet is left alone and never created. It
/// never confirms the setting: callers do that only for a value read from
/// storage.
pub fn reconcile_transparent_policy(
    db_path: String,
    network: String,
    private_queries: bool,
) -> Result<Option<ApiAppliedTransparentPolicy>, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let applied = rt
            .block_on(sync_engine::transparent_ledger::set_transparent_policy(
                &db_path,
                network,
                private_queries,
            ))
            .map_err(|e| e.to_string())?;
        let resulting = match applied {
            Some(applied) => Some(applied),
            None => sync_engine::transparent_ledger::current_transparent_policy(&db_path, network)
                .map_err(|e| e.to_string())?,
        };
        Ok(resulting.map(ApiAppliedTransparentPolicy::from))
    })
}

/// The wallet's durable transparent policy, read without changing or creating
/// anything; `None` when there is no wallet. Startup uses it to show a saved
/// `false` on a wallet that still requires private recovery as the
/// unfinished opt-out it is, so one toggle governs both.
pub fn read_transparent_policy(
    db_path: String,
    network: String,
) -> Result<Option<ApiAppliedTransparentPolicy>, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        sync_engine::transparent_ledger::current_transparent_policy(&db_path, network)
            .map(|applied| applied.map(ApiAppliedTransparentPolicy::from))
            .map_err(|e| e.to_string())
    })
}

// ======================== Full Sync ========================

/// What an [`ApiSyncProgressEvent`] reports.
pub enum ApiSyncEventKind {
    /// The sync is still running.
    Progress,
    /// The sync completed. Also re-reported after the deferred
    /// inactive-account refresh or the ephemeral address checks change
    /// wallet data.
    Completed,
    /// A post-sync follow-up changed wallet data after completion: re-read
    /// balances, history, and open receipts. The sync stays complete, and
    /// its stream stays open until every follow-up ends.
    FollowupUpdated,
}

impl From<sync_engine::SyncEventKind> for ApiSyncEventKind {
    fn from(kind: sync_engine::SyncEventKind) -> Self {
        match kind {
            sync_engine::SyncEventKind::Progress => Self::Progress,
            sync_engine::SyncEventKind::Completed => Self::Completed,
            sync_engine::SyncEventKind::FollowupUpdated => Self::FollowupUpdated,
        }
    }
}

/// Progress event streamed to Dart during sync.
pub struct ApiSyncProgressEvent {
    pub kind: ApiSyncEventKind,
    pub checking: Option<ApiSyncCheckingProgress>,
    pub scanned_height: u64,
    pub chain_tip_height: u64,
    pub percentage: f64,
    /// UI-only smoothed progress target. Dart chooses the display tick and
    /// advances at most `display_target_blocks` virtual blocks to this target.
    pub display_target_percentage: f64,
    pub display_target_blocks: u64,
    /// Total pending scan blocks. None before queue discovery, Some(0) if empty.
    pub remaining_scan_blocks: Option<u64>,
    /// Inclusive start of the earliest pending scan range, regardless of priority.
    pub pending_scan_start_height: Option<u64>,
    pub is_syncing: bool,
    pub has_new_tx: bool,
    /// Completed and total work units for measurable preparation phases.
    pub phase_completed_units: u64,
    pub phase_total_units: u64,
    /// Current sync phase. Preparation adds `"active_utxo"` and
    /// `"chain_prepare"` before the existing download/scan phases.
    pub phase: String,
    /// Sync job `percentage` belongs to, named from the first event of every
    /// attempt. A new attempt with the same id (retry, endpoint fallback,
    /// relaunch) continues the same fraction.
    pub sync_job_id: String,
}

fn run_full_sync_internal<F>(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    mode: u8,
    active_account_target: Option<sync_engine::ActiveSyncAccountTarget>,
    on_progress: F,
) -> Result<(), String>
where
    F: Fn(&sync_engine::SyncProgressEvent) + Send + Sync,
{
    // The runtime's shutdown waits at most a short grace for blocking work,
    // so `SYNC_RUNNING` clears and the progress stream closes even when a
    // step ignored its cancellation.
    crate::wallet::bounded_runtime::run_exclusive(&SYNC_RUNNING, "Sync already running", |rt| {
        DESIRED_SYNC_MODE.store(mode, Ordering::SeqCst);
        let network = parse_network_and_migrate(&db_path, &network)?;
        let cancel = SYNC_CANCEL.clone();
        cancel.store(false, Ordering::Relaxed);

        rt.block_on(async {
            sync_engine::run_sync_inner(
                &db_path,
                &lightwalletd_url,
                network,
                cancel,
                mode,
                &DESIRED_SYNC_MODE,
                active_account_target,
                true,
                |progress| on_progress(&progress),
            )
            .await
        })
    })
}

/// Progress of one additional scan cycle; absent during ordinary syncing.
pub struct ApiSyncCheckingProgress {
    pub cycle: u32,
    pub percentage: f64,
    pub display_target_percentage: f64,
}

/// Start a full sync. Streams progress events to Dart via StreamSink.
/// mode: 1=foreground, 2=background. Sync exits if desired mode changes.
pub fn start_full_sync(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    mode: u8,
    sink: StreamSink<ApiSyncProgressEvent>,
) -> Result<(), String> {
    let active_account_target = (mode == 1).then(|| ACTIVE_SYNC_ACCOUNT.clone());
    let result = run_full_sync_internal(
        db_path,
        lightwalletd_url,
        network,
        mode,
        active_account_target,
        |progress| {
            if sink
                .add(ApiSyncProgressEvent {
                    kind: progress.kind.into(),
                    checking: progress.checking.map(|checking| ApiSyncCheckingProgress {
                        cycle: checking.cycle,
                        percentage: checking.percentage,
                        display_target_percentage: checking.display_target_percentage,
                    }),
                    scanned_height: progress.scanned_height,
                    chain_tip_height: progress.chain_tip_height,
                    percentage: progress.percentage,
                    display_target_percentage: progress.display_target_percentage,
                    display_target_blocks: progress.display_target_blocks,
                    remaining_scan_blocks: progress.remaining_scan_blocks,
                    pending_scan_start_height: progress.pending_scan_start_height,
                    is_syncing: progress.is_syncing,
                    has_new_tx: progress.has_new_tx,
                    phase_completed_units: progress.phase_completed_units,
                    phase_total_units: progress.phase_total_units,
                    phase: progress.phase.clone(),
                    sync_job_id: progress.sync_job_id.clone(),
                })
                .is_err()
            {
                log::warn!(
                    "[{}] sync: StreamSink closed, progress not delivered",
                    sync_engine::elapsed(),
                );
            }
        },
    );

    // Generated Dart exposes the sink stream, while the FRB task future is
    // detached. Forward terminal errors through the stream it actually reads.
    if let Err(error) = result {
        if sink.add_error(error.clone()).is_err() {
            log::warn!(
                "[{}] sync: StreamSink closed before error delivery: {error}",
                sync_engine::elapsed(),
            );
        }
    }

    Ok(())
}

/// Blocking sync entrypoint that uses the same API-layer network parsing,
/// desired-mode globals, and running guard as `start_full_sync`, but without
/// a StreamSink. Used by Rust integration tests that want to stay on the
/// public API surface.
pub fn run_full_sync_blocking(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    mode: u8,
) -> Result<(), String> {
    run_full_sync_internal(db_path, lightwalletd_url, network, mode, None, |_| {})
}

/// Cancel a running full sync.
#[frb(sync)]
pub fn cancel_full_sync() {
    SYNC_CANCEL.store(true, Ordering::Relaxed);
}

/// Check whether a sync cancel has been requested.
#[frb(sync)]
pub fn is_sync_cancel_requested() -> bool {
    SYNC_CANCEL.load(Ordering::Relaxed)
}

/// Check if a sync is currently running.
#[frb(sync)]
pub fn is_sync_running() -> bool {
    SYNC_RUNNING.load(Ordering::SeqCst)
}

/// Runs an isolated scan for one short-lived payment-link claim database.
///
/// Claim syncs do not use the main wallet's process-global running guard or
/// desired mode. Different claim IDs can therefore scan independent databases
/// concurrently with each other and with the main wallet.
pub fn run_payment_link_claim_sync(
    claim_id: String,
    db_path: String,
    lightwalletd_url: String,
    network: String,
    allow_resubmit: bool,
) -> Result<(), String> {
    if claim_id.trim().is_empty() {
        return Err("Payment-link claim ID must not be empty".into());
    }

    let cancel = Arc::new(AtomicBool::new(false));
    {
        let mut active = PAYMENT_LINK_CLAIM_SYNCS
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if active.contains_key(&claim_id) {
            return Err(format!(
                "Payment-link claim sync already running: {claim_id}"
            ));
        }
        active.insert(claim_id.clone(), cancel.clone());
    }

    let result = catch(panic::AssertUnwindSafe(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let runtime = tokio::runtime::Runtime::new().map_err(|error| format!("tokio: {error}"))?;
        runtime.block_on(sync_engine::run_payment_link_claim_sync(
            &db_path,
            &lightwalletd_url,
            network,
            cancel,
            allow_resubmit,
        ))
    }));

    PAYMENT_LINK_CLAIM_SYNCS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .remove(&claim_id);

    result
}

/// Independent single-funding Gift Card preparation / post-submit observation.
pub struct ApiGiftCardCheckProgress {
    pub phase: String,
    pub completed: u64,
    pub total: u64,
    pub funding_height: u32,
    pub checked_height: u32,
    pub total_zatoshi: u64,
    pub unspent_zatoshi: u64,
    pub complete: bool,
}

pub fn run_payment_link_claim_check(
    claim_id: String,
    db_path: String,
    lightwalletd_url: String,
    fallback_urls: Vec<String>,
    network: String,
    allow_resubmit: bool,
    sink: StreamSink<ApiGiftCardCheckProgress>,
) -> Result<(), String> {
    if claim_id.trim().is_empty() {
        return Err("Gift Card claim ID required".into());
    }
    let cancel = Arc::new(AtomicBool::new(false));
    {
        let mut active = PAYMENT_LINK_CLAIM_SYNCS
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if active.contains_key(&claim_id) {
            return Err("Gift Card check already running".into());
        }
        active.insert(claim_id.clone(), cancel.clone());
    }
    let result = catch(panic::AssertUnwindSafe(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let runtime = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
        runtime.block_on(async {
            for attempt in 0..3 {
                let result = sync_engine::gift_card_claim::run(
                    &db_path,
                    &lightwalletd_url,
                    &fallback_urls,
                    network,
                    cancel.clone(),
                    allow_resubmit,
                    |phase, completed, total, state| {
                        if sink
                            .add(ApiGiftCardCheckProgress {
                                phase: phase.into(),
                                completed,
                                total,
                                funding_height: state.funding_height,
                                checked_height: state.checked_height,
                                total_zatoshi: state.total,
                                unspent_zatoshi: state.unspent,
                                complete: phase == "complete",
                            })
                            .is_err()
                        {
                            cancel.store(true, Ordering::Relaxed);
                        }
                    },
                )
                .await;
                match result {
                    Err(error)
                        if attempt < 2
                            && !cancel.load(Ordering::Relaxed)
                            && (error.contains("observation restart required")
                                || error.contains("range is not contiguous")
                                || error.contains("tip changed during inspection")) =>
                    {
                        continue
                    }
                    result => return result.map(|_| ()),
                }
            }
            unreachable!()
        })
    }));
    PAYMENT_LINK_CLAIM_SYNCS
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .remove(&claim_id);
    result
}

/// None identifies a retained claim from a version using ordinary wallet sync.
pub fn get_payment_link_claim_confirmations(
    db_path: String,
    claim_txids: String,
) -> Result<Option<i32>, String> {
    catch(|| sync_engine::gift_card_claim::confirmations(&db_path, &claim_txids))
}

/// Cancels only the isolated scan associated with `claim_id`.
#[frb(sync)]
pub fn cancel_payment_link_claim_sync(claim_id: String) {
    if let Some(cancel) = PAYMENT_LINK_CLAIM_SYNCS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get(&claim_id)
    {
        cancel.store(true, Ordering::Relaxed);
    }
}

pub(crate) static SYNC_CANCEL: std::sync::LazyLock<Arc<AtomicBool>> =
    std::sync::LazyLock::new(|| Arc::new(AtomicBool::new(false)));

pub(crate) static SYNC_RUNNING: AtomicBool = AtomicBool::new(false);

// ======================== Mempool Observer ========================

/// A wallet-relevant transaction, a clean stream end, or an advancing
/// chain tip observed before the mempool observer resubscribes.
pub struct ApiMempoolTxEvent {
    /// Lower-case hex of the tx id.
    pub txid_hex: String,
    /// Account UUIDs that this event is known to affect. Empty means the
    /// tx is wallet-relevant but not account-scoped enough for Rust to
    /// name the account, so Dart keeps the legacy behavior of refreshing
    /// the active account.
    pub account_uuids: Vec<String>,
    /// `true` when the tx is wallet-relevant: either the wallet DB
    /// already has this txid as unmined, or the observer decrypted
    /// and stored a new inbound transaction from the mempool. Dart
    /// uses this flag to decide whether to refresh balance + history
    /// immediately.
    pub matched: bool,
    /// `true` when the server ended the mempool stream, which
    /// lightwalletd does when a block is mined; the fields above are
    /// then empty. Dart checks the tip on it instead of waiting for
    /// its next poll.
    pub new_block: bool,
    /// An advancing tip read by this observer before resubscribing.
    pub observed_tip_height: Option<u32>,
}

/// Shared lifecycle state for the background mempool observer.
///
/// The previous revision of this file used a plain
/// `MEMPOOL_RUNNING: AtomicBool` + `MEMPOOL_CANCEL:
/// LazyLock<Arc<AtomicBool>>` pair, which was racy: `start` would
/// reset the shared cancel flag *after* the running-bit CAS, and a
/// `stop` call that landed in between would set `cancel=true` only
/// to have `start` immediately clear it back to `false`. That lost
/// the stop signal entirely and let the observer keep talking to
/// lightwalletd after the UI had asked for shutdown.
///
/// This replacement pairs each run with its own `Arc<AtomicBool>`
/// cancel token held inside a mutex-protected state struct. `start`
/// installs a fresh token while holding the mutex; `stop` takes
/// the same mutex and writes `true` to whichever token is
/// currently installed. A `stop` that lands in the middle of a
/// `start` is serialized by the mutex and sees the new token, and
/// a `stop` that lands after the observer exits becomes a no-op
/// because `cancel` is `None`. There is no longer a window in
/// which a stop can be lost.
pub(crate) struct MempoolObserverState {
    /// `true` while an observer coroutine is in flight. Mirrors
    /// the old `MEMPOOL_RUNNING` atomic.
    running: bool,
    /// Cancel token for the current run. `Some` while `running`
    /// is `true`; `None` otherwise. Holding a strong reference
    /// here lets `stop` write to the same flag the observer's
    /// sleep loop is already polling.
    cancel: Option<Arc<AtomicBool>>,
}

pub(crate) static MEMPOOL_OBSERVER_STATE: std::sync::LazyLock<
    std::sync::Mutex<MempoolObserverState>,
> = std::sync::LazyLock::new(|| {
    std::sync::Mutex::new(MempoolObserverState {
        running: false,
        cancel: None,
    })
});

/// Start the background mempool observer.
///
/// Blocks until [`stop_mempool_observer`] is called or the
/// observer returns on an unrecoverable setup error. Only parsed
/// wallet-relevant mempool txs are pushed to `sink` as
/// [`ApiMempoolTxEvent`]s; unrelated txs are filtered inside Rust.
/// Each clean end of the stream is pushed too, with `new_block` set.
///
/// The FRB layer runs this on the Rust isolate thread pool, so
/// Dart can `await` the call while the observer keeps polling
/// lightwalletd in the background. Dart is expected to fire this
/// alongside `start_full_sync` and call `stop_mempool_observer`
/// alongside `cancel_full_sync` — the two lifecycles are parallel
/// but separately controlled (intentional: the same bug in one
/// path must not silently take down the other).
pub fn start_mempool_observer(
    db_path: String,
    network: String,
    lightwalletd_url: String,
    sink: StreamSink<ApiMempoolTxEvent>,
) -> Result<(), String> {
    // Install a fresh cancel token under the state mutex. The
    // mutex serializes with `stop_mempool_observer`, so a stop
    // that raced us cannot leak into the *next* run: it either
    // runs first (and sees `running == false`, which is a no-op)
    // or runs after us (and finds this new token, which the
    // observer will then honour).
    let cancel = {
        let mut state = MEMPOOL_OBSERVER_STATE
            .lock()
            .map_err(|e| format!("mempool state mutex poisoned: {e}"))?;
        if state.running {
            return Err("Mempool observer already running".into());
        }
        let token = Arc::new(AtomicBool::new(false));
        state.running = true;
        state.cancel = Some(token.clone());
        token
    };

    let result = catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = crate::wallet::bounded_runtime::BoundedRuntime::new()?;
        // One sink for both callbacks.
        let sink = Arc::new(sink);
        let block_sink = sink.clone();
        rt.block_on(async {
            crate::wallet::sync_engine::mempool::run_mempool_observer(
                db_path,
                network,
                lightwalletd_url,
                cancel,
                move |event| {
                    if sink
                        .add(ApiMempoolTxEvent {
                            txid_hex: event.txid_hex,
                            account_uuids: event.account_uuids,
                            matched: event.matched,
                            new_block: false,
                            observed_tip_height: None,
                        })
                        .is_err()
                    {
                        log::warn!("mempool: StreamSink closed, event not delivered");
                    }
                },
                move |event| {
                    use crate::wallet::sync_engine::mempool::MempoolBlockEvent;
                    let observed_tip_height = match event {
                        MempoolBlockEvent::StreamEnded => None,
                        MempoolBlockEvent::TipAdvanced(height) => Some(height),
                    };
                    if block_sink
                        .add(ApiMempoolTxEvent {
                            txid_hex: String::new(),
                            account_uuids: Vec::new(),
                            matched: false,
                            new_block: observed_tip_height.is_none(),
                            observed_tip_height,
                        })
                        .is_err()
                    {
                        log::warn!("mempool: StreamSink closed, new-block event not delivered");
                    }
                },
            )
            .await
        })
    });

    // Clear running + drop the cancel token so a subsequent
    // `stop_mempool_observer` call is a no-op rather than
    // incorrectly flipping a token the observer never consumes.
    // A poisoned mutex here is best-effort logged; `result`
    // still carries the actual observer outcome.
    match MEMPOOL_OBSERVER_STATE.lock() {
        Ok(mut state) => {
            state.running = false;
            state.cancel = None;
        }
        Err(e) => {
            log::error!("mempool: state mutex poisoned during teardown: {e}");
        }
    }

    result
}

/// Ask the running mempool observer to exit at the next cancel
/// check (inside the 100ms sleep slices or between stream
/// messages). Safe to call when no observer is running — the
/// stored cancel token is `None` in that case and this becomes a
/// no-op.
#[frb(sync)]
pub fn stop_mempool_observer() {
    match MEMPOOL_OBSERVER_STATE.lock() {
        Ok(state) => {
            if let Some(token) = state.cancel.as_ref() {
                token.store(true, Ordering::Relaxed);
            }
        }
        Err(e) => {
            log::error!("mempool: state mutex poisoned in stop: {e}");
        }
    }
}

/// Check whether the mempool observer task is currently running.
#[frb(sync)]
pub fn is_mempool_observer_running() -> bool {
    MEMPOOL_OBSERVER_STATE
        .lock()
        .map(|s| s.running)
        .unwrap_or(false)
}

// ======================== Data Structures ========================

pub struct SyncProgress {
    pub scanned_height: u64,
    pub chain_tip_height: u64,
    pub is_syncing: bool,
    pub is_complete: bool,
    /// Id of the stored sync job (unfinished, or scanned to the end by an
    /// attempt that stopped before completing), or empty when none is stored.
    pub sync_job_id: String,
    /// Last reported fraction of that job, in the units of
    /// `ApiSyncProgressEvent::percentage`.
    pub sync_job_fraction: f64,
    /// Whether that job started from a completed sync: a catch-up, which a
    /// relaunch keeps showing as one.
    pub sync_job_from_completed_sync: bool,
}

pub enum WalletBalanceAvailability {
    Available,
    SummaryUnavailable,
    AccountUnavailable,
    ShieldedRecoveryRequired,
}

/// What the transparent fields of a [`WalletBalance`] represent.
pub enum TransparentBalanceAuthority {
    /// Current authorized amounts.
    Current,
    /// No current authority: the transparent fields are zero because nothing
    /// is spendable, and `transparent_last_known` holds the prior amount.
    LastKnown,
    /// No current authority and no prior amount. Show as unavailable, never 0.
    Unavailable,
    /// No current authority, and private recovery will not restore it on its
    /// own: `transparent_stop` says why. The transparent fields are zero, and
    /// `transparent_last_known` holds the prior amount, if any.
    Stopped,
}

/// Why private transparent recovery cannot restore an account's authority.
pub enum TransparentStopReason {
    /// An integrity failure quarantined the account's evidence.
    Quarantined,
    /// Legacy public evidence the private ledger cannot explain.
    LegacyDiscrepancy,
    /// The service withdrew a publication the account was recovered from.
    Withdrawn,
    /// Recovery stalled repeatedly, or a record it needs failed three times.
    Stalled,
    /// The wallet requires private recovery while private queries are off:
    /// turning them off did not finish. Turning them off again restores public
    /// lookups.
    OptOutUnfinished,
    /// The selected private query server could not provide compatible history.
    IncompatibleServer,
}

/// Display-only totals from one validated ordinary and PQ read. Empty amounts
/// mean a known vault transfer needs a previous complete snapshot.
pub struct VaultHomeBalance {
    pub ironwood: Option<u64>,
    pub transparent: Option<u64>,
    pub quantum_safe: Option<u64>,
    /// Incoming Vault funds awaiting indexing or confirmation, excluding locks.
    pub quantum_safe_confirming: Option<u64>,
}

/// Outstanding payment discovery for this balance. A normal check can
/// finish after the block scan. Only a failed check warrants a warning.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PaymentCheck {
    Checking,
    Failed,
    /// Swap filters are current with a slightly trailing publication.
    /// Keep refreshing the balance without showing a payment check.
    FilterLag,
    /// The last successful filter check covered the preceding scan.
    /// A new check is needed before settling this block.
    FilterRefresh,
    /// No pending lookup. Retry the verified publication gap even at an unchanged tip.
    FilterBehind,
}

pub struct WalletBalance {
    pub transparent_check: Option<PaymentCheck>,
    pub swap_check: Option<PaymentCheck>,
    pub vault_home: Option<VaultHomeBalance>,
    pub availability: WalletBalanceAvailability,
    pub transparent_authority: TransparentBalanceAuthority,
    /// Informational prior transparent total, present only with
    /// `TransparentBalanceAuthority::LastKnown` or `Stopped`. It never
    /// authorizes a spend.
    pub transparent_last_known: Option<u64>,
    /// Why recovery is stopped, present only with
    /// `TransparentBalanceAuthority::Stopped`.
    pub transparent_stop: Option<TransparentStopReason>,
    /// The wallet durably requires private transparent authority, so a
    /// current amount lasts only until the chain moves past the private
    /// ledger's coverage.
    pub transparent_private: bool,
    /// Confirmed Quantum-Safe funds; separate from legacy transparent/shielding balances.
    pub quantum_safe_total: Option<u64>,
    pub quantum_safe_spendable: Option<u64>,
    pub transparent: u64,
    pub sapling: u64,
    pub orchard: u64,
    pub ironwood: u64,
    pub transparent_locked: u64,
    pub sapling_locked: u64,
    pub orchard_locked: u64,
    pub ironwood_locked: u64,
    pub transparent_pending: u64,
    pub sapling_pending: u64,
    pub orchard_pending: u64,
    pub ironwood_pending: u64,
    /// Wallet-created change that has not reached the trusted confirmation depth.
    pub change_pending_confirmation: u64,
    /// Other received value awaiting confirmations or additional witness scanning.
    pub value_pending_spendability: u64,
    /// Notes at or below the ZIP-317 marginal fee, excluded from normal spendability.
    pub uneconomic_value: u64,
    /// The shielded balance an ordinary send can spend, which from NU9 on is the larger of
    /// what the account's new keys and its old Ironwood notes can pay. Use this for
    /// "available to send".
    pub spendable: u64,
    /// The funds that need a key switch, part of `orchard` and `ironwood`. Null
    /// before NU9.
    pub old_keys: Option<OldKeysBalance>,
    /// Sum of owner-locked balances. Like `spendable` and `total`, without
    /// Sapling, which only a pool migration spends and shows.
    pub locked: u64,
    /// Sum of the balances of every pool but Sapling, locked and pending
    /// amounts included.
    pub total: u64,
    /// The pending value that waits only on confirmations, by pool and
    /// transaction, read in the same snapshot as the amounts above. Empty
    /// while the wallet still has older blocks to scan; pending value it does
    /// not list has no known wait.
    pub pending_spendable: Vec<PendingSpendableEntry>,
    /// The wallet's chain tip when the entries were read: their block counts
    /// and confirmations are measured from it.
    pub pending_spendable_tip_height: u32,
}

/// The Ironwood funds at an account's old addresses once NU9 has replaced their keys. All of its
/// Orchard funds are at old addresses too.
pub struct OldKeysBalance {
    pub spendable: u64,
    pub pending: u64,
    /// Whether the account has received funds at its new addresses.
    pub switched: bool,
}

/// Funds one transaction gave the account that are short of
/// confirmations: its change, or what it received.
pub struct PendingSpendableEntry {
    /// sapling, orchard, ironwood or quantum_safe.
    pub pool: String,
    /// As [`TransactionInfo::txid_hex`].
    pub txid_hex: String,
    /// Change from the account's own transaction, not funds received.
    pub is_change: bool,
    pub value: u64,
    /// Blocks after [`WalletBalance::pending_spendable_tip_height`] before
    /// the funds can be spent.
    pub blocks_until_spendable: u32,
    /// Confirmations the transaction has at that tip; zero while unmined.
    pub confirmations: u32,
}

pub struct ScanRangeInfo {
    pub start: u64,
    pub end: u64,
    pub priority: u8,
}

pub struct ScanResult {
    pub blocks_scanned: u64,
}

pub struct SubtreeRoot {
    pub completing_block_height: u64,
    pub root_hash: Vec<u8>,
}

pub struct BlockMetaInfo {
    pub height: u64,
    pub hash: Vec<u8>,
    pub time: u32,
    pub sapling_outputs_count: u32,
    pub orchard_actions_count: u32,
}

/// Flat address-validation result for the Dart side.
///
/// `wrong_network` marks the one case where `is_valid` is false but the input
/// is still a real Zcash address: it decoded fine, and `address_type` carries
/// the kind it decoded to, but its encoding belongs to a network other than
/// the one this build talks to. For input that is not an address we can send
/// to at all, `address_type` is `"invalid"` and `wrong_network` is false.
#[frb]
pub struct AddressValidationResult {
    pub is_valid: bool,
    pub address_type: String,
    pub wrong_network: bool,
    /// Equivalent TEX address for a valid P2PKH recipient; absent for every other kind.
    pub tex_address: Option<String>,
    /// This recipient cannot be paid from a Post-quantum vault.
    #[frb(default = false)]
    pub vault_unsupported: bool,
}

// ======================== Panic Guard ========================

pub(super) fn catch<T, E: From<String>>(
    f: impl FnOnce() -> Result<T, E> + panic::UnwindSafe,
) -> Result<T, E> {
    match panic::catch_unwind(f) {
        Ok(result) => result,
        Err(e) => Err(super::panic_message(e.as_ref()).into()),
    }
}

pub(crate) fn parse_network_and_migrate(
    db_path: &str,
    network: &str,
) -> Result<WalletNetwork, String> {
    let network = keys::parse_network(network)?;
    keys::ensure_db_migrated_once(db_path, network)?;
    Ok(network)
}

// ======================== Sync Functions ========================

pub fn update_chain_tip(db_path: String, network: String, height: u64) -> Result<(), String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::update_chain_tip(&db_path, network, height)
    })
}

pub struct SubtreeIndices {
    pub next_sapling: u64,
    pub next_orchard: u64,
    pub next_ironwood: u64,
}

pub fn get_next_subtree_indices(
    db_path: String,
    network: String,
) -> Result<SubtreeIndices, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let (s, o, i) = wallet_sync::get_next_subtree_indices(&db_path, network)?;
        Ok(SubtreeIndices {
            next_sapling: s,
            next_orchard: o,
            next_ironwood: i,
        })
    })
}

pub fn put_subtree_roots(
    db_path: String,
    network: String,
    sapling_start_index: u64,
    sapling_roots: Vec<SubtreeRoot>,
    orchard_start_index: u64,
    orchard_roots: Vec<SubtreeRoot>,
    ironwood_start_index: u64,
    ironwood_roots: Vec<SubtreeRoot>,
) -> Result<(), String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let sapling: Vec<(u64, Vec<u8>)> = sapling_roots
            .into_iter()
            .map(|r| (r.completing_block_height, r.root_hash))
            .collect();
        wallet_sync::put_sapling_subtree_roots(&db_path, network, sapling_start_index, &sapling)?;
        let orchard: Vec<(u64, Vec<u8>)> = orchard_roots
            .into_iter()
            .map(|r| (r.completing_block_height, r.root_hash))
            .collect();
        wallet_sync::put_orchard_subtree_roots(&db_path, network, orchard_start_index, &orchard)?;
        let ironwood: Vec<(u64, Vec<u8>)> = ironwood_roots
            .into_iter()
            .map(|r| (r.completing_block_height, r.root_hash))
            .collect();
        wallet_sync::put_ironwood_subtree_roots(
            &db_path,
            network,
            ironwood_start_index,
            &ironwood,
        )?;
        Ok(())
    })
}

pub fn suggest_scan_ranges(db_path: String, network: String) -> Result<Vec<ScanRangeInfo>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let ranges = wallet_sync::suggest_scan_ranges(&db_path, network)?;
        Ok(ranges
            .into_iter()
            .map(|r| ScanRangeInfo {
                start: r.start,
                end: r.end,
                priority: r.priority,
            })
            .collect())
    })
}

pub fn write_block_metadata(cache_path: String, blocks: Vec<BlockMetaInfo>) -> Result<(), String> {
    catch(|| {
        let tuples: Vec<_> = blocks
            .into_iter()
            .map(|b| {
                (
                    b.height,
                    b.hash,
                    b.time,
                    b.sapling_outputs_count,
                    b.orchard_actions_count,
                )
            })
            .collect();
        wallet_sync::write_block_metadata(&cache_path, &tuples)
    })
}

pub fn scan_blocks(
    db_path: String,
    cache_path: String,
    network: String,
    from_height: u64,
    tree_state_network: String,
    tree_state_height: u64,
    tree_state_hash: String,
    tree_state_time: u32,
    tree_state_sapling_tree: String,
    tree_state_orchard_tree: String,
    tree_state_ironwood_tree: String,
    limit: u64,
) -> Result<ScanResult, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let scanned = wallet_sync::scan_blocks(
            &db_path,
            &cache_path,
            network,
            from_height,
            &tree_state_network,
            tree_state_height,
            &tree_state_hash,
            tree_state_time,
            &tree_state_sapling_tree,
            &tree_state_orchard_tree,
            &tree_state_ironwood_tree,
            limit,
        )?;
        Ok(ScanResult {
            blocks_scanned: scanned,
        })
    })
}

// ======================== Balance & Progress ========================

pub fn get_sync_status(db_path: String, network: String) -> Result<SyncProgress, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let p = wallet_sync::get_sync_progress(&db_path, network)?;
        let (sync_job_id, sync_job_fraction, sync_job_from_completed_sync) =
            crate::wallet::sync_engine::stored_progress_job(&db_path).unwrap_or_default();
        Ok(SyncProgress {
            scanned_height: p.scanned_height,
            chain_tip_height: p.chain_tip_height,
            is_syncing: p.is_syncing,
            is_complete: p.is_complete,
            sync_job_id,
            sync_job_fraction,
            sync_job_from_completed_sync,
        })
    })
}

pub fn get_balance(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<WalletBalance, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        #[cfg(feature = "bonsai-regtest")]
        let _pq_network = crate::wallet::network::enter_pq_network(network);
        #[cfg(feature = "bonsai-regtest")]
        let vault_read = if crate::wallet::network::bonsai_activation(network).is_some() {
            Some(wallet_sync::bonsai::holdings::read(
                &db_path,
                network,
                &account_uuid,
            )?)
        } else {
            None
        };
        #[cfg(not(feature = "bonsai-regtest"))]
        let vault_read: Option<(_, _, Option<(u64, u64)>, Option<VaultHomeBalance>)> = None;
        let (b, pending_spendable, quantum, vault_home) = match vault_read {
            Some(read) => read,
            None => {
                let (balance, pending) =
                    wallet_sync::get_wallet_balance_with_pending(&db_path, network, &account_uuid)?;
                (balance, pending, None, None)
            }
        };
        let availability = match b.availability {
            wallet_sync::WalletBalanceAvailability::Available => {
                WalletBalanceAvailability::Available
            }
            wallet_sync::WalletBalanceAvailability::SummaryUnavailable => {
                WalletBalanceAvailability::SummaryUnavailable
            }
            wallet_sync::WalletBalanceAvailability::AccountUnavailable => {
                WalletBalanceAvailability::AccountUnavailable
            }
            wallet_sync::WalletBalanceAvailability::ShieldedRecoveryRequired => {
                WalletBalanceAvailability::ShieldedRecoveryRequired
            }
        };
        let transparent_authority = match b.transparent_authority {
            wallet_sync::TransparentBalanceAuthority::Current => {
                TransparentBalanceAuthority::Current
            }
            wallet_sync::TransparentBalanceAuthority::LastKnown => {
                TransparentBalanceAuthority::LastKnown
            }
            wallet_sync::TransparentBalanceAuthority::Unavailable => {
                TransparentBalanceAuthority::Unavailable
            }
            wallet_sync::TransparentBalanceAuthority::Stopped => {
                TransparentBalanceAuthority::Stopped
            }
        };
        let transparent_stop = b.transparent_stop.map(|reason| match reason {
            wallet_sync::TransparentStopReason::Quarantined => TransparentStopReason::Quarantined,
            wallet_sync::TransparentStopReason::LegacyDiscrepancy => {
                TransparentStopReason::LegacyDiscrepancy
            }
            wallet_sync::TransparentStopReason::Withdrawn => TransparentStopReason::Withdrawn,
            wallet_sync::TransparentStopReason::Stalled => TransparentStopReason::Stalled,
            wallet_sync::TransparentStopReason::IncompatibleServer => {
                TransparentStopReason::IncompatibleServer
            }
            wallet_sync::TransparentStopReason::OptOutUnfinished => {
                TransparentStopReason::OptOutUnfinished
            }
        });
        let locked = b.transparent_locked + b.orchard_locked + b.ironwood_locked;
        let pending = b.transparent_pending + b.orchard_pending + b.ironwood_pending;
        Ok(WalletBalance {
            transparent_check: if b.transparent_stop.is_some()
                || pending_spendable.transparent_failed
            {
                Some(PaymentCheck::Failed)
            } else if b.transparent_private
                && !matches!(transparent_authority, TransparentBalanceAuthority::Current)
            {
                Some(PaymentCheck::Checking)
            } else {
                None
            },
            swap_check: if pending_spendable.swap_failed {
                Some(PaymentCheck::Failed)
            } else if pending_spendable.swap_checking {
                Some(PaymentCheck::Checking)
            } else {
                use crate::wallet::sync_engine::payment_checks::FilterStatus;
                pending_spendable.swap_filter.map(|status| match status {
                    FilterStatus::Trailing => PaymentCheck::FilterLag,
                    FilterStatus::Refreshing => PaymentCheck::FilterRefresh,
                    FilterStatus::Behind => PaymentCheck::FilterBehind,
                })
            },
            vault_home,
            quantum_safe_total: quantum.map(|v: (u64, u64)| v.0),
            quantum_safe_spendable: quantum.map(|v: (u64, u64)| v.1),
            availability,
            transparent_authority,
            transparent_last_known: b.transparent_last_known,
            transparent_stop,
            transparent_private: b.transparent_private,
            transparent: b.transparent,
            sapling: b.sapling,
            orchard: b.orchard,
            ironwood: b.ironwood,
            transparent_locked: b.transparent_locked,
            sapling_locked: b.sapling_locked,
            orchard_locked: b.orchard_locked,
            ironwood_locked: b.ironwood_locked,
            transparent_pending: b.transparent_pending,
            sapling_pending: b.sapling_pending,
            orchard_pending: b.orchard_pending,
            ironwood_pending: b.ironwood_pending,
            change_pending_confirmation: b.change_pending_confirmation,
            value_pending_spendability: b.value_pending_spendability,
            uneconomic_value: b.uneconomic_value,
            spendable: b.spendable,
            old_keys: b.old_keys.map(|old| OldKeysBalance {
                spendable: old.spendable,
                pending: old.pending,
                switched: old.switched,
            }),
            locked,
            total: b.transparent + b.orchard + b.ironwood + locked + pending,
            pending_spendable_tip_height: pending_spendable.tip_height,
            pending_spendable: pending_spendable
                .entries
                .into_iter()
                .map(|entry| PendingSpendableEntry {
                    pool: entry.pool.into(),
                    txid_hex: hex::encode(&entry.txid),
                    is_change: entry.is_change,
                    value: entry.value,
                    blocks_until_spendable: entry.blocks_until_spendable,
                    confirmations: entry.confirmations,
                })
                .collect(),
        })
    })
}

// ======================== Rewind ========================

pub fn rewind_to_height(db_path: String, network: String, height: u64) -> Result<u64, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::rewind_to_height(&db_path, network, height)
    })
}

// ======================== Address Validation ========================

/// Validate a recipient address against the network this build talks to.
///
/// `network` is the usual `"main"` / `"test"` / `"regtest"` name; an unknown
/// name is a programming error and comes back as an `Err`, not as an invalid
/// address.
pub fn validate_address(
    address: String,
    network: String,
) -> Result<AddressValidationResult, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        match wallet_sync::validate_address(&address, network) {
            Ok(wallet_sync::AddressValidation::Valid {
                address_type,
                tex_address,
                vault_unsupported,
            }) => Ok(AddressValidationResult {
                is_valid: true,
                address_type,
                wrong_network: false,
                tex_address,
                vault_unsupported,
            }),
            Ok(wallet_sync::AddressValidation::WrongNetwork { address_type }) => {
                Ok(AddressValidationResult {
                    is_valid: false,
                    address_type,
                    wrong_network: true,
                    tex_address: None,
                    vault_unsupported: true,
                })
            }
            Err(_) => Ok(AddressValidationResult {
                is_valid: false,
                address_type: "invalid".into(),
                wrong_network: false,
                tex_address: None,
                vault_unsupported: true,
            }),
        }
    })
}

// ======================== Send (2-step: propose then execute) ========================

pub struct ProposalResult {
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
    /// `message` as sentences the app can show in the display language;
    /// empty when `message` has no fixed shape.
    pub notices: Vec<BroadcastNotice>,
    /// Server rejection is distinct from a missing response, but is not finality.
    pub broadcast_failure_kind: Option<String>,
    /// The pool the server's node refused the transaction for touching
    /// because it is frozen: "sapling", "orchard" or "ironwood".
    pub frozen_pool: Option<String>,
}

impl From<wallet_sync::ExecuteProposalResult> for ExecuteProposalResult {
    fn from(r: wallet_sync::ExecuteProposalResult) -> Self {
        Self {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            notices: api_broadcast_notices(r.notices),
            broadcast_failure_kind: r.broadcast_failure_kind,
            frozen_pool: r.frozen_pool,
        }
    }
}

/// One sentence of a broadcast result's English `message`. The result's
/// `message` is these sentences in English, one space apart. Dart builds them
/// from ARB keys by `kind` and shows `message` for a kind it does not know.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BroadcastNotice {
    pub kind: String,
    pub index: Option<u32>,
    pub total: Option<u32>,
    pub txid: Option<String>,
    /// Rust, dependency or server text, shown untranslated.
    pub detail: Option<String>,
    pub expiry_height: Option<u32>,
    pub chain_height: Option<u64>,
}

impl From<crate::wallet::sync::broadcast_notice::BroadcastNotice> for BroadcastNotice {
    fn from(notice: crate::wallet::sync::broadcast_notice::BroadcastNotice) -> Self {
        Self {
            kind: notice.kind,
            index: notice.index,
            total: notice.total,
            txid: notice.txid,
            detail: notice.detail,
            expiry_height: notice.expiry_height,
            chain_height: notice.chain_height,
        }
    }
}

pub(crate) fn api_broadcast_notices(
    notices: Vec<crate::wallet::sync::broadcast_notice::BroadcastNotice>,
) -> Vec<BroadcastNotice> {
    notices.into_iter().map(BroadcastNotice::from).collect()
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

pub struct KeystoneMigrationMessage {
    pub id: String,
    pub redacted_pczt: Vec<u8>,
    /// Number of spend authorization signatures expected from Keystone.
    pub expected_signature_count: u32,
}

pub struct KeystoneMigrationSigningRequest {
    pub request_id: String,
    pub messages: Vec<KeystoneMigrationMessage>,
    pub signing_batch_limit: u32,
}

/// One signed message in the compact "signatures-only" Keystone response: the
/// produced spend-authorization signatures for request message `id`. Replaces
/// the prior full-signed-PCZT payload. Dart builds this from the decoded
/// `KeystoneSigResult` and feeds it into the migration completion calls.
pub struct KeystoneSignedMigrationMessage {
    pub id: String,
    pub sigs: Vec<crate::api::keystone::KeystoneActionSig>,
}

/// One signer-redacted PCZT prepared for Keystone's signatures-only batch
/// protocol, plus the number of Orchard/Ironwood signatures expected back.
pub struct KeystoneBatchPczt {
    pub redacted_pczt: Vec<u8>,
    pub expected_signature_count: u32,
}

pub struct KeystoneMigrationProofStatus {
    pub ready_count: u32,
    pub total_count: u32,
    pub is_ready: bool,
    pub is_failed: bool,
    pub message: Option<String>,
}

pub struct MigrationScheduledBroadcast {
    pub txid_hex: String,
    pub value_zatoshi: u64,
    pub scheduled_at_ms: i64,
    pub schedule_start_height: Option<u32>,
    pub scheduled_height: u32,
    pub status: String,
}

pub struct MigrationScheduledTransfer {
    pub part_index: u32,
    pub value_zatoshi: u64,
    pub block_offset: u32,
    /// Blocks per ZIP 318 reference block the schedule was drawn at; an
    /// approved schedule drawn at another spacing is refused.
    pub blocks_per_reference_block: u32,
}

pub struct MigrationOutboxItem {
    /// Stable Swift outbox item identifier. This is the finalized txid.
    pub item_id: String,
    pub part_index: u32,
    pub txid_hex: String,
    pub raw_transaction: Vec<u8>,
    pub anchor_boundary_height: u32,
    pub scheduled_height: u32,
    pub schedule_start_height: u32,
    pub expiry_height: u32,
    /// Height the part was signed for; the outbox holds it like the foreground.
    pub target_height: u32,
}

pub struct MigrationOutboxBatch {
    pub run_id: String,
    pub timing_mean_blocks: u32,
    pub timing_max_blocks: u32,
    pub next_proof_height: Option<u32>,
    pub items: Vec<MigrationOutboxItem>,
}

pub struct MigrationOutboxScheduleUpdate {
    pub item_id: String,
    pub scheduled_height: u32,
    pub schedule_start_height: u32,
}

pub enum MigrationPartState {
    Preparing,
    Scheduled,
    Migrating,
    Confirming,
    Completed,
    NeedsInput,
}

pub struct MigrationPartStatus {
    pub part_index: u32,
    pub schedule_order: Option<u32>,
    pub value_zatoshi: u64,
    pub state: MigrationPartState,
    pub txid_hex: Option<String>,
    pub schedule_start_height: Option<u32>,
    /// Backward-compatible alias for `effective_scheduled_height`.
    pub scheduled_height: Option<u32>,
    /// First absolute block height assigned to this logical migration part.
    pub original_scheduled_height: Option<u32>,
    /// Current absolute block height after any catch-up rescheduling.
    pub effective_scheduled_height: Option<u32>,
    /// Actual block containing the transaction, once observed in the local chain.
    pub mined_height: Option<u32>,
    pub confirmation_count: u32,
    pub confirmation_target: u32,
}

pub enum MigrationPreparationTransactionState {
    AwaitingInputs,
    Scheduled,
    Broadcasted,
    Confirming,
    Completed,
}

pub enum MigrationPreparationOutputKind {
    Migration,
    Change,
    Continuation,
}

pub struct MigrationPreparationOutputStatus {
    /// Actual Orchard note value, including any fee reserved for its migration.
    pub value_zatoshi: u64,
    /// Canonical ZIP 318 value that will reach Ironwood for migration outputs.
    pub target_value_zatoshi: Option<u64>,
    pub kind: MigrationPreparationOutputKind,
    pub next_round: Option<u32>,
}

pub struct MigrationPreparationTransactionStatus {
    pub stage_index: u32,
    pub approximate_value_zatoshi: u64,
    pub round: u32,
    pub fee_zatoshi: u64,
    pub planned_height: u32,
    pub projected_height: u32,
    pub projected_completion_height: u32,
    pub outputs: Vec<MigrationPreparationOutputStatus>,
    pub state: MigrationPreparationTransactionState,
    pub scheduled_height: Option<u32>,
    pub mined_height: Option<u32>,
    pub confirmation_count: u32,
    pub confirmation_target: u32,
}

/// One account's slot in a batched migration-status read.
///
/// `status` and `error` are mutually exclusive: a per-account failure is
/// reported here so it cannot fail the whole batch, matching the
/// per-account error handling the caller already does.
pub struct MigrationStatusEntry {
    pub account_uuid: String,
    pub status: Option<MigrationStatus>,
    pub error: Option<String>,
}

pub struct MigrationStatus {
    pub phase: String,
    pub active_run_id: Option<String>,
    pub target_values_zatoshi: Vec<u64>,
    pub prepared_note_count: u32,
    /// Minimum confirmation depth across the active denomination split
    /// frontier, including parallel split roots.
    pub denomination_confirmation_count: u32,
    pub denomination_confirmation_target: u32,
    /// Denomination split transactions that have reached the wallet's trusted
    /// confirmation depth, rather than transactions that are merely mined.
    pub denomination_split_completed_count: u32,
    /// Total denomination split transactions planned for this migration run.
    pub denomination_split_total_count: u32,
    pub pending_tx_count: u32,
    pub broadcasted_tx_count: u32,
    pub confirmed_tx_count: u32,
    pub total_count: u32,
    pub signed_child_pczt_count: u32,
    pub pending_split_stage_count: u32,
    pub message: Option<String>,
    pub can_abandon: bool,
    pub signing_batch_limit: u32,
    pub schedule_mean_delay_blocks: u32,
    pub schedule_max_delay_blocks: u32,
    pub preparation_mean_delay_blocks: Option<u32>,
    pub next_action_height: Option<u32>,
    /// Earliest chain height at which the next ZIP 318 proof window should be
    /// retried. Kept separate from `next_action_height`, which may instead
    /// describe an earlier scheduled broadcast.
    pub next_proof_window_height: Option<u32>,
    /// Migration parts expected to use that proof window.
    pub next_proof_window_part_indices: Option<Vec<u32>>,
    /// Exact foreground proof preflight. `None` means no signed proof action
    /// is currently applicable; `Some(false)` keeps a height-due action gated
    /// until its anchor checkpoint and witness are actually available.
    pub proof_ready: Option<bool>,
    pub estimated_completion_height: Option<u32>,
    pub next_action_part_index: Option<u32>,
    pub current_signing_part_indices: Option<Vec<u32>>,
    pub scheduled_broadcasts: Vec<MigrationScheduledBroadcast>,
    pub preparation_transactions: Option<Vec<MigrationPreparationTransactionStatus>>,
    pub parts: Vec<MigrationPartStatus>,
}

pub struct OrchardMigrationPrivatePlan {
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
    pub scheduled_transfers: Vec<MigrationScheduledTransfer>,
}

fn to_wallet_migration_schedule(
    schedule: Vec<MigrationScheduledTransfer>,
) -> Vec<wallet_sync::MigrationScheduleEntry> {
    schedule
        .into_iter()
        .map(|entry| wallet_sync::MigrationScheduleEntry {
            part_index: Some(entry.part_index),
            value_zatoshi: entry.value_zatoshi,
            block_offset: entry.block_offset,
            blocks_per_reference_block: entry.blocks_per_reference_block,
        })
        .collect()
}

/// One hardware broadcast's result. No API returns it; Dart builds it from a
/// [`StoreAndBroadcastPcztsResult`] for single-transaction flows.
#[frb(unignore)]
pub struct ExtractAndBroadcastPcztResult {
    pub txid: String,
    pub status: String,
    pub message: Option<String>,
    /// `message` as sentences; see [`BroadcastNotice`].
    pub notices: Vec<BroadcastNotice>,
}

pub struct StoreAndBroadcastPcztsResult {
    pub txids: String,
    pub status: String,
    pub broadcasted_count: u32,
    pub total_count: u32,
    pub message: Option<String>,
    /// `message` as sentences; see [`BroadcastNotice`].
    pub notices: Vec<BroadcastNotice>,
    /// For stored Quantum-Safe payments, distinguishes rejection from an unknown result.
    pub broadcast_failure_kind: Option<String>,
    pub frozen_pool: Option<String>,
}

impl From<wallet_sync::StoreAndBroadcastPcztsResult> for StoreAndBroadcastPcztsResult {
    fn from(result: wallet_sync::StoreAndBroadcastPcztsResult) -> Self {
        Self {
            txids: result.txids,
            status: result.status,
            broadcasted_count: result.broadcasted_count,
            total_count: result.total_count,
            message: result.message,
            notices: api_broadcast_notices(result.notices),
            broadcast_failure_kind: result.broadcast_failure_kind,
            frozen_pool: result.frozen_pool,
        }
    }
}

pub struct SendMaxEstimateResult {
    pub amount_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub needs_sapling_params: bool,
}

pub struct ShieldTransparentResult {
    pub txids: String,
    pub status: String,
    pub broadcasted_count: u32,
    pub total_count: u32,
    pub message: Option<String>,
    pub fee_zatoshi: u64,
    pub shielded_zatoshi: u64,
}

pub struct ShieldTransparentStatus {
    /// Whether to offer Shield. A hardware account keeps the offer after NU9,
    /// so that trying says why it can't.
    pub can_shield: bool,
    pub fee_zatoshi: u64,
    pub shielded_zatoshi: u64,
    pub reason: String,
    /// Shielding waits only for the wallet to observe its transparent coins
    /// unspent through the latest block; a later sync restores it.
    pub catching_up: bool,
}

pub struct ShieldTransparentPcztResult {
    pub proposal_id: u64,
    /// The PCZT to sign, or `None` if a Keystone approves the proposal's
    /// [`bonsai_keystone_sign_request`] instead, as after NU9.
    pub pczt_bytes: Option<Vec<u8>>,
    pub fee_zatoshi: u64,
    pub shielded_zatoshi: u64,
    pub needs_sapling_params: bool,
}

/// Pairs every card address with the same funding amount.
fn payment_link_batch_pairs(addresses: Vec<String>, amount_zatoshi: u64) -> Vec<(String, u64)> {
    addresses
        .into_iter()
        .map(|address| (address, amount_zatoshi))
        .collect()
}

/// Quotes the complete batch, including its actual destination addresses.
pub fn estimate_payment_link_batch_fee(
    db_path: String,
    network: String,
    account_uuid: String,
    addresses: Vec<String>,
    amount_zatoshi: u64,
) -> Result<u64, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::estimate_payment_link_batch_fee(
            &db_path,
            network,
            &account_uuid,
            &payment_link_batch_pairs(addresses, amount_zatoshi),
        )
        .map_err(ApiWalletError::from)
    })
}

/// Proposes a Gift Card batch only if it fits in one funding transaction.
pub fn propose_payment_link_batch(
    db_path: String,
    network: String,
    account_uuid: String,
    send_flow_id: String,
    addresses: Vec<String>,
    amount_zatoshi: u64,
) -> Result<ProposalResult, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::propose_payment_link_batch(
            &db_path,
            network,
            &account_uuid,
            &send_flow_id,
            &payment_link_batch_pairs(addresses, amount_zatoshi),
        )
        .map(api_proposal_result)
        .map_err(ApiWalletError::from)
    })
}

fn api_proposal_result(result: wallet_sync::ProposalResult) -> ProposalResult {
    ProposalResult {
        proposal_id: result.proposal_id,
        needs_sapling_params: result.needs_sapling_params,
        fee_zatoshi: result.fee_zatoshi,
    }
}

// Service payments must use ordinary shielded notes even when a recipient or
// a balance change would cause Send to switch to public inputs. This policy
// works before NU8 and does not require the Bonsai feature.
const SHIELDED_ONLY: &str = "shielded_only";

fn api_send_max_result(r: wallet_sync::SendMaxEstimateResult) -> SendMaxEstimateResult {
    SendMaxEstimateResult {
        amount_zatoshi: r.amount_zatoshi,
        fee_zatoshi: r.fee_zatoshi,
        needs_sapling_params: r.needs_sapling_params,
    }
}

fn require_bonsai_funding(
    network: WalletNetwork,
    pool: &str,
    memo: Option<&str>,
) -> Result<(), String> {
    if !matches!(
        pool,
        "ironwood" | "quantum_safe" | "quantum_safe_only" | "transparent"
    ) {
        return Err("Unsupported Quantum-Safe funding source".into());
    }
    if memo.is_some_and(|m| !m.is_empty()) {
        return Err("Cross-pool Quantum-Safe payments do not support memos".into());
    }
    #[cfg(feature = "bonsai-regtest")]
    if crate::wallet::network::bonsai_activation(network).is_some() {
        return Ok(());
    }
    #[cfg(not(feature = "bonsai-regtest"))]
    let _ = network;
    Err("Quantum-Safe payments are not activated on this network".into())
}

pub struct QuantumSafeShieldProposal {
    pub proposal_id: u64,
    pub amount_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub to_address: String,
}

/// Propose the explicit Quantum-Safe->Shield action; signing uses the ordinary Send pipeline.
pub fn propose_quantum_safe_shield(
    db_path: String,
    network: String,
    account_uuid: String,
    send_flow_id: String,
) -> Result<QuantumSafeShieldProposal, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        #[cfg(feature = "bonsai-regtest")]
        let _pq_network = crate::wallet::network::enter_pq_network(network);
        require_bonsai_funding(network, "quantum_safe", None)?;
        #[cfg(feature = "bonsai-regtest")]
        {
            let (proposal, amount, to) =
                wallet_sync::bonsai::shielded::shield(&db_path, &account_uuid, &send_flow_id)?;
            return Ok(QuantumSafeShieldProposal {
                proposal_id: proposal.proposal_id,
                amount_zatoshi: amount,
                fee_zatoshi: proposal.fee_zatoshi,
                to_address: to,
            });
        }
        #[cfg(not(feature = "bonsai-regtest"))]
        Err("This build does not include Quantum-Safe Regtest".into())
    })
}

/// Review a same-account conversion with an exclusive funding pool.
pub fn propose_quantum_safe_conversion(
    db_path: String,
    network: String,
    account_uuid: String,
    send_flow_id: String,
    source_pool: String,
) -> Result<QuantumSafeShieldProposal, String> {
    catch(|| {
        if !matches!(
            source_pool.as_str(),
            "quantum_safe" | "ironwood" | "transparent"
        ) {
            return Err("Unsupported conversion source".into());
        }
        let network = parse_network_and_migrate(&db_path, &network)?;
        #[cfg(feature = "bonsai-regtest")]
        let _pq_network = crate::wallet::network::enter_pq_network(network);
        require_bonsai_funding(network, "quantum_safe", None)?;
        #[cfg(feature = "bonsai-regtest")]
        {
            let (proposal, amount, to) = wallet_sync::bonsai::conversion::propose(
                &db_path,
                &account_uuid,
                &send_flow_id,
                &source_pool,
            )?;
            return Ok(QuantumSafeShieldProposal {
                proposal_id: proposal.proposal_id,
                amount_zatoshi: amount,
                fee_zatoshi: proposal.fee_zatoshi,
                to_address: to,
            });
        }
        #[cfg(not(feature = "bonsai-regtest"))]
        Err("This build does not include Quantum-Safe Regtest".into())
    })
}

pub struct NoteConsolidationStatus {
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

pub struct ConsolidationBatchProposalResult {
    pub proposal_id: u64,
    pub pool_name: String,
    pub inputs_count: u32,
    pub output_zatoshi: u64,
    pub fee_zatoshi: u64,
    pub remaining_spendable_note_count: u32,
    pub needs_more_batches: bool,
    pub needs_more_after_confirmation: bool,
}

pub struct ConsolidationBatchResult {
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

pub struct KeystoneConsolidationRoundMessage {
    pub id: String,
    pub redacted_pczt: Vec<u8>,
    pub expected_signature_count: u32,
    pub inputs_count: u32,
    pub output_zatoshi: u64,
    pub fee_zatoshi: u64,
}

pub struct KeystoneConsolidationRoundResult {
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

pub struct KeystoneConsolidationCompleteResult {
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

/// Step 1: Propose a transfer. Returns proposal info including whether Sapling params are needed.
pub fn propose_send(
    db_path: String,
    network: String,
    account_uuid: String,
    send_flow_id: String,
    to_address: String,
    amount_zatoshi: u64,
    memo: Option<String>,
    funding_pool: Option<String>,
) -> Result<ProposalResult, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        #[cfg(feature = "bonsai-regtest")]
        let _pq_network = crate::wallet::network::enter_pq_network(network);
        if funding_pool.as_deref() == Some(SHIELDED_ONLY) {
            return wallet_sync::propose_send_for_purpose(
                &db_path,
                network,
                &account_uuid,
                &send_flow_id,
                &to_address,
                amount_zatoshi,
                memo.as_deref(),
                wallet_sync::SendPurpose::Ordinary,
            )
            .map(api_proposal_result)
            .map_err(Into::into);
        }
        if let Some(pool) = funding_pool.as_deref() {
            require_bonsai_funding(network, pool, memo.as_deref())?;
            #[cfg(feature = "bonsai-regtest")]
            {
                let proposal = if pool == "ironwood" {
                    wallet_sync::bonsai::shielded::propose(
                        &db_path,
                        &account_uuid,
                        &to_address,
                        amount_zatoshi,
                        &send_flow_id,
                    )?
                } else if pool == "transparent" {
                    wallet_sync::bonsai::propose_transparent(
                        &db_path,
                        &account_uuid,
                        &to_address,
                        amount_zatoshi,
                        &send_flow_id,
                    )?
                } else {
                    if pool == "quantum_safe_only" {
                        wallet_sync::bonsai::propose_pq(
                            &db_path,
                            &account_uuid,
                            &to_address,
                            amount_zatoshi,
                            &send_flow_id,
                        )?
                    } else {
                        wallet_sync::bonsai::propose(
                            &db_path,
                            &account_uuid,
                            &to_address,
                            amount_zatoshi,
                            &send_flow_id,
                        )?
                    }
                };
                return Ok(api_proposal_result(proposal));
            }
        }
        wallet_sync::propose_send(
            &db_path,
            network,
            &account_uuid,
            &send_flow_id,
            &to_address,
            amount_zatoshi,
            memo.as_deref(),
        )
        .map(api_proposal_result)
        .map_err(Into::into)
    })
}

/// Fee policy for new transactions at this wallet's authoritative target height.
/// Reads only local chain state; no network request is made.
pub struct WalletFeePolicy {
    pub target_height: u32,
    pub marginal_fee_zatoshi: u64,
    pub minimum_fee_zatoshi: u64,
    /// Whether NU9 is active at `target_height`, so new Gift Cards get addresses of new keys.
    pub new_keys: bool,
}

pub fn get_wallet_fee_policy(db_path: String, network: String) -> Result<WalletFeePolicy, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let target_height = wallet_sync::fee_policy_target(&db_path, network)?;
        let marginal_fee = crate::wallet::fees::marginal_fee(
            &network,
            zcash_protocol::consensus::BlockHeight::from_u32(target_height),
        );
        // One height decides both, so a new Gift Card can't get the reserve of other keys.
        let new_keys = zcash_protocol::consensus::Parameters::is_nu_active(
            &network,
            zcash_protocol::consensus::NetworkUpgrade::Nu9,
            target_height.into(),
        );
        // The app sets this aside on a new Gift Card, for the fee to redeem it.
        let minimum_fee_zatoshi = if new_keys {
            wallet_sync::key_switch::CARD_CLAIM_FEE
        } else {
            2 * marginal_fee
        };
        Ok(WalletFeePolicy {
            target_height,
            marginal_fee_zatoshi: marginal_fee,
            minimum_fee_zatoshi,
            new_keys,
        })
    })
}

/// Mobile Review has no proposal yet. This estimate neither reserves inputs
/// nor asks the device for approval. Only the signed proposal is authoritative.
pub fn estimate_ledger_pq_coins(
    db_path: String,
    network: String,
    account_uuid: String,
    to_address: String,
    amount_zatoshi: u64,
) -> Result<u32, ApiWalletError> {
    catch(|| {
        #[cfg(feature = "bonsai-hardware")]
        {
            let network = crate::wallet::keys::parse_network(&network)?;
            require_bonsai_funding(network, "quantum_safe_only", None)?;
            let _pq_network = crate::wallet::network::enter_pq_network(network);
            Ok(wallet_sync::bonsai::quote_pq_coins(
                &db_path,
                &account_uuid,
                &to_address,
                amount_zatoshi,
            )?)
        }
        #[cfg(not(feature = "bonsai-hardware"))]
        {
            let _ = (db_path, network, account_uuid, to_address, amount_zatoshi);
            Ok(0)
        }
    })
}

/// Estimate the fee for a transfer without storing a proposal.
pub fn estimate_fee(
    db_path: String,
    network: String,
    account_uuid: String,
    to_address: String,
    amount_zatoshi: u64,
    memo: Option<String>,
    funding_pool: Option<String>,
) -> Result<u64, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        #[cfg(feature = "bonsai-regtest")]
        let _pq_network = crate::wallet::network::enter_pq_network(network);
        if funding_pool.as_deref() == Some(SHIELDED_ONLY) {
            return wallet_sync::estimate_shielded_fee(
                &db_path,
                network,
                &account_uuid,
                &to_address,
                amount_zatoshi,
                memo.as_deref(),
            )
            .map_err(Into::into);
        }
        if let Some(pool) = funding_pool.as_deref() {
            require_bonsai_funding(network, pool, memo.as_deref())?;
            #[cfg(feature = "bonsai-regtest")]
            {
                let (_, fee) = if pool == "ironwood" {
                    wallet_sync::bonsai::shielded::quote(
                        &db_path,
                        &account_uuid,
                        &to_address,
                        Some(amount_zatoshi),
                    )?
                } else if pool == "transparent" {
                    wallet_sync::bonsai::quote_transparent(
                        &db_path,
                        &account_uuid,
                        &to_address,
                        Some(amount_zatoshi),
                    )?
                } else {
                    if pool == "quantum_safe_only" {
                        wallet_sync::bonsai::quote_pq(
                            &db_path,
                            &account_uuid,
                            &to_address,
                            Some(amount_zatoshi),
                        )?
                    } else {
                        wallet_sync::bonsai::quote(
                            &db_path,
                            &account_uuid,
                            &to_address,
                            Some(amount_zatoshi),
                        )?
                    }
                };
                return Ok(fee);
            }
        }
        wallet_sync::estimate_fee(
            &db_path,
            network,
            &account_uuid,
            &to_address,
            amount_zatoshi,
            memo.as_deref(),
        )
        .map_err(Into::into)
    })
}

/// Read-only Vault Max after fees. When hardware cannot sign the full payment,
/// the signer limit carries the amount to fill and the device to name in the warning.
pub fn estimate_vault_max(
    db_path: String,
    network: String,
    account_uuid: String,
    to_address: String,
    funding_pool: String,
) -> Result<SendMaxEstimateResult, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        require_bonsai_funding(network, &funding_pool, None)?;
        #[cfg(feature = "bonsai-regtest")]
        {
            let _pq_network = crate::wallet::network::enter_pq_network(network);
            let (amount, fee) = wallet_sync::bonsai::quote_vault_max(
                &db_path,
                &account_uuid,
                &to_address,
                &funding_pool,
            )?;
            Ok(SendMaxEstimateResult {
                amount_zatoshi: amount,
                fee_zatoshi: fee,
                needs_sapling_params: false,
            })
        }
        #[cfg(not(feature = "bonsai-regtest"))]
        {
            let _ = (account_uuid, to_address);
            Err("This build does not include Quantum-Safe Regtest"
                .to_owned()
                .into())
        }
    })
}

/// Estimate the maximum recipient amount for the current recipient and memo.
pub fn estimate_send_max(
    db_path: String,
    network: String,
    account_uuid: String,
    to_address: String,
    memo: Option<String>,
    funding_pool: Option<String>,
) -> Result<SendMaxEstimateResult, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        #[cfg(feature = "bonsai-regtest")]
        let _pq_network = crate::wallet::network::enter_pq_network(network);
        if funding_pool.as_deref() == Some(SHIELDED_ONLY) {
            return wallet_sync::estimate_send_max_for_purpose(
                &db_path,
                network,
                &account_uuid,
                &to_address,
                memo.as_deref(),
                wallet_sync::SendPurpose::Ordinary,
            )
            .map(api_send_max_result)
            .map_err(Into::into);
        }
        if let Some(pool) = funding_pool.as_deref() {
            require_bonsai_funding(network, pool, memo.as_deref())?;
            #[cfg(feature = "bonsai-regtest")]
            {
                let (amount, fee) = if pool == "ironwood" {
                    wallet_sync::bonsai::shielded::quote(
                        &db_path,
                        &account_uuid,
                        &to_address,
                        None,
                    )?
                } else if pool == "transparent" {
                    wallet_sync::bonsai::quote_transparent(
                        &db_path,
                        &account_uuid,
                        &to_address,
                        None,
                    )?
                } else {
                    if pool == "quantum_safe_only" {
                        wallet_sync::bonsai::quote_pq(&db_path, &account_uuid, &to_address, None)?
                    } else {
                        wallet_sync::bonsai::quote(&db_path, &account_uuid, &to_address, None)?
                    }
                };
                return Ok(SendMaxEstimateResult {
                    amount_zatoshi: amount,
                    fee_zatoshi: fee,
                    needs_sapling_params: false,
                });
            }
        }
        let r = wallet_sync::estimate_send_max(
            &db_path,
            network,
            &account_uuid,
            &to_address,
            memo.as_deref(),
        )?;
        Ok(api_send_max_result(r))
    })
}

/// Propose a Gift Card claim from its temporary wallet. Uses the claim
/// confirmation policy and discards the outgoing viewing key, so the link's
/// seed cannot recover the recipient address.
pub fn propose_payment_link_claim(
    db_path: String,
    network: String,
    account_uuid: String,
    send_flow_id: String,
    to_address: String,
    amount_zatoshi: u64,
) -> Result<ProposalResult, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::propose_send_for_purpose(
            &db_path,
            network,
            &account_uuid,
            &send_flow_id,
            &to_address,
            amount_zatoshi,
            None,
            wallet_sync::SendPurpose::PaymentLinkClaim,
        )
        .map(api_proposal_result)
    })
}

/// Estimate the maximum Gift Card claim under the claim confirmation policy.
pub fn estimate_payment_link_claim_max(
    db_path: String,
    network: String,
    account_uuid: String,
    to_address: String,
) -> Result<SendMaxEstimateResult, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let r = wallet_sync::estimate_send_max_for_purpose(
            &db_path,
            network,
            &account_uuid,
            &to_address,
            None,
            wallet_sync::SendPurpose::PaymentLinkClaim,
        )?;
        Ok(api_send_max_result(r))
    })
}

/// Step 2: Execute a previously proposed transfer and broadcast to the network.
/// spend_params_path and output_params_path are required only if needs_sapling_params was true.
pub fn execute_proposal(
    db_path: String,
    lightwalletd_url: String,
    proposal_id: u64,
    send_flow_id: String,
    mnemonic_bytes: Vec<u8>,
    spend_params_path: Option<String>,
    output_params_path: Option<String>,
) -> Result<ExecuteProposalResult, ApiWalletError> {
    catch(|| {
        let mnemonic_bytes = Zeroizing::new(mnemonic_bytes);

        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::execute_proposal_with_seed_loader(
            &db_path,
            &lightwalletd_url,
            proposal_id,
            &send_flow_id,
            move |_, _| {
                let seed = keys::mnemonic_bytes_to_seed(mnemonic_bytes.as_slice())?;
                drop(mnemonic_bytes);
                Ok(seed)
            },
            spend_params_path.as_deref(),
            output_params_path.as_deref(),
        ))?;
        Ok(r.into())
    })
}

/// macOS-only software send path that keeps encrypted mnemonic payloads out of
/// Dart memory. Rust reads and decrypts the stored mnemonic, derives the seed,
/// and zeroizes intermediate material.
pub fn execute_proposal_with_macos_stored_mnemonic(
    db_path: String,
    lightwalletd_url: String,
    proposal_id: u64,
    send_flow_id: String,
    password: String,
    spend_params_path: Option<String>,
    output_params_path: Option<String>,
) -> Result<ExecuteProposalResult, ApiWalletError> {
    catch(|| {
        let password = Zeroizing::new(password.into_bytes());
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::execute_proposal_with_seed_loader(
            &db_path,
            &lightwalletd_url,
            proposal_id,
            &send_flow_id,
            move |network, account_id| {
                secret_store::seed_from_macos_stored_mnemonic(
                    network,
                    &account_id.expose_uuid().to_string(),
                    password,
                )
            },
            spend_params_path.as_deref(),
            output_params_path.as_deref(),
        ))?;
        Ok(r.into())
    })
}

/// Inspect authoritative spendable Orchard/Ironwood note counts and plan how
/// many single-tx consolidation batches are needed to fit within transaction
/// limits.
pub fn get_note_consolidation_status(
    db_path: String,
    network: String,
    account_uuid: String,
    required_action_reduction: Option<u32>,
) -> Result<NoteConsolidationStatus, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let status = wallet_sync::get_note_consolidation_status(
            &db_path,
            network,
            &account_uuid,
            required_action_reduction,
        )?;
        Ok(status.into())
    })
}

impl From<wallet_sync::consolidation::NoteConsolidationStatus> for NoteConsolidationStatus {
    fn from(status: wallet_sync::consolidation::NoteConsolidationStatus) -> Self {
        Self {
            spendable_note_count: status.spendable_note_count,
            orchard_spendable_note_count: status.orchard_spendable_note_count,
            ironwood_spendable_note_count: status.ironwood_spendable_note_count,
            tx_actions_count_max: status.tx_actions_count_max,
            target_notes_max: status.target_notes_max,
            max_inputs_per_batch: status.max_inputs_per_batch,
            batches_needed_count: status.batches_needed_count,
            notes_to_consolidate_count: status.notes_to_consolidate_count,
            estimated_total_fee_zatoshi: status.estimated_total_fee_zatoshi,
            can_consolidate: status.can_consolidate,
            pool_name: status.pool_name,
        }
    }
}

/// A local preview. The opaque approvals bind each reviewed batch to its inputs and fee.
pub struct Nu9PreparationQuote {
    pub status: NoteConsolidationStatus,
    pub approvals: Vec<String>,
}

/// Only suggest preparation while the observed chain and local rules both say NU8.
/// A successor may not yet be in this SDK's schedule.
#[frb(sync)]
pub fn is_nu8_preparation_window(
    network: String,
    tip_height: u64,
    consensus_branch_id: String,
    upgrade_height: u64,
) -> bool {
    use crate::wallet::network::{highest_known_activation_before, RPC_UPGRADE_ALLOWLIST};
    use crate::wallet::network_upgrade::{hold_heights, BROADCAST_HOLD_BLOCKS};
    use zcash_protocol::consensus::{BlockHeight, BranchId, NetworkUpgrade, Parameters};
    let (Ok(network), Ok(tip), Ok(upgrade)) = (
        keys::parse_network(&network),
        u32::try_from(tip_height),
        u32::try_from(upgrade_height),
    ) else {
        return false;
    };
    let raw = consensus_branch_id.trim();
    let hex = raw
        .strip_prefix("0x")
        .or_else(|| raw.strip_prefix("0X"))
        .unwrap_or(raw);
    // Mainnet may learn the NU8 activation via RPC before a compiled-in
    // schedule ships. No funds move until the payment resolver verifies it.
    let local_nu8 = match network.activation_height(NetworkUpgrade::Nu8) {
        Some(_) => BranchId::for_height(&network, BlockHeight::from_u32(tip)) == BranchId::Nu8,
        None => {
            RPC_UPGRADE_ALLOWLIST.contains(&NetworkUpgrade::Nu8)
                && highest_known_activation_before(network, NetworkUpgrade::Nu8)
                    .is_some_and(|floor| tip > floor)
        }
    };
    tip > 0
        && hex.len() == 8
        && u32::from_str_radix(hex, 16) == Ok(u32::from(BranchId::Nu8))
        && local_nu8
        && !hold_heights(&network, tip).is_some_and(|h| h.holds_migrations_at(tip))
        && (upgrade <= tip || upgrade > tip.saturating_add(1 + BROADCAST_HOLD_BLOCKS))
}

#[cfg(test)]
mod nu9_window_tests {
    use super::is_nu8_preparation_window;
    use crate::wallet::network::WalletNetwork;
    use zcash_protocol::consensus::{BranchId, NetworkUpgrade, Parameters};

    #[test]
    fn nu9_requires_nu8_at_tip_and_respects_the_broadcast_hold() {
        let tip = u64::from(u32::from(
            WalletNetwork::Test
                .activation_height(NetworkUpgrade::Nu8)
                .unwrap(),
        ));
        let nu8 = format!("0x{:08X}", u32::from(BranchId::Nu8));
        let check = |height, branch: &str, next| {
            is_nu8_preparation_window("test".into(), height, branch.into(), next)
        };
        assert!(check(tip, &nu8, 0));
        assert!(check(tip, &nu8, tip + 12));
        assert!(!check(tip, &nu8, tip + 11));
        assert!(!check(tip - 1, &nu8, 0));
        assert!(!check(tip, "", 0));
        assert!(!check(tip, "ffffffff", 0));
        assert!(!check(u64::MAX, &nu8, 0));
    }
}

/// Inspect the selected account locally. This never reserves inputs or creates a payment.
pub fn get_nu9_preparation_status(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<Option<Nu9PreparationQuote>, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        Ok(
            wallet_sync::get_nu9_preparation_status(&db_path, network, &account_uuid)?.map(
                |(status, approvals)| Nu9PreparationQuote {
                    status: status.into(),
                    approvals,
                },
            ),
        )
    })
}

/// Propose one single-transaction consolidation batch and store it in the
/// proposal store for hardware (Keystone/Ledger) PCZT or software execution.
pub fn propose_consolidation_batch(
    db_path: String,
    network: String,
    account_uuid: String,
    send_flow_id: String,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    nu9_approval: Option<Vec<String>>,
    lightwalletd_url: Option<String>,
) -> Result<ConsolidationBatchProposalResult, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let result = rt.block_on(wallet_sync::propose_consolidation_batch(
            &db_path,
            network,
            &account_uuid,
            &send_flow_id,
            prior_pending_outputs_count,
            target_notes_max,
            nu9_approval.as_deref(),
            lightwalletd_url.as_deref(),
        ))?;
        Ok(ConsolidationBatchProposalResult {
            proposal_id: result.proposal_id,
            pool_name: result.pool_name,
            inputs_count: result.inputs_count,
            output_zatoshi: result.output_zatoshi,
            fee_zatoshi: result.fee_zatoshi,
            remaining_spendable_note_count: result.remaining_spendable_note_count,
            needs_more_batches: result.needs_more_batches,
            needs_more_after_confirmation: result.needs_more_after_confirmation,
        })
    })
}

/// Execute and broadcast one software-signed note consolidation batch.
pub fn execute_consolidation_batch(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    mnemonic_bytes: Vec<u8>,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    nu9_approval: Option<Vec<String>>,
) -> Result<ConsolidationBatchResult, String> {
    catch(|| {
        let mnemonic_bytes = Zeroizing::new(mnemonic_bytes);
        let network = parse_network_and_migrate(&db_path, &network)?;
        let seed = keys::mnemonic_bytes_to_seed(mnemonic_bytes.as_slice())?;
        drop(mnemonic_bytes);

        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::consolidate_one_batch(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            seed,
            prior_pending_outputs_count,
            target_notes_max,
            nu9_approval.as_deref(),
        ))?;
        Ok(ConsolidationBatchResult {
            txid: r.txid,
            status: r.status,
            inputs_consolidated_count: r.inputs_consolidated_count,
            output_zatoshi: r.output_zatoshi,
            fee_zatoshi: r.fee_zatoshi,
            remaining_spendable_note_count: r.remaining_spendable_note_count,
            needs_more_batches: r.needs_more_batches,
            message: r.message,
            broadcast_failure_kind: r.broadcast_failure_kind,
        })
    })
}

/// macOS-only software consolidation path that loads and decrypts the stored
/// mnemonic inside Rust, derives the seed, and zeroizes intermediate material.
pub fn execute_consolidation_batch_with_macos_stored_mnemonic(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    password: String,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    nu9_approval: Option<Vec<String>>,
) -> Result<ConsolidationBatchResult, String> {
    catch(|| {
        let password = Zeroizing::new(password.into_bytes());
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::consolidate_one_batch_with_seed_loader(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            prior_pending_outputs_count,
            target_notes_max,
            nu9_approval.as_deref(),
            move |network, account_id| {
                secret_store::seed_from_macos_stored_mnemonic(
                    network,
                    &account_id.expose_uuid().to_string(),
                    password,
                )
            },
        ))?;
        Ok(ConsolidationBatchResult {
            txid: r.txid,
            status: r.status,
            inputs_consolidated_count: r.inputs_consolidated_count,
            output_zatoshi: r.output_zatoshi,
            fee_zatoshi: r.fee_zatoshi,
            remaining_spendable_note_count: r.remaining_spendable_note_count,
            needs_more_batches: r.needs_more_batches,
            message: r.message,
            broadcast_failure_kind: r.broadcast_failure_kind,
        })
    })
}

/// Prepare one multi-transaction Keystone batch consolidation signing round
/// (`zcash-sign-batch`) bounded by Keystone firmware 3.1.4+ UR/signature caps.
pub fn prepare_keystone_consolidation_round(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    prior_pending_outputs_count: u32,
    target_notes_max: Option<u32>,
    nu9_approval: Option<Vec<String>>,
    max_fragment_len: usize,
) -> Result<KeystoneConsolidationRoundResult, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::prepare_keystone_consolidation_round(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            prior_pending_outputs_count,
            target_notes_max,
            max_fragment_len,
            nu9_approval.as_deref(),
        ))?;
        Ok(KeystoneConsolidationRoundResult {
            request_id: r.request_id,
            pool_name: r.pool_name,
            batch_count: r.batch_count,
            total_inputs_count: r.total_inputs_count,
            total_output_zatoshi: r.total_output_zatoshi,
            total_fee_zatoshi: r.total_fee_zatoshi,
            remaining_spendable_note_count: r.remaining_spendable_note_count,
            needs_more_rounds: r.needs_more_rounds,
            ur_parts: r.ur_parts,
            messages: r
                .messages
                .into_iter()
                .map(|m| KeystoneConsolidationRoundMessage {
                    id: m.id,
                    redacted_pczt: m.redacted_pczt,
                    expected_signature_count: m.expected_signature_count,
                    inputs_count: m.inputs_count,
                    output_zatoshi: m.output_zatoshi,
                    fee_zatoshi: m.fee_zatoshi,
                })
                .collect(),
        })
    })
}

/// Prove all unproved PCZTs in a prepared Keystone consolidation round in the
/// background while the user scans the batch QR on Keystone.
pub fn prove_keystone_consolidation_round(request_id: String) -> Result<(), String> {
    catch(|| wallet_sync::prove_keystone_consolidation_round(&request_id))
}

/// Verify compact Keystone signatures, finalize all transactions, broadcast
/// each independent consolidation transaction, store the accepted-or-ambiguous
/// prefix, and reconcile SQLite locks.
pub fn complete_keystone_consolidation_round(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    request_id: String,
    response_cbor: Vec<u8>,
) -> Result<KeystoneConsolidationCompleteResult, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::complete_keystone_consolidation_round(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            &request_id,
            &response_cbor,
        ))?;
        Ok(KeystoneConsolidationCompleteResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            inputs_consolidated_count: r.inputs_consolidated_count,
            remaining_spendable_note_count: r.remaining_spendable_note_count,
            needs_more_rounds: r.needs_more_rounds,
            needs_more_after_confirmation: r.needs_more_after_confirmation,
            message: r.message,
            broadcast_failure_kind: r.broadcast_failure_kind,
        })
    })
}

/// Idempotently discard a prepared Keystone consolidation round and unlock its
/// reserved SQLite inputs.
pub fn discard_keystone_consolidation_round(request_id: String) -> Result<(), String> {
    catch(|| wallet_sync::discard_keystone_consolidation_round(&request_id))
}

pub fn migrate_orchard_to_ironwood(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    mnemonic_bytes: Vec<u8>,
    password: String,
    salt_base64: String,
    approved_schedule: Vec<MigrationScheduledTransfer>,
    space_preparation_broadcasts: bool,
) -> Result<IronwoodMigrationResult, String> {
    catch(|| {
        let mnemonic_bytes = Zeroizing::new(mnemonic_bytes);
        let password = Zeroizing::new(password.into_bytes());
        let network = parse_network_and_migrate(&db_path, &network)?;
        let seed = keys::mnemonic_bytes_to_seed(mnemonic_bytes.as_slice())?;
        drop(mnemonic_bytes);

        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::migrate_orchard_to_ironwood(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            seed,
            password,
            &salt_base64,
            to_wallet_migration_schedule(approved_schedule),
            wallet_sync::PreparationTimingPolicy::from_spacing_enabled(
                space_preparation_broadcasts,
            ),
        ))?;
        Ok(IronwoodMigrationResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            migrated_zatoshi: r.migrated_zatoshi,
        })
    })
}

pub fn retire_unbroadcast_orchard_migration(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    expected_run_id: String,
) -> Result<(), String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        rt.block_on(wallet_sync::retire_unbroadcast_orchard_migration(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            &expected_run_id,
        ))
    })
}

pub fn abandon_orchard_migration(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    expected_run_id: String,
    native_attempted_txids: Vec<String>,
) -> Result<(), String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        rt.block_on(wallet_sync::abandon_orchard_migration(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            &expected_run_id,
            &native_attempted_txids,
        ))
    })
}

pub fn get_orchard_migration_status(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<MigrationStatus, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let balance = wallet_sync::get_wallet_balance(&db_path, network, &account_uuid)?;
        migration_status_from_balance(&db_path, network, &account_uuid, &balance)
    })
}

/// Migration statuses for several accounts from a single wallet summary.
///
/// `get_orchard_migration_status` needs four per-account pool balances,
/// but obtaining them through `get_wallet_balance` computes a summary
/// across *every* account. Calling it once per account — which the
/// migration coordinator does on every poll — is therefore quadratic in
/// account count, and profiling showed it accounted for ~81% of all
/// balance computations in the process.
///
/// This computes the summary once and derives each account's status
/// from it. Statuses in one batch also share a single point-in-time
/// snapshot, instead of being read seconds apart as the per-account
/// loop did.
///
/// A per-account failure is reported in that entry's `error` rather
/// than failing the batch, so one bad account cannot blank the sweep.
pub fn get_orchard_migration_statuses(
    db_path: String,
    network: String,
    account_uuids: Vec<String>,
) -> Result<Vec<MigrationStatusEntry>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let uuid_refs = account_uuids
            .iter()
            .map(String::as_str)
            .collect::<Vec<&str>>();
        let balances = wallet_sync::get_wallet_balances(&db_path, network, &uuid_refs)?;

        Ok(account_uuids
            .iter()
            .zip(balances.iter())
            .map(|(account_uuid, balance)| {
                match migration_status_from_balance(&db_path, network, account_uuid, balance) {
                    Ok(status) => MigrationStatusEntry {
                        account_uuid: account_uuid.clone(),
                        status: Some(status),
                        error: None,
                    },
                    Err(error) => MigrationStatusEntry {
                        account_uuid: account_uuid.clone(),
                        status: None,
                        error: Some(error),
                    },
                }
            })
            .collect())
    })
}

fn migration_status_from_balance(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    balance: &wallet_sync::WalletBalance,
) -> Result<MigrationStatus, String> {
    {
        let db_path = db_path.to_string();
        let account_uuid = account_uuid.to_string();
        let status = wallet_sync::migration_status(
            &db_path,
            network,
            &account_uuid,
            balance.orchard,
            balance.orchard_pending,
            balance.ironwood,
            balance.ironwood_pending,
        )?;
        let proof_ready = wallet_sync::orchard_migration_proof_readiness(
            &db_path,
            network,
            &account_uuid,
            &status,
        )?;
        Ok(MigrationStatus {
            phase: status.phase,
            active_run_id: status.active_run_id,
            target_values_zatoshi: status.target_values_zatoshi,
            prepared_note_count: status.prepared_note_count,
            denomination_confirmation_count: status.denomination_confirmation_count,
            denomination_confirmation_target: status.denomination_confirmation_target,
            denomination_split_completed_count: status.denomination_split_completed_count,
            denomination_split_total_count: status.denomination_split_total_count,
            pending_tx_count: status.pending_tx_count,
            broadcasted_tx_count: status.broadcasted_tx_count,
            confirmed_tx_count: status.confirmed_tx_count,
            total_count: status.total_count,
            signed_child_pczt_count: status.signed_child_pczt_count,
            pending_split_stage_count: status.pending_split_stage_count,
            message: status.message,
            can_abandon: status.can_abandon,
            signing_batch_limit: status.signing_batch_limit,
            schedule_mean_delay_blocks: status.schedule_mean_delay_blocks,
            schedule_max_delay_blocks: status.schedule_max_delay_blocks,
            preparation_mean_delay_blocks: Some(status.preparation_mean_delay_blocks),
            next_action_height: status.next_action_height,
            next_proof_window_height: status.next_proof_window_height,
            next_proof_window_part_indices: Some(status.next_proof_window_part_indices),
            proof_ready,
            estimated_completion_height: status.estimated_completion_height,
            next_action_part_index: status.next_action_part_index,
            current_signing_part_indices: Some(status.current_signing_part_indices),
            scheduled_broadcasts: status
                .scheduled_broadcasts
                .into_iter()
                .map(|broadcast| MigrationScheduledBroadcast {
                    txid_hex: broadcast.txid_hex,
                    value_zatoshi: broadcast.value_zatoshi,
                    scheduled_at_ms: broadcast.scheduled_at_ms,
                    schedule_start_height: broadcast.schedule_start_height,
                    scheduled_height: broadcast.scheduled_height,
                    status: broadcast.status,
                })
                .collect(),
            preparation_transactions: Some(
                status
                    .preparation_transactions
                    .into_iter()
                    .map(|transaction| MigrationPreparationTransactionStatus {
                        stage_index: transaction.stage_index,
                        approximate_value_zatoshi: transaction.approximate_value_zatoshi,
                        round: transaction.round,
                        fee_zatoshi: transaction.fee_zatoshi,
                        planned_height: transaction.planned_height,
                        projected_height: transaction.projected_height,
                        projected_completion_height: transaction.projected_completion_height,
                        outputs: transaction
                            .outputs
                            .into_iter()
                            .map(|output| MigrationPreparationOutputStatus {
                                value_zatoshi: output.value_zatoshi,
                                target_value_zatoshi: output.target_value_zatoshi,
                                kind: match output.kind {
                                    wallet_sync::MigrationPreparationOutputKind::Migration => {
                                        MigrationPreparationOutputKind::Migration
                                    }
                                    wallet_sync::MigrationPreparationOutputKind::Change => {
                                        MigrationPreparationOutputKind::Change
                                    }
                                    wallet_sync::MigrationPreparationOutputKind::Continuation => {
                                        MigrationPreparationOutputKind::Continuation
                                    }
                                },
                                next_round: output.next_round,
                            })
                            .collect(),
                        state: match transaction.state {
                            wallet_sync::MigrationPreparationTransactionState::AwaitingInputs => {
                                MigrationPreparationTransactionState::AwaitingInputs
                            }
                            wallet_sync::MigrationPreparationTransactionState::Scheduled => {
                                MigrationPreparationTransactionState::Scheduled
                            }
                            wallet_sync::MigrationPreparationTransactionState::Broadcasted => {
                                MigrationPreparationTransactionState::Broadcasted
                            }
                            wallet_sync::MigrationPreparationTransactionState::Confirming => {
                                MigrationPreparationTransactionState::Confirming
                            }
                            wallet_sync::MigrationPreparationTransactionState::Completed => {
                                MigrationPreparationTransactionState::Completed
                            }
                        },
                        scheduled_height: transaction.scheduled_height,
                        mined_height: transaction.mined_height,
                        confirmation_count: transaction.confirmation_count,
                        confirmation_target: transaction.confirmation_target,
                    })
                    .collect(),
            ),
            parts: status
                .parts
                .into_iter()
                .map(|part| MigrationPartStatus {
                    part_index: part.part_index,
                    schedule_order: part.schedule_order,
                    value_zatoshi: part.value_zatoshi,
                    state: match part.state {
                        wallet_sync::MigrationPartState::Preparing => MigrationPartState::Preparing,
                        wallet_sync::MigrationPartState::Scheduled => MigrationPartState::Scheduled,
                        wallet_sync::MigrationPartState::Migrating => MigrationPartState::Migrating,
                        wallet_sync::MigrationPartState::Confirming => {
                            MigrationPartState::Confirming
                        }
                        wallet_sync::MigrationPartState::Completed => MigrationPartState::Completed,
                        wallet_sync::MigrationPartState::NeedsInput => {
                            MigrationPartState::NeedsInput
                        }
                    },
                    txid_hex: part.txid_hex,
                    schedule_start_height: part.schedule_start_height,
                    scheduled_height: part.scheduled_height,
                    original_scheduled_height: part.original_scheduled_height,
                    effective_scheduled_height: part.effective_scheduled_height,
                    mined_height: part.mined_height,
                    confirmation_count: part.confirmation_count,
                    confirmation_target: part.confirmation_target,
                })
                .collect(),
        })
    }
}

pub fn get_orchard_migration_private_plan(
    db_path: String,
    network: String,
    account_uuid: String,
    space_preparation_broadcasts: bool,
) -> Result<Option<OrchardMigrationPrivatePlan>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::get_orchard_migration_private_plan(
            &db_path,
            network,
            &account_uuid,
            wallet_sync::PreparationTimingPolicy::from_spacing_enabled(
                space_preparation_broadcasts,
            ),
        )
        .map(|plan| {
            plan.map(|plan| OrchardMigrationPrivatePlan {
                target_values_zatoshi: plan.target_values_zatoshi,
                total_input_zatoshi: plan.total_input_zatoshi,
                total_migratable_zatoshi: plan.total_migratable_zatoshi,
                orchard_change_zatoshi: plan.orchard_change_zatoshi,
                denomination_split_fee_zatoshi: plan.denomination_split_fee_zatoshi,
                migration_fee_zatoshi: plan.migration_fee_zatoshi,
                estimated_total_fee_zatoshi: plan.estimated_total_fee_zatoshi,
                planned_batch_count: plan.planned_batch_count,
                denomination_split_stage_count: plan.denomination_split_stage_count,
                denomination_split_layer_count: plan.denomination_split_layer_count,
                signing_batch_limit: plan.signing_batch_limit,
                schedule_mean_delay_blocks: plan.schedule_mean_delay_blocks,
                schedule_max_delay_blocks: plan.schedule_max_delay_blocks,
                proof_readiness_delay_blocks: plan.proof_readiness_delay_blocks,
                estimated_proof_ready_height: plan.estimated_proof_ready_height,
                scheduled_transfers: plan
                    .scheduled_transfers
                    .into_iter()
                    .map(|entry| MigrationScheduledTransfer {
                        part_index: entry.part_index.unwrap_or(0),
                        value_zatoshi: entry.value_zatoshi,
                        block_offset: entry.block_offset,
                        blocks_per_reference_block: entry.blocks_per_reference_block,
                    })
                    .collect(),
            })
        })
    })
}

/// Foreground-only migration preparation for the Swift-owned outbox.
/// Denomination stages may advance, and every currently provable signed child
/// is materialized, but scheduled child transactions are never broadcast here.
pub fn prepare_orchard_migration_outbox(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    password: String,
    salt_base64: String,
) -> Result<IronwoodMigrationResult, String> {
    catch(|| {
        let password = Zeroizing::new(password.into_bytes());
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let result = rt.block_on(wallet_sync::IronwoodMigrationResult::prepare_outbox(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            password.as_slice(),
            &salt_base64,
        ))?;
        Ok(IronwoodMigrationResult {
            txids: result.txids,
            status: result.status,
            broadcasted_count: result.broadcasted_count,
            total_count: result.total_count,
            message: result.message,
            fee_zatoshi: result.fee_zatoshi,
            migrated_zatoshi: result.migrated_zatoshi,
        })
    })
}

pub fn export_orchard_migration_outbox(
    db_path: String,
    network: String,
    account_uuid: String,
    password: String,
    salt_base64: String,
) -> Result<Option<MigrationOutboxBatch>, String> {
    catch(|| {
        let password = Zeroizing::new(password.into_bytes());
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::IronwoodMigrationResult::export_outbox(
            &db_path,
            network,
            &account_uuid,
            password.as_slice(),
            &salt_base64,
        )
        .map(|batch| {
            batch.map(|batch| MigrationOutboxBatch {
                run_id: batch.run_id,
                timing_mean_blocks: batch.timing_mean_blocks,
                timing_max_blocks: batch.timing_max_blocks,
                next_proof_height: batch.next_proof_height,
                items: batch
                    .items
                    .into_iter()
                    .map(|item| MigrationOutboxItem {
                        item_id: item.item_id,
                        part_index: item.part_index,
                        txid_hex: item.txid_hex,
                        raw_transaction: item.raw_tx,
                        anchor_boundary_height: item.anchor_boundary_height,
                        scheduled_height: item.scheduled_height,
                        schedule_start_height: item.schedule_start_height,
                        expiry_height: item.expiry_height,
                        target_height: item.target_height,
                    })
                    .collect(),
            })
        })
    })
}

#[allow(clippy::too_many_arguments)]
pub fn reconcile_orchard_migration_outbox_receipt(
    db_path: String,
    network: String,
    account_uuid: String,
    run_id: String,
    txid_hex: String,
    outcome: String,
    remote_height: u32,
    response_message: Option<String>,
    schedule_updates: Vec<MigrationOutboxScheduleUpdate>,
    accepted_raw_transaction: Option<Vec<u8>>,
) -> Result<(), String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let schedule_updates = schedule_updates
            .into_iter()
            .map(|update| {
                (
                    update.item_id,
                    update.scheduled_height,
                    update.schedule_start_height,
                )
            })
            .collect();
        wallet_sync::IronwoodMigrationResult::reconcile_outbox_receipt(
            &db_path,
            network,
            &account_uuid,
            &run_id,
            &txid_hex,
            &outcome,
            remote_height,
            response_message.as_deref(),
            schedule_updates,
            accepted_raw_transaction,
        )
    })
}

pub fn broadcast_due_orchard_migration_transactions(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    password: String,
    salt_base64: String,
) -> Result<IronwoodMigrationResult, String> {
    catch(|| {
        let password = Zeroizing::new(password.into_bytes());
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::broadcast_due_orchard_migration_transactions(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            password,
            &salt_base64,
        ))?;
        Ok(IronwoodMigrationResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            migrated_zatoshi: r.migrated_zatoshi,
        })
    })
}

/// `wallet_open_tip_height` is the authoritative chain tip observed when the
/// desktop wallet-open epoch began. It floors the post-accept wallet-overdue
/// redraw so on-open overdue parts scheduled between the locally synced tip
/// and the network tip are redrawn by the single fallback acceptance instead
/// of staying wedged behind the consumed on-open allowance. Pass `None` when
/// no authoritative open tip is known.
pub fn broadcast_one_due_orchard_migration_transaction(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    password: String,
    salt_base64: String,
    wallet_open_tip_height: Option<u32>,
) -> Result<IronwoodMigrationResult, String> {
    catch(|| {
        let password = Zeroizing::new(password.into_bytes());
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(
            wallet_sync::broadcast_one_due_orchard_migration_transaction(
                &db_path,
                &lightwalletd_url,
                network,
                &account_uuid,
                password,
                &salt_base64,
                wallet_open_tip_height,
            ),
        )?;
        Ok(IronwoodMigrationResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            migrated_zatoshi: r.migrated_zatoshi,
        })
    })
}

/// Prepares denomination PCZTs for the approved schedule, with expiry heights
/// derived from their planned broadcast heights.
pub fn prepare_orchard_migration_denominations_pczt(
    db_path: String,
    network: String,
    account_uuid: String,
    approved_schedule: Vec<MigrationScheduledTransfer>,
    space_preparation_broadcasts: bool,
) -> Result<KeystoneMigrationSigningRequest, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let approved_schedule = to_wallet_migration_schedule(approved_schedule);
        let request = wallet_sync::prepare_orchard_migration_denominations_pczt(
            &db_path,
            network,
            &account_uuid,
            (!approved_schedule.is_empty()).then_some(approved_schedule.as_slice()),
            wallet_sync::PreparationTimingPolicy::from_spacing_enabled(
                space_preparation_broadcasts,
            ),
        )?;
        Ok(KeystoneMigrationSigningRequest {
            request_id: request.request_id,
            signing_batch_limit: request.signing_batch_limit,
            messages: request
                .messages
                .into_iter()
                .map(|message| KeystoneMigrationMessage {
                    id: message.id,
                    redacted_pczt: message.redacted_pczt,
                    expected_signature_count: message.expected_signature_count,
                })
                .collect(),
        })
    })
}

pub fn create_or_resume_private_migration_draft(
    db_path: String,
    network: String,
    account_uuid: String,
    approved_schedule: Vec<MigrationScheduledTransfer>,
    space_preparation_broadcasts: bool,
) -> Result<String, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::create_or_resume_private_migration_draft(
            &db_path,
            network,
            &account_uuid,
            to_wallet_migration_schedule(approved_schedule),
            wallet_sync::PreparationTimingPolicy::from_spacing_enabled(
                space_preparation_broadcasts,
            ),
        )
    })
}

/// Convert the FRB-boundary signed messages (compact action signatures with
/// `Vec<u8>` sigs) into the wallet-layer form (`[u8; 64]` sigs), validating each
/// signature is exactly 64 bytes. Shared by all three migration completion FRB
/// wrappers so the conversion (and its length check) stays in one place.
fn to_wallet_action_sigs(
    label: &str,
    sigs: Vec<crate::api::keystone::KeystoneActionSig>,
) -> Result<Vec<pczt::roles::signer::SpendAuthSignature>, String> {
    sigs.into_iter()
        .map(|action| crate::api::keystone::action_sig_from_api(action, label))
        .collect()
}

fn to_wallet_signed_messages(
    signed_messages: Vec<KeystoneSignedMigrationMessage>,
) -> Result<Vec<wallet_sync::KeystoneSignedMigrationMessage>, String> {
    signed_messages
        .into_iter()
        .map(|message| {
            let sigs = to_wallet_action_sigs(&message.id, message.sigs)?;
            Ok(wallet_sync::KeystoneSignedMigrationMessage {
                id: message.id,
                sigs,
            })
        })
        .collect()
}

pub fn complete_orchard_migration_denominations_pczt(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    request_id: String,
    signed_messages: Vec<KeystoneSignedMigrationMessage>,
    password: String,
    salt_base64: String,
    approved_schedule: Vec<MigrationScheduledTransfer>,
) -> impl std::future::Future<Output = Result<IronwoodMigrationResult, String>> {
    // Protect the owned input now, before the returned future can be dropped.
    let password = zeroize::Zeroizing::new(password);
    async move {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let signed_messages = to_wallet_signed_messages(signed_messages)?;
        let r = wallet_sync::complete_orchard_migration_denominations_pczt(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            &request_id,
            signed_messages,
            password.as_bytes(),
            &salt_base64,
            to_wallet_migration_schedule(approved_schedule),
        )
        .await?;
        Ok(IronwoodMigrationResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            migrated_zatoshi: r.migrated_zatoshi,
        })
    }
}

/// Prepares the split and migration PCZTs for one Keystone signing session.
///
/// The approved schedule must still match the denomination plan when the
/// signing request is created.
pub fn prepare_orchard_migration_single_qr_pczt(
    db_path: String,
    network: String,
    account_uuid: String,
    approved_schedule: Vec<MigrationScheduledTransfer>,
    space_preparation_broadcasts: bool,
) -> Result<KeystoneMigrationSigningRequest, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let request = wallet_sync::prepare_orchard_migration_single_qr_pczt(
            &db_path,
            network,
            &account_uuid,
            to_wallet_migration_schedule(approved_schedule),
            wallet_sync::PreparationTimingPolicy::from_spacing_enabled(
                space_preparation_broadcasts,
            ),
        )?;
        Ok(KeystoneMigrationSigningRequest {
            request_id: request.request_id,
            signing_batch_limit: request.signing_batch_limit,
            messages: request
                .messages
                .into_iter()
                .map(|message| KeystoneMigrationMessage {
                    id: message.id,
                    redacted_pczt: message.redacted_pczt,
                    expected_signature_count: message.expected_signature_count,
                })
                .collect(),
        })
    })
}

pub fn complete_orchard_migration_single_qr_pczt(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    request_id: String,
    signed_messages: Vec<KeystoneSignedMigrationMessage>,
    password: String,
    salt_base64: String,
) -> impl std::future::Future<Output = Result<IronwoodMigrationResult, String>> {
    // Protect the owned input now, before the returned future can be dropped.
    let password = zeroize::Zeroizing::new(password);
    async move {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let signed_messages = to_wallet_signed_messages(signed_messages)?;
        let r = wallet_sync::complete_orchard_migration_single_qr_pczt(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            &request_id,
            signed_messages,
            password.as_bytes(),
            &salt_base64,
        )
        .await?;
        Ok(IronwoodMigrationResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            migrated_zatoshi: r.migrated_zatoshi,
        })
    }
}

pub fn prepare_orchard_migration_batch_pczt(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<KeystoneMigrationSigningRequest, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let request =
            wallet_sync::prepare_orchard_migration_batch_pczt(&db_path, network, &account_uuid)?;
        Ok(KeystoneMigrationSigningRequest {
            request_id: request.request_id,
            signing_batch_limit: request.signing_batch_limit,
            messages: request
                .messages
                .into_iter()
                .map(|message| KeystoneMigrationMessage {
                    id: message.id,
                    redacted_pczt: message.redacted_pczt,
                    expected_signature_count: message.expected_signature_count,
                })
                .collect(),
        })
    })
}

pub fn keystone_migration_proof_status(
    request_id: String,
) -> Result<KeystoneMigrationProofStatus, String> {
    catch(|| {
        let status = wallet_sync::keystone_migration_proof_status(&request_id)?;
        Ok(KeystoneMigrationProofStatus {
            ready_count: status.ready_count,
            total_count: status.total_count,
            is_ready: status.is_ready,
            is_failed: status.is_failed,
            message: status.message,
        })
    })
}

pub fn discard_keystone_migration_request(request_id: String) -> Result<(), String> {
    catch(|| wallet_sync::discard_keystone_migration_request(&request_id))
}

pub fn discard_all_keystone_migration_requests() -> Result<(), String> {
    catch(wallet_sync::discard_all_keystone_migration_requests)
}

pub fn complete_orchard_migration_batch_pczt(
    db_path: String,
    network: String,
    account_uuid: String,
    request_id: String,
    signed_messages: Vec<KeystoneSignedMigrationMessage>,
    password: String,
    salt_base64: String,
) -> Result<IronwoodMigrationResult, String> {
    catch(|| {
        let password = Zeroizing::new(password.into_bytes());
        let network = parse_network_and_migrate(&db_path, &network)?;
        let signed_messages = to_wallet_signed_messages(signed_messages)?;
        let r = wallet_sync::complete_orchard_migration_batch_pczt(
            &db_path,
            network,
            &account_uuid,
            &request_id,
            signed_messages,
            password.as_slice(),
            &salt_base64,
        )?;
        Ok(IronwoodMigrationResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            migrated_zatoshi: r.migrated_zatoshi,
        })
    })
}

pub fn migrate_orchard_to_ironwood_with_macos_stored_mnemonic(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    password: String,
    salt_base64: String,
    approved_schedule: Vec<MigrationScheduledTransfer>,
    space_preparation_broadcasts: bool,
) -> Result<IronwoodMigrationResult, String> {
    catch(|| {
        let password_bytes = Zeroizing::new(password.into_bytes());
        let network = parse_network_and_migrate(&db_path, &network)?;
        let seed = secret_store::seed_from_macos_stored_mnemonic(
            network,
            &account_uuid,
            password_bytes.clone(),
        )?;

        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::migrate_orchard_to_ironwood(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            seed,
            password_bytes,
            &salt_base64,
            to_wallet_migration_schedule(approved_schedule),
            wallet_sync::PreparationTimingPolicy::from_spacing_enabled(
                space_preparation_broadcasts,
            ),
        ))?;
        Ok(IronwoodMigrationResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            migrated_zatoshi: r.migrated_zatoshi,
        })
    })
}

/// Dry-run transparent shielding without creating or broadcasting a transaction.
pub fn get_shield_transparent_status(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<ShieldTransparentStatus, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let r = wallet_sync::get_shield_transparent_status(&db_path, network, &account_uuid)?;
        Ok(ShieldTransparentStatus {
            can_shield: r.can_shield,
            fee_zatoshi: r.fee_zatoshi,
            shielded_zatoshi: r.shielded_zatoshi,
            reason: r.reason,
            catching_up: r.catching_up,
        })
    })
}

/// Local DB progress only; no address discovery or network requests.
pub struct LedgerShieldingProgress {
    pub input_count: u32,
    pub input_limit: u32,
    pub below_threshold: bool,
}

pub fn get_ledger_shielding_progress(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<LedgerShieldingProgress, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let progress = rt.block_on(wallet_sync::get_ledger_shielding_progress(
            &db_path,
            network,
            &account_uuid,
        ))?;
        Ok(LedgerShieldingProgress {
            input_count: progress.input_count,
            input_limit: progress.input_limit,
            below_threshold: progress.below_threshold,
        })
    })
}

/// Reserve the transparent inputs for prepare_vault_payment.
pub fn propose_vault_shield(
    db_path: String,
    network: String,
    account_uuid: String,
    send_flow_id: String,
) -> Result<u64, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        rt.block_on(wallet_sync::propose_vault_shield(
            &db_path,
            network,
            &account_uuid,
            &send_flow_id,
        ))
        .map_err(Into::into)
    })
}

/// Create a height-appropriate transparent-shielding PCZT for hardware accounts.
pub fn create_shield_transparent_pczt(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    send_flow_id: String,
) -> Result<ShieldTransparentPcztResult, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::create_shield_transparent_pczt(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            &send_flow_id,
        ))?;
        Ok(ShieldTransparentPcztResult {
            proposal_id: r.proposal_id,
            pczt_bytes: r.pczt_bytes,
            fee_zatoshi: r.fee_zatoshi,
            shielded_zatoshi: r.shielded_zatoshi,
            needs_sapling_params: r.needs_sapling_params,
        })
    })
}

/// Shield spendable transparent funds into the account's shielded balance.
/// Software-account only.
pub fn shield_transparent_balance(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    mnemonic_bytes: Vec<u8>,
) -> Result<ShieldTransparentResult, ApiWalletError> {
    catch(|| {
        let mnemonic_bytes = Zeroizing::new(mnemonic_bytes);
        let network = parse_network_and_migrate(&db_path, &network)?;

        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::shield_transparent_balance(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            move || {
                let seed = keys::mnemonic_bytes_to_seed(mnemonic_bytes.as_slice())?;
                drop(mnemonic_bytes);
                Ok(seed)
            },
        ))?;
        Ok(ShieldTransparentResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            shielded_zatoshi: r.shielded_zatoshi,
        })
    })
}

/// macOS-only software transparent shielding path that keeps encrypted mnemonic
/// payloads out of Dart memory. Rust reads and decrypts the stored mnemonic,
/// derives the seed, and zeroizes intermediate material.
pub fn shield_transparent_balance_with_macos_stored_mnemonic(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    account_uuid: String,
    password: String,
) -> Result<ShieldTransparentResult, ApiWalletError> {
    catch(|| {
        let password = Zeroizing::new(password.into_bytes());
        let network = parse_network_and_migrate(&db_path, &network)?;

        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let r = rt.block_on(wallet_sync::shield_transparent_balance(
            &db_path,
            &lightwalletd_url,
            network,
            &account_uuid,
            || secret_store::seed_from_macos_stored_mnemonic(network, &account_uuid, password),
        ))?;
        Ok(ShieldTransparentResult {
            txids: r.txids,
            status: r.status,
            broadcasted_count: r.broadcasted_count,
            total_count: r.total_count,
            message: r.message,
            fee_zatoshi: r.fee_zatoshi,
            shielded_zatoshi: r.shielded_zatoshi,
        })
    })
}

// ======================== Diversified Address ========================

pub fn get_next_available_address(
    db_path: String,
    network: String,
    account_uuid: String,
    address_request: String,
) -> Result<String, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let address_request = wallet_sync::parse_address_request_kind(&address_request)?;
        wallet_sync::get_next_available_address(&db_path, network, &account_uuid, address_request)
    })
}

// ======================== Enhancement ========================

pub struct TxDataRequest {
    pub request_type: String,
    pub txid: Option<String>,
    pub address: Option<String>,
    pub block_range_start: Option<u64>,
    pub block_range_end: Option<u64>,
}

pub fn get_transaction_data_requests(
    db_path: String,
    network: String,
) -> Result<Vec<TxDataRequest>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let reqs = wallet_sync::get_transaction_data_requests(&db_path, network)?;
        Ok(reqs
            .into_iter()
            .map(|r| TxDataRequest {
                request_type: r.request_type,
                txid: r.txid,
                address: r.address,
                block_range_start: r.block_range_start,
                block_range_end: r.block_range_end,
            })
            .collect())
    })
}

pub fn decrypt_and_store_transaction(
    db_path: String,
    network: String,
    tx_bytes: Vec<u8>,
    mined_height: Option<u64>,
) -> Result<(), String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::decrypt_and_store_transaction(&db_path, network, &tx_bytes, mined_height)
    })
}

pub fn set_transaction_status(
    db_path: String,
    network: String,
    txid_hex: String,
    status: i64,
) -> Result<(), String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::set_transaction_status(&db_path, network, &txid_hex, status)
    })
}

// ======================== Transaction History ========================

// Lets the fields carry `#[frb(...)]` attributes.
#[frb]
pub struct TransactionInfo {
    pub hybrid_encryption: Option<bool>,
    pub discovered_by_pir: Option<bool>,
    pub txid_hex: String,
    pub mined_height: u64,
    pub expired_unmined: bool,
    pub account_balance_delta: i64,
    /// The network fee shown for the transaction. Zero unless `fee_state` is
    /// `Known`. Display only: it is never subtracted from `display_amount`
    /// or `account_balance_delta`.
    pub fee: u64,
    pub fee_state: TransactionFeeState,
    pub block_time: u64,
    pub is_transparent: bool,
    pub tx_kind: String,
    /// Number of spent notes for a fully classified same-pool consolidation only.
    pub consolidation_input_count: Option<u32>,
    pub display_amount: u64,
    pub display_pool: String,
    /// Exact output pool for ordinary Activity labels. The legacy display pool
    /// remains available for Gift Cards; shielding and migration leave this unset.
    pub activity_pool: Option<String>,
    /// The pool a `migration` moved funds out of: "orchard" or "sapling".
    pub migration_source_pool: Option<String>,
    /// Hidden TEX funding step matched by the existing history classifier.
    pub funding_parent_txid: Option<String>,
    /// Zero means unmined; absent means no matched funding dependency.
    pub funding_parent_mined_height: Option<u64>,
    pub funding_parent_expired: Option<bool>,
    pub created_time: u64,
    /// Whether the recipients, payment amounts, and memos are known.
    pub details_complete: bool,
    /// Whether later discovery or enhancement can still change this entry.
    /// A provisional debit is a net amount, not a payment amount.
    pub provisional: bool,
    /// Whether the entry is provisional only because private recovery is
    /// still checking its transparent side, or its history has not been read
    /// yet (as right after Private queries is turned on). False for an entry
    /// that waits on scanning or lacks payment details.
    #[frb(default = false)]
    pub awaits_private_check: bool,
    /// Whether every effect the account has in the entry is settled: no
    /// scan or private check still running can change it. A provisional
    /// entry whose effects are settled stays provisional until the wallet
    /// learns more another way.
    #[frb(default = false)]
    pub effects_settled: bool,
    /// Whether `display_amount` is a balance movement that retains its fee,
    /// rather than an established payment. Show it as a net change, including
    /// when the account's fee share is unknown.
    pub amount_includes_fee: bool,
}

/// The network fee shown for a transaction.
pub enum TransactionFeeState {
    /// The account's attributed fee is known.
    Known,
    /// The account spent funds, or may have, but its fee share is unknown.
    /// Show it as unknown, never as zero.
    Unknown,
    /// The account spent nothing, so it paid no fee.
    NotApplicable,
}

pub struct TransactionDetail {
    pub hybrid_encryption: Option<bool>,
    pub discovered_by_pir: Option<bool>,
    pub txid_hex: String,
    pub tx_kind: String,
    /// Exact whole-transaction network fee. Display only; does not identify the payer
    /// or the account's share, and does not establish payment completeness.
    pub network_fee: Option<u64>,
    pub primary_address: Option<String>,
    pub source_address: Option<String>,
    pub source_pool: Option<String>,
    /// For a receive: the wallet account recorded as having sent every
    /// received output shown. An account, never an address.
    pub source_account_uuid: Option<String>,
    pub memo: Option<String>,
    pub outputs: Vec<TransactionDetailOutput>,
    /// Whether `outputs` holds every recipient and memo.
    pub details_complete: bool,
    /// See [`TransactionInfo::provisional`].
    pub provisional: bool,
    /// What transparent txid enhancement knows about the transaction's
    /// transparent outputs; `None` when it has no transparent part the
    /// account recorded.
    pub transparent_details_state: Option<TransparentDetailsState>,
    /// The shown transparent outputs, in order, when the state is
    /// `Available`: every output, or the first two of private details.
    pub transparent_recipients: Vec<TransparentRecipient>,
    /// Every transparent output when the state is `Available`, including any
    /// `transparent_recipients` leaves out.
    pub transparent_output_count: Option<u32>,
    /// What the private details leave out, by name: `non_standard_sender`,
    /// `multiple_source_scripts`, `shared_funding`,
    /// `shielded_and_transparent_funding`, `non_standard_output`,
    /// `more_than_two_outputs`. Empty when nothing is left out or the details
    /// came from the raw transaction; non-empty is when a receipt may offer
    /// [`enhance_transaction_publicly`].
    pub transparent_omissions: Vec<String>,
}

/// Whether a transparent or mixed transaction's outputs are known.
pub enum TransparentDetailsState {
    /// `transparent_recipients` holds every transparent output.
    Available,
    /// No lookup has answered yet; a later sync fills them in.
    Pending,
    /// The last lookup failed; a later sync retries when the service is
    /// reachable.
    Unavailable,
    /// The lookup was given up after three replies failed on content: no sync
    /// asks again until the transaction is mined at another height. Show it as
    /// `Unavailable`, but do not re-read or prioritise it.
    GaveUp,
    /// Private mode cannot look the transaction up: the private publication
    /// does not cover it.
    NotCovered,
}

/// One transparent output of a transaction.
pub struct TransparentRecipient {
    pub output_index: u32,
    /// The P2PKH or P2SH address it pays; `None` for other scripts.
    pub address: Option<String>,
    pub amount_zatoshi: u64,
    /// Whether the account recorded this output as its own.
    pub is_own: bool,
}

/// What a development lookup found. Nothing is stored.
pub struct TransparentDetailsLookup {
    /// `found`, `absent`, `placementUnknown` or `unsupported`.
    pub outcome: String,
    pub recipients: Vec<TransparentRecipient>,
    /// The whole transaction's exact fee, when the publication knows it.
    pub fee_zatoshi: Option<u64>,
    pub transparent_input_count: u32,
    pub coinbase: bool,
}

pub struct TransactionDetailOutput {
    pub address: Option<String>,
    pub amount_zatoshi: u64,
    pub pool: String,
    /// Exact output pool for activity and Gift Card destination metadata.
    pub activity_pool: Option<String>,
    pub uses_orchard_receiver: bool,
}

/// Lightweight account-wide ordering metadata. Reused while this DB snapshot
/// remains current; it does not establish payment amounts or completeness.
pub struct ActivityHistoryIndex {
    pub snapshot_id: String,
    pub summaries: Vec<ActivityHistorySummary>,
}

pub struct ActivityHistorySummary {
    pub txid_hex: String,
    pub mined_height: u64,
    pub expired_unmined: bool,
    pub block_time: u64,
    pub created_time: u64,
    pub source_order: u32,
}

pub struct ActivityHistoryRows {
    pub stale: bool,
    pub transactions: Vec<TransactionInfo>,
}

pub fn get_activity_history_index(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<ActivityHistoryIndex, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let account = crate::wallet::keys::parse_account_uuid(&account_uuid)?;
        let index = wallet_sync::history_pages::index(&db_path, network, account)?;
        Ok(ActivityHistoryIndex {
            snapshot_id: index.snapshot_id,
            summaries: index
                .summaries
                .into_iter()
                .map(|s| ActivityHistorySummary {
                    txid_hex: s.txid_hex,
                    mined_height: s.mined_height,
                    expired_unmined: s.expired_unmined,
                    block_time: s.block_time,
                    created_time: s.created_time,
                    source_order: s.source_order,
                })
                .collect(),
        })
    })
}

/// At most 20 requested transactions, plus their classification dependencies.
/// Each native detail/output read also contains at most 20 transactions.
pub fn get_activity_history_rows(
    db_path: String,
    network: String,
    account_uuid: String,
    snapshot_id: String,
    txid_hexes: Vec<String>,
) -> Result<ActivityHistoryRows, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let account = crate::wallet::keys::parse_account_uuid(&account_uuid)?;
        let result = wallet_sync::history_pages::rows(
            &db_path,
            network,
            account,
            &snapshot_id,
            &txid_hexes,
        )?;
        Ok(ActivityHistoryRows {
            stale: result.stale,
            transactions: result
                .transactions
                .into_iter()
                .map(api_transaction_info)
                .collect(),
        })
    })
}

pub fn get_transaction_history(
    db_path: String,
    network: String,
    limit: Option<u32>,
    account_uuid: String,
) -> Result<Vec<TransactionInfo>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let txs = wallet_sync::get_transaction_history(&db_path, network, limit, &account_uuid)?;
        Ok(txs.into_iter().map(api_transaction_info).collect())
    })
}

/// The Activity rows of one transaction, `txid_hex` as
/// [`TransactionInfo::txid_hex`], exactly as [`get_transaction_history`]
/// lists them, without reading the history of the account's other
/// transactions. Empty when the account has no row for it. A receipt reads
/// its transaction with this instead of the whole history.
pub fn get_transaction_rows(
    db_path: String,
    network: String,
    account_uuid: String,
    txid_hex: String,
) -> Result<Vec<TransactionInfo>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let txs = wallet_sync::get_transaction_rows(&db_path, network, &account_uuid, &txid_hex)?;
        Ok(txs.into_iter().map(api_transaction_info).collect())
    })
}

/// Activity rows for a set of txids in TransactionInfo storage byte order.
/// Shares one DB snapshot and returns no rows for unrelated transactions.
pub fn get_transaction_rows_for_txids(
    db_path: String,
    network: String,
    account_uuid: String,
    txid_hexes: Vec<String>,
) -> Result<Vec<TransactionInfo>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let txs = wallet_sync::get_transaction_rows_for_txids(
            &db_path,
            network,
            &account_uuid,
            &txid_hexes,
        )?;
        Ok(txs.into_iter().map(api_transaction_info).collect())
    })
}

fn api_transaction_info(t: wallet_sync::TransactionInfo) -> TransactionInfo {
    TransactionInfo {
        hybrid_encryption: t.hybrid_encryption,
        discovered_by_pir: t.discovered_by_pir,
        txid_hex: t.txid_hex,
        mined_height: t.mined_height,
        expired_unmined: t.expired_unmined,
        account_balance_delta: t.account_balance_delta,
        fee: t.fee,
        fee_state: match t.fee_state {
            wallet_sync::TransactionFeeState::Known => TransactionFeeState::Known,
            wallet_sync::TransactionFeeState::Unknown => TransactionFeeState::Unknown,
            wallet_sync::TransactionFeeState::NotApplicable => TransactionFeeState::NotApplicable,
        },
        block_time: t.block_time,
        is_transparent: t.is_transparent,
        tx_kind: t.tx_kind,
        consolidation_input_count: t.consolidation_input_count,
        display_amount: t.display_amount,
        display_pool: t.display_pool,
        activity_pool: t.activity_pool,
        migration_source_pool: t.migration_source_pool,
        funding_parent_txid: t.funding_parent_txid,
        funding_parent_mined_height: t.funding_parent_mined_height,
        funding_parent_expired: t.funding_parent_expired,
        created_time: t.created_time,
        details_complete: t.details_complete,
        provisional: t.provisional,
        // A row settled after its history was read is not waiting.
        awaits_private_check: t.provisional && t.awaits_private_check,
        effects_settled: t.effects_settled,
        amount_includes_fee: t.amount_includes_fee,
    }
}

pub fn get_previous_transaction_count_for_address(
    db_path: String,
    network: String,
    account_uuid: String,
    address: String,
) -> Result<u32, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::get_previous_transaction_count_for_address(
            &db_path,
            network,
            &account_uuid,
            &address,
        )
    })
}

pub fn get_export_birthday_height(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<u64, String> {
    catch(|| {
        let _network = parse_network_and_migrate(&db_path, &network)?;
        let anchor = wallet_sync::get_export_birthday_anchor(&db_path, &account_uuid)?;
        Ok(anchor.block_height)
    })
}

/// Header time of block `height`, answered without any network request:
/// the scanned block's time, or on mainnet an estimate from the compiled-in
/// block-time table. `None` means no local answer exists (off mainnet, before
/// the block is scanned); callers may then fall back to [`get_block_time`].
pub fn get_local_block_time(
    db_path: String,
    network: String,
    height: u64,
) -> Result<Option<u64>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::get_local_block_time(&db_path, network, height)
    })
}

pub fn get_block_time(lightwalletd_url: String, height: u64) -> Result<u64, String> {
    catch(|| fetch_block_time(&lightwalletd_url, height))
}

fn fetch_block_time(lightwalletd_url: &str, block_height: u64) -> Result<u64, String> {
    use zcash_client_backend::proto::service::BlockId;

    let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
    rt.block_on(async {
        let mut client = sync_engine::open_lwd_channel(lightwalletd_url)
            .await
            .map_err(|e| e.to_string())?;
        let block = tokio::time::timeout(
            std::time::Duration::from_secs(10),
            client.get_block(BlockId {
                height: block_height,
                hash: vec![],
            }),
        )
        .await
        .map_err(|_| "get_block: timed out waiting for response".to_string())?
        .map_err(|e| format!("get_block: {e}"))?
        .into_inner();

        Ok(u64::from(block.time))
    })
}

#[frb(sync)]
pub fn is_hybrid_recipient(address: String) -> bool {
    wallet_sync::hybrid_delivery::recipient(&address)
}

pub fn get_transaction_detail(
    db_path: String,
    network: String,
    account_uuid: String,
    txid_hex: String,
    tx_kind: String,
) -> Result<TransactionDetail, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let detail = wallet_sync::get_transaction_detail(
            &db_path,
            network,
            &account_uuid,
            &txid_hex,
            &tx_kind,
        )?;
        Ok(TransactionDetail {
            hybrid_encryption: detail.hybrid_encryption,
            discovered_by_pir: detail.discovered_by_pir,
            txid_hex: detail.txid_hex,
            tx_kind: detail.tx_kind,
            network_fee: detail.network_fee,
            primary_address: detail.primary_address,
            source_address: detail.source_address,
            source_pool: detail.source_pool,
            source_account_uuid: detail.source_account_uuid,
            memo: detail.memo,
            outputs: detail
                .outputs
                .into_iter()
                .map(|output| TransactionDetailOutput {
                    address: output.address,
                    amount_zatoshi: output.amount_zatoshi,
                    pool: output.pool,
                    activity_pool: output.activity_pool,
                    uses_orchard_receiver: output.uses_orchard_receiver,
                })
                .collect(),
            details_complete: detail.details_complete,
            provisional: detail.provisional,
            transparent_details_state: detail.transparent_details.as_ref().map(|view| match view {
                wallet_sync::TransparentDetailsView::Available { .. } => {
                    TransparentDetailsState::Available
                }
                wallet_sync::TransparentDetailsView::Pending => TransparentDetailsState::Pending,
                wallet_sync::TransparentDetailsView::Unavailable => {
                    TransparentDetailsState::Unavailable
                }
                wallet_sync::TransparentDetailsView::GaveUp => TransparentDetailsState::GaveUp,
                wallet_sync::TransparentDetailsView::NotCovered => {
                    TransparentDetailsState::NotCovered
                }
            }),
            transparent_output_count: match &detail.transparent_details {
                Some(wallet_sync::TransparentDetailsView::Available { output_count, .. }) => {
                    Some(*output_count)
                }
                _ => None,
            },
            transparent_omissions: match &detail.transparent_details {
                Some(wallet_sync::TransparentDetailsView::Available { omissions, .. }) => {
                    omissions.clone()
                }
                _ => Vec::new(),
            },
            transparent_recipients: match detail.transparent_details {
                Some(wallet_sync::TransparentDetailsView::Available { rows, .. }) => rows
                    .into_iter()
                    .map(|row| TransparentRecipient {
                        output_index: row.output_index,
                        address: row.address,
                        amount_zatoshi: row.amount_zatoshi,
                        is_own: row.is_own,
                    })
                    .collect(),
                _ => Vec::new(),
            },
        })
    })
}

/// Serves `txid_hex` (as [`TransactionInfo::txid_hex`]) first in the next
/// transparent txid enhancement run for the wallet at `db_path`. A detail
/// view calls it on open while the details are pending or unavailable.
#[flutter_rust_bridge::frb(sync)]
pub fn prioritize_transparent_details(db_path: String, txid_hex: String) -> Result<(), String> {
    let txid: [u8; 32] = hex::decode(&txid_hex)
        .map_err(|e| format!("Invalid txid: {e}"))?
        .try_into()
        .map_err(|_| "Invalid txid length".to_string())?;
    sync_engine::transparent_details::prioritize(&db_path, txid);
    Ok(())
}

/// Loads one transaction's full details from lightwalletd because the user
/// asked to, then stores them as any enhancement payload. This reveals the
/// transaction (`txid_hex`, as [`TransactionInfo::txid_hex`]) to the server,
/// so the app calls it only from an explicit, disclosed user action, never
/// automatically, and it runs whatever the transparent policy is. Rust sends
/// nothing unless `account_uuid` holds a transparent part of the transaction.
/// `cancel_epoch` is [`public_transaction_load_epoch`] read when the user's
/// load began: a [`cancel_public_transaction_loads`] since then stops the load
/// before it opens the wallet, even one made before this call reached Rust.
pub fn enhance_transaction_publicly(
    db_path: String,
    network: String,
    lightwalletd_url: String,
    account_uuid: String,
    txid_hex: String,
    cancel_epoch: u64,
) -> Result<(), String> {
    catch(|| {
        // Migration may create a database a reset just deleted. This explicit
        // load opens only existing storage, before any network request.
        let network = keys::parse_network(&network)?;
        let account = keys::parse_account_uuid(&account_uuid)?;
        let txid: [u8; 32] = hex::decode(&txid_hex)
            .map_err(|e| format!("Invalid txid: {e}"))?
            .try_into()
            .map_err(|_| "Invalid txid length".to_string())?;
        sync_engine::transparent_details::enhance_publicly(
            &db_path,
            network,
            &lightwalletd_url,
            account,
            txid,
            cancel_epoch,
        )
    })
}

/// The cancellation epoch for a public load beginning now, to pass to
/// [`enhance_transaction_publicly`]. Read synchronously when the load
/// registers, before any asynchronous step.
#[frb(sync)]
pub fn public_transaction_load_epoch() -> u64 {
    sync_engine::transparent_details::public_load_epoch()
}

/// Cancels every [`enhance_transaction_publicly`] in flight: one still
/// connecting sends nothing, and none stores what it receives. The app calls
/// it on lock and before deleting an account or the wallet.
#[frb(sync)]
pub fn cancel_public_transaction_loads() {
    sync_engine::transparent_details::cancel_public_loads();
}

/// Debug builds only: one
/// private txid display lookup of `txid_hex` (as [`TransactionInfo::txid_hex`])
/// mined at `mined_height`, on mainnet, persisting nothing.
pub fn debug_lookup_transparent_details(
    network: String,
    txid_hex: String,
    mined_height: u64,
) -> Result<TransparentDetailsLookup, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        let txid: [u8; 32] = hex::decode(&txid_hex)
            .map_err(|e| format!("Invalid txid: {e}"))?
            .try_into()
            .map_err(|_| "Invalid txid length".to_string())?;
        let found = sync_engine::transparent_details::debug_lookup(network, txid, mined_height)?;
        Ok(TransparentDetailsLookup {
            outcome: found.outcome.to_owned(),
            recipients: found
                .outputs
                .into_iter()
                .enumerate()
                .map(|(index, (amount_zatoshi, address))| TransparentRecipient {
                    output_index: index as u32,
                    address,
                    amount_zatoshi,
                    is_own: false,
                })
                .collect(),
            fee_zatoshi: found.fee,
            transparent_input_count: found.transparent_input_count,
            coinbase: found.coinbase,
        })
    })
}

// ======================== Utility ========================

#[flutter_rust_bridge::frb(sync)]
pub fn get_blocks_dir(cache_path: String) -> String {
    wallet_sync::get_blocks_dir(&cache_path)
}

// ======================== PCZT (Hardware Wallet) ========================

/// Create a PCZT from a stored proposal for hardware wallet signing.
pub fn create_pczt_from_proposal(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    proposal_id: u64,
    send_flow_id: String,
) -> Result<Vec<u8>, ApiWalletError> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        Ok(rt.block_on(wallet_sync::create_pczt_from_proposal(
            &db_path,
            &lightwalletd_url,
            network,
            proposal_id,
            &send_flow_id,
        ))?)
    })
}

pub struct TexPcztPairResult {
    pub pczts: Vec<Vec<u8>>,
    pub signer_pczts: Vec<Vec<u8>>,
}

/// Create the two ordered PCZTs for a ZIP-320 Keystone send.
pub fn create_tex_pczts_from_proposal(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    proposal_id: u64,
    send_flow_id: String,
) -> Result<TexPcztPairResult, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let result = rt.block_on(wallet_sync::create_tex_pczts_from_proposal(
            &db_path,
            &lightwalletd_url,
            network,
            proposal_id,
            &send_flow_id,
        ))?;
        Ok(TexPcztPairResult {
            pczts: result.pczts,
            signer_pczts: result.signer_pczts,
        })
    })
}

/// Release a stored proposal without executing it. Called by the Dart send
/// flow when the user cancels before `create_pczt_from_proposal` so the
/// proposal ID cannot be replayed. Idempotent.
pub fn discard_proposal(proposal_id: u64, send_flow_id: String) -> Result<(), String> {
    wallet_sync::discard_proposal(proposal_id, &send_flow_id)
}

/// Remove the replayable proposal capability but keep its owner-scoped wallet
/// input lock until the original expiry height. Use this when broadcast
/// acceptance is uncertain or the accepted transaction could not be persisted
/// locally, so a conflicting send cannot be created immediately.
pub fn retain_proposal_lock_until_expiry(
    proposal_id: u64,
    send_flow_id: String,
) -> Result<(), String> {
    wallet_sync::retain_proposal_lock_until_expiry(proposal_id, &send_flow_id)
}

/// Kick off process-lifetime Orchard proving-key warm-up for sends.
///
/// Safe to call repeatedly. The first call starts a background worker and
/// returns immediately; proving blocks on the same shared cache if it catches
/// up before warm-up completes.
#[flutter_rust_bridge::frb(sync)]
pub fn warm_orchard_proving_key_cache() {
    wallet_sync::start_orchard_proving_key_warmup();
}

/// Add Orchard (and Sapling if needed) proofs to a PCZT locally. The output
/// is the wallet-owned proof PCZT that later receives compact signatures from
/// the hardware wallet. Legacy transparent-input paths combine it with a full
/// signed PCZT instead.
///
/// `spend_params_path` and `output_params_path` are only consulted when the
/// PCZT has a non-empty Sapling bundle (e.g. sending to a Sapling-only
/// recipient). Orchard-only sends can pass `None` for both. The caller is
/// responsible for ensuring the referenced files exist — the `proposal
/// .needsSaplingParams` flag on the propose result already tells the Dart
/// layer when it needs to download them.
pub fn add_proofs_to_pczt(
    pczt_bytes: Vec<u8>,
    spend_params_path: Option<String>,
    output_params_path: Option<String>,
) -> Result<Vec<u8>, String> {
    wallet_sync::add_proofs_to_pczt(
        &pczt_bytes,
        spend_params_path.as_deref(),
        output_params_path.as_deref(),
    )
}

/// Legacy full-PCZT signer redaction for transparent-input transactions that
/// Keystone's signatures-only batch response cannot represent.
pub fn redact_pczt_for_signer(pczt_bytes: Vec<u8>) -> Result<Vec<u8>, String> {
    wallet_sync::redact_pczt_for_signer(&pczt_bytes)
}

/// Prepare one PCZT for Keystone's `zcash-sign-batch` request. This rejects
/// input types that the signatures-only response cannot represent and signing
/// sets above the device's 96-signature per-transaction limit.
pub fn prepare_pczt_for_keystone_batch(
    pczt_bytes: Vec<u8>,
) -> Result<KeystoneBatchPczt, ApiWalletError> {
    let prepared = wallet_sync::prepare_pczt_for_keystone_batch(&pczt_bytes)?;
    Ok(KeystoneBatchPczt {
        redacted_pczt: prepared.redacted_pczt,
        expected_signature_count: prepared.expected_signature_count,
    })
}

/// Legacy full-PCZT completion for transparent-input transactions. Validate
/// and finalize every signed PCZT, broadcast parent before child, then
/// atomically persist only the accepted-or-ambiguous transaction prefix.
pub async fn store_and_broadcast_signed_pczts_for_proposal(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    proposal_id: u64,
    send_flow_id: String,
    pczt_with_proofs: Vec<Vec<u8>>,
    pczt_with_signatures: Vec<Vec<u8>>,
    spend_params_path: Option<String>,
    output_params_path: Option<String>,
) -> Result<StoreAndBroadcastPcztsResult, ApiWalletError> {
    let network = match parse_network_and_migrate(&db_path, &network) {
        Ok(network) => network,
        Err(error) => {
            return match wallet_sync::discard_proposal(proposal_id, &send_flow_id) {
                Ok(()) => Err(error.into()),
                Err(cleanup_error) => Err(format!(
                    "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                )
                .into()),
            };
        }
    };
    let result = wallet_sync::store_and_broadcast_signed_pczts_for_proposal(
        &db_path,
        &lightwalletd_url,
        network,
        proposal_id,
        &send_flow_id,
        &pczt_with_proofs,
        &pczt_with_signatures,
        spend_params_path.as_deref(),
        output_params_path.as_deref(),
    )
    .await?;
    Ok(result.into())
}

/// Apply a compact Keystone batch response to wallet-owned proof PCZTs,
/// validate every signature and transaction before network I/O, then broadcast
/// and persist with the same proposal-lock guarantees as the full-PCZT path.
pub async fn store_and_broadcast_pczts_with_keystone_signatures_for_proposal(
    db_path: String,
    lightwalletd_url: String,
    network: String,
    proposal_id: u64,
    send_flow_id: String,
    pczt_with_proofs: Vec<Vec<u8>>,
    signature_blobs: Vec<Vec<u8>>,
    spend_params_path: Option<String>,
    output_params_path: Option<String>,
) -> Result<StoreAndBroadcastPcztsResult, ApiWalletError> {
    let network = match parse_network_and_migrate(&db_path, &network) {
        Ok(network) => network,
        Err(error) => {
            return match wallet_sync::discard_proposal(proposal_id, &send_flow_id) {
                Ok(()) => Err(error.into()),
                Err(cleanup_error) => Err(format!(
                    "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                )
                .into()),
            };
        }
    };
    let signatures = signature_blobs
        .into_iter()
        .enumerate()
        .map(|(index, blob)| {
            crate::wallet::keystone::decode_compact_action_sigs(&blob).map_err(|error| {
                format!(
                    "Decode Keystone signature batch message {}: {error}",
                    index + 1
                )
            })
        })
        .collect::<Result<Vec<_>, String>>();
    let signatures = match signatures {
        Ok(signatures) => signatures,
        Err(error) => {
            return match wallet_sync::discard_proposal(proposal_id, &send_flow_id) {
                Ok(()) => Err(error.into()),
                Err(cleanup_error) => Err(format!(
                    "{error}; additionally failed to release proposal inputs: {cleanup_error}"
                )
                .into()),
            };
        }
    };
    let result = wallet_sync::store_and_broadcast_pczts_with_compact_signatures_for_proposal(
        &db_path,
        &lightwalletd_url,
        network,
        proposal_id,
        &send_flow_id,
        &pczt_with_proofs,
        &signatures,
        spend_params_path.as_deref(),
        output_params_path.as_deref(),
    )
    .await?;
    Ok(result.into())
}

/// Computes the stable transaction ID before a finalized PCZT crosses the
/// irreversible broadcast boundary.
#[flutter_rust_bridge::frb(sync)]
pub fn get_pczt_txid(pczt_bytes: Vec<u8>) -> Result<String, String> {
    catch(|| wallet_sync::txid_from_io_finalized_pczt(&pczt_bytes).map(|txid| txid.to_string()))
}

/// Returns the expiry height committed to by an IO-finalized PCZT.
#[flutter_rust_bridge::frb(sync)]
pub fn get_pczt_expiry_height(pczt_bytes: Vec<u8>) -> Result<u32, String> {
    catch(|| wallet_sync::expiry_height_from_io_finalized_pczt(&pczt_bytes))
}

#[cfg(test)]
mod validate_address_tests {
    //! The FRB boundary contract every Dart consumer of `wrongNetwork` relies
    //! on. Needs no DB or network.
    use super::validate_address;

    const MAINNET_UA: &str = "u1flce76a85e0zvdtrqaqj59mdk2mv35d074lafaeej5s09qjm4vflc9gndayyxt37v6tekfg\
                              ram4p9209ygugkz7es438hc9gsujwmcm0trr7zt5lcz8xmpfg9rqyfyznc83ax697lc5ur3ne\
                              m8wwyen732wemtxcg6lxr4n2agm437m2";

    #[test]
    fn valid_on_its_own_network() {
        let result = validate_address(MAINNET_UA.into(), "main".into()).unwrap();
        assert!(result.is_valid);
        assert!(!result.wrong_network);
        assert_eq!(result.address_type, "unified");
    }

    #[test]
    fn well_formed_but_for_another_network_is_wrong_network_with_its_type() {
        let result = validate_address(MAINNET_UA.into(), "test".into()).unwrap();
        assert!(!result.is_valid);
        assert!(result.wrong_network);
        assert_eq!(result.address_type, "unified");
    }

    #[test]
    fn garbage_is_invalid_not_wrong_network() {
        let result = validate_address("not-an-address".into(), "main".into()).unwrap();
        assert!(!result.is_valid);
        assert!(!result.wrong_network);
        assert_eq!(result.address_type, "invalid");
    }

    #[test]
    fn unknown_network_name_is_a_programming_error() {
        assert!(validate_address(MAINNET_UA.into(), "moonnet".into()).is_err());
    }
}

/// Positive, scanned evidence for a Gift Card's shielded inputs. This reads
/// only the claim database; it never submits or retransmits a transaction.
pub struct PaymentLinkSpendEvidence {
    pub all_funds_spent_elsewhere: bool,
    pub conflicted_txids: Vec<String>,
    pub local_claim_txids: Vec<String>,
    pub verified_height: u64,
}

pub fn get_payment_link_spend_evidence(
    db_path: String,
    account_uuid: String,
    claim_txids: String,
) -> Result<PaymentLinkSpendEvidence, String> {
    catch(|| {
        let evidence =
            wallet_sync::payment_link_spend_evidence(&db_path, &account_uuid, &claim_txids)?;
        Ok(PaymentLinkSpendEvidence {
            all_funds_spent_elsewhere: evidence.all_funds_spent_elsewhere,
            conflicted_txids: evidence.conflicted_txids,
            local_claim_txids: evidence.local_claim_txids,
            verified_height: evidence.verified_height,
        })
    })
}

/// End the foreground signing session during normal application shutdown.
/// Durable signed or submitted transactions are retained for recovery.
pub fn shutdown_signing_reservations() -> Result<(), String> {
    wallet_sync::shutdown_signing_reservations()
}

/// In-memory only. No wallet read or network request on the UI thread.
#[frb(sync)]
pub fn transparent_recovery_retry_delay_ms(db_path: String) -> Option<u32> {
    sync_engine::transparent_ledger::retry_delay_ms(&db_path, std::time::Instant::now())
}

/// Durable pending work, including obligations that cannot currently be retried.
pub struct EnhanceRecoveryStatus {
    pub queries: u32,
    pub rediscovery: u32,
    pub suspended: u32,
    /// Private transaction-status obligations still awaiting Status PIR. A
    /// deferred private status failure leaves these durable without payload
    /// work, so they count toward a recovery-only sync restart.
    pub status: u32,
    /// A public transparent-service wait expired. Retry only its accounts,
    /// independently of the payload/status backoff and without a new block.
    pub transparent_retry_due: bool,
    pub service_state: String,
}
pub fn get_enhance_recovery_status(
    db_path: String,
    network: String,
) -> Result<EnhanceRecoveryStatus, String> {
    let network = keys::parse_network(&network)?;
    sync_engine::enhance_recovery_status(&db_path, network)
}

/// Allow new private swap addresses (see `require_new_address`). Private queries don't
/// affect it, and payments to addresses already handed out are found either way.
#[frb(sync)]
pub fn set_near_swap_privacy_enabled(enabled: bool) {
    NEAR_SWAP_PRIVACY.store(enabled, Ordering::SeqCst);
}

/// How the wallet finds the post-quantum payments that it receives. Only devnet has them.
pub enum ApiPqDiscoveryMode {
    /// Downloads everyone's payment payloads and tries each.
    Scanning,
    /// Looks the wallet's own payments up on a private server, and never downloads the others.
    Pir,
    /// Scans, and compares the result with the private server.
    Both,
}

/// Sets how post-quantum payments are found. A sync that is running finishes as it began.
#[frb(sync)]
pub fn set_pq_discovery_mode(mode: ApiPqDiscoveryMode) {
    use sync_engine::discovery::{set_mode, Mode};
    set_mode(match mode {
        ApiPqDiscoveryMode::Scanning => Mode::Scanning,
        ApiPqDiscoveryMode::Pir => Mode::Pir,
        ApiPqDiscoveryMode::Both => Mode::Both,
    });
}

/// What the last private search for post-quantum payments came to.
pub struct ApiPqDiscoveryStatus {
    /// The last block that the server answered for, if the last search worked.
    pub searched_to: Option<u32>,
    /// Whether the last search failed, so newer payments can be missing in PIR mode.
    pub failed: bool,
    /// How many payments the server and the full scan disagree about, if both are used.
    pub differences: u32,
}

/// In memory only. No wallet read or network request on the UI thread.
#[frb(sync)]
pub fn pq_discovery_status() -> ApiPqDiscoveryStatus {
    use sync_engine::discovery::State;
    let (searched_to, failed, differences) = match sync_engine::discovery::state() {
        State::Pending => (None, false, 0),
        State::SearchedTo(height) => (Some(height.into()), false, 0),
        State::Failed => (None, true, 0),
        State::Differs(height, count) => (Some(height.into()), false, count),
    };
    ApiPqDiscoveryStatus {
        searched_to,
        failed,
        differences,
    }
}

/// Whether new private swap addresses are allowed (see [`set_near_swap_privacy_enabled`]).
pub(crate) fn near_swap_privacy_enabled() -> bool {
    NEAR_SWAP_PRIVACY.load(Ordering::SeqCst)
}

/// Same software send lifecycle, with an authenticated refund record on change.
pub fn propose_swap_funding(
    db_path: String,
    network: String,
    account_uuid: String,
    send_flow_id: String,
    deposit_address: String,
    amount_zatoshi: u64,
    refund_index: u64,
) -> Result<ProposalResult, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let r = wallet_sync::propose_send_with_swap_refund(
            &db_path,
            network,
            &account_uuid,
            &send_flow_id,
            &deposit_address,
            amount_zatoshi,
            refund_index,
        )?;
        Ok(ProposalResult {
            proposal_id: r.proposal_id,
            needs_sapling_params: r.needs_sapling_params,
            fee_zatoshi: r.fee_zatoshi,
        })
    })
}

/// The fee [`propose_swap_funding`] would pay for any refund index: the refund memo
/// does not change the fee, so this also sizes a swap before its refund quote exists.
pub fn estimate_swap_funding_fee(
    db_path: String,
    network: String,
    account_uuid: String,
    deposit_address: String,
    amount_zatoshi: u64,
) -> Result<u64, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::estimate_fee_with_swap_refund(
            &db_path,
            network,
            &account_uuid,
            &deposit_address,
            amount_zatoshi,
        )
    })
}

/// Discover indexed Quantum-Safe receipts. A false result asks the unlocked signer for keys,
/// which include a software account's new Ironwood keys from NU9 on.
/// Seed material is optional and zeroized on every path.
pub fn refresh_bonsai_account(
    db_path: String,
    network: String,
    lightwalletd_url: String,
    account_uuid: String,
    mnemonic_bytes: Option<Vec<u8>>,
    password: Option<String>,
) -> Result<bool, String> {
    let mnemonic_bytes = mnemonic_bytes.map(Zeroizing::new);
    let password = password.map(|password| Zeroizing::new(password.into_bytes()));
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        #[cfg(feature = "bonsai-regtest")]
        let _pq_network = crate::wallet::network::enter_pq_network(network);
        #[cfg(feature = "bonsai-regtest")]
        {
            if crate::wallet::network::bonsai_activation(network).is_none() {
                return Err("Quantum-Safe payments are not configured for this network".into());
            }
            let seed = if let Some(bytes) = mnemonic_bytes {
                Some(keys::mnemonic_bytes_to_seed(&bytes)?)
            } else if let Some(password) = password {
                Some(secret_store::seed_from_macos_stored_mnemonic(
                    network,
                    &account_uuid,
                    password,
                )?)
            } else {
                None
            };
            if let Some(seed) = &seed {
                wallet_sync::key_switch::store_seed_keys(&db_path, network, &account_uuid, seed)?;
            }
            let rt = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
            let complete = rt.block_on(wallet_sync::bonsai::refresh_at(
                &db_path,
                &lightwalletd_url,
                &account_uuid,
                seed,
            ))?;
            Ok(complete && !wallet_sync::key_switch::needs_seed(&db_path, network, &account_uuid)?)
        }
        #[cfg(not(feature = "bonsai-regtest"))]
        {
            let _ = (
                network,
                lightwalletd_url,
                account_uuid,
                mnemonic_bytes,
                password,
            );
            Err("This build does not include Quantum-Safe Regtest".into())
        }
    })
}

/// Whether this build signs Quantum vault payments with a hardware wallet: a build with
/// the `bonsai-hardware` feature.
/// Dart offers hardware accounts the Quantum vault only when this is true.
#[flutter_rust_bridge::frb(sync)]
pub fn bonsai_hardware_enabled() -> bool {
    cfg!(feature = "bonsai-hardware")
}

/// What the Keystone and Ledger Quantum vault entry points return, before reading the
/// wallet, in a build without `bonsai-hardware`.
#[cfg(not(feature = "bonsai-hardware"))]
pub(crate) const BONSAI_HARDWARE_UNAVAILABLE: &str =
    "This build does not sign Quantum-Safe payments with a hardware wallet";

/// Runs Quantum-Safe discovery for a Keystone account and returns the key request to show
/// the device as a `zcash-pczt` payload, or `None` once the account has every key it needs.
pub fn bonsai_keystone_key_request(
    db_path: String,
    network: String,
    lightwalletd_url: String,
    account_uuid: String,
) -> Result<Option<Vec<u8>>, String> {
    catch(|| {
        #[cfg(feature = "bonsai-hardware")]
        {
            let network = parse_network_and_migrate(&db_path, &network)?;
            let _scope = crate::wallet::network::enter_pq_network(network);
            if crate::wallet::network::bonsai_activation(network).is_none() {
                return Err("Quantum-Safe payments are not activated on this network".into());
            }
            let rt = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
            rt.block_on(wallet_sync::bonsai::keystone::key_request(
                &db_path,
                &lightwalletd_url,
                &account_uuid,
            ))
        }
        #[cfg(not(feature = "bonsai-hardware"))]
        {
            let _ = (db_path, network, lightwalletd_url, account_uuid);
            Err(BONSAI_HARDWARE_UNAVAILABLE.into())
        }
    })
}

/// Stores the receiver keys from the Keystone's reply to [`bonsai_keystone_key_request`].
pub fn bonsai_keystone_provision(
    db_path: String,
    network: String,
    account_uuid: String,
    reply: Vec<u8>,
) -> Result<(), String> {
    catch(|| {
        #[cfg(feature = "bonsai-hardware")]
        {
            let network = parse_network_and_migrate(&db_path, &network)?;
            let _scope = crate::wallet::network::enter_pq_network(network);
            if crate::wallet::network::bonsai_activation(network).is_none() {
                return Err("Quantum-Safe payments are not activated on this network".into());
            }
            wallet_sync::bonsai::keystone::provision(&db_path, &account_uuid, &reply)
        }
        #[cfg(not(feature = "bonsai-hardware"))]
        {
            let _ = (db_path, network, account_uuid, reply);
            Err(BONSAI_HARDWARE_UNAVAILABLE.into())
        }
    })
}

/// Returns the `zcash-pczt` payload Keystone signs for a Quantum-Safe proposal, or `None`
/// when the proposal is an ordinary one, as every proposal is without `bonsai-hardware`.
/// With `signed_pczt`, the payload Keystone signed first, returns instead the second
/// payload of a payment to a TEX address, or `None` for any other payment.
///
/// A key switch or a payment from new keys returns its own payload, built on the newest block
/// of `lightwalletd_url`.
///
/// Checks the selected server's branch and expiry window before releasing the QR payload.
pub fn bonsai_keystone_sign_request(
    db_path: String,
    lightwalletd_url: String,
    proposal_id: u64,
    send_flow_id: String,
    signed_pczt: Option<Vec<u8>>,
) -> Result<Option<Vec<u8>>, ApiWalletError> {
    catch(|| {
        if signed_pczt.is_none() {
            let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
            let request = wallet_sync::key_switch::sign_request(
                &db_path,
                &lightwalletd_url,
                proposal_id,
                &send_flow_id,
            );
            if let Some(request) = rt.block_on(request)? {
                return Ok(Some(request));
            }
        }
        #[cfg(feature = "bonsai-hardware")]
        {
            let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
            rt.block_on(wallet_sync::bonsai::keystone::sign_request(
                &db_path,
                &lightwalletd_url,
                proposal_id,
                &send_flow_id,
                signed_pczt.as_deref(),
            ))
            .map_err(Into::into)
        }
        #[cfg(not(feature = "bonsai-hardware"))]
        {
            let _ = (
                db_path,
                lightwalletd_url,
                proposal_id,
                send_flow_id,
                signed_pczt,
            );
            Ok(None)
        }
    })
}

/// Whether the wallet lacks the new keys of a Keystone account, and so can't see what the
/// account holds at its new addresses.
pub fn keystone_new_keys_missing(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<bool, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::key_switch::keys_missing(&db_path, network, &account_uuid)
    })
}

/// Stores the account's new keys from the `accounts` in its Keystone's connect code. Returns
/// false if the code has none for this account.
pub fn store_keystone_new_keys(
    db_path: String,
    network: String,
    account_uuid: String,
    accounts: Vec<crate::wallet::keystone::KeystoneAccountInfo>,
) -> Result<bool, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        wallet_sync::key_switch::store_keys(&db_path, network, &account_uuid, &accounts)
    })
}

/// Checks a Keystone's scanned `reply` to the payload of a key switch or a payment from new
/// keys, and keeps it for [`bonsai_keystone_finish`]. After an error the same payload can be
/// answered again. Other replies are only checked at the end.
pub fn bonsai_keystone_check_reply(
    proposal_id: u64,
    send_flow_id: String,
    reply: Vec<u8>,
) -> Result<(), String> {
    catch(|| {
        wallet_sync::key_switch::read_reply(proposal_id, &send_flow_id, &reply)?;
        Ok(())
    })
}

/// How long a Keystone takes over a reviewed Quantum-Safe payment or key switch.
pub struct ApiKeystoneSigningTime {
    /// The coins a Quantum-Safe payment spends.
    pub coins: u32,
    /// About how many seconds the Keystone takes to sign them.
    pub sign_seconds: u32,
    /// About how many seconds scanning the Keystone's signed reply takes.
    pub scan_seconds: u32,
}

/// About how long a Keystone takes over a key switch, whatever the transaction spends.
pub(super) const KEY_SWITCH_TIME: ApiKeystoneSigningTime = ApiKeystoneSigningTime {
    coins: 0,
    sign_seconds: 105,
    scan_seconds: 60,
};

/// A payment from an account's old keys, which switches them too.
pub struct ApiPaymentKeySwitch {
    /// What the payment leaves, which moves to the account's new keys.
    pub moved_zatoshi: u64,
    /// How long it takes if a Keystone approves it.
    pub keystone_time: ApiKeystoneSigningTime,
}

/// The key switch that a payment which isn't reserved yet makes along the way, if any.
pub fn estimate_payment_key_switch(
    db_path: String,
    network: String,
    account_uuid: String,
    to_address: String,
    amount_zatoshi: u64,
) -> Result<Option<ApiPaymentKeySwitch>, ApiWalletError> {
    catch(|| {
        let network = crate::wallet::keys::parse_network(&network)?;
        let moved = wallet_sync::key_switch::estimate_moved_by_payment(
            &db_path,
            network,
            &account_uuid,
            &to_address,
            amount_zatoshi,
        )?;
        Ok(moved.map(|moved_zatoshi| ApiPaymentKeySwitch {
            moved_zatoshi,
            keystone_time: KEY_SWITCH_TIME,
        }))
    })
}

/// What a reviewed payment moves to the account's new keys, or `None` if it doesn't switch them.
pub fn payment_moved_to_new_keys(
    proposal_id: u64,
    send_flow_id: String,
) -> Result<Option<u64>, String> {
    catch(|| wallet_sync::key_switch::moved_by_payment(proposal_id, &send_flow_id))
}

/// How long the Keystone takes to approve a reviewed key switch or Quantum-Safe proposal and
/// Vizor to scan its reply, or `None` for any other proposal, or one that is not a Keystone
/// account's.
pub fn bonsai_keystone_signing_time(
    db_path: String,
    proposal_id: u64,
    send_flow_id: String,
) -> Result<Option<ApiKeystoneSigningTime>, String> {
    catch(|| {
        if wallet_sync::key_switch::switches_keys(proposal_id, &send_flow_id)? {
            return Ok(Some(KEY_SWITCH_TIME));
        }
        #[cfg(feature = "bonsai-hardware")]
        {
            use wallet_sync::{bonsai::keystone, key_switch};
            let to_u32 = |n: usize| u32::try_from(n).unwrap_or(u32::MAX);
            let time = match key_switch::coins_signing_time(proposal_id, &send_flow_id)? {
                None => keystone::signing_time(&db_path, proposal_id, &send_flow_id)?,
                time => time,
            };
            Ok(time.map(|t| ApiKeystoneSigningTime {
                coins: to_u32(t.coins),
                sign_seconds: to_u32(t.sign_seconds),
                scan_seconds: to_u32(t.scan_seconds),
            }))
        }
        #[cfg(not(feature = "bonsai-hardware"))]
        {
            let _ = (db_path, proposal_id, send_flow_id);
            Ok(None)
        }
    })
}

/// Stores and broadcasts a Quantum-Safe payment from the PCZT Keystone signed for
/// [`bonsai_keystone_sign_request`]. A payment to a TEX address also needs
/// `payment_pczt`, the PCZT Keystone signed second.
///
/// The reply to the payload of a key switch or a payment from new keys goes in
/// `signed_pczt`.
pub fn bonsai_keystone_finish(
    db_path: String,
    lightwalletd_url: String,
    proposal_id: u64,
    send_flow_id: String,
    signed_pczt: Vec<u8>,
    payment_pczt: Option<Vec<u8>>,
) -> Result<ExecuteProposalResult, ApiWalletError> {
    catch(|| {
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let transfer = rt.block_on(wallet_sync::key_switch::finish(
            &db_path,
            &lightwalletd_url,
            proposal_id,
            &send_flow_id,
            &signed_pczt,
        ))?;
        if let Some(sent) = transfer {
            return Ok(sent.into());
        }
        #[cfg(feature = "bonsai-hardware")]
        {
            let r = rt.block_on(wallet_sync::bonsai::keystone::finish(
                &db_path,
                &lightwalletd_url,
                proposal_id,
                &send_flow_id,
                signed_pczt,
                payment_pczt,
            ))?;
            Ok(r.into())
        }
        #[cfg(not(feature = "bonsai-hardware"))]
        {
            let _ = payment_pczt;
            Err(BONSAI_HARDWARE_UNAVAILABLE.to_owned().into())
        }
    })
}
