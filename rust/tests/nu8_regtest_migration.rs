//! Crosses NU8 with an Orchard-to-Ironwood migration on a zakurad and ztreamerd regtest
//! chain (`scripts/nu8-regtest`). Checks the migration rows of the tip table in
//! `docs/network-upgrades.md`: parts stay unsent from A-11, the run ends as
//! `stopped_by_upgrade` once A-1 is scanned, and a new run moves the rest after A.
//!
//! It also checks ZIP 219 after A: Orchard funds may not pay a Sapling address.
//!
//! Blocked on the current stack: zakurad mines no Orchard coinbase ("Miner address needs an
//! Ironwood-compatible or transparent receiver"), and the wallet's builder refuses Orchard
//! transactions before NU6.3 ("Cannot create Orchard transactions without an Orchard anchor,
//! or before NU6.3 activation"), so the chain never holds Orchard notes. The test shields
//! mature transparent coinbase into Orchard before NU6.3 and fails at that step until one
//! of the two changes. Run it with:
//!
//! ```text
//! NU8_REGTEST_LANE=3 NU8_REGTEST_NU63_HEIGHT=220 NU8_REGTEST_NU7_HEIGHT=220 \
//!   NU8_REGTEST_NU8_HEIGHT=360 NU8_REGTEST_TEST=nu8_regtest_migration \
//!   scripts/nu8-regtest/run-rust-test.sh
//! ```

mod nu8_regtest;

use nu8_regtest::*;
use rust_lib_zcash_wallet::api::sync as sync_api;

const PENDING_PASSWORD: &str = "nu8-regtest-password";
const PENDING_SALT_BASE64: &str = "AAECAwQFBgcICQoLDA0ODw==";
const COINBASE_MATURITY: u64 = 100;
/// Early enough that preparation finishes and parts fall due before NU8 under fast
/// migration timing (delays of at most 48 blocks).
const RUN_START_BEFORE_NU8: u64 = 100;
/// The app's polling makes several broadcast passes per 25-second block.
const BROADCASTS_PER_BLOCK: usize = 3;
/// Blocks past the last scheduled height before a waiting run fails the test.
const SCHEDULE_SLACK_BLOCKS: u64 = 20;
/// Migrations hold from the tip 11 blocks before activation.
const MIGRATION_HOLD_BLOCKS: u64 = 11;

