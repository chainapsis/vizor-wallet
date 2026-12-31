//! Private transparent recovery and activation.
//!
//! After each completed sync, [`run`] asks a [`RecoverySource`] about each
//! account in passes, with no database lock held across a source call. A pass
//! answers with the adapter's [`PassReport`]: the batch state and progress,
//! whose [`Retry`] says when to pass again. The source then settles a `Ready`
//! batch itself ([`RecoverySource::apply`]): its commits are applied in order,
//! each in its own library transaction, and the batch is acknowledged only
//! once every one committed. The adapter's [`PassPlan`] reads each pass and
//! its settlement and names the next [`Step`]; budgets, waits, holds and
//! promotion are the coordinator's. The transparent PIR source takes the
//! wallet write lock for one commit at a time and steps aside between commits
//! for a waiting writer, so a foreground wallet write waits at most one
//! commit, and cancellation stops a settlement between commits. A `Pending`
//! or `Withdrawn` batch applies nothing and is never acknowledged.
//!
//! Under `PrivateRequired`, a trusted source's commits are qualified as they
//! are applied ([`Trust::Trusted`]): the trusted-indexer decision, which is
//! what lets a recovered account be promoted. Commits of an untrusted source
//! are only observed, and never qualify an account for promotion.
//!
//! A `Ready` batch can resolve retired revisions, provisional revisions an
//! earlier batch exported that its commits succeed. Only trusted commits
//! withdraw their evidence, so an observed settlement refuses such a batch
//! before applying anything, the run holds the account, and the source
//! reports the retirements again until a trusted run reconciles them.
//!
//! A candidate account's state lives only in the library's `tpir_*` tables.
//! It never changes balances, input selection, locks, address allocation, or
//! history directly. An older public receipt already held by the wallet
//! may independently justify a request to rewind the compact scan. Under
//! `PrivateRequired`, each recovered candidate is then offered for promotion;
//! the library rechecks everything and refuses while any blocker remains. An
//! active account's later commits project into the wallet in the same
//! transaction.
//!
//! A run is bounded. The active account goes first and the rest follow from a
//! rotating cursor. Each account gets one counted pass per run (stale commits
//! retry from a fresh watch set at most [`LIMITS`] times) within
//! [`ACCOUNT_BUDGET`], and the run at most [`RUN_BUDGET`]. A settled historical
//! gap permits one wider watch set under the original deadline. Other work
//! waits for a later run. Service delays and the backoff for an invalid
//! pass skip the account without traffic until the deadline. A same-block
//! retry visits only accounts whose deadlines expired.
//! An interrupted retry stays due unless the service supplied a new delay.
//! An account that cannot progress is held in memory
//! for [`HOLD`] and skipped without traffic, as is a quarantined account.
//! Software and hardware accounts recover from their stored birthday.
//!
//! Private queries off captures `Public`, so [`run`] returns before any read
//! or request. On supported mainnet, private queries on captures
//! `PrivateRequired`, and [`run`] first raises the wallet's durable policy
//! from a confirmed preference. The coordinator takes no lightwalletd client,
//! so it cannot make a public request.

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};

use futures::{stream::FuturesUnordered, StreamExt};
use std::future::Future;
use std::sync::{LazyLock, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};
use tokio::sync::Mutex as AsyncMutex;

pub(crate) use zakura_pir_client::transparent::{
    Applied, ApplyAction, ApplyFailure, BatchState, PassReport, Retry, Trust, WithdrawnCause,
};
use zakura_pir_client::transparent::{
    HoldCause as PlanHold, PassLimits, PassPlan, Step, StopCause,
};
use zcash_client_backend::data_api::{
    transparent_ledger::{
        AccountLifecycle, RecoveryBlocker, TransparentAddressWatchSet, TransparentLedgerMode,
        TransparentLedgerRead, TransparentLedgerWrite,
    },
    WalletRead,
};
use zcash_client_sqlite::{error::SqliteClientError, AccountUuid};

use super::enhancement::transport::Publication;
use super::enhancement::{may_raise, EnhancementPolicy};
use super::retry_backoff::{BoundedBackoff, RetryAction};
use super::SyncError;
use crate::wallet::db::{with_wallet_db_write_lock, WalletDatabase};
use crate::wallet::network::WalletNetwork;

#[cfg(test)]
pub(crate) mod fixture;
mod history;
pub(crate) mod import_discovery;
pub(crate) mod pir;
mod policy;
#[cfg(feature = "bonsai-regtest")]
pub(crate) mod pq;
mod pq_store;
#[cfg(test)]
pub(crate) mod tests;

pub(crate) use pir::TransparentPirSource;
use policy::raise_to_required;
pub(crate) use policy::{
    current_transparent_policy, forget_private_ledger, set_transparent_policy,
};

