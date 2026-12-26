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
//! and the chain again. Everything retrieved before that stays in the
//! account's store (`pq_store`), so a discovery cut short resumes.
//!
//! A pass runs through [`run_detached`], on a thread and runtime of its own,
//! and stops at its deadline. A pass abandoned past [`CANCEL_GRACE`] keeps the
//! account's turn until it returns, so no other pass shares its store, and its
//! wallet handle refuses to commit.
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

/// Waits between passes that failed. After the last, discovery gives up.
const FAILURE_BACKOFF: [Duration; 2] = [Duration::from_secs(2), Duration::from_secs(5)];
/// How often to ask again for a publication that ends below the wallet's tip,
/// or a service that is at capacity.
const POLL: Duration = Duration::from_secs(3);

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
    /// Time ran out with more to retrieve, or before the service reached the
    /// wallet's tip. What was retrieved is kept.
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
/// many passes as it takes until `until`.
///
/// A wallet this build selects private recovery for, but whose durable policy
/// is still weaker, is raised first, as the coordinator does.
pub(crate) async fn discover(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    until: Instant,
) -> Result<Found, Stop> {
    if durable_mode(db).map_err(|_| Stop::Failed)? != TransparentLedgerMode::PrivateRequired {
        raise_to_required(db, db_path, || may_raise(db_path, network))
            .await
            .map_err(|_| Stop::Failed)?;
    }
    let mut turn = tokio::time::timeout_at(until.into(), turn(db_path, account))
        .await
        .map_err(|_| Stop::Pending)?;
    let mut failures = 0;
    let mut reset = false;
    let mut reported_behind = false;
    loop {
        // Read for every pass: the app may have moved to another server.
        let (returned, result) = match origin_for(network, source_origin(db_path)) {
            Some(origin) => pass(turn, db_path, network, account, origin, until).await?,
            None => (turn, Err(Stop::Unavailable)),
        };
        turn = returned;
        let wait = match result {
            Ok(Passed::Found(found)) => return Ok(found),
            Ok(Passed::Unscanned) => return Err(Stop::Unscanned),
            Ok(Passed::Again) => Duration::ZERO,
            Ok(Passed::Later) => POLL,
            Ok(Passed::Behind(scope)) => {
                // Once per discovery, so waiting for a block is not taken for
                // a service that has stopped.
                if let Some(scope) = scope.filter(|_| !reported_behind) {
                    reported_behind = true;
                    scope.report(health::Outcome::Behind);
                }
                POLL
            }
            // The pass deleted the store; one that is refused again has some
            // other fault.
            Ok(Passed::Reset) if !reset => {
                reset = true;
                Duration::ZERO
            }
            Ok(Passed::Reset) => return Err(Stop::Failed),
            Err(stop) => {
                let Some(wait) = FAILURE_BACKOFF.get(failures) else {
                    return Err(stop);
                };
                failures += 1;
                *wait
            }
        };
        if Instant::now() + wait >= until {
            return Err(match result {
                Err(stop) => stop,
                Ok(_) => Stop::Pending,
            });
        }
        tokio::time::sleep(wait).await;
    }
}

type Turn = tokio::sync::OwnedMutexGuard<()>;

/// One pass at a time uses an account's store, whether Receive, an account
/// switch or a completed sync asked for it.
async fn turn(db_path: &str, account: AccountUuid) -> Turn {
    type Turns = HashMap<(String, AccountUuid), Arc<tokio::sync::Mutex<()>>>;
    static TURNS: LazyLock<Mutex<Turns>> = LazyLock::new(Default::default);
    let lock = TURNS
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .entry((db_path.to_owned(), account))
        .or_default()
        .clone();
    lock.lock_owned().await
}

/// What one pass came to, short of a failure.
enum Passed {
    Found(Found),
    /// More to retrieve now.
    Again,
    /// More to retrieve once the service or the chain settles.
    Later,
    /// The publication ends below the wallet's tip.
    Behind(Option<health::Scope>),
    /// The store no longer continues the publication and was deleted.
    Reset,
    Unscanned,
}

