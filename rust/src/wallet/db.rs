use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicU64, AtomicUsize, Ordering},
        Mutex, MutexGuard, OnceLock, TryLockError,
    },
    time::{Duration, Instant},
};

use voting_crypto_deps::rand::rngs::OsRng;
use zcash_client_sqlite::{util::SystemClock, EnhancePirSession, TransparentPirSession, WalletDb};

use crate::wallet::network::WalletNetwork;
use crate::wallet::sync_engine::enhancement::transparent_ledger_mode_for;

pub(crate) type WalletDatabase = WalletDb<rusqlite::Connection, WalletNetwork, SystemClock, OsRng>;

/// User-driven wallet operations can afford a longer wait for a short sync write.
pub(crate) const WALLET_DB_BUSY_TIMEOUT: Duration = Duration::from_secs(10);
/// Account creation/import runs after sync is paused, so a shorter wait exposes real stalls.
pub(crate) const ACCOUNT_MUTATION_DB_BUSY_TIMEOUT: Duration = Duration::from_secs(5);
/// The sync loop should absorb brief read/write overlap without stretching cancel too far.
pub(crate) const SYNC_DB_BUSY_TIMEOUT: Duration = Duration::from_secs(2);
pub(crate) const READ_DB_BUSY_TIMEOUT: Duration = Duration::from_secs(2);

/// Seqlock-style write epoch for in-process wallet-summary cache invalidation.
///
/// Even values mean no write is in progress. Entering
/// [`with_wallet_db_write_lock`] makes the epoch odd; the matching RAII
/// drop (including unwind) makes it even again. Summary readers publish
/// only when the epoch is even and unchanged across the load.
static WALLET_DB_WRITE_EPOCH: AtomicU64 = AtomicU64::new(0);
static WALLET_DB_WRITE_LOCK: OnceLock<Mutex<()>> = OnceLock::new();

struct WriteEpochGuard;

impl Drop for WriteEpochGuard {
    fn drop(&mut self) {
        WALLET_DB_WRITE_EPOCH.fetch_add(1, Ordering::Release);
    }
}

/// Current wallet-DB write epoch. Even = idle; odd = a locked write is active.
pub(crate) fn wallet_db_write_epoch() -> u64 {
    WALLET_DB_WRITE_EPOCH.load(Ordering::Acquire)
}

/// Writers waiting to take [`WALLET_DB_WRITE_LOCK`], or to reserve the
/// wallet's SQLite write lock directly.
static WALLET_DB_WRITERS_WAITING: AtomicUsize = AtomicUsize::new(0);

/// Counts a writer as waiting for the wallet's write lock while it lives.
/// Hold one only while acquiring, never while writing: a long background
/// write ([`writers_waiting`]) steps aside between its transactions for as
/// long as any writer is counted.
pub(crate) struct WaitingWriter(());

impl WaitingWriter {
    pub(crate) fn new() -> Self {
        WALLET_DB_WRITERS_WAITING.fetch_add(1, Ordering::AcqRel);
        Self(())
    }
}

impl Drop for WaitingWriter {
    fn drop(&mut self) {
        WALLET_DB_WRITERS_WAITING.fetch_sub(1, Ordering::AcqRel);
    }
}

/// Whether another writer is waiting for the wallet's write lock: a write
/// made of many transactions lets it go first between them.
pub(crate) fn writers_waiting() -> bool {
    WALLET_DB_WRITERS_WAITING.load(Ordering::Acquire) > 0
}

pub(crate) fn open_wallet_db_with_timeout(
    db_path: &str,
    network: WalletNetwork,
    timeout: Duration,
) -> Result<WalletDatabase, String> {
    let conn = rusqlite::Connection::open(db_path)
        .map_err(|e| format!("Failed to open wallet DB: {e}"))?;
    configure_wallet_connection(&conn, timeout, true)?;
    ensure_mined_transaction_history(&conn)?;
    Ok(wallet_db(conn, db_path, network))
}

/// Like [`open_wallet_db_with_timeout`], but fails instead of creating a file
/// at `db_path`. For a write that follows a network wait, during which a
/// wallet reset may have deleted the wallet: reopening must not leave an
/// orphan database behind.
pub(crate) fn open_existing_wallet_db_with_timeout(
    db_path: &str,
    network: WalletNetwork,
    timeout: Duration,
) -> Result<WalletDatabase, String> {
    let conn = open_existing_wallet_raw_conn_with_timeout(db_path, timeout)?;
    ensure_mined_transaction_history(&conn)?;
    Ok(wallet_db(conn, db_path, network))
}