/// Fresh watch sets tried after stale commits in one run. Each account gets
/// one counted pass per run: a grown window, a changed watch set, or a
/// continuation that asks for more waits for the next run.
const LIMITS: PassLimits = PassLimits { stale_refreshes: 3 };
/// Time one account may take in a run, waits included.
const ACCOUNT_BUDGET: Duration = Duration::from_secs(120);
/// Time one run may take. Accounts it does not reach wait for a later run.
const RUN_BUDGET: Duration = Duration::from_secs(180);
/// Abandons a source call that ignores its exit signal. A transparent PIR
/// pass stops itself at [`pir::PASS_DEADLINE`], well before.
const PASS_BACKSTOP: Duration = Duration::from_secs(pir::PASS_DEADLINE.as_secs() + 30);
/// How long an account that cannot progress is skipped.
const HOLD: Duration = Duration::from_secs(60 * 60);
/// Allow a transient chain or target mismatch to settle before holding.
const INVALID_BACKOFF: [Duration; 2] = [Duration::from_secs(10), Duration::from_secs(30)];

/// What a source is asked about one account.
#[derive(Clone, Copy)]
pub(crate) struct SourceRequest<'a> {
    pub(crate) account: AccountUuid,
    /// Only the initial pass of each account can use the run's publication.
    publication: Option<&'a std::sync::Arc<Publication>>,
    /// The account's watch set as the wallet reported it. Its context binds
    /// every commit of the answer.
    pub(crate) watch: &'a TransparentAddressWatchSet<AccountUuid>,
    /// Cancellation, or the end of the account's time budget. A source stops
    /// at it, waits for any work it started, and returns
    /// [`SourceError::Cancelled`].
    pub(crate) should_exit: &'a (dyn Fn() -> bool + Sync),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum SourceError {
    /// No private source is configured or reachable. Nothing was sent.
    Unavailable,
    /// The adapter rejected a known unsupported server protocol.
    IncompatibleServer,
    /// The adapter rejected the pass for a possibly transient reason.
    Invalid,
    /// The call failed. Earlier commits stay durable; the account is retried
    /// in a later run. It carries no detail: a private source's errors can
    /// name addresses, outpoints, or pages, and must not reach logs.
    Failed,
    /// Cancellation stopped the call. Nothing it retrieved may be applied.
    Cancelled,
}

/// A private transparent recovery source that answers in batches.
///
/// Implementations must not fall back to a public source. They must honor
/// [`SourceRequest::should_exit`] and return only once any work they started
/// has stopped: the coordinator never abandons a call on cancellation. A
/// `Ready` batch stays settleable until the account's next pass.
/// Calls for two distinct accounts may overlap. A given account always
/// completes settlement before another pass starts for it.
pub(crate) trait RecoverySource: Sync {
    /// Whether every commit comes from an origin the wallet trusts, so that
    /// under `PrivateRequired` the coordinator qualifies its revisions.
    fn trusted(&self) -> bool;

    /// Previously verified coverage can precede the account birthday.
    fn historical_start(&self, _account: AccountUuid) -> Result<Option<u32>, SyncError> {
        Ok(None)
    }

    /// First covered shard from the latest pass, when served by transparent PIR.
    fn birthday_shard(&self, _account: AccountUuid) -> Option<u32> {
        None
    }

    /// One pass over `request.account`. Only a `Ready` batch has commits; the
    /// source keeps them, opaque, until [`Self::apply`] settles the batch.
    fn recover(
        &self,
        request: SourceRequest<'_>,
    ) -> impl Future<Output = Result<PassReport, SourceError>> + Send;

