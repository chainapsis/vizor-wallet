//! A failed transport can leave exactly the same durable work as a check
//! that has never run. Remember that distinction for presentation only.
//! After restart the wallet's coverage determines what still needs checking.
use crate::wallet::pir_config::process_selection;
use std::{
    collections::HashMap,
    sync::{LazyLock, Mutex},
};
use zcash_client_sqlite::AccountUuid;

#[derive(Clone, Copy, Eq, Hash, PartialEq)]
pub(crate) enum Payment {
    Transparent,
    Swap,
}

#[derive(Default)]
struct Failures {
    sequence: u64,
    accounts: HashMap<(String, AccountUuid, Payment), (u64, u64)>,
}

static FAILURES: LazyLock<Mutex<Failures>> = LazyLock::new(Default::default);

/// Forget display state when the wallet or one of its accounts is removed.
pub(crate) fn forget(path: &str, account: Option<AccountUuid>) {
    FAILURES
        .lock()
        .unwrap()
        .accounts
        .retain(|(db, id, _), _| db != path || account.is_some_and(|removed| removed != *id));
}

impl Payment {
    pub(crate) fn failed(self, path: &str, account: AccountUuid, server: u64) {
        if server != process_selection().generation() {
            return;
        }
        let mut failures = FAILURES.lock().unwrap();
        failures.sequence += 1;
        let stamp = (server, failures.sequence);
        failures
            .accounts
            .insert((path.into(), account, self), stamp);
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
            sequence: FAILURES.lock().unwrap().sequence,
        }
    }

    pub(crate) fn unresolved(
        &self,
        path: &str,
        account: AccountUuid,
        payment: Payment,
        covered: bool,
    ) -> bool {
        let mut failures = FAILURES.lock().unwrap();
        let key = (path.to_owned(), account, payment);
        let Some(&(server, sequence)) = failures.accounts.get(&key) else {
            return false;
        };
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
}