/// [`open_existing_wallet_db_with_timeout`], but every commit is rolled back
/// and fails once `exit` holds. For work on a detached thread that both waits
/// for the network and writes: its caller may have stopped waiting for it.
///
/// Its transactions reserve the writer when they begin, since SQLite does not
/// wait `timeout` for one that has already read ([`open_mempool_wallet_db`]).
#[cfg(feature = "bonsai-regtest")]
pub(crate) fn open_existing_wallet_db_committing_until(
    db_path: &str,
    network: WalletNetwork,
    timeout: Duration,
    exit: impl Fn() -> bool + Send + 'static,
) -> Result<WalletDatabase, String> {
    let mut conn = open_existing_wallet_raw_conn_with_timeout(db_path, timeout)?;
    ensure_mined_transaction_history(&conn)?;
    conn.set_transaction_behavior(rusqlite::TransactionBehavior::Immediate);
    conn.commit_hook(Some(exit));
    Ok(wallet_db(conn, db_path, network))
}

/// The wallet library reads the chain tip before writing decrypted notes.
/// Reserve the writer at the start of its store transaction so another
/// connection cannot invalidate that snapshot (SQLITE_BUSY_SNAPSHOT).
pub(crate) fn open_mempool_wallet_db(
    db_path: &str,
    network: WalletNetwork,
) -> Result<WalletDatabase, String> {
    let mut conn = open_existing_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
    ensure_mined_transaction_history(&conn)?;
    conn.set_transaction_behavior(rusqlite::TransactionBehavior::Immediate);
    Ok(wallet_db(conn, db_path, network))
}

/// Bind public-lookup consent to the existing database for the lifetime of
/// the returned wallet. SQLite owns the Unix descriptor that pins the inode.
pub(crate) fn open_wallet_for_public_lookup(
    db_path: &str,
    network: WalletNetwork,
) -> Result<(WalletDatabase, WalletFileId), String> {
    #[cfg(not(unix))]
    let file = wallet_file_id(db_path).map_err(|e| e.to_string())?;
    let conn = open_existing_wallet_connection(db_path)?;
    #[cfg(unix)]
    let file = opened_wallet_file_id(&conn)?;
    configure_wallet_connection(&conn, WALLET_DB_BUSY_TIMEOUT, true)?;
    ensure_mined_transaction_history(&conn)?;
    Ok((wallet_db(conn, db_path, network), file))
}

#[cfg(unix)]
fn opened_wallet_file_id(conn: &rusqlite::Connection) -> Result<WalletFileId, String> {
    use rusqlite::ffi;

    // Use the name SQLite opened (including symlink resolution). The caller
    // separately checks its requested path against this identity.
    let path = conn.path().ok_or("the wallet has no database path")?;
    let file = wallet_file_id(path).map_err(|e| e.to_string())?;
    let mut moved: std::ffi::c_int = 0;
    // SAFETY: conn owns the live SQLite handle and HAS_MOVED writes one int.
    let rc = unsafe {
        ffi::sqlite3_file_control(
            conn.handle(),
            c"main".as_ptr(),
            ffi::SQLITE_FCNTL_HAS_MOVED,
            (&mut moved as *mut std::ffi::c_int).cast(),
        )
    };
    if rc != ffi::SQLITE_OK {
        return Err(format!(
            "cannot verify opened wallet: {}",
            ffi::Error::new(rc)
        ));
    }
    if moved != 0 {
        return Err("the wallet changed before the lookup; nothing was sent".to_owned());
    }
    Ok(file)
}

/// Preserve mined evidence before backend rewinds clear it, including sends
/// without change. Spend links alone also exist for never-mined transactions.
/// Install on writable open before any scan or rewind; an uninitialized DB has
/// no transactions yet and will be handled on its next writable open.
pub(crate) fn ensure_mined_transaction_history(conn: &rusqlite::Connection) -> Result<(), String> {
    let install: bool = conn.query_row(
        "SELECT EXISTS (SELECT 1 FROM pragma_table_info('transactions') WHERE name = 'mined_height')
         AND NOT EXISTS (SELECT 1 FROM sqlite_master WHERE type = 'trigger'
                         AND name = 'vizor_preserve_mined_transaction')",
        [], |row| row.get(0),
    ).map_err(|e| format!("Mined history schema check: {e}"))?;
    if !install {
        return Ok(());
    }
    let tx = conn
        .unchecked_transaction()
        .map_err(|e| format!("Mined history transaction: {e}"))?;
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS vizor_mined_transactions (txid BLOB PRIMARY KEY NOT NULL);
         CREATE TRIGGER IF NOT EXISTS vizor_preserve_mined_transaction
         BEFORE UPDATE OF mined_height ON transactions
         WHEN OLD.mined_height IS NOT NULL
         BEGIN
             INSERT INTO vizor_mined_transactions (txid)
             SELECT OLD.txid WHERE NOT EXISTS (
                 SELECT 1 FROM vizor_mined_transactions WHERE txid = OLD.txid
             );
         END;
         CREATE TRIGGER IF NOT EXISTS vizor_delete_mined_transaction
         AFTER DELETE ON transactions
         BEGIN
             DELETE FROM vizor_mined_transactions WHERE txid = OLD.txid;
         END;",
    )
    .map_err(|e| format!("Mined history schema: {e}"))?;
    tx.commit()
        .map_err(|e| format!("Mined history commit: {e}"))
}