    /// Settles `account`'s last `Ready` batch: applies its commits to `db` in
    /// order with `trust`, each in its own wallet transaction under the
    /// wallet write lock, stopping at the first the wallet refuses, then
    /// acknowledges the batch once every one committed. The transparent PIR
    /// source takes the lock for one commit at a time, so other wallet writes
    /// wait at most one commit, and stops between commits once `should_exit`
    /// holds ([`ApplyAction::Interrupted`]). Under [`Trust::Observed`] a batch
    /// resolving retired revisions is refused before anything applies. No
    /// network request is made. `Ok(None)` when no unsettled `Ready` batch is
    /// held for the account.
    fn apply(
        &self,
        account: AccountUuid,
        db: &mut WalletDatabase,
        trust: Trust,
        should_exit: &(dyn Fn() -> bool + Sync),
    ) -> impl Future<Output = Result<Option<Applied>, ApplyFailure>> + Send;
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct RunStats {
    /// Accounts the run visited, not counting those it skipped without a
    /// source call.
    pub(crate) accounts: usize,
    /// Commits the library applied.
    pub(crate) commits: usize,
    /// Of those, commits whose revision was qualified as they applied.
    pub(crate) qualified: usize,
    /// Commits refused as stale and retried from a fresh watch set.
    pub(crate) stale_retries: usize,
    /// Candidate accounts promoted to private authority.
    pub(crate) promoted: usize,
    /// Accounts skipped without a source call until their retry deadline.
    pub(crate) waiting: usize,
    /// Quarantined accounts skipped.
    pub(crate) quarantined: usize,
    /// Held accounts skipped.
    pub(crate) held: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum RunOutcome {
    /// The captured or durable policy does not permit private recovery.
    /// Nothing was read from the source.
    NotEnabled,
    /// The source is unavailable. Nothing was committed after that.
    SourceUnavailable,
    /// Every account was visited, or the run budget ended the run.
    Finished(RunStats),
    /// Cancellation stopped the run. Applied commits stay durable.
    Exited,
}

/// Why an account is held out of recovery for [`HOLD`].
///
/// Holds live in memory only, so a restart retries a held account once.
/// Transient failures and stalls remain eligible for retry.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum HoldCause {
    /// The source withdrew a publication it had answered from.
    Withdrawn(WithdrawnCause),
    /// A batch resolved retired revisions, but its commits did not go
    /// through the trusted operation, the only one that reconciles them.
    Unreconciled,
    /// Promotion found legacy public evidence the complete ledger cannot
    /// explain, which retrying does not change.
    LegacyDiscrepancy,
    /// The bounded birthday extension could not resolve the historical gap.
    MissingHistory,
    /// A directory entry of the account failed on content three times, so the
    /// library no longer asks for it and the account cannot be covered.
    FailedEntries,
    /// The adapter rejected the pass. A different server may be compatible.
    IncompatibleServer,
}

/// The cause of `account`'s hold in the wallet at `db_path`, while it lasts.
/// The balance read reports it as the account's stop reason.
pub(crate) fn recovery_hold(db_path: &str, account: AccountUuid) -> Option<HoldCause> {
    hold_at(db_path, account, Instant::now())
}

/// One account's hold and its service or invalid-pass retry deadline.
///
/// The wait lives in memory only, so a restart may pass the account sooner:
/// an app start is something the service sees anyway.
#[derive(Clone, Copy, Debug, Default)]
struct Hold {
    held: Option<(HoldCause, Instant)>,
    not_before: Option<Instant>,
    invalid_backoff: BoundedBackoff,
}

impl Hold {
    fn set(&mut self, cause: HoldCause, now: Instant) {
        self.held = Some((cause, now + HOLD));
        // Only supersede an invalid-pass backoff. A service wait reported
        // before settlement must survive an evidence hold.
        if self.invalid_backoff.has_failures() {
            self.invalid_backoff.reset();
            self.not_before = None;
        }
    }
}

/// Holds by wallet path and account.
static HOLDS: LazyLock<Mutex<HashMap<(String, AccountUuid), Hold>>> =
    LazyLock::new(Default::default);

/// Each wallet's rotating start among the accounts a run visits after the
/// active one.
static CURSORS: LazyLock<Mutex<HashMap<String, usize>>> = LazyLock::new(Default::default);

fn holds() -> MutexGuard<'static, HashMap<(String, AccountUuid), Hold>> {
    HOLDS.lock().unwrap_or_else(PoisonError::into_inner)
}

fn hold_at(db_path: &str, account: AccountUuid, now: Instant) -> Option<HoldCause> {
    holds()
        .get(&(db_path.to_owned(), account))
        .and_then(|hold| hold.held)
        .filter(|(_, until)| now < *until)
        .map(|(cause, _)| cause)
}

fn set_hold(db_path: &str, account: AccountUuid, cause: HoldCause, now: Instant) {
    holds()
        .entry((db_path.to_owned(), account))
        .or_default()
        .set(cause, now);
}

fn record_invalid(db_path: &str, account: AccountUuid, now: Instant) {
    let mut holds = holds();
    let hold = holds.entry((db_path.to_owned(), account)).or_default();
    match hold.invalid_backoff.record_failure(&INVALID_BACKOFF, now) {
        RetryAction::RetryAt(deadline) => {
            hold.held = None;
            hold.not_before = Some(deadline);
        }
        RetryAction::Exhausted => {
            // Exhaustion already reset the count, so set() will keep the deadline.
            hold.not_before = None;
            hold.set(HoldCause::IncompatibleServer, now);
        }
    }
}

/// Skips `account` until `now + delay`, the delay the service named.
fn set_not_before(db_path: &str, account: AccountUuid, now: Instant, delay: Duration) {
    holds()
        .entry((db_path.to_owned(), account))
        .or_default()
        .not_before = Some(now + delay);
}

/// Whether the account's retry deadline is still to come.
fn waiting_at(db_path: &str, account: AccountUuid, now: Instant) -> bool {
    holds()
        .get(&(db_path.to_owned(), account))
        .and_then(|hold| hold.not_before)
        .is_some_and(|until| now < until)
}

/// Drops every hold and wait of the wallet at `db_path`: forgetting its
/// private ledger removes the evidence and companions they were held over, so
/// the next private run starts each account afresh. It also lets the next
/// sync run recovery at the current block.
pub(crate) fn clear_holds(db_path: &str) {
    holds().retain(|(path, _), _| path != db_path);
    clear_recovery_tip(db_path);
}