#[test]
#[ignore = "requires the NU8 regtest chain (scripts/nu8-regtest)"]
fn migration_is_held_and_stopped_at_nu8_then_resumes() {
    let heights = configure_wallet();
    let a = heights.nu8;
    rust_lib_zcash_wallet::api::simple::configure_fast_testnet_migration(true);
    run_harness("up.sh", &[]);
    let start = latest_height();
    // Transparent coinbase matures, then shields into Orchard before NU6.3's send hold.
    assert!(
        start + 2 + COINBASE_MATURITY + 1 < heights.nu6_3 - 4,
        "NU6.3 at {} leaves no room to shield mature coinbase into Orchard; the tip is {start}",
        heights.nu6_3
    );
    assert!(
        heights.nu6_3 + 2 + RUN_START_BEFORE_NU8 <= a,
        "NU8 at {a} leaves no room to prepare a run after NU6.3"
    );

    let wallet = Wallet::create("NU8 migration");
    run_harness(
        "fund-coinbase.sh",
        &[
            &wallet.transparent_address,
            "2",
            &COINBASE_MATURITY.to_string(),
        ],
    );
    wallet.sync();
    let shielding = wallet.shield().unwrap_or_else(|error| {
        panic!(
            "this chain cannot create Orchard notes before NU6.3, so the migration rows \
                 cannot run (see the module docs): {error}"
        )
    });
    mine_to(heights.nu6_3 + 2);
    wallet.sync();
    assert!(
        mined_height(&shielding).is_some_and(|height| height < heights.nu6_3),
        "the shielding mines before NU6.3"
    );
    let funded = wallet.balance();
    assert!(
        funded.orchard > 0,
        "no Orchard funds: {}",
        describe(&funded)
    );
    eprintln!(
        "nu8: funded at tip {}: {}",
        latest_height(),
        describe(&funded)
    );

    mine_to(a - RUN_START_BEFORE_NU8);
    wallet.sync();
    let first = migrate(&wallet);
    assert_eq!(
        first.status, "waiting_denom_confirmations",
        "{:?}",
        first.message
    );
    let first_run_id = status(&wallet).active_run_id.expect("first run is active");

    let window = rust_lib_zcash_wallet::api::wallet::get_network_upgrade_window(
        NETWORK.into(),
        latest_height(),
    )
    .expect("read the upgrade window")
    .expect("NU8 is ahead");
    assert_eq!(window.next_activation_height, a);
    let hold_starts = a - MIGRATION_HOLD_BLOCKS;
    while status(&wallet).phase != "broadcast_scheduled" {
        assert!(
            latest_height() < hold_starts,
            "preparation was still running at {}",
            latest_height()
        );
        mine(1);
        wallet.sync();
        advance(&wallet);
    }
    let first_due = run_parts(&wallet, &first_run_id)
        .iter()
        .map(|part| part.scheduled_height)
        .min()
        .expect("the first run schedules parts");
    assert!(
        first_due < a,
        "a part must fall due before NU8 to exercise the hold: first at {first_due}"
    );
    eprintln!("nu8: run {first_run_id} scheduled, first part due at {first_due}, A={a}");

    // The app stays closed until the hold, so every part is still unsent there.
    mine_to(hold_starts);
    while latest_height() < a - 1 {
        wallet.sync();
        advance(&wallet);
        assert!(
            mempool_migration_txids(&wallet, &first_run_id).is_empty(),
            "a migration part was broadcast inside the hold window at {}",
            latest_height()
        );
        mine(1);
    }
    eprintln!("nu8: A-11 to A-2: no migration part broadcast");

    // A-1: old-branch parts stay held, and the scan of A-1 stops the run.
    wallet.sync();
    advance(&wallet);
    assert!(
        mempool_migration_txids(&wallet, &first_run_id).is_empty(),
        "an old-branch part was broadcast at A-1"
    );
    let held = run_parts(&wallet, &first_run_id);
    assert!(
        held.iter()
            .any(|part| part.status == "scheduled" && part.scheduled_height < a),
        "a part due before NU8 was held"
    );
    assert!(
        held.iter().all(|part| part.status != "broadcasted"),
        "no part is left in flight at the upgrade"
    );
    let held_statuses = part_statuses(&held);
    let stopped = status(&wallet);
    assert_eq!(
        stopped.phase, "stopped_by_upgrade",
        "the run stops once the block before NU8 is scanned: {:?}",
        stopped.message
    );
    assert!(
        stopped.active_run_id.is_none(),
        "a stopped run is a receipt"
    );
    let after_stop = wallet.balance();
    eprintln!(
        "nu8: A-1 scanned: run stopped_by_upgrade; balance {}",
        describe(&after_stop)
    );

    // After A, ZIP 219 refuses Orchard funds paying a Sapling address.
    mine(1);
    wallet.sync();
    let deposit = wallet.send_to(&sapling_address());
    assert!(
        deposit
            .as_ref()
            .is_err_and(|e| e.contains(SAPLING_DEPOSIT_TEXT)),
        "Sapling deposit after A: {deposit:?}"
    );
    eprintln!("nu8: after A, Orchard funds paying a Sapling address are refused (ZIP 219)");

    // A new run moves the rest under NU8.
    let second = migrate(&wallet);
    let second_run_id = status(&wallet).active_run_id.expect("second run is active");
    assert_ne!(second_run_id, first_run_id);
    let preparation_deadline = latest_height() + RUN_START_BEFORE_NU8 * 3;
    loop {
        let current = status(&wallet);
        if current.phase == "broadcast_scheduled" {
            break;
        }
        assert_eq!(
            current.active_run_id.as_deref(),
            Some(second_run_id.as_str())
        );
        assert!(
            latest_height() < preparation_deadline,
            "second run preparation is still {} at {}: {:?}",
            current.phase,
            latest_height(),
            current.message
        );
        mine(1);
        wallet.sync();
        advance(&wallet);
    }
    let second_parts = run_parts(&wallet, &second_run_id);
    assert!(!second_parts.is_empty(), "the second run schedules parts");
    let last_scheduled = second_parts
        .iter()
        .map(|part| part.scheduled_height)
        .max()
        .unwrap_or_default();
    let mut phase = second.status;
    while phase != "complete" {
        assert!(
            latest_height() <= last_scheduled + SCHEDULE_SLACK_BLOCKS,
            "second run still {phase} at {}",
            latest_height()
        );
        mine(1);
        wallet.sync();
        advance(&wallet);
        phase = status(&wallet).phase;
    }
    for part in run_parts(&wallet, &second_run_id) {
        assert_eq!(
            branch_id(&part.txid_hex),
            NU8_BRANCH_ID,
            "second-run part {} is on the NU8 branch",
            part.txid_hex
        );
    }

    // The stopped run stays a receipt: the later run neither reopens nor retires it.
    assert_eq!(
        run_phases(&wallet),
        vec![
            (first_run_id.clone(), "stopped_by_upgrade".to_string()),
            (second_run_id, "complete".to_string()),
        ]
    );
    assert_eq!(
        part_statuses(&run_parts(&wallet, &first_run_id)),
        held_statuses,
        "the stopped run's parts are untouched"
    );
    let migrated = wallet.balance();
    assert!(migrated.ironwood > 0, "{}", describe(&migrated));
    assert!(migrated.orchard < funded.orchard, "{}", describe(&migrated));
    eprintln!(
        "nu8: second run complete on the NU8 branch at {}; balance {}",
        latest_height(),
        describe(&migrated)
    );
}