pub(crate) fn open_wallet_db_for_read_with_timeout(
    db_path: &str,
    network: WalletNetwork,
    timeout: Duration,
) -> Result<WalletDatabase, String> {
    let conn = rusqlite::Connection::open(db_path)
        .map_err(|e| format!("Failed to open wallet DB: {e}"))?;
    configure_wallet_connection(&conn, timeout, false)?;
    Ok(wallet_db(conn, db_path, network))
}

pub(crate) fn open_wallet_db_readonly_with_timeout(
    db_path: &str,
    network: WalletNetwork,
    timeout: Duration,
) -> Result<WalletDatabase, String> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(timeout))?;
    Ok(wallet_db(conn, db_path, network))
}

/// Every wallet handle selects its transparent ledger mode explicitly; the
/// library rejects transparent selection, stores, and history on an
/// unconfigured handle. A wallet that durably requires private recovery keeps
/// it even when this build selects a weaker mode: the library resolves every
/// read under the durable policy, including one applied after the handle
/// opened. Under a public mode, a transparent coin is an input only once it
/// was observed unspent through the block before the target.
fn wallet_db(conn: rusqlite::Connection, db_path: &str, network: WalletNetwork) -> WalletDatabase {
    WalletDb::from_connection(conn, network, SystemClock, OsRng)
        .with_transparent_ledger_mode(transparent_ledger_mode_for(db_path, network))
        .with_public_input_freshness(true)
        .with_enhance_pir_session(enhance_pir_session(db_path))
        .with_transparent_pir_session(transparent_pir_session(db_path))
}

/// The Enhance PIR session of the wallet at `db_path`, shared by every handle
/// this process opens on it.
///
/// The session counts, in memory, the Enhance replies for each note position
/// that failed on content; the library stops querying a position after three.
/// One session lives for the app's lifetime, so the bound holds across syncs
/// and handles within one app session, and an app restart starts a fresh
/// allowance. Sessions are keyed by path and never shared between wallets; a
/// wallet recreated at the same path drops counts for requests it no longer
/// has at its first work read.
pub(crate) fn enhance_pir_session(db_path: &str) -> EnhancePirSession {
    static SESSIONS: OnceLock<Mutex<HashMap<String, EnhancePirSession>>> = OnceLock::new();
    SESSIONS
        .get_or_init(Default::default)
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .entry(db_path.to_owned())
        .or_default()
        .clone()
}

/// The transparent PIR session of the wallet at `db_path`, shared by every
/// handle this process opens on it.
///
/// The session remembers, in memory, the chain tip at which each transparent
/// txid lookup was newly queued, and the library withholds that lookup until
/// the tip changes, so a private reply never turns into a query within the
/// same sync. It must outlive syncs and handles: a fresh session releases the
/// work the previous one held. Like the Enhance session it lives for the
/// app's lifetime, is keyed by path and is never shared between wallets; an
/// app restart starts a fresh one.
pub(crate) fn transparent_pir_session(db_path: &str) -> TransparentPirSession {
    static SESSIONS: OnceLock<Mutex<HashMap<String, TransparentPirSession>>> = OnceLock::new();
    SESSIONS
        .get_or_init(Default::default)
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .entry(db_path.to_owned())
        .or_default()
        .clone()
}

/// A configured wallet handle over a connection the caller already holds, so
/// its reads share any transaction that connection has open.
pub(crate) fn wallet_db_on<'c>(
    conn: &'c rusqlite::Connection,
    db_path: &str,
    network: WalletNetwork,
) -> WalletDb<&'c rusqlite::Connection, WalletNetwork, SystemClock, OsRng> {
    WalletDb::from_connection(conn, network, SystemClock, OsRng)
        .with_transparent_ledger_mode(transparent_ledger_mode_for(db_path, network))
        .with_public_input_freshness(true)
        .with_transparent_pir_session(transparent_pir_session(db_path))
}

pub(crate) fn open_wallet_raw_conn_with_timeout(
    db_path: &str,
    timeout: Duration,
) -> Result<rusqlite::Connection, String> {
    let conn = rusqlite::Connection::open(db_path)
        .map_err(|e| format!("Failed to open wallet DB: {e}"))?;
    configure_wallet_connection(&conn, timeout, true)?;
    Ok(conn)
}

