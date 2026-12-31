//! Private discovery of an account's post-quantum transparent receipts.
//!
//! Public discovery sends every post-quantum address to lightwalletd's index,
//! so the wallet library refuses it under `PrivateRequired`. [`discover`]
//! instead retrieves the receipts from the transparent PIR service, over the
//! same routed transport and selected server as private transparent recovery.
//! There is no fall back to the index: a pass that cannot finish says why
//! ([`Stop`]), and the caller tries again later.
//!
//! Only a pass that covered every watched key through the wallet's tip changes
//! the wallet, in one library transaction that checks the policy, the account
//! and the chain again, and only while the server and route it asked are still
//! selected. Everything retrieved before that stays in the account's store
//! (`pq_store`), so a discovery cut short resumes.
//!
//! A pass runs through [`run_detached`], on a thread and runtime of its own,
//! and stops at its deadline or while [`set_paused`] holds. A pass abandoned
//! past [`CANCEL_GRACE`] keeps the account's turn until it returns, so no other
//! pass shares its store and deleting that waits for it ([`hold_turns`]). Its
//! wallet handle refuses to commit, and it creates no store.
//!
//! Logs carry outcome and variant names, never keys, addresses or adapter
//! text.
//!
//! [`CANCEL_GRACE`]: crate::wallet::bounded_runtime::CANCEL_GRACE

use std::collections::HashMap;
use std::fmt;
use std::ops::Range;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, LazyLock, Mutex, PoisonError};
use std::time::{Duration, Instant};

use zakura_pir_client::transparent::engine_store::SqliteStore;
use zakura_pir_client::transparent::{
    sync_pq_transparent_account_private, PassError, PqPirIncompleteReason, PqPirRecoveryLimits,
    PqPirSource, PqPirSyncOutcome, PqPirWaitReason, RecoveryError, TransparentPirHttp,
};
use zakura_pir_protocol::transparent::filter::{BlockHash, MAINNET_GENESIS_DISPLAY};
use zakura_pq_keys::PqKeyIndex;
use zcash_client_backend::data_api::transparent_ledger::{
    TransparentLedgerMode, TransparentLedgerRead,
};
use zcash_client_sqlite::AccountUuid;

use super::pir::{
    origin_for, source_origin, MAX_PRIVATE_BYTES, MAX_QUERIES, MAX_RESPONSE_BYTES, MAX_SHARDS,
};
use super::{policy::raise_to_required, pq_store, SourceError};
use crate::wallet::bounded_runtime::{run_detached, Detached};
use crate::wallet::db::{
    open_existing_wallet_db_committing_until, WalletDatabase, WALLET_DB_BUSY_TIMEOUT,
};
use crate::wallet::network::WalletNetwork;
use crate::wallet::pir_config::{health, PirProduct};
use crate::wallet::sync_engine::enhancement::{
    may_raise, transparent_ledger_mode_for, RoutedExchange,
};
use crate::wallet::sync_engine::watch_for_exit;

/// Set while account deletion or a reset drains discovery, and while turning
/// Private queries off lowers the policy. Dart holds it throughout, so a
/// discovery that starts late stops as well.
static PAUSED: AtomicBool = AtomicBool::new(false);

pub(crate) fn set_paused(paused: bool) {
    PAUSED.store(paused, Ordering::SeqCst);
}

/// When a [`discover`] that may run until `until` has to stop.
pub(crate) fn stops_at(until: Instant) -> impl Fn() -> bool + Copy + Send + Sync + 'static {
    move || {
        Instant::now() >= until
            || PAUSED.load(Ordering::SeqCst)
            || crate::wallet::sync::proposal_locks::is_shutting_down()
    }
}

/// What a finished discovery found.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Found {
    /// Every watched key was read through the wallet's tip.
    Complete,
    /// The signer must provide these keys first.
    Provision(Range<PqKeyIndex>),
}

/// Why discovery ended without an answer. The text reaches Dart, which tells
/// the cases apart by it (`private_retrieval.dart`), so neither changes alone.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Stop {
    /// The service has not reached the wallet's tip or is busy, another writer
    /// holds the wallet database, or discovery was stopped with more to
    /// retrieve. What was retrieved is kept.
    Pending,
    /// The wallet has not scanned its own tip yet. A caller catches up first,
    /// as after any other tip race.
    Unscanned,
    /// The service speaks a protocol this build does not.
    Incompatible,
    /// No service is selected, reachable or serving.
    Unavailable,
    /// Anything else, a reply that failed verification included.
    Failed,
}

