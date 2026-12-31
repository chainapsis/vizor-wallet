//! Durable transparent policy transitions.
//!
//! Two paths change a wallet's durable policy: the private-queries setting
//! ([`set_transparent_policy`]) and the coordinator's raise of a wallet whose
//! policy is still weaker than this build selects ([`raise_to_required`]).
//! Both go through the policy fence, so no public lookup authorized under the
//! old policy is sent after the new one applies, and both decide under it, so
//! neither acts on a policy the other is about to change.
//!
//! A raise needs private queries on supported mainnet. Lowering needs an
//! explicit toggle-off, which returns a private wallet to public lookups. Nothing else weakens a wallet: reads honor a durable
//! `PrivateRequired` whatever the handle selects.
//!
//! Lowering also forgets what private recovery alone contributed
//! ([`forget_private_ledger`]). Leaving `PrivateRequired` only revokes private
//! authority; without forgetting, a publication's facts would keep counting in
//! public mode, and a false spend would hide a real output in both modes. A
//! forget that cannot finish fails the toggle-off, which stays pending until a
//! retry forgets, and is also retried at every sync start while the wallet is
//! public.

use std::path::Path;
use std::time::Duration;

use zakura_pir_client::transparent::{
    forget_private_recovery, ForgetError, Interrupted, WriteGate,
};
use zcash_client_backend::data_api::transparent_ledger::{
    AppliedTransparentPolicy, ForgottenTransparentLedger, TransparentLedgerMode,
    TransparentLedgerRead,
};

use super::super::enhancement::transparent_mode_for_preference;
use super::super::lwd::transparent_lookup::apply_transparent_policy_fenced_if;
use super::super::{SyncError, WalletDatabase};
use super::{pir, pq_store};
use crate::wallet::db::{
    open_existing_wallet_db_with_timeout, with_wallet_db_write_lock, WALLET_DB_BUSY_TIMEOUT,
};
use crate::wallet::network::WalletNetwork;

/// How long a transition waits for public lookups in flight before failing
/// without applying anything.
pub(crate) const POLICY_DRAIN: Duration = Duration::from_secs(30);

/// Reconciles the durable policy of the wallet at `db_path` with the
/// private-queries setting, selecting from the arguments rather than the live
/// preference, so a rollback can raise again while the live preference is off.
///
/// - `true` raises to `PrivateRequired` when private queries on `network` select
///   it and the applied policy is weaker. It never lowers, so startup, which
///   only ever passes `true`, cannot demote a wallet. When nothing is
///   selected, the wallet is not opened at all.
/// - `false` lowers to `Public` when the applied policy is anything else, in
///   every build.
///
/// The applied policy is read under the policy fence, so a raise that has
/// already decided to apply commits before this reads it: a toggle-off that
/// waits behind a raise lowers what the raise applied.
///
/// Returns the policy this call applied, or `None` when nothing needed to
/// change. A missing wallet is left missing. Lowering fails when the private
/// facts cannot be forgotten, even though `Public` already applied: the
/// caller keeps the opt-out pending, and a retry applies nothing new and
/// forgets again.
pub(crate) async fn set_transparent_policy(
    db_path: &str,
    network: WalletNetwork,
    private_queries: bool,
) -> Result<Option<AppliedTransparentPolicy>, SyncError> {
    let target = if !private_queries {
        TransparentLedgerMode::Public
    } else if transparent_mode_for_preference(network, true)
        == TransparentLedgerMode::PrivateRequired
    {
        TransparentLedgerMode::PrivateRequired
    } else {
        return Ok(None);
    };
    let Some(mut db) = open_policy_wallet(db_path, network)? else {
        return Ok(None);
    };
    // This handle only reads and applies the policy. The strictest mode reads
    // any durable policy, including one a raise commits after this open.
    db.set_transparent_ledger_mode(TransparentLedgerMode::PrivateRequired);
    let applied =
        apply_transparent_policy_fenced_if(&mut db, db_path, target, POLICY_DRAIN, |db| {
            Ok(applied_policy(db)?.mode != target)
        })
        .await?;
    if let Some(applied) = applied {
        log::info!("transparent policy: applied {:?}", applied.mode);
    }
    // A settings change: the next sync may run recovery at the current tip.
    super::clear_recovery_tip(db_path);
    if target == TransparentLedgerMode::Public {
        // Facts private recovery alone reported keep counting under the public
        // policy until they are forgotten, so the opt-out is not finished
        // before then.
        forget_private_ledger(db_path, network)?;
    }
    Ok(applied)
}