/// [`open_wallet_raw_conn_with_timeout`] for a wallet that must already exist, so a
/// late writer cannot recreate a database a reset deleted.
pub(crate) fn open_existing_wallet_raw_conn_with_timeout(
    db_path: &str,
    timeout: Duration,
) -> Result<rusqlite::Connection, String> {
    let conn = open_existing_wallet_connection(db_path)?;
    configure_wallet_connection(&conn, timeout, true)?;
    Ok(conn)
}

fn open_existing_wallet_connection(db_path: &str) -> Result<rusqlite::Connection, String> {
    rusqlite::Connection::open_with_flags(
        db_path,
        rusqlite::OpenFlags::default().difference(rusqlite::OpenFlags::SQLITE_OPEN_CREATE),
    )
    .map_err(|e| format!("Failed to open wallet DB: {e}"))
}

fn configure_wallet_connection(
    conn: &rusqlite::Connection,
    timeout: Duration,
    ensure_wal: bool,
) -> Result<(), String> {
    conn.busy_timeout(timeout)
        .map_err(|e| format!("Failed to configure wallet DB busy timeout: {e}"))?;
    if ensure_wal {
        let journal_mode: String = conn
            .pragma_update_and_check(None, "journal_mode", "WAL", |row| row.get(0))
            .map_err(|e| format!("Failed to enable wallet DB WAL mode: {e}"))?;
        if !journal_mode.eq_ignore_ascii_case("wal") {
            return Err(format!(
                "Failed to enable wallet DB WAL mode: SQLite returned journal_mode={journal_mode}"
            ));
        }
    }
    rusqlite::vtab::array::load_module(conn)
        .map_err(|e| format!("Failed to load SQLite array module: {e}"))?;
    Ok(())
}

pub(crate) fn with_wallet_db_write_lock<T>(
    operation: &'static str,
    write: impl FnOnce() -> T,
) -> T {
    let guard = acquire_wallet_db_write_lock(operation);
    run_wallet_db_write(operation, guard, write)
}

/// Acquire the shared lock without specializing its wait path per callback.
fn acquire_wallet_db_write_lock(operation: &'static str) -> MutexGuard<'static, ()> {
    // Serializes wallet-DB writes across FRB foreground calls, C-FFI
    // background sync calls, and Rust sync tasks inside this process. This
    // does not coordinate with a separate OS process that opens the same DB.
    //
    // Also drives a seqlock-style epoch so the process-wide wallet-summary
    // cache can reject loads that overlapped a write. The epoch is global
    // (not keyed by path), which may over-invalidate unrelated wallets —
    // correctness over precision.
    let lock = WALLET_DB_WRITE_LOCK.get_or_init(|| Mutex::new(()));
    let wait_start = Instant::now();
    let waiting = WaitingWriter::new();
    let guard = match lock.lock() {
        Ok(guard) => guard,
        Err(poisoned) => {
            log::error!("wallet DB write lock poisoned while entering {operation}; continuing");
            poisoned.into_inner()
        }
    };
    drop(waiting);

    report_wallet_db_write_wait(operation, wait_start.elapsed());

    guard
}

/// Report contention after acquisition, before entering the write epoch.
fn report_wallet_db_write_wait(operation: &'static str, waited: Duration) {
    if waited >= Duration::from_millis(50) {
        log::info!(
            "wallet DB write lock waited {:.3}s for {operation}",
            waited.as_secs_f64()
        );
    }
}

/// Best-effort exit cleanup must not queue indefinitely behind a scan. Taking
/// this same lock still orders cleanup after any accepted proposal creator.
pub(crate) fn with_wallet_db_write_lock_until<T>(
    operation: &'static str,
    deadline: Instant,
    write: impl FnOnce() -> T,
) -> Result<T, String> {
    let lock = WALLET_DB_WRITE_LOCK.get_or_init(|| Mutex::new(()));
    let waiting = WaitingWriter::new();
    let guard = lock_until(lock, operation, deadline)?;
    drop(waiting);
    Ok(run_wallet_db_write(operation, guard, write))
}

fn lock_until<'a>(
    lock: &'a Mutex<()>,
    operation: &'static str,
    deadline: Instant,
) -> Result<MutexGuard<'a, ()>, String> {
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err("Shutdown DB cleanup deferred to startup recovery".into());
        }
        let guard = match lock.try_lock() {
            Ok(guard) => guard,
            Err(TryLockError::Poisoned(poisoned)) => {
                log::error!("wallet DB write lock poisoned while entering {operation}; continuing");
                poisoned.into_inner()
            }
            Err(TryLockError::WouldBlock) => {
                std::thread::sleep(remaining.min(Duration::from_millis(5)));
                continue;
            }
        };
        return Ok(guard);
    }
}

