// Each integration-test binary imports only the helpers it exercises.
#![allow(dead_code)]

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{LazyLock, Mutex, MutexGuard};

use rust_lib_zcash_wallet::api::{sync as sync_api, wallet as wallet_api};
use tempfile::TempDir;
use uuid::Uuid;

pub const REGTEST_NETWORK: &str = "regtest";
static REGTEST_LOCK: LazyLock<Mutex<()>> = LazyLock::new(|| Mutex::new(()));

pub struct SaplingParams {
    pub spend_path: String,
    pub output_path: String,
}

pub fn repo_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("rust crate should live under repo root")
        .to_path_buf()
}

pub fn exclusive_regtest() -> MutexGuard<'static, ()> {
    match REGTEST_LOCK.lock() {
        Ok(guard) => guard,
        Err(poisoned) => poisoned.into_inner(),
    }
}

pub fn lightwalletd_url() -> String {
    let port: u16 = std::env::var("VIZOR_E2E_LWD_PORT")
        .expect("launch this test via scripts/e2e/e2e_fast_runner.py")
        .parse()
        .unwrap();
    format!("http://127.0.0.1:{port}")
}

fn control(args: &[&str]) -> String {
    let output = Command::new("python3")
        .arg(repo_root().join("scripts/e2e/regtest_chain.py"))
        .args(args)
        .stderr(std::process::Stdio::inherit())
        .output()
        .expect("run regtest control");
    assert!(output.status.success(), "regtest control failed");
    String::from_utf8(output.stdout).expect("regtest control output")
}

pub fn fund_spendable(address: &str, minimum: u64) -> Vec<String> {
    control(&["fund", address, &minimum.to_string()])
        .lines()
        .map(str::to_owned)
        .collect()
}

fn configure_upgrades() -> u32 {
    let height: u32 = std::env::var("VIZOR_E2E_NU63")
        .expect("launch this test via scripts/e2e/e2e_fast_runner.py")
        .parse()
        .unwrap();
    rust_lib_zcash_wallet::api::simple::configure_regtest_ironwood_activation_height(height)
        .expect("configure regtest");
    if let Ok(nu7_raw) = std::env::var("VIZOR_E2E_NU7") {
        let nu7: u32 = nu7_raw.parse().expect("parse VIZOR_E2E_NU7");
        if nu7 != u32::MAX {
            rust_lib_zcash_wallet::api::simple::configure_regtest_nu7_activation_height(nu7)
                .expect("configure regtest NU7");
        }
    }
    if let Ok(nu8_raw) = std::env::var("VIZOR_E2E_NU8") {
        let nu8: u32 = nu8_raw.parse().expect("parse VIZOR_E2E_NU8");
        if nu8 != u32::MAX {
            let pq: u32 = std::env::var("VIZOR_E2E_PQ")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(nu8);
            rust_lib_zcash_wallet::api::simple::configure_bonsai_regtest(nu8, pq)
                .expect("configure regtest NU8/Bonsai");
        }
    }
    height
}

pub fn ensure_regtest_up() {
    let height = configure_upgrades();
    let chain = wallet_api::get_chain_upgrade_status(lightwalletd_url(), REGTEST_NETWORK.into())
        .expect("check isolated chain");
    assert_eq!(chain.nu6_3_activation_height, Some(u64::from(height)));
    assert!(chain.ironwood_active_at_tip);
}

pub fn prepare_ironwood_chain() -> u32 {
    assert!(matches!(
        std::env::var("VIZOR_E2E_BACKEND").as_deref(),
        Ok("zakura" | "zebra")
    ));
    let activation = configure_upgrades();
    assert_eq!(
        current_tip_height(),
        2,
        "expected a fresh pre-activation chain"
    );
    activation
}

pub fn fund_orchard(amount: u64, addresses: &[&str]) {
    let status = Command::new(repo_root().join("scripts/nu7-regtest/fund-orchard.py"))
        .arg("--funder")
        .arg(std::env::var("VIZOR_E2E_ORCHARD_FUNDER").expect("missing Orchard signer"))
        .arg("--amount-zatoshi")
        .arg(amount.to_string())
        .args(addresses)
        .status()
        .expect("fund pre-activation Orchard notes");
    assert!(status.success(), "Orchard funding failed");
}

pub fn activate_ironwood(activation: u32) {
    let tip = u32::try_from(current_tip_height()).unwrap();
    assert!(tip < activation);
    mine_blocks(activation - tip);
    assert_eq!(current_tip_height(), u64::from(activation));
}

pub fn reorg_pending_claim(fork: u64, txids: &str) {
    let height = fork.to_string();
    let mut args = vec!["reorg-pending", height.as_str()];
    args.extend(txids.split(','));
    control(&args);
}

pub fn mine_blocks(blocks: u32) {
    control(&["mine", &blocks.to_string()]);
}

