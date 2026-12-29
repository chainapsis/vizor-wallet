//! A failed transport can leave exactly the same durable work as a check
//! that has never run. Remember that distinction for presentation only.
//! After restart the wallet's coverage determines what still needs checking.
use crate::wallet::pir_config::process_selection;
use std::{
    collections::HashMap,
    sync::{LazyLock, Mutex},
};
use zcash_client_backend::data_api::{
    one_time_ivk::restore::RecoveryToken, transparent_ledger::ChainPoint,
};
use zcash_client_sqlite::AccountUuid;

#[derive(Clone, Copy, Eq, Hash, PartialEq)]
pub(crate) enum Payment {
    Transparent,
    Swap,
}

#[derive(Default)]
struct Checks {
    sequence: u64,
    accounts: HashMap<(String, AccountUuid, Payment), Failure>,
    filters: HashMap<(String, AccountUuid), FilterRead>,
}

#[derive(Clone, Copy)]
struct Failure {
    server: u64,
    sequence: u64,
    missed_tip: Option<u32>,
}

/// A completed filter read is evidence for the display only. Match the
/// account's actual marker (including its hash) and recovery token again in
/// the balance snapshot. A restart has no evidence until a new read.
#[derive(Clone, Copy)]
pub(crate) struct FilterRead {
    server: u64,
    generation: u64,
    token: RecoveryToken,
    marker: ChainPoint,
    scanned: u32,
    advancing: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum FilterStatus {
    Trailing,
    Refreshing,
    /// The service answered for this scan, but publication is too far behind.
    Behind,
}

impl FilterRead {
    fn current(&self, server: u64, token: RecoveryToken) -> bool {
        self.server == server
            && self.generation == super::recovery_generation()
            && self.token == token
    }

    pub(crate) fn confirmed_through(&self, tip: u32) -> Option<u32> {
        (tip == self.scanned).then(|| self.marker.height.into())
    }

    pub(crate) fn status(&self, tip: u32) -> Option<FilterStatus> {
        let lag = self.scanned.checked_sub(self.marker.height.into())?;
        // A new scan can beat publication by one block on top of the
        // usual two. A wider gap needs evidence of progress.
        const MAX_ADVANCING_LAG: u32 = 5;
        let healthy = lag <= 3 || (lag <= MAX_ADVANCING_LAG && self.advancing);
        match tip.checked_sub(self.scanned)? {
            0 if healthy => Some(FilterStatus::Trailing),
            0 => Some(FilterStatus::Behind),
            1 if healthy && lag < MAX_ADVANCING_LAG => Some(FilterStatus::Refreshing),
            _ => None,
        }
    }
}

/// Changing the active account only changes scheduling. Retire the worker
/// while holding the same lock as record_filter and filter_read, carrying
/// forward only completed reads from the generation we just cancelled.
/// Late replies still fail record_filter's worker check. Server, recovery
/// token and marker checks still apply on every balance read.
pub(crate) fn cancel_for_account_switch() {
    let mut checks = CHECKS.lock().unwrap();
    let retired = super::cancel_recovery();
    for read in checks.filters.values_mut() {
        if read.generation == retired {
            read.generation = retired.wrapping_add(1);
        }
    }
}

/// Record only ranges the wallet accepted through the published head or
/// scanned tip. A failed, partial, or stale read breaks the progress streak.
pub(super) fn record_filter(
    path: &str,
    account: AccountUuid,
    server: u64,
    generation: u64,
    token: RecoveryToken,
    scanned: u32,
    marker: Option<ChainPoint>,
) {
    let mut checks = CHECKS.lock().unwrap();
    if server != process_selection().generation() || generation != super::recovery_generation() {
        return;
    }
    let key = (path.to_owned(), account);
    let previous = checks.filters.remove(&key);
    if let Some(marker) = marker {
        let advancing = previous.is_some_and(|last| {
            last.current(server, token)
                && last.scanned <= scanned
                && (last.marker.height < marker.height
                    || (last.advancing && last.scanned == scanned && last.marker == marker))
        });
        checks.filters.insert(
            key,
            FilterRead {
                server,
                generation,
                token,
                marker,
                scanned,
                advancing,
            },
        );
    }
}

static CHECKS: LazyLock<Mutex<Checks>> = LazyLock::new(Default::default);

/// Forget display state when the wallet or one of its accounts is removed.
pub(crate) fn forget(path: &str, account: Option<AccountUuid>) {
    let mut checks = CHECKS.lock().unwrap();
    let keep = |db: &str, id| db != path || account.is_some_and(|removed| removed != id);
    checks.accounts.retain(|(db, id, _), _| keep(db, *id));
    checks.filters.retain(|(db, id), _| keep(db, *id));
}

impl Payment {
    pub(crate) fn failed(self, path: &str, account: AccountUuid, server: u64) {
        self.failed_at(path, account, server, None);
    }