/// [`with_wallet_db_write_lock`] for an async caller with a budget: the wait
/// yields to the runtime instead of blocking its worker, and is given up,
/// returning `None` without writing, once `give_up` holds.
pub(crate) async fn with_wallet_db_write_lock_unless<T>(
    operation: &'static str,
    give_up: &(dyn Fn() -> bool + Sync),
    write: impl FnOnce() -> T,
) -> Option<T> {
    let lock = WALLET_DB_WRITE_LOCK.get_or_init(|| Mutex::new(()));
    let wait_start = Instant::now();
    let waiting = WaitingWriter::new();
    loop {
        if give_up() {
            log::info!("wallet DB write lock wait given up for {operation}");
            return None;
        }
        // No guard may live across the await below.
        {
            let guard = match lock.try_lock() {
                Ok(guard) => Some(guard),
                Err(TryLockError::Poisoned(poisoned)) => {
                    log::error!(
                        "wallet DB write lock poisoned while entering {operation}; continuing"
                    );
                    Some(poisoned.into_inner())
                }
                Err(TryLockError::WouldBlock) => None,
            };
            if let Some(guard) = guard {
                // The budget or exit may have come while the lock was taken.
                if give_up() {
                    drop(guard);
                    log::info!("wallet DB write lock wait given up for {operation}");
                    return None;
                }
                drop(waiting);
                report_wallet_db_write_wait(operation, wait_start.elapsed());
                return Some(run_wallet_db_write(operation, guard, write));
            }
        }
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
}

/// Holds the wallet write lock from a thread of its own until the returned
/// sender is dropped, or for `at_most`: contention for tests.
#[cfg(test)]
pub(crate) fn hold_wallet_db_write_lock(at_most: Duration) -> std::sync::mpsc::Sender<()> {
    let (release, released) = std::sync::mpsc::channel::<()>();
    let (held, holding) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        with_wallet_db_write_lock("test.hold", || {
            held.send(()).unwrap();
            let _ = released.recv_timeout(at_most);
        })
    });
    holding.recv().unwrap();
    release
}

/// Runs `test` of `module` (the caller's `module_path!()`) alone in a child
/// test process and returns true once it passed there. Inside that child it
/// returns false, and the caller runs the test body.
///
/// For a test whose deadlines must measure only its own requests and wallet
/// writers: unrelated tests in this process can hold the process-wide wallet
/// write lock beyond them.
#[cfg(test)]
pub(crate) fn isolated_test(module: &str, test: &str) -> bool {
    // cargo-nextest already runs every test in its own process.
    if std::env::var_os("NEXTEST_RUN_ID").is_some() {
        return false;
    }
    let module = module.split_once("::").unwrap().1;
    let name = format!("{module}::{test}");
    const MARKER: &str = "VIZOR_TEST_PROCESS";
    if std::env::var(MARKER).as_deref() == Ok(name.as_str()) {
        return false;
    }
    let output = std::process::Command::new(std::env::current_exe().unwrap())
        .args(["--exact", name.as_str(), "--test-threads=1"])
        .env(MARKER, &name)
        .output()
        .expect("start isolated test process");
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(
        output.status.success() && stdout.contains("1 passed; 0 failed; 0 ignored"),
        "isolated {name} failed or selected no test:\n{}\n{}",
        stdout,
        String::from_utf8_lossy(&output.stderr),
    );
    true
}

fn run_wallet_db_write<T>(
    operation: &'static str,
    guard: MutexGuard<'_, ()>,
    write: impl FnOnce() -> T,
) -> T {
    // Odd while the write closure runs; Drop makes it even on every exit.
    WALLET_DB_WRITE_EPOCH.fetch_add(1, Ordering::AcqRel);
    let _epoch_guard = WriteEpochGuard;

    let hold_start = Instant::now();
    let result = write();
    report_wallet_db_write_hold(operation, hold_start.elapsed());

    drop(_epoch_guard);
    drop(guard);
    result
}

/// Report the completed closure while its epoch and write lock remain held.
fn report_wallet_db_write_hold(operation: &'static str, held: Duration) {
    if held >= Duration::from_secs(1) {
        log::info!(
            "wallet DB write lock held {:.3}s by {operation}",
            held.as_secs_f64()
        );
    }
}

#[cfg(unix)]
pub(crate) type WalletFileId = (u64, u64);
#[cfg(not(unix))]
pub(crate) type WalletFileId = same_file::Handle;