// Exact payments use one external transaction, including on Zebra, where
// ordinary spendable funding may produce multiple coinbase outputs.
pub fn fund_wallet(unified_address: &str, amount_zec: &str) -> String {
    control(&["fund-exact", unified_address, amount_zec])
        .trim()
        .to_owned()
}

pub fn current_tip_height() -> u64 {
    wallet_api::get_latest_block_height(lightwalletd_url(), "regtest".into())
        .expect("failed to fetch regtest chain tip")
}

pub fn default_birthday() -> u64 {
    // Isolated chains mine a bootstrap block before funding. Use its tree
    // state so the wallet never needs a synthetic genesis response.
    2
}

pub fn create_wallet(account_name: &str) -> (TempDir, wallet_api::WalletCreationResult) {
    create_wallet_with_birthday(account_name, Some(default_birthday()))
}

pub fn create_wallet_with_birthday(
    account_name: &str,
    birthday_height: Option<u64>,
) -> (TempDir, wallet_api::WalletCreationResult) {
    let tempdir = tempfile::tempdir().expect("tempdir");
    let db_path = tempdir.path().join("zcash_wallet.db");
    let result = wallet_api::create_wallet(
        REGTEST_NETWORK.into(),
        path_str(&db_path),
        birthday_height,
        Some(account_name.into()),
    )
    .expect("create_wallet");
    (tempdir, result)
}

pub fn import_wallet_with_birthday(
    mnemonic: &str,
    account_name: &str,
    birthday_height: Option<u64>,
) -> (TempDir, wallet_api::WalletImportResult) {
    import_wallet_with_passphrase_and_birthday(mnemonic, "", account_name, birthday_height)
}

pub fn import_wallet_with_passphrase_and_birthday(
    mnemonic: &str,
    bip39_passphrase: &str,
    account_name: &str,
    birthday_height: Option<u64>,
) -> (TempDir, wallet_api::WalletImportResult) {
    let tempdir = tempfile::tempdir().expect("tempdir");
    let db_path = tempdir.path().join("zcash_wallet.db");
    let result = wallet_api::import_wallet(
        mnemonic.into(),
        bip39_passphrase.into(),
        birthday_height,
        REGTEST_NETWORK.into(),
        path_str(&db_path),
        Some(account_name.into()),
    )
    .expect("import_wallet");
    (tempdir, result)
}

pub fn add_account_with_birthday(
    db_path: &Path,
    account_name: &str,
    mnemonic: &str,
    birthday_height: Option<u64>,
) -> wallet_api::AccountCreationResult {
    wallet_api::add_account(
        path_str(db_path),
        REGTEST_NETWORK.into(),
        account_name.into(),
        mnemonic.into(),
        String::new(),
        birthday_height,
    )
    .expect("add_account")
}

pub fn list_accounts(db_path: &Path) -> Vec<wallet_api::AccountInfo> {
    wallet_api::list_accounts(path_str(db_path), REGTEST_NETWORK.into()).expect("list_accounts")
}

pub fn sync_wallet(db_path: &Path) {
    sync_api::run_full_sync_blocking(
        path_str(db_path),
        lightwalletd_url(),
        REGTEST_NETWORK.into(),
        1,
    )
    .expect("run_full_sync_blocking");
}

pub fn get_balance(db_path: &Path, account_uuid: &str) -> sync_api::WalletBalance {
    sync_api::get_balance(
        path_str(db_path),
        REGTEST_NETWORK.into(),
        account_uuid.into(),
    )
    .expect("get_balance")
}

pub fn get_transaction_history(
    db_path: &Path,
    account_uuid: &str,
) -> Vec<sync_api::TransactionInfo> {
    sync_api::get_transaction_history(
        path_str(db_path),
        REGTEST_NETWORK.into(),
        Some(20),
        account_uuid.into(),
    )
    .expect("get_transaction_history")
}

pub fn path_str(path: &Path) -> String {
    path.to_str().expect("utf-8 path").to_string()
}

// --- VZR-89 scan_queue helpers (orphaned-range rescue tests) --------------

/// Lowest birthday across surviving accounts — the threshold below which any
/// pending scan range is orphaned.
pub fn min_account_birthday(db_path: &Path) -> i64 {
    let conn = rusqlite::Connection::open(db_path).expect("open wallet db");
    conn.query_row("SELECT MIN(birthday_height) FROM accounts", [], |r| {
        r.get(0)
    })
    .expect("min birthday")
}

/// True if any pending (priority > Scanned) scan range starts below `height`.
pub fn has_pending_scan_below(db_path: &Path, height: i64) -> bool {
    let conn = rusqlite::Connection::open(db_path).expect("open wallet db");
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM scan_queue WHERE block_range_start < ?1 AND priority > 10)",
        [height],
        |r| r.get(0),
    )
    .expect("query scan_queue")
}