impl fmt::Display for Stop {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Pending => "private post-quantum discovery is still catching up",
            Self::Unscanned => {
                "private post-quantum discovery: wallet scan changed during discovery"
            }
            Self::Incompatible => "private post-quantum discovery failed: incompatible server",
            Self::Unavailable => "private post-quantum discovery failed: server unavailable",
            Self::Failed => "private post-quantum discovery failed",
        })
    }
}

/// Whether discovery for the wallet behind `db` must stay private: this build
/// selects private recovery, or the wallet durably requires it. Either alone
/// makes the library refuse public discovery.
pub(crate) fn required(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
) -> Result<bool, String> {
    Ok(
        transparent_ledger_mode_for(db_path, network) == TransparentLedgerMode::PrivateRequired
            || durable_mode(db)? == TransparentLedgerMode::PrivateRequired,
    )
}

fn durable_mode(db: &WalletDatabase) -> Result<TransparentLedgerMode, String> {
    db.applied_transparent_policy()
        .map(|applied| applied.mode)
        .map_err(|error| error.to_string())
}

/// Reads `account`'s watched post-quantum keys through the wallet's tip, in as
/// many passes as the budgets take, unless `should_exit` holds first.
///
/// It never waits for the service: one that is behind or failing ends it at
/// once, and Dart asks again later without holding up account deletion.
///
/// A wallet this build selects private recovery for, but whose durable policy
/// is still weaker, is raised first, as the coordinator does. A stopped
/// discovery never raises it: turning Private queries off lowers the policy
/// before the live setting changes, and must not find it raised again.
pub(crate) async fn discover(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    should_exit: impl Fn() -> bool + Copy + Send + Sync + 'static,
) -> Result<Found, Stop> {
    if durable_mode(db).map_err(|_| Stop::Failed)? != TransparentLedgerMode::PrivateRequired {
        if should_exit() {
            return Err(Stop::Pending);
        }
        let may_raise = || !should_exit() && may_raise(db_path, network);
        raise_to_required(db, db_path, may_raise)
            .await
            .map_err(|_| Stop::Failed)?;
        // Turned off meanwhile: a pass would only leave a store behind.
        if durable_mode(db).map_err(|_| Stop::Failed)? != TransparentLedgerMode::PrivateRequired {
            return Err(if should_exit() {
                Stop::Pending
            } else {
                Stop::Failed
            });
        }
    }
    let mut turn = tokio::select! {
        biased;
        _ = watch_for_exit(&should_exit) => return Err(Stop::Pending),
        turn = turn(db_path, account) => turn,
    };
    let mut reset = false;
    loop {
        let (returned, passed) = pass(turn, db_path, network, account, should_exit).await?;
        turn = returned;
        match passed {
            Passed::Found(found) => return Ok(found),
            Passed::Again => {}
            // The pass deleted the store; one that is refused again has some
            // other fault.
            Passed::Reset if !reset => reset = true,
            Passed::Reset => return Err(Stop::Failed),
        }
    }
}

pub(super) type Turn = tokio::sync::OwnedMutexGuard<()>;

type Turns = HashMap<(String, AccountUuid), Arc<tokio::sync::Mutex<()>>>;
static TURNS: LazyLock<Mutex<Turns>> = LazyLock::new(Default::default);

/// One pass at a time uses an account's store, whether Receive, an account
/// switch or a completed sync asked for it.
async fn turn(db_path: &str, account: AccountUuid) -> Turn {
    let lock = TURNS
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .entry((db_path.to_owned(), account))
        .or_default()
        .clone();
    lock.lock_owned().await
}

/// Takes the turn of `account`, or of every account, so that its store can be
/// deleted. Waits at most `wait` in all for passes still running; the turn of
/// one that runs on is left out.
pub(super) fn hold_turns(db_path: &str, account: Option<AccountUuid>, wait: Duration) -> Vec<Turn> {
    let turns: Vec<_> = TURNS
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .iter()
        .filter(|((path, id), _)| path == db_path && account.is_none_or(|only| only == *id))
        .map(|(_, turn)| turn.clone())
        .collect();
    let deadline = Instant::now() + wait;
    let hold = |turn: Arc<tokio::sync::Mutex<()>>| loop {
        match turn.clone().try_lock_owned() {
            Ok(held) => return Some(held),
            Err(_) if Instant::now() >= deadline => return None,
            Err(_) => std::thread::sleep(Duration::from_millis(20)),
        }
    };
    turns.into_iter().filter_map(hold).collect()
}