#[cfg(unix)]
pub(crate) fn wallet_file_id(path: &str) -> std::io::Result<WalletFileId> {
    use std::os::unix::fs::MetadataExt;
    // Closing even a separate descriptor can release SQLite's process-wide
    // POSIX locks on this inode. Check its metadata without opening it.
    let metadata = std::fs::metadata(path)?;
    Ok((metadata.dev(), metadata.ino()))
}

#[cfg(not(unix))]
pub(crate) fn wallet_file_id(path: &str) -> std::io::Result<WalletFileId> {
    same_file::Handle::from_path(path)
}

/// An autocommit reader owned by one sync attempt. Open on first use so
/// skipped reads cannot fail a sync. Statements and transactions stay local
/// to their callers, allowing the next read to see intervening commits.
pub(crate) struct WalletDbReader<'a> {
    path: &'a str,
    opened: Option<(WalletFileId, rusqlite::Connection)>,
}

impl<'a> WalletDbReader<'a> {
    pub(crate) fn new(path: &'a str) -> Self {
        Self { path, opened: None }
    }

    pub(crate) fn path(&self) -> &'a str {
        self.path
    }

    pub(crate) fn connection(&mut self) -> Result<&rusqlite::Connection, String> {
        let file = wallet_file_id(self.path).map_err(|e| format!("Failed to open DB: {e}"))?;
        if self
            .opened
            .as_ref()
            .is_none_or(|(previous, _)| previous != &file)
        {
            let conn = open_readonly_conn_with_timeout(self.path, Some(SYNC_DB_BUSY_TIMEOUT))?;
            self.opened = Some((file, conn));
        }
        Ok(&self.opened.as_ref().expect("reader was opened above").1)
    }
}