/// Simulate a wallet already stuck by a PRE-FIX account deletion: demote the
/// (normally Ignored) sub-birthday range to Historic so it looks like the
/// orphan librustzcash leaves behind after deleting an old-birthday account.
/// Returns the number of rows flipped to Historic.
pub fn inject_orphaned_historic_below(db_path: &Path, height: i64) -> usize {
    let conn = rusqlite::Connection::open(db_path).expect("open wallet db");
    conn.execute(
        "UPDATE scan_queue SET priority = 20 WHERE block_range_end <= ?1 AND priority = 0",
        [height],
    )
    .expect("inject orphaned historic range")
}

/// Simulate the harder pre-fix stuck state: a deleted old-birthday account that
/// was only PARTIALLY synced leaves a `Scanned` (priority 10) range below the
/// surviving birthday, followed by an `Ignored` gap up to the birthday. This is
/// the configuration that pins librustzcash's `block_fully_scanned` and blocks
/// sync completion until the rescue prune demotes the leftover Scanned range.
pub fn inject_orphaned_scanned_below(db_path: &Path, birthday: i64) {
    assert!(
        birthday > 2,
        "birthday must leave room for a sub-birthday range"
    );
    let mid = birthday / 2 + 1;
    let conn = rusqlite::Connection::open(db_path).expect("open wallet db");
    conn.execute(
        "DELETE FROM scan_queue WHERE block_range_end <= ?1",
        [birthday],
    )
    .expect("clear sub-birthday ranges");
    conn.execute(
        "INSERT INTO scan_queue (block_range_start, block_range_end, priority) VALUES (1, ?1, 10)",
        [mid],
    )
    .expect("inject leftover scanned range");
    conn.execute(
        "INSERT INTO scan_queue (block_range_start, block_range_end, priority) VALUES (?1, ?2, 0)",
        [mid, birthday],
    )
    .expect("inject ignored gap");
}

pub fn execute_send(
    db_path: &Path,
    sender_account_uuid: &str,
    sender_mnemonic: &str,
    to_address: &str,
    amount_zatoshi: u64,
) -> String {
    let send_flow_id = "regtest-send-flow";
    let proposal = sync_api::propose_send(
        path_str(db_path),
        REGTEST_NETWORK.into(),
        sender_account_uuid.into(),
        send_flow_id.into(),
        to_address.into(),
        amount_zatoshi,
        None,
        None,
    )
    .expect("propose_send");

    let sapling_params = if proposal.needs_sapling_params {
        Some(
            sapling_params().expect(
                "proposal needs Sapling params, but REGTEST_SAPLING_PARAMS_DIR is missing or incomplete",
            ),
        )
    } else {
        None
    };

    sync_api::execute_proposal(
        path_str(db_path),
        lightwalletd_url(),
        proposal.proposal_id,
        send_flow_id.into(),
        sender_mnemonic.as_bytes().to_vec(),
        sapling_params.as_ref().map(|p| p.spend_path.clone()),
        sapling_params.as_ref().map(|p| p.output_path.clone()),
    )
    .expect("execute_proposal")
    .txids
}

pub fn assert_confirmed_receives(history: &[sync_api::TransactionInfo], txids: &[String]) {
    assert!(!txids.is_empty(), "funding should return transaction IDs");
    assert_eq!(
        positive_history_count(history),
        txids.len(),
        "unexpected incoming transactions"
    );
    for txid in txids {
        let id = zcash_protocol::TxId::from_hex(txid).expect("funding transaction ID");
        let history_id = hex::encode(id.as_ref());
        let tx = history
            .iter()
            .find(|tx| tx.txid_hex == history_id)
            .expect("funding transaction missing from wallet history");
        assert!(tx.mined_height > 0 && tx.account_balance_delta > 0);
        println!(
            "confirmed receive {txid} at height {}: {} zatoshi",
            tx.mined_height, tx.account_balance_delta
        );
    }
}

pub fn positive_history_count(history: &[sync_api::TransactionInfo]) -> usize {
    history
        .iter()
        .filter(|tx| tx.account_balance_delta > 0)
        .count()
}

pub fn history_txids(history: &[sync_api::TransactionInfo]) -> Vec<String> {
    history.iter().map(|tx| tx.txid_hex.clone()).collect()
}

pub fn unique_account_uuids(accounts: &[wallet_api::AccountInfo]) -> usize {
    let ids: std::collections::HashSet<Uuid> = accounts
        .iter()
        .map(|a| Uuid::parse_str(&a.uuid).expect("valid account uuid"))
        .collect();
    ids.len()
}

pub fn sapling_params() -> Option<SaplingParams> {
    let dir = std::env::var("REGTEST_SAPLING_PARAMS_DIR").ok()?;
    let dir = PathBuf::from(dir);
    let spend_path = dir.join("sapling-spend.params");
    let output_path = dir.join("sapling-output.params");
    if spend_path.is_file() && output_path.is_file() {
        Some(SaplingParams {
            spend_path: path_str(&spend_path),
            output_path: path_str(&output_path),
        })
    } else {
        None
    }
}