/// The server selection is process-wide. Let affected wallets retry at the
/// same tip, preserving unrelated evidence holds and service waits.
pub(crate) fn clear_incompatible_server_holds() {
    let mut tips = recovery_tips();
    holds().retain(|(path, _), hold| {
        if hold.invalid_backoff.has_failures()
            || matches!(hold.held, Some((HoldCause::IncompatibleServer, _)))
        {
            tips.remove(path);
            return false;
        }
        true
    });
}

/// The chain tip of each wallet's last recovery run in this process.
static RECOVERY_TIPS: LazyLock<Mutex<HashMap<String, u64>>> = LazyLock::new(Default::default);

fn recovery_tips() -> MutexGuard<'static, HashMap<String, u64>> {
    RECOVERY_TIPS.lock().unwrap_or_else(PoisonError::into_inner)
}

/// A new block permits every account to run. At the same block, only an
/// expired service wait or invalid-pass backoff permits another pass.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum RecoverySchedule {
    Block,
    ServiceWait,
}

pub(crate) fn recovery_schedule(db_path: &str, tip: u64) -> Option<RecoverySchedule> {
    if recovery_tips().get(db_path).is_none_or(|&last| tip > last) {
        Some(RecoverySchedule::Block)
    } else if service_retry_due(db_path) {
        Some(RecoverySchedule::ServiceWait)
    } else {
        None
    }
}

#[cfg(test)]
pub(crate) fn recovery_due(db_path: &str, tip: u64) -> bool {
    recovery_schedule(db_path, tip).is_some()
}

/// Whether a retry deadline has expired for an account that is not held.
/// Read by the app's tip poll so catch-up does not need another block.
pub(crate) fn service_retry_due(db_path: &str) -> bool {
    retry_delay_ms(db_path, Instant::now()) == Some(0)
}

/// Earliest eligible retry on the same monotonic clock as the pass. Round up
/// so a millisecond timer cannot consume its one wake-up before the deadline.
pub(crate) fn retry_delay_ms(db_path: &str, now: Instant) -> Option<u32> {
    holds()
        .iter()
        .filter(|((path, _), hold)| {
            path == db_path && hold.held.is_none_or(|(_, until)| now >= until)
        })
        .filter_map(|(_, hold)| hold.not_before)
        .min()
        .map(|deadline| {
            let nanos = deadline.saturating_duration_since(now).as_nanos();
            u32::try_from(nanos.div_ceil(1_000_000)).unwrap_or(u32::MAX)
        })
}

/// Takes an account's expired retry deadline exactly once. Accounts with
/// no deadline must not gain a pass from another account's service retry.
fn take_service_retry(db_path: &str, account: AccountUuid, now: Instant) -> bool {
    let mut holds = holds();
    let Some(hold) = holds.get_mut(&(db_path.to_owned(), account)) else {
        return false;
    };
    if hold.not_before.is_some_and(|until| now >= until) {
        hold.not_before = None;
        true
    } else {
        false
    }
}

/// Records that the wallet at `db_path` ran recovery at chain tip `tip`.
pub(crate) fn recovery_ran(db_path: &str, tip: u64) {
    recovery_tips().insert(db_path.to_owned(), tip);
}

/// Lets the next sync of the wallet at `db_path` run recovery at the current
/// tip: a settings change is something the service sees anyway.
pub(crate) fn clear_recovery_tip(db_path: &str) {
    recovery_tips().remove(db_path);
}

/// A lower birthday changes the historical evidence for this account.
pub(super) fn history_expanded(path: &str, account: AccountUuid) {
    clear_recovery_tip(path);
    if let Some(hold) = holds().get_mut(&(path.to_owned(), account)) {
        if matches!(
            hold.held,
            Some((HoldCause::MissingHistory | HoldCause::LegacyDiscrepancy, _))
        ) {
            hold.held = None;
        }
    }
}

/// The order a run visits `accounts` in: `first`, when it is one of them,
/// then the rest from the wallet's cursor. The cursor advances one account
/// per run, so a run its budget cuts short does not always leave out the same
/// accounts.
fn visiting_order(
    db_path: &str,
    accounts: Vec<AccountUuid>,
    first: Option<AccountUuid>,
) -> Vec<AccountUuid> {
    let first = first.filter(|first| accounts.contains(first));
    let mut rest: Vec<_> = accounts
        .into_iter()
        .filter(|account| Some(*account) != first)
        .collect();
    if !rest.is_empty() {
        let mut cursors = CURSORS.lock().unwrap_or_else(PoisonError::into_inner);
        let cursor = cursors.entry(db_path.to_owned()).or_default();
        let start = *cursor % rest.len();
        rest.rotate_left(start);
        *cursor = cursor.wrapping_add(1);
    }
    first.into_iter().chain(rest).collect()
}

enum AccountOutcome {
    /// The account's pass ended. Public service waits are recorded as soon
    /// as the source answers, independently of the content-aware plan.
    Done,
    /// A failure, a rejection, or a withdrawal ended the account's passes for
    /// this run; it is not offered for promotion.
    Skipped,
    /// A time slice ended between commits. Resume without promotion or warning.
    Deferred,
    Stop(RunOutcome),
}