pub(crate) fn open_readonly_conn_with_timeout(
    db_path: &str,
    timeout: Option<Duration>,
) -> Result<rusqlite::Connection, String> {
    let conn =
        rusqlite::Connection::open_with_flags(db_path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
            .map_err(|e| format!("Failed to open DB: {e}"))?;
    if let Some(timeout) = timeout {
        conn.busy_timeout(timeout)
            .map_err(|e| format!("Failed to configure DB busy timeout: {e}"))?;
    }
    // Same module write paths get via `configure_wallet_connection`.
    // Needed so read-only history queries can bind txid sets with `rarray`
    // instead of re-scanning `v_transactions` (and its `raw` blobs).
    rusqlite::vtab::array::load_module(&conn)
        .map_err(|e| format!("Failed to load SQLite array module: {e}"))?;
    Ok(conn)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::panic::{catch_unwind, AssertUnwindSafe};

    #[cfg(unix)]
    #[test]
    fn public_lookup_rejects_replacement_before_file_identity_is_recorded() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        drop(rusqlite::Connection::open(path).unwrap());
        let conn = open_existing_wallet_connection(path).unwrap();
        let original = wallet_file_id(path).unwrap();
        assert_eq!(opened_wallet_file_id(&conn).unwrap(), original);

        std::fs::remove_file(path).unwrap();
        drop(rusqlite::Connection::open(path).unwrap());
        // The lookup's SQLite connection alone keeps the original inode live.
        assert_ne!(wallet_file_id(path).unwrap(), original);
        assert!(opened_wallet_file_id(&conn)
            .unwrap_err()
            .contains("wallet changed before the lookup"));
    }

    #[cfg(unix)]
    #[test]
    fn reusing_sync_reader_preserves_sqlite_lock_against_another_process() {
        const PROBE_PATH: &str = "VIZOR_TEST_SYNC_READER_LOCK_DB";
        if let Some(path) = std::env::var_os(PROBE_PATH) {
            let probe = rusqlite::Connection::open_with_flags(
                path,
                rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
            )
            .unwrap();
            probe.busy_timeout(Duration::ZERO).unwrap();
            let result = probe.query_row("SELECT count(*) FROM events", [], |row| {
                row.get::<_, i64>(0)
            });
            assert_eq!(
                result.unwrap_err().sqlite_error_code(),
                Some(rusqlite::ErrorCode::DatabaseBusy)
            );
            return;
        }

        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let writer = rusqlite::Connection::open(&path).unwrap();
        writer
            .execute_batch("PRAGMA journal_mode=DELETE; CREATE TABLE events(id INTEGER)")
            .unwrap();
        let mut reader = WalletDbReader::new(path.to_str().unwrap());
        reader.connection().unwrap();
        writer.execute_batch("BEGIN EXCLUSIVE").unwrap();
        reader.connection().unwrap();

        let test =
            "wallet::db::tests::reusing_sync_reader_preserves_sqlite_lock_against_another_process";
        let probe = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", test])
            .env(PROBE_PATH, &path)
            .output()
            .unwrap();
        let stdout = String::from_utf8_lossy(&probe.stdout);
        assert!(
            probe.status.success() && stdout.contains("1 passed"),
            "{stdout}"
        );
    }

    #[test]
    fn sync_reader_retries_open_and_observes_commits_between_reads() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let mut reader = WalletDbReader::new(path.to_str().unwrap());
        assert!(reader.connection().is_err());
        let writer = rusqlite::Connection::open(&path).unwrap();
        writer
            .execute_batch("CREATE TABLE events(id INTEGER)")
            .unwrap();
        let count = |conn: &rusqlite::Connection| {
            conn.query_row("SELECT COUNT(*) FROM events", [], |r| r.get::<_, i64>(0))
                .unwrap()
        };
        let conn = reader.connection().unwrap();
        conn.pragma_update(None, "cache_size", -1234).unwrap();
        assert_eq!(count(conn), 0);
        assert!(conn.execute("INSERT INTO events VALUES (1)", []).is_err());
        writer.execute("INSERT INTO events VALUES (2)", []).unwrap();
        let conn = reader.connection().unwrap();
        assert_eq!(count(conn), 1);
        let size: i64 = conn
            .pragma_query_value(None, "cache_size", |r| r.get(0))
            .unwrap();
        assert_eq!(size, -1234);
        // Unix permits moving a database while SQLite still has it open.
        #[cfg(unix)]
        {
            drop(writer);
            std::fs::rename(&path, dir.path().join("old.db")).unwrap();
            assert!(reader.connection().is_err());
            let replacement = rusqlite::Connection::open(&path).unwrap();
            replacement
                .execute_batch("CREATE TABLE events(id INTEGER)")
                .unwrap();
            assert_eq!(count(reader.connection().unwrap()), 0);
        }
    }

    /// Every handle the app opens on one wallet counts Enhance content
    /// failures in the same session: three unreadable replies recorded
    /// through one handle suspend the request for every other handle on that
    /// wallet, so opening a fresh handle for the next sync never restores the
    /// allowance. A wallet at another path keeps its own.
    #[test]
    fn every_handle_on_a_wallet_shares_its_enhance_allowance() {
        use zcash_client_backend::data_api::enhance_pir::EnhancementMode;
        use zcash_client_backend::data_api::enhance_pir::{
            EnhancePirRead, EnhancePirSuspension, EnhancePirWork, EnhancePirWrite,
            TransactionEnhancementWork,
        };

        let (dir, path, request) =
            crate::wallet::sync::private_shielding_tests::wallet_with_a_private_memo_query();
        let other_path = dir.path().join("other.db").to_str().unwrap().to_owned();
        std::fs::copy(&path, &other_path).unwrap();
        let network = WalletNetwork::Regtest;
        let open = |path: &str| {
            let mut db = open_wallet_db_with_timeout(path, network, SYNC_DB_BUSY_TIMEOUT).unwrap();
            db.set_enhancement_mode(EnhancementMode::PrivateIronwood);
            db
        };
        let query = TransactionEnhancementWork::Private(EnhancePirWork::Query(request));
        let suspended = TransactionEnhancementWork::Private(EnhancePirWork::Suspended(
            EnhancePirSuspension::Rejected(request),
        ));
        let mut first = open(&path);
        assert!(first
            .transaction_enhancement_work()
            .unwrap()
            .contains(&query));

        for _ in 0..3 {
            first
                .record_ironwood_enhance_unreadable(&[request])
                .unwrap();
        }
        let second = open(&path);
        let work = second.transaction_enhancement_work().unwrap();
        assert!(work.contains(&suspended), "{work:?}");
        assert!(!work.contains(&query));

        let mut other = open(&other_path);
        // The copy starts a separate session with its own failure allowance.
        {
            use zcash_client_backend::data_api::{WalletRead as _, WalletWrite as _};
            let tip = other.chain_height().unwrap().unwrap();
            other.update_chain_tip(tip).unwrap();
        }
        let work = other.transaction_enhancement_work().unwrap();
        assert!(work.contains(&query), "another wallet keeps its allowance");
        assert!(!work.contains(&suspended));
    }

    #[test]
    fn mined_history_is_atomic_and_removed_with_transaction() {
        let conn = rusqlite::Connection::open_in_memory().unwrap();
        ensure_mined_transaction_history(&conn).unwrap();
        conn.execute_batch(
            "CREATE TABLE transactions (txid BLOB PRIMARY KEY, mined_height INTEGER);
            INSERT INTO transactions VALUES (X'01', 100), (X'02', NULL);",
        )
        .unwrap();
        // Existing mined rows are covered when upgrading; initialization is idempotent.
        ensure_mined_transaction_history(&conn).unwrap();
        ensure_mined_transaction_history(&conn).unwrap();
        conn.execute_batch(
            "CREATE TRIGGER reject_history BEFORE INSERT ON vizor_mined_transactions
            BEGIN SELECT RAISE(ABORT, 'injected history failure'); END;",
        )
        .unwrap();
        assert!(conn
            .execute(
                "UPDATE transactions SET mined_height = NULL WHERE txid = X'01'",
                []
            )
            .is_err());
        assert_eq!(
            conn.query_row(
                "SELECT mined_height FROM transactions WHERE txid = X'01'",
                [],
                |r| r.get::<_, i64>(0)
            )
            .unwrap(),
            100
        );
        conn.execute_batch(
            "DROP TRIGGER reject_history;
            BEGIN;
            UPDATE transactions SET mined_height = NULL;
            ROLLBACK;",
        )
        .unwrap();
        let count = || {
            conn.query_row("SELECT COUNT(*) FROM vizor_mined_transactions", [], |r| {
                r.get::<_, i64>(0)
            })
            .unwrap()
        };
        assert_eq!(count(), 0);
        conn.execute("UPDATE transactions SET mined_height = NULL", [])
            .unwrap();
        assert_eq!(count(), 1);
        // An outer conflict policy can override a trigger's INSERT OR IGNORE.
        // Repeated observations must work even with an explicit ABORT policy.
        conn.execute_batch(
            "UPDATE transactions SET mined_height = 100 WHERE txid = X'01';
            UPDATE OR ABORT transactions SET mined_height = NULL WHERE txid = X'01';",
        )
        .unwrap();
        assert_eq!(count(), 1);
        conn.execute("DELETE FROM transactions WHERE txid = X'01'", [])
            .unwrap();
        assert_eq!(count(), 0);
    }

    #[test]
    fn configure_wallet_connection_enables_wal_mode() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let conn = rusqlite::Connection::open(file.path()).unwrap();

        configure_wallet_connection(&conn, Duration::from_millis(1), true).unwrap();

        let journal_mode: String = conn
            .pragma_query_value(None, "journal_mode", |row| row.get(0))
            .unwrap();
        assert_eq!(journal_mode.to_ascii_lowercase(), "wal");
    }

    #[test]
    fn configure_wallet_connection_can_skip_wal_for_read_paths() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let conn = rusqlite::Connection::open(file.path()).unwrap();

        configure_wallet_connection(&conn, Duration::from_millis(1), false).unwrap();

        let journal_mode: String = conn
            .pragma_query_value(None, "journal_mode", |row| row.get(0))
            .unwrap();
        assert_ne!(journal_mode.to_ascii_lowercase(), "wal");
    }

    #[test]
    fn with_wallet_db_write_lock_runs_closure() {
        let mut called = false;

        with_wallet_db_write_lock("test", || {
            called = true;
        });

        assert!(called);
    }

    #[test]
    fn deadline_does_not_wait_for_a_busy_writer() {
        // A private lock: parallel tests keep the global one busy and can
        // starve a polling acquirer past any deadline. Acquiring it does not
        // touch the global write epoch that other tests assert on.
        let lock = Mutex::new(());
        let (entered_tx, entered_rx) = std::sync::mpsc::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();
        std::thread::scope(|scope| {
            let busy = &lock;
            scope.spawn(move || {
                let _guard = busy.lock().unwrap();
                entered_tx.send(()).unwrap();
                release_rx.recv().unwrap();
            });
            entered_rx.recv().unwrap();
            let result = lock_until(
                &lock,
                "test.deadline",
                Instant::now() + Duration::from_millis(20),
            );
            release_tx.send(()).unwrap();
            assert!(result.is_err());
        });
        assert!(lock_until(
            &lock,
            "test.after_deadline",
            Instant::now() + Duration::from_secs(5),
        )
        .is_ok());
    }

    #[test]
    fn write_lock_epoch_is_odd_inside_critical_section() {
        // Under `cargo test` parallelism other suites may hold the write lock,
        // so only assert the epoch parity that is exclusive to our section.
        with_wallet_db_write_lock("test_epoch", || {
            assert_eq!(wallet_db_write_epoch() % 2, 1);
        });
    }

    #[test]
    fn write_lock_epoch_completes_on_unwind() {
        let result = catch_unwind(AssertUnwindSafe(|| {
            with_wallet_db_write_lock("test_panic", || {
                panic!("force unwind while write epoch is odd");
            });
        }));
        assert!(result.is_err());

        // The Drop guard must have made the epoch even again and released the
        // mutex; otherwise this acquisition would hang or see a stuck odd epoch
        // owned by the panicked section.
        with_wallet_db_write_lock("test_after_panic", || {
            assert_eq!(wallet_db_write_epoch() % 2, 1);
        });
    }
}