    pub(super) fn failed_at(
        self,
        path: &str,
        account: AccountUuid,
        server: u64,
        missed_tip: Option<u32>,
    ) {
        let mut checks = CHECKS.lock().unwrap();
        if server != process_selection().generation() {
            return;
        }
        checks.sequence += 1;
        if self == Payment::Swap {
            checks.filters.remove(&(path.into(), account));
        }
        let stamp = Failure {
            server,
            sequence: checks.sequence,
            missed_tip,
        };
        checks.accounts.insert((path.into(), account, self), stamp);
    }
}

/// Capture before opening the balance snapshot. An older read must never
/// clear a failure that arrived while the read was running.
pub(crate) struct BalanceRead {
    server: u64,
    sequence: u64,
}

impl BalanceRead {
    pub(crate) fn start() -> Self {
        Self {
            server: process_selection().generation(),
            sequence: CHECKS.lock().unwrap().sequence,
        }
    }

    pub(crate) fn filter_read(
        &self,
        path: &str,
        account: AccountUuid,
        token: RecoveryToken,
        marker: ChainPoint,
    ) -> Option<FilterRead> {
        let checks = CHECKS.lock().unwrap();
        let last = checks.filters.get(&(path.to_owned(), account))?;
        if !last.current(self.server, token)
            || last.marker != marker
            || self.server != process_selection().generation()
        {
            return None;
        }
        Some(*last)
    }

    pub(crate) fn unresolved(
        &self,
        path: &str,
        account: AccountUuid,
        payment: Payment,
        covered: bool,
    ) -> bool {
        self.unresolved_through(path, account, payment, covered, None)
    }

    /// The chain can keep advancing after a failed request. An otherwise
    /// idle swap queue can clear that failure once its actual filter marker
    /// covers the missed tip, even when newer blocks are still unpublished.
    pub(crate) fn unresolved_through(
        &self,
        path: &str,
        account: AccountUuid,
        payment: Payment,
        covered: bool,
        through: Option<u32>,
    ) -> bool {
        let mut failures = CHECKS.lock().unwrap();
        let key = (path.to_owned(), account, payment);
        let Some(&Failure {
            server,
            sequence,
            missed_tip,
        }) = failures.accounts.get(&key)
        else {
            return false;
        };
        let covered = covered
            || missed_tip
                .zip(through)
                .is_some_and(|(missed, height)| height >= missed);
        if sequence <= self.sequence && (server != self.server || covered) {
            failures.accounts.remove(&key);
            return false;
        }
        server == self.server
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn old_balance_reads_and_other_accounts_cannot_clear_a_failure() {
        let path = "payment-check-test";
        let account = AccountUuid::from_uuid(uuid::Uuid::from_u128(1));
        let other = AccountUuid::from_uuid(uuid::Uuid::from_u128(2));
        let before = BalanceRead::start();
        Payment::Swap.failed(path, account, before.server);
        assert!(before.unresolved(path, account, Payment::Swap, true));
        let after = BalanceRead::start();
        assert!(!after.unresolved(path, other, Payment::Swap, false));
        assert!(!after.unresolved(path, account, Payment::Transparent, false));
        assert!(after.unresolved(path, account, Payment::Swap, false));
        assert!(!after.unresolved(path, account, Payment::Swap, true));
        assert!(!after.unresolved(path, account, Payment::Swap, false));
    }

    #[test]
    fn filter_evidence_is_local_to_the_wallet_account_and_recovery_history() {
        use zcash_primitives::block::BlockHash;

        let path = "filter-evidence";
        let account = AccountUuid::from_uuid(uuid::Uuid::from_u128(1));
        let other = AccountUuid::from_uuid(uuid::Uuid::from_u128(2));
        let server = process_selection().generation();
        let generation = super::super::recovery_generation();
        let token = RecoveryToken {
            generation: 4,
            history_revision: 1,
        };
        let marker = ChainPoint {
            height: 100.into(),
            hash: BlockHash([1; 32]),
        };
        let read = |path, account, token, point, tip| {
            BalanceRead::start()
                .filter_read(path, account, token, point)
                .and_then(|last| last.status(tip))
        };
        record_filter(path, account, server, generation, token, 102, Some(marker));
        assert_eq!(
            read(path, account, token, marker, 102),
            Some(FilterStatus::Trailing)
        );
        assert_eq!(
            read(path, account, token, marker, 103),
            Some(FilterStatus::Refreshing)
        );
        assert_eq!(read(path, account, token, marker, 104), None);
        assert_eq!(read(path, other, token, marker, 102), None);
        assert_eq!(read("other", account, token, marker, 102), None);
        assert_eq!(
            read(
                path,
                account,
                RecoveryToken {
                    generation: 5,
                    ..token
                },
                marker,
                102
            ),
            None
        );
        assert_eq!(
            read(
                path,
                account,
                token,
                ChainPoint {
                    hash: BlockHash([2; 32]),
                    ..marker
                },
                102
            ),
            None
        );
        forget(path, Some(account));
        record_filter(
            path,
            account,
            server + 1,
            generation,
            token,
            102,
            Some(marker),
        );
        assert_eq!(read(path, account, token, marker, 102), None);
        record_filter(path, account, server, generation, token, 103, Some(marker));
        assert_eq!(
            read(path, account, token, marker, 103),
            Some(FilterStatus::Trailing),
            "three blocks need no previous read"
        );
        forget(path, None);
    }
}