/// What one pass came to, short of a failure.
enum Passed {
    Found(Found),
    /// More to retrieve now.
    Again,
    /// The store no longer continues the publication and was deleted.
    Reset,
}

/// Runs one pass against the server now selected, holding `turn` until it has
/// really returned.
async fn pass(
    turn: Turn,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    should_exit: impl Fn() -> bool + Copy + Send + Sync + 'static,
) -> Result<(Turn, Passed), Stop> {
    #[cfg(test)]
    let Some(transport) = super::pir::test_transport::get(db_path) else {
        // No test reaches the live service by accident.
        return Err(Stop::Unavailable);
    };
    // Taken before the server is read, so a move after that is noticed.
    let epoch = health::Epoch::current();
    let Some(origin) = origin_for(network, source_origin(db_path)) else {
        return Err(Stop::Unavailable);
    };
    let scope = health::Scope::product(&origin, PirProduct::Transparent);
    let cancel = Arc::new(AtomicBool::new(false));
    let stop = cancel.clone();
    let path = db_path.to_owned();
    let ran = run_detached("pq-transparent-pir", cancel, &should_exit, move |io| {
        let exit = move || stop.load(Ordering::SeqCst) || should_exit();
        let result = (|| {
            let exchange = RoutedExchange::transparent(&origin, &exit, io)
                .map_err(|_| (Stop::Failed, "transport refused the origin"))?;
            #[cfg(test)]
            let exchange = transport.attach(exchange);
            let http = TransparentPirHttp::new(exchange, MAX_RESPONSE_BYTES);
            retrieve(&path, network, account, &origin, epoch, http, exit.clone())
        })();
        (turn, result, exit())
    })
    .await;
    let (turn, result, exiting) = match ran {
        Detached::Returned(ran) => ran,
        Detached::Abandoned => return Err(Stop::Pending),
        Detached::NotStarted | Detached::Panicked => {
            log::error!("private post-quantum discovery: pass did not run");
            return Err(Stop::Failed);
        }
    };
    match result {
        // Requests refused while stopping say nothing about the service.
        Err(_) if exiting => Err(Stop::Pending),
        // Nor do requests or a commit refused because the app moved to another
        // server or route meanwhile. The next pass uses that one.
        Err(_) if epoch != health::Epoch::current() => Ok((turn, Passed::Again)),
        Err((stop, name)) => {
            log::warn!("private post-quantum discovery: pass failed ({name})");
            if let Some(scope) = scope.filter(|_| stop == Stop::Incompatible) {
                scope.report(health::Outcome::Incompatible);
            }
            Err(stop)
        }
        Ok(outcome) => Ok((turn, interpret(outcome, scope)?)),
    }
}

fn interpret(outcome: PqPirSyncOutcome, scope: Option<health::Scope>) -> Result<Passed, Stop> {
    let (name, passed) = match outcome {
        PqPirSyncOutcome::Complete(_) => {
            if let Some(scope) = scope {
                scope.report(health::Outcome::Success);
            }
            ("complete", Ok(Passed::Found(Found::Complete)))
        }
        PqPirSyncOutcome::Provision(range) => {
            ("needs keys", Ok(Passed::Found(Found::Provision(range))))
        }
        PqPirSyncOutcome::More { reason, .. } => match reason {
            PqPirIncompleteReason::QueryBudget
            | PqPirIncompleteReason::ByteBudget
            | PqPirIncompleteReason::PendingLimit => ("budget reached", Ok(Passed::Again)),
            PqPirIncompleteReason::Overloaded { .. } => {
                // As transparent recovery, which asks the same service, does.
                if let Some(scope) = scope {
                    scope.report(health::Outcome::Refused);
                }
                ("overloaded", Err(Stop::Pending))
            }
            PqPirIncompleteReason::StaleRevision { .. } => ("stale revision", Err(Stop::Pending)),
            PqPirIncompleteReason::ContentFailed { .. } => ("failed entries", Err(Stop::Pending)),
        },
        // Retrying cannot help until a new publication replaces the entry.
        PqPirSyncOutcome::ContentHeld { .. } => ("entries held", Err(Stop::Failed)),
        PqPirSyncOutcome::Wait { reason, .. } => match reason {
            PqPirWaitReason::TipBlockUnknown { .. } => ("tip not scanned", Err(Stop::Unscanned)),
            // Normal for the seconds after each block, so it is not reported
            // against the server. Transparent recovery reports real lag.
            PqPirWaitReason::PublicationBehind { .. } => ("publication behind", Err(Stop::Pending)),
            PqPirWaitReason::ChainChanged | PqPirWaitReason::ChainUnknown { .. } => {
                ("chain changed", Err(Stop::Pending))
            }
        },
        PqPirSyncOutcome::ResetRequired { .. } => ("store reset", Ok(Passed::Reset)),
    };
    log::info!("private post-quantum discovery: {name}");
    passed
}