/// Runs one pass, holding `turn` until it has really returned. `Err` when the
/// deadline passed or the pass could not run.
async fn pass(
    turn: Turn,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    origin: String,
    until: Instant,
) -> Result<(Turn, Result<Passed, Stop>), Stop> {
    #[cfg(test)]
    let Some(transport) = super::pir::test_transport::get(db_path) else {
        // No test reaches the live service by accident.
        return Err(Stop::Unavailable);
    };
    let scope = health::Scope::product(&origin, PirProduct::Transparent);
    let cancel = Arc::new(AtomicBool::new(false));
    let stop = cancel.clone();
    let path = db_path.to_owned();
    let should_exit =
        move || Instant::now() >= until || crate::wallet::sync::proposal_locks::is_shutting_down();
    let ran = run_detached("pq-transparent-pir", cancel, &should_exit, move |io| {
        let exit = move || stop.load(Ordering::SeqCst) || should_exit();
        let result = (|| {
            let exchange = RoutedExchange::transparent(&origin, &exit, io)
                .map_err(|_| (Stop::Failed, "transport refused the origin"))?;
            #[cfg(test)]
            let exchange = transport.attach(exchange);
            let http = TransparentPirHttp::new(exchange, MAX_RESPONSE_BYTES);
            retrieve(&path, network, account, &origin, http, exit.clone())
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
    let result = match result {
        // Requests refused at the deadline say nothing about the service.
        Err(_) if exiting => return Err(Stop::Pending),
        Err((stop, name)) => {
            log::warn!("private post-quantum discovery: pass failed ({name})");
            if let Some(scope) = scope.filter(|_| stop == Stop::Incompatible) {
                scope.report(health::Outcome::Incompatible);
            }
            Err(stop)
        }
        Ok(outcome) => Ok(interpret(outcome, scope)?),
    };
    Ok((turn, result))
}

fn interpret(outcome: PqPirSyncOutcome, scope: Option<health::Scope>) -> Result<Passed, Stop> {
    let (name, passed) = match outcome {
        PqPirSyncOutcome::Complete(_) => {
            if let Some(scope) = scope {
                scope.report(health::Outcome::Success);
            }
            ("complete", Passed::Found(Found::Complete))
        }
        PqPirSyncOutcome::Provision(range) => {
            ("needs keys", Passed::Found(Found::Provision(range)))
        }
        PqPirSyncOutcome::More { reason, .. } => match reason {
            PqPirIncompleteReason::QueryBudget
            | PqPirIncompleteReason::ByteBudget
            | PqPirIncompleteReason::PendingLimit => ("budget reached", Passed::Again),
            PqPirIncompleteReason::Overloaded { .. } => ("overloaded", Passed::Later),
            PqPirIncompleteReason::StaleRevision { .. } => ("stale revision", Passed::Later),
            PqPirIncompleteReason::ContentFailed { .. } => ("failed entries", Passed::Later),
        },
        // Retrying cannot help until a new publication replaces the entry.
        PqPirSyncOutcome::ContentHeld { .. } => {
            log::warn!("private post-quantum discovery: entries held");
            return Err(Stop::Failed);
        }
        PqPirSyncOutcome::Wait { reason, .. } => match reason {
            PqPirWaitReason::TipBlockUnknown { .. } => ("tip not scanned", Passed::Unscanned),
            PqPirWaitReason::PublicationBehind { .. } => {
                ("publication behind", Passed::Behind(scope))
            }
            PqPirWaitReason::ChainChanged | PqPirWaitReason::ChainUnknown { .. } => {
                ("chain changed", Passed::Later)
            }
        },
        PqPirSyncOutcome::ResetRequired { .. } => ("store reset", Passed::Reset),
    };
    log::info!("private post-quantum discovery: {name}");
    Ok(passed)
}

/// One library pass over `account`'s store. A store the library says cannot
/// continue the publication is deleted.
fn retrieve(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    origin: &str,
    mut http: TransparentPirHttp<RoutedExchange<'_>>,
    exit: impl Fn() -> bool + Send + 'static,
) -> Result<PqPirSyncOutcome, (Stop, &'static str)> {
    let mut db =
        open_existing_wallet_db_committing_until(db_path, network, WALLET_DB_BUSY_TIMEOUT, exit)
            .map_err(|_| (Stop::Failed, "wallet unreadable"))?;
    // The library recovers privately only through a private handle over a
    // private policy. This handle asks nothing of the public index.
    db.set_transparent_ledger_mode(TransparentLedgerMode::PrivateRequired);
    let unusable = |_| (Stop::Failed, "store unusable");
    let name = account.expose_uuid().to_string();
    let path = pq_store::prepare(db_path, &name, origin).map_err(unusable)?;
    let mut store = SqliteStore::open(&path).map_err(|_| (Stop::Failed, "store unusable"))?;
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

/// `outage` says a request failed because the service was unreachable or not
/// serving.
fn classify(error: RecoveryError, outage: bool) -> (Stop, &'static str) {
    match error {
        _ if outage => (Stop::Unavailable, "service unavailable"),
        RecoveryError::Invalid(message) => match SourceError::from(PassError::Invalid(message)) {
            SourceError::IncompatibleServer => (Stop::Incompatible, "incompatible server"),
            _ => (Stop::Failed, "invalid"),
        },
        RecoveryError::Failure(_) => (Stop::Failed, "failure"),
        RecoveryError::PublicationChanged => (Stop::Failed, "publication changed"),
    }
}