/// Removes what private recovery alone contributed to the wallet at
/// `db_path` once its durable policy is `Public`: outputs, spends and
/// transactions only a publication reported, and the recovery state that
/// would project them again. Public discovery then rebuilds the transparent
/// view from its own observations, so a fabricated receive or a false spend
/// of a real output does not outlive the policy that admitted it.
///
/// The library deletes every companion first and forgets nothing unless that
/// succeeded; see [`forget_private_recovery`]. A wallet still
/// `PrivateRequired` is left as it is, and a missing one is left missing.
/// Returns what was removed, or `None` when nothing was attempted.
pub(crate) fn forget_private_ledger(
    db_path: &str,
    network: WalletNetwork,
) -> Result<Option<ForgottenTransparentLedger>, SyncError> {
    let Some(mut db) = open_policy_wallet(db_path, network)? else {
        return Ok(None);
    };
    // The library forgets only through a public handle over a public policy,
    // and refuses any other before deleting a companion.
    db.set_transparent_ledger_mode(TransparentLedgerMode::Public);
    let forgotten = match forget_private_recovery(
        &pir::companion_dir(db_path),
        &mut db,
        &mut WriteLockGate,
        pir::REMOVE_WAIT,
    ) {
        Ok(forgotten) => forgotten,
        Err(ForgetError::NotPublic) => return Ok(None),
        Err(error) => return Err(SyncError::db(format!("forget_private_recovery: {error}"))),
    };
    // Public discovery reads every privately read post-quantum key again in
    // full, so only the retrieval stores are left to delete.
    #[cfg(feature = "bonsai-regtest")]
    let _turns = super::pq::hold_turns(db_path, None, pir::REMOVE_WAIT);
    pq_store::clear(db_path)
        .map_err(|error| SyncError::db(format!("forget post-quantum stores: {error}")))?;
    // A hold names facts or a companion that no longer exist: a private run
    // after this starts the account afresh.
    super::clear_holds(db_path);
    if !forgotten.removed_nothing() {
        log::info!(
            "transparent policy: forgot private ledger facts ({} spends, {} outputs, {} transactions, {} events; {} outputs retained)",
            forgotten.spends,
            forgotten.outputs,
            forgotten.transactions,
            forgotten.events,
            forgotten.retained_outputs,
        );
    }
    Ok(Some(forgotten))
}

/// Runs the forget under the wallet write lock.
struct WriteLockGate;

impl WriteGate for WriteLockGate {
    fn write<T>(&mut self, write: impl FnOnce() -> T) -> Result<T, Interrupted> {
        Ok(with_wallet_db_write_lock(
            "transparent_policy.forget",
            write,
        ))
    }
}

/// The durable policy of the wallet at `db_path`, read without creating or
/// changing anything; `None` when there is no wallet.
pub(crate) fn current_transparent_policy(
    db_path: &str,
    network: WalletNetwork,
) -> Result<Option<AppliedTransparentPolicy>, SyncError> {
    let Some(mut db) = open_policy_wallet(db_path, network)? else {
        return Ok(None);
    };
    // Any configured mode reads the stored policy as it is.
    db.set_transparent_ledger_mode(TransparentLedgerMode::PrivateRequired);
    applied_policy(&db).map(Some)
}

/// Opens the wallet at `db_path` for a policy transition without ever
/// creating one: a wallet reset may delete the file between any check and the
/// open, and a transition must not leave an empty database in its place.
/// Returns `None` when there is no wallet at `db_path`.
pub(crate) fn open_policy_wallet(
    db_path: &str,
    network: WalletNetwork,
) -> Result<Option<WalletDatabase>, SyncError> {
    if !Path::new(db_path).exists() {
        return Ok(None);
    }
    match open_existing_wallet_db_with_timeout(db_path, network, WALLET_DB_BUSY_TIMEOUT) {
        Ok(db) => Ok(Some(db)),
        // Deleted after the check: still no wallet, and nothing was created.
        Err(_) if !Path::new(db_path).exists() => Ok(None),
        Err(error) => Err(SyncError::db(error)),
    }
}

/// Raises the wallet behind `db` to `PrivateRequired` when its durable policy
/// is weaker and `may_raise` holds, both checked again under the fence. The
/// caller passes the live selection and confirmation, so a toggle-off that
/// lands while the raise waits for the fence wins.
///
/// Checking first keeps a raise that would apply nothing from taking the
/// fence of the wallet at `db_path`, which blocks its public lookups while it
/// waits.
///
/// Returns whether this call applied `PrivateRequired`.
pub(super) async fn raise_to_required(
    db: &mut WalletDatabase,
    db_path: &str,
    may_raise: impl Fn() -> bool,
) -> Result<bool, SyncError> {
    let weaker = |db: &WalletDatabase| -> Result<bool, SyncError> {
        Ok(applied_policy(db)?.mode != TransparentLedgerMode::PrivateRequired)
    };
    if !may_raise() || !weaker(db)? {
        return Ok(false);
    }
    let raised = apply_transparent_policy_fenced_if(
        db,
        db_path,
        TransparentLedgerMode::PrivateRequired,
        POLICY_DRAIN,
        |db| Ok(may_raise() && weaker(db)?),
    )
    .await?;
    Ok(raised.is_some())
}

fn applied_policy(db: &WalletDatabase) -> Result<AppliedTransparentPolicy, SyncError> {
    db.applied_transparent_policy()
        .map_err(|error| SyncError::db(format!("applied_transparent_policy: {error}")))
}