/// One library pass over `account`'s store, whose answer the wallet takes only
/// while `epoch` is current. A store the library says cannot continue the
/// publication is deleted.
fn retrieve(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    origin: &str,
    epoch: health::Epoch,
    mut http: TransparentPirHttp<RoutedExchange<'_>>,
    exit: impl Fn() -> bool + Clone + Send + 'static,
) -> Result<PqPirSyncOutcome, (Stop, &'static str)> {
    let refuse = {
        let exit = exit.clone();
        move || exit() || epoch != health::Epoch::current()
    };
    let mut db =
        open_existing_wallet_db_committing_until(db_path, network, WALLET_DB_BUSY_TIMEOUT, refuse)
            .map_err(|error| local(error, "wallet unreadable"))?;
    // The library recovers privately only through a private handle over a
    // private policy. This handle asks nothing of the public index.
    db.set_transparent_ledger_mode(TransparentLedgerMode::PrivateRequired);
    let unusable = |error| local(error, "store unusable");
    let name = account.expose_uuid().to_string();
    let open = || {
        // A deletion that stopped waiting for this pass has already been here.
        if exit() {
            return Err((Stop::Pending, "stopped"));
        }
        let path = pq_store::prepare(db_path, &name, origin).map_err(unusable)?;
        SqliteStore::open(path).map_err(|error| local(error, "store unusable"))
    };
    // A damaged store, or one of another build's version, costs only another
    // retrieval. Kept, it would fail every pass.
    let mut store = open().or_else(|error| {
        if error.0 == Stop::Pending {
            return Err(error);
        }
        pq_store::remove_account(db_path, &name).map_err(unusable)?;
        open()
    })?;
    let limits = PqPirRecoveryLimits {
        shards: MAX_SHARDS,
        queries: MAX_QUERIES,
        private_bytes: MAX_PRIVATE_BYTES,
    };
    let source = PqPirSource {
        origin,
        genesis: BlockHash::from_display_hex(MAINNET_GENESIS_DISPLAY)
            .map_err(|_| (Stop::Failed, "genesis"))?,
    };
    let result = {
        let (mut filters, mut shards) = http.split();
        sync_pq_transparent_account_private(
            &mut db,
            account,
            crate::wallet::confirmations_policy(),
            &limits,
            &source,
            &mut store,
            &mut filters,
            &mut shards,
        )
    };
    match result {
        Ok(outcome) => {
            if matches!(outcome, PqPirSyncOutcome::ResetRequired { .. }) {
                drop(store);
                pq_store::remove_account(db_path, &name).map_err(unusable)?;
            }
            Ok(outcome)
        }
        Err(error) => Err(classify(error, http.outage())),
    }
}

/// A failure in the wallet's own files. Another writer that kept a database
/// past its busy timeout says nothing about the service, and is soon done.
fn local(error: impl fmt::Display, name: &'static str) -> (Stop, &'static str) {
    if error.to_string().contains("database is locked") {
        (Stop::Pending, "database locked")
    } else {
        (Stop::Failed, name)
    }
}

/// `outage` says a request failed because the service was unreachable or not
/// serving.
pub(super) fn classify(error: RecoveryError, outage: bool) -> (Stop, &'static str) {
    match error {
        _ if outage => (Stop::Unavailable, "service unavailable"),
        RecoveryError::Invalid(message) => match SourceError::from(PassError::Invalid(message)) {
            SourceError::IncompatibleServer => (Stop::Incompatible, "incompatible server"),
            _ => (Stop::Failed, "invalid"),
        },
        RecoveryError::Failure(message) => local(message, "failure"),
        RecoveryError::PublicationChanged => (Stop::Failed, "publication changed"),
    }
}