struct Part {
    status: String,
    scheduled_height: u64,
    txid_hex: String,
}

fn status(wallet: &Wallet) -> sync_api::MigrationStatus {
    sync_api::get_orchard_migration_status(
        wallet.db.clone(),
        NETWORK.to_string(),
        wallet.account_uuid.clone(),
    )
    .expect("read migration status")
}

/// Starts a run when none is active; otherwise continues the active one.
fn migrate(wallet: &Wallet) -> sync_api::IronwoodMigrationResult {
    let approved_schedule = if status(wallet).active_run_id.is_some() {
        Vec::new()
    } else {
        sync_api::get_orchard_migration_private_plan(
            wallet.db.clone(),
            NETWORK.to_string(),
            wallet.account_uuid.clone(),
            false,
        )
        .expect("read migration plan")
        .map(|plan| plan.scheduled_transfers)
        .unwrap_or_default()
    };
    sync_api::migrate_orchard_to_ironwood(
        wallet.db.clone(),
        lightwalletd_url(),
        NETWORK.to_string(),
        wallet.account_uuid.clone(),
        wallet.mnemonic.as_bytes().to_vec(),
        PENDING_PASSWORD.to_string(),
        PENDING_SALT_BASE64.to_string(),
        approved_schedule,
        false,
    )
    .expect("migrate Orchard to Ironwood")
}

/// Does what the foreground app does each block for an active run. The app
/// broadcasts one due part per pass.
fn advance(wallet: &Wallet) {
    let current = status(wallet);
    if current.active_run_id.is_none() {
        return;
    }
    if current.phase != "broadcast_scheduled" {
        migrate(wallet);
        return;
    }
    for _ in 0..BROADCASTS_PER_BLOCK {
        sync_api::broadcast_one_due_orchard_migration_transaction(
            wallet.db.clone(),
            lightwalletd_url(),
            NETWORK.to_string(),
            wallet.account_uuid.clone(),
            PENDING_PASSWORD.to_string(),
            PENDING_SALT_BASE64.to_string(),
            None,
        )
        .expect("broadcast a due migration part");
    }
}

fn mempool_migration_txids(wallet: &Wallet, run_id: &str) -> Vec<String> {
    let mempool: Vec<String> = rpc("getrawmempool", "[]")
        .as_array()
        .expect("mempool is a list")
        .iter()
        .filter_map(|txid| txid.as_str().map(str::to_string))
        .collect();
    run_parts(wallet, run_id)
        .into_iter()
        .map(|part| part.txid_hex)
        .filter(|txid| mempool.contains(txid) || mempool.contains(&reversed_hex(txid)))
        .collect()
}

fn run_parts(wallet: &Wallet, run_id: &str) -> Vec<Part> {
    let conn = rusqlite::Connection::open(&wallet.db).expect("open wallet DB");
    let mut stmt = conn
        .prepare(
            "SELECT status, scheduled_height, txid_hex
             FROM vizor_migration_pending_txs
             WHERE run_id = ?1
             ORDER BY part_index",
        )
        .expect("prepare part query");
    stmt.query_map([run_id], |row| {
        Ok(Part {
            status: row.get(0)?,
            scheduled_height: row.get(1)?,
            txid_hex: row.get(2)?,
        })
    })
    .expect("query parts")
    .collect::<Result<_, _>>()
    .expect("read parts")
}

fn part_statuses(parts: &[Part]) -> Vec<(String, String)> {
    parts
        .iter()
        .map(|part| (part.txid_hex.clone(), part.status.clone()))
        .collect()
}

fn run_phases(wallet: &Wallet) -> Vec<(String, String)> {
    let conn = rusqlite::Connection::open(&wallet.db).expect("open wallet DB");
    let mut stmt = conn
        .prepare("SELECT run_id, phase FROM vizor_migration_runs ORDER BY created_at_ms")
        .expect("prepare run query");
    stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
        .expect("query runs")
        .collect::<Result<_, _>>()
        .expect("read runs")
}