/// Runs private recovery for every account under `policy`, then offers each
/// recovered candidate account for promotion.
///
/// Runs only when the captured mode is `PrivateRequired`. A `Public` durable
/// policy is first raised behind the policy fence, but only while [`may_raise`] holds for the wallet at
/// `db_path`: an unconfirmed preference or a concurrent toggle-off raises
/// nothing. `active` gets the next free slot if still pending. `clock` measures
/// the budgets and holds. Holds the wallet write lock for each commit of a
/// settlement, its acknowledgment, and each promotion, never across a source
/// call or a wait. A foreground wallet write, such as a send, waits for at
/// most one commit.
#[allow(clippy::too_many_arguments)]
pub(crate) async fn run<S: RecoverySource>(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    policy: EnhancementPolicy,
    source: &S,
    active: &(dyn Fn() -> Option<AccountUuid> + Sync),
    schedule: RecoverySchedule,
    on_active_updated: &(dyn Fn() + Sync),
    clock: fn() -> Instant,
    should_exit: &(dyn Fn() -> bool + Sync),
) -> Result<RunOutcome, SyncError> {
    if policy.transparent_mode() == TransparentLedgerMode::Public {
        return Ok(RunOutcome::NotEnabled);
    }
    policy.configure_db(db);
    if policy.transparent_mode() == TransparentLedgerMode::PrivateRequired
        && raise_to_required(db, db_path, || may_raise(db_path, network)).await?
    {
        log::info!("transparent policy: applied PrivateRequired");
    }
    let durable = db.applied_transparent_policy().map_err(db_error)?.mode;
    if durable == TransparentLedgerMode::Public {
        return Ok(RunOutcome::NotEnabled);
    }
    let deadline = clock() + RUN_BUDGET;
    let accounts = db.get_account_ids().map_err(db_error)?;
    // Deleted accounts must not leave a deadline that restarts every poll.
    holds().retain(|(path, account), _| path != db_path || accounts.contains(account));
    let mut priority = active();
    let accounts = visiting_order(db_path, accounts, priority);
    let server = crate::wallet::pir_config::process_selection().generation();
    let failed =
        |account| super::payment_checks::Payment::Transparent.failed(db_path, account, server);
    // Keep the existing single wallet connection. Only source retrieval
    // releases this lock, so settlements and promotions cannot interleave.
    let stopped = AtomicBool::new(false);
    let exit = || stopped.load(Ordering::Relaxed) || should_exit();
    let run = AsyncMutex::new(Run {
        db,
        db_path,
        source,
        publication: (accounts.len() > 1).then(Publication::new),
        qualify: source.trusted() && durable == TransparentLedgerMode::PrivateRequired,
        clock,
        should_exit: &exit,
        stats: RunStats::default(),
    });
    let mut remaining: HashSet<_> = accounts.iter().copied().collect();
    let mut queue = accounts.into_iter();
    let mut pending = FuturesUnordered::new();
    loop {
        if !should_exit() && clock() < deadline {
            // Only reorder undispatched accounts. Leave both in-flight passes
            // and the relative order of the remaining accounts intact.
            let selected = active();
            if selected != priority {
                priority = selected;
                let waiting = queue.as_mut_slice();
                if let Some(i) = waiting.iter().position(|id| Some(*id) == selected) {
                    waiting[..=i].rotate_right(1);
                }
            }
            for account in queue.by_ref().take(2 - pending.len()) {
                pending.push(Run::visit(&run, account, schedule, deadline));
            }
        }
        let Some((account, result)) = pending.next().await else {
            return Ok(if should_exit() {
                RunOutcome::Exited
            } else {
                RunOutcome::Finished(run.lock().await.stats)
            });
        };
        match result {
            Ok(AccountOutcome::Stop(outcome)) => {
                if outcome == RunOutcome::SourceUnavailable {
                    for &missed in &remaining {
                        failed(missed);
                    }
                }
                // Signal the peer and drain it before releasing the sync guard.
                stopped.store(true, Ordering::Relaxed);
                while pending.next().await.is_some() {}
                return Ok(outcome);
            }
            Err(error) => {
                failed(account);
                stopped.store(true, Ordering::Relaxed);
                while pending.next().await.is_some() {}
                return Err(error);
            }
            Ok(outcome) => {
                remaining.remove(&account);
                if matches!(outcome, AccountOutcome::Skipped) {
                    failed(account);
                }
                // The normal final refresh covers the last (or only) account.
                if !remaining.is_empty()
                    && matches!(outcome, AccountOutcome::Done | AccountOutcome::Skipped)
                    && !should_exit()
                    && active() == Some(account)
                {
                    on_active_updated();
                }
            }
        }
    }
}

/// One run's fixed inputs and running totals.
struct Run<'a, S> {
    db: &'a mut WalletDatabase,
    db_path: &'a str,
    source: &'a S,
    publication: Option<std::sync::Arc<Publication>>,
    /// Commits are qualified as they are applied.
    qualify: bool,
    clock: fn() -> Instant,
    should_exit: &'a (dyn Fn() -> bool + Sync),
    stats: RunStats,
}

impl<S: RecoverySource> Run<'_, S> {
    async fn visit(
        shared: &AsyncMutex<Self>,
        account: AccountUuid,
        schedule: RecoverySchedule,
        deadline: Instant,
    ) -> (AccountUuid, Result<AccountOutcome, SyncError>) {
        let result = async {
            let mut run = shared.lock().await;
            if (run.should_exit)() {
                return Ok(AccountOutcome::Stop(RunOutcome::Exited));
            }
            let now = (run.clock)();
            if now >= deadline {
                return Ok(AccountOutcome::Deferred);
            }
            let service_retry = take_service_retry(run.db_path, account, now);
            if run.skip(account, now)?
                || (schedule == RecoverySchedule::ServiceWait && !service_retry)
            {
                return Ok(AccountOutcome::Deferred);
            }
            drop(run);
            let outcome =
                Self::recover_account(shared, account, (now + ACCOUNT_BUDGET).min(deadline))
                    .await?;
            let mut run = shared.lock().await;
            // Restore an interrupted retry without shortening a new service wait.
            if service_retry
                && matches!(
                    outcome,
                    AccountOutcome::Deferred | AccountOutcome::Stop(RunOutcome::Exited)
                )
            {
                holds()
                    .entry((run.db_path.to_owned(), account))
                    .or_default()
                    .not_before
                    .get_or_insert(now);
            }
            if !matches!(outcome, AccountOutcome::Stop(_)) {
                run.stats.accounts += 1;
                if matches!(outcome, AccountOutcome::Done) && run.promote(account)? {
                    run.stats.promoted += 1;
                }
            }
            Ok(outcome)
        }
        .await;
        (account, result)
    }

    /// Whether `account` is skipped in this run without a source call,
    /// counting why.
    fn skip(&mut self, account: AccountUuid, now: Instant) -> Result<bool, SyncError> {
        if let Some(cause) = hold_at(self.db_path, account, now) {
            log::info!("transparent ledger: skipping a held account ({cause:?})");
            self.stats.held += 1;
            return Ok(true);
        }
        if waiting_at(self.db_path, account, now) {
            self.stats.waiting += 1;
            return Ok(true);
        }
        // A quarantined account accepts no commit, so a pass would only cost
        // traffic. Only a private snapshot reports quarantine.
        if quarantined(self.db, account)? {
            self.stats.quarantined += 1;
            return Ok(true);
        }
        Ok(false)
    }

    /// Recovers `account` in one counted pass, retried from a fresh watch set
    /// on stale commits or once for a verified historical gap, until `deadline`. The adapter's
    /// [`PassPlan`] names each next step; the coordinator holds the account
    /// and stops the run.
    async fn recover_account(
        shared: &AsyncMutex<Self>,
        account: AccountUuid,
        deadline: Instant,
    ) -> Result<AccountOutcome, SyncError> {
        let mut run = shared.lock().await;
        let source = run.source;
        let mut publication = run.publication.clone();
        let Some(watch) = watch_set(run.db, account)? else {
            return Ok(AccountOutcome::Done);
        };
        let (clock, should_exit) = (run.clock, run.should_exit);
        let pass_exit = move || should_exit() || clock() >= deadline;
        let mut floor = if run.qualify {
            run.source.historical_start(account)?
        } else {
            None
        };
        let mut extended = false;
        let mut plan = PassPlan::new(watch, LIMITS);
        if let Step::Done(_) = plan.first() {
            return Ok(AccountOutcome::Done);
        }
        loop {
            if should_exit() {
                return Ok(AccountOutcome::Stop(RunOutcome::Exited));
            }
            // The plan keys its watch set by the PIR protocol's block hash;
            // sources take the wallet's, which has the same bytes.
            let mut watch = plan
                .watch()
                .clone()
                .map_block_hash(|hash| zcash_primitives::block::BlockHash(hash.0));
            if let Some(height) = floor {
                for address in &mut watch.addresses {
                    address.required_from = address.required_from.min(height.into());
                }
            }
            let initial = publication.take();
            let request = SourceRequest {
                publication: initial.as_ref(),
                account,
                watch: &watch,
                should_exit: &pass_exit,
            };
            drop(run);
            let answer = tokio::time::timeout(PASS_BACKSTOP, source.recover(request)).await;
            run = shared.lock().await;
            // An answer that raced cancellation is discarded whole.
            if should_exit() {
                return Ok(AccountOutcome::Stop(RunOutcome::Exited));
            }
            // Only consecutive invalid passes count. Cancellation discards
            // the attempt and leaves the previous result intact.
            if !matches!(
                answer,
                Ok(Err(SourceError::Invalid
                    | SourceError::IncompatibleServer
                    | SourceError::Cancelled))
            ) {
                if let Some(hold) = holds().get_mut(&(run.db_path.to_owned(), account)) {
                    hold.invalid_backoff.reset();
                }
            }
            let report = match answer {
                Ok(Ok(report)) => report,
                Ok(Err(SourceError::Unavailable)) => {
                    return Ok(AccountOutcome::Stop(RunOutcome::SourceUnavailable));
                }
                Ok(Err(SourceError::IncompatibleServer)) => {
                    set_hold(run.db_path, account, HoldCause::IncompatibleServer, clock());
                    return Ok(AccountOutcome::Skipped);
                }
                Ok(Err(SourceError::Invalid)) => {
                    record_invalid(run.db_path, account, clock());
                    return Ok(AccountOutcome::Skipped);
                }
                Ok(Err(SourceError::Failed)) => {
                    log::warn!("transparent ledger: source call failed");
                    return Ok(AccountOutcome::Skipped);
                }
                Ok(Err(SourceError::Cancelled)) => {
                    log::info!("transparent ledger: account budget spent");
                    return Ok(AccountOutcome::Done);
                }
                Err(_) => {
                    log::warn!("transparent ledger: source call passed its backstop");
                    return Ok(AccountOutcome::Skipped);
                }
            };
            // Content-aware `report.retry()` deliberately stalls failed
            // entries. It must not remove the publication/capacity wait the
            // service requested, including when settlement holds the account.
            if let Retry::After(delay) = report.progress.retry() {
                set_not_before(run.db_path, account, clock(), delay);
            }
            if report.state == BatchState::Pending {
                log::info!(
                    "transparent ledger: source batch pending ({:?})",
                    report.retry()
                );
            }
            let target = plan
                .watch()
                .target
                .map_or(0, |target| u32::from(target.height));
            // Settled whatever the pass reported: nothing is held unless it
            // was `Ready`.
            let settled = run.apply(account, &pass_exit).await;
            match &settled {
                Ok(Some(_)) => {
                    let behind = report.progress.behind(u64::from(target));
                    if behind > 0 {
                        log::info!("transparent ledger: publication {behind} blocks behind");
                    }
                }
                Err(failure) if failure.action() == ApplyAction::Refresh => {
                    if let Some(shared) = &run.publication {
                        shared.retire();
                    }
                    run.stats.stale_retries += 1;
                }
                _ => {}
            }
            let Some(fresh) = watch_set(run.db, account)? else {
                return Ok(AccountOutcome::Done);
            };
            match plan.next(&report, &settled, fresh) {
                // Even a stale commit cannot bypass a public service wait.
                // A later run starts from the fresh watch set.
                Step::Pass | Step::Refresh => {
                    if matches!(report.progress.retry(), Retry::After(_)) {
                        return Ok(AccountOutcome::Done);
                    }
                }
                Step::Hold(cause) => {
                    let cause = match cause {
                        PlanHold::Withdrawn(cause) => {
                            log::warn!(
                                "transparent ledger: publication withdrawn ({cause:?}); \
                                 holding the account"
                            );
                            HoldCause::Withdrawn(cause)
                        }
                        // Only trusted commits withdraw the retired
                        // revisions' evidence, so nothing was applied or
                        // acknowledged, and the source reports them again.
                        PlanHold::Unreconciled => {
                            log::warn!(
                                "transparent ledger: retired revisions need trusted \
                                 reconciliation; holding the account"
                            );
                            HoldCause::Unreconciled
                        }
                        // Everything else the pass read settled; the entry is
                        // no longer asked for.
                        PlanHold::FailedEntries => {
                            log::warn!(
                                "transparent ledger: a directory entry failed three times; \
                                 holding the account"
                            );
                            HoldCause::FailedEntries
                        }
                    };
                    set_hold(run.db_path, account, cause, clock());
                    return Ok(AccountOutcome::Skipped);
                }
                // Logs carry the error's message, which names only its kind:
                // nested errors can quote wallet history.
                Step::Skip => {
                    match &settled {
                        // Stopped between commits: what applied stays, and
                        // the next pass replays the rest. Neither a hold nor
                        // a stall.
                        Err(failure) if failure.action() == ApplyAction::Interrupted => {
                            if should_exit() {
                                return Ok(AccountOutcome::Stop(RunOutcome::Exited));
                            }
                            log::info!(
                                "transparent ledger: account budget spent while settling; \
                                 the next run continues"
                            );
                            return Ok(AccountOutcome::Deferred);
                        }
                        Ok(_) => log::warn!(
                            "transparent ledger: nothing to settle; skipping the account"
                        ),
                        Err(failure) if failure.action() == ApplyAction::Refresh => log::warn!(
                            "transparent ledger: commits stayed stale; retrying next run"
                        ),
                        Err(failure) => log::warn!(
                            "transparent ledger: {}; skipping the account",
                            failure.error
                        ),
                    }
                    return Ok(AccountOutcome::Skipped);
                }
                // The policy no longer permits this run's recovery, or
                // changed since it was captured: a later run decides afresh.
                Step::Stop(StopCause::NotEnabled | StopCause::PolicyChanged) => {
                    return Ok(AccountOutcome::Stop(RunOutcome::NotEnabled))
                }
                // Only a failed settlement fails.
                Step::Fail => {
                    return Err(SyncError::db(match settled {
                        Err(failure) => format!("transparent ledger: {}", failure.error),
                        Ok(_) => "transparent ledger: settlement failed".to_owned(),
                    }))
                }
                Step::Done(Some(Retry::Complete | Retry::Stalled))
                    if run.qualify && matches!(settled, Ok(Some(_))) =>
                {
                    let Some(shard) = run.source.birthday_shard(account) else {
                        return Ok(AccountOutcome::Done);
                    };
                    let Some(start) = watch
                        .addresses
                        .iter()
                        .map(|a| u32::from(a.required_from))
                        .min()
                    else {
                        return Ok(AccountOutcome::Done);
                    };
                    match history::decide(run.db, run.db_path, account, shard, start, extended)? {
                        history::Action::None => return Ok(AccountOutcome::Done),
                        history::Action::Extend(height) => {
                            // A single new watch range under the original account
                            // deadline. No retry on delay, stale data or cancellation.
                            floor = Some(height);
                            extended = true;
                        }
                        history::Action::Queued => return Ok(AccountOutcome::Deferred),
                        history::Action::Stalled => {
                            set_hold(run.db_path, account, HoldCause::MissingHistory, clock());
                            return Ok(AccountOutcome::Skipped);
                        }
                    }
                }
                Step::Done(_) => return Ok(AccountOutcome::Done),
            }
        }
    }

    /// Has the source settle `account`'s `Ready` batch, trusted exactly when
    /// the run qualifies, until `should_exit` stops it between commits, and
    /// counts the commits that applied, the committed prefix of a refused or
    /// interrupted batch included.
    async fn apply(
        &mut self,
        account: AccountUuid,
        should_exit: &(dyn Fn() -> bool + Sync),
    ) -> Result<Option<Applied>, ApplyFailure> {
        let trust = if self.qualify {
            Trust::Trusted
        } else {
            Trust::Observed
        };
        let settled = self
            .source
            .apply(account, self.db, trust, should_exit)
            .await;
        let stats = match &settled {
            Ok(None) => return settled,
            Ok(Some(applied)) => applied.stats,
            Err(failure) => failure.stats,
        };
        self.stats.commits += stats.applied;
        self.stats.qualified += stats.qualified;
        settled
    }

    /// Offers a recovered candidate account for promotion. Returns whether it
    /// was promoted by this call. A blocked promotion changes nothing and is
    /// retried after a later run, except that legacy evidence the ledger
    /// cannot explain holds the account.
    fn promote(&mut self, account: AccountUuid) -> Result<bool, SyncError> {
        match watch_set(self.db, account)? {
            Some(watch) if watch.lifecycle == AccountLifecycle::Candidate => {}
            _ => return Ok(false),
        }
        let db = &mut *self.db;
        let promoted = with_wallet_db_write_lock("sync_engine.transparent_ledger.promote", || {
            db.activate_transparent_ledger(account)
        });
        match promoted {
            Ok(()) => Ok(true),
            // Blocker kinds name no address or outpoint.
            Err(SqliteClientError::TransparentActivationBlocked(blockers)) => {
                log::info!("transparent ledger: promotion blocked ({blockers:?})");
                if blockers.contains(&RecoveryBlocker::LegacyDiscrepancy) {
                    log::warn!(
                        "transparent ledger: legacy evidence disagrees; holding the account"
                    );
                    set_hold(
                        self.db_path,
                        account,
                        HoldCause::LegacyDiscrepancy,
                        (self.clock)(),
                    );
                }
                Ok(false)
            }
            Err(SqliteClientError::TransparentRecoveryNotEnabled)
            | Err(SqliteClientError::AccountUnknown) => Ok(false),
            Err(error) => Err(db_error(error)),
        }
    }
}

/// Whether `account` is quarantined, from its private snapshot.
fn quarantined(db: &WalletDatabase, account: AccountUuid) -> Result<bool, SyncError> {
    match db.transparent_ledger_snapshot(account, crate::wallet::confirmations_policy()) {
        Ok(snapshot) => Ok(snapshot
            .blockers
            .contains(&RecoveryBlocker::RecoverySuspended)),
        // Its first pass finds a deleted account gone.
        Err(SqliteClientError::AccountUnknown) => Ok(false),
        Err(error) => Err(db_error(error)),
    }
}

/// The account's watch set, or `None` once the account is gone.
fn watch_set(
    db: &WalletDatabase,
    account: AccountUuid,
) -> Result<Option<TransparentAddressWatchSet<AccountUuid>>, SyncError> {
    match db.transparent_watch_set(account) {
        Ok(watch) => Ok(Some(watch)),
        Err(SqliteClientError::AccountUnknown) => Ok(None),
        Err(error) => Err(db_error(error)),
    }
}

fn db_error(error: SqliteClientError) -> SyncError {
    SyncError::db(format!("transparent ledger: {error}"))
}
