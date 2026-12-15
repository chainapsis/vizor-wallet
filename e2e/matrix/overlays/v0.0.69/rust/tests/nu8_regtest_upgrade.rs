//! Plan step A5: what `mobile/v0.0.69` does when it crosses NU8 on a zakurad and ztreamerd
//! regtest chain (`scripts/nu8-regtest`). The build has no compiled NU8 height on Regtest. It
//! learns NU8 only from the indexer's `GetLightdInfo` before each send or shielding
//! (`rust/src/wallet/sync_engine/rpc_upgrades.rs`), and it trusts the one server on Regtest.
//!
//! The test configures only NU6.3 and NU7. It mines one block at a time and records, for each
//! step, whether the wallet accepts or refuses the transaction, the transaction's branch ID,
//! expiry and mined height, and the balance. It asserts only what the harness needs, so one run
//! reports every row. Rows are printed as `nu8-v069:` lines and as a table at the end.
//!
//! The A-5 row signs an NU7-branch send with expiry A-1 and then restarts zakurad, which drops
//! its mempool. Each wallet sync resubmits unmined, unexpired transactions, so by default the
//! next sync puts it back and it mines before A. With `NU8_V069_KEEP_A5_OUT=1`, zakurad also
//! restarts before blocks A-3, A-2 and A-1, so the transaction misses every pre-NU8 block, as
//! one would on mainnet if no miner includes it before A. Later rows check whether the wallet
//! releases its notes, and whether the node rejects the same bytes at A-2, A-1 and A.
//!
//! v0.0.69 refuses a Regtest NU7 height that does not follow NU6.3, so this file and the copied
//! `lib.sh` default to NU6.3=2, NU7=3, NU8=300 (main's lane uses NU7=2).
//!
//! Run with `NU8_REGTEST_LANE=7 scripts/nu8-regtest/run-rust-test.sh`.

use std::path::{Path, PathBuf};
use std::process::Command;

use rust_lib_zcash_wallet::api::{simple as simple_api, sync as sync_api, wallet as wallet_api};

const NETWORK: &str = "regtest";
const NU8_BRANCH_ID: u32 = 0x42e1_3092;
const NU7_BRANCH_ID: u32 = 0x7719_0ad9;
const SEND_ZATOSHI: u64 = 1_000_000;
/// Blocks that funding takes after the starting tip: five coinbase blocks and maturity.
const FUNDING_BLOCKS: u64 = 5 + 100;
/// The harness's anyone-can-spend miner address. `fund-coinbase.sh` with this address restarts
/// zakurad, which drops its mempool, and mines one ordinary block.
const OP_TRUE_ADDRESS: &str = "t2SRyAR26tXTnZHfpa3jPqeyYmxCbAZxUnh";

#[test]
#[ignore = "requires the NU8 regtest chain (scripts/nu8-regtest)"]
fn v0_0_69_crosses_nu8_from_lightd_info() {
    let heights = configure_wallet();
    let a = heights.nu8;
    let keep_a5_out = std::env::var("NU8_V069_KEEP_A5_OUT").is_ok_and(|v| v == "1");
    let mut report = Report::default();
    run_harness("up.sh", &[]);
    assert!(
        latest_height() + FUNDING_BLOCKS + 12 <= a,
        "NU8 at {a} leaves no room to fund before A-12; reset the lane or raise NU8_REGTEST_NU8_HEIGHT"
    );
    log(&format!(
        "heights NU6.3={} NU7={} NU8={a}; wallet configured with NU6.3 and NU7 only; keep the A-5 tx out of blocks: {keep_a5_out}",
        heights.nu6_3, heights.nu7
    ));
    log_lightd("start");
    // The compiled path, which the Send screen reads for its hold copy.
    log(&format!(
        "compiled upgrade window at A-20: {}",
        describe_window(a - 20)
    ));

    let wallet = Wallet::create("NU8 v0.0.69");
    // Ironwood coinbase for sends, transparent coinbase for shielding. Both need 100 confirmations.
    run_harness("fund-coinbase.sh", &[&wallet.unified_address, "3", "0"]);
    run_harness(
        "fund-coinbase.sh",
        &[&wallet.transparent_address, "2", "100"],
    );
    wallet.sync();
    let funded = wallet.balance();
    log(&format!(
        "funded at tip {}: {}",
        latest_height(),
        describe(&funded)
    ));
    report.balance("fund", latest_height(), &funded);
    assert!(funded.ironwood > 0, "no Ironwood funds: {}", describe(&funded));
    assert!(
        funded.transparent > 0,
        "no transparent funds: {}",
        describe(&funded)
    );

    // A-12: an ordinary send.
    mine_to(a - 12);
    wallet.sync();
    log_lightd("A-12");
    let early = wallet.send_to_self(a, "A-12");
    report.attempt(&early);
    mine(1);
    wallet.sync();
    report.after_mining(&wallet, &early, a);
    report.balance("A-12 mined", latest_height(), &wallet.balance());

    // A-5: the last tip outside the hold. The send is signed on the NU7 branch with expiry A-1.
    // Restarting zakurad drops it from the mempool, so it misses every pre-NU8 block.
    mine_to(a - 5);
    wallet.sync();
    let before_dropped = wallet.balance();
    report.balance("A-5 before send", latest_height(), &before_dropped);
    let dropped = wallet.send_to_self(a, "A-5 (mempool dropped)");
    report.attempt(&dropped);
    let dropped_raw = dropped
        .txid
        .as_deref()
        .and_then(|txid| wallet.tx_facts(txid))
        .and_then(|facts| facts.raw_hex);
    report.balance("A-5 after send", latest_height(), &wallet.balance());
    run_harness("fund-coinbase.sh", &[OP_TRUE_ADDRESS, "1", "0"]);
    if let Some(txid) = dropped.txid.as_deref() {
        log(&format!(
            "after the zakurad restart at tip {}: node has the A-5 tx: {}; mempool {}",
            latest_height(),
            try_rpc("getrawtransaction", &format!("[\"{txid}\", 1]")).is_ok(),
            try_rpc("getrawmempool", "[]")
                .map(|v| v.to_string())
                .unwrap_or_else(|e| e)
        ));
    }

    // A-4 to A-2: main refuses sends and shielding here with the hold message.
    for tip in [a - 4, a - 3, a - 2] {
        if latest_height() < tip {
            mine_next(keep_a5_out);
        }
        assert_eq!(latest_height(), tip, "one block per step");
        wallet.sync();
        let label = format!("A-{}", a - tip);
        if tip == a - 4 {
            log_lightd(&label);
        }
        log(&format!(
            "{label}: compiled upgrade window: {}",
            describe_window(tip)
        ));
        let before = wallet.balance();
        let send = wallet.send_to_self(a, &label);
        report.attempt(&send);
        let shield = wallet.shield(a, &label);
        report.attempt(&shield);
        let after = wallet.balance();
        report.balance(&format!("{label} after attempts"), tip, &after);
        log(&format!(
            "{label}: spendable before {} after {}; locked before {} after {}",
            before.spendable, after.spendable, before.locked, after.locked
        ));
        if tip == a - 2 {
            if let Some(raw) = dropped_raw.as_deref() {
                report.rebroadcast(&label, tip, raw);
            }
        }
    }

    // A-1: the next block is A, on the NU8 branch.
    mine_next(keep_a5_out);
    assert_eq!(latest_height(), a - 1, "one block per step");
    wallet.sync();
    log_lightd("A-1");
    report.dropped_status(&wallet, &dropped, "A-1");
    if let Some(raw) = dropped_raw.as_deref() {
        report.rebroadcast("A-1", a - 1, raw);
    }
    report.balance("A-1 before attempts", a - 1, &wallet.balance());
    let edge_send = wallet.send_to_self(a, "A-1");
    report.attempt(&edge_send);
    let edge_shield = wallet.shield(a, "A-1");
    report.attempt(&edge_shield);
    mine(1);
    wallet.sync();
    log_lightd("A");
    report.after_mining(&wallet, &edge_send, a);
    report.after_mining(&wallet, &edge_shield, a);
    report.dropped_status(&wallet, &dropped, "A");
    report.balance("A", a, &wallet.balance());
    if let Some(raw) = dropped_raw.as_deref() {
        report.rebroadcast("A", a, raw);
    }

    // A+1: the indexer reports branch 42e13092 and no pending upgrade.
    mine(1);
    wallet.sync();
    log_lightd("A+1");
    let late = wallet.send_to_self(a, "A+1");
    report.attempt(&late);
    mine(1);
    wallet.sync();
    report.after_mining(&wallet, &late, a);
    report.dropped_status(&wallet, &dropped, "A+2");
    report.balance("A+2", a + 2, &wallet.balance());

    // A second sync from the same DB.
    wallet.sync();
    let resynced = wallet.balance();
    report.balance("A+2 re-sync", a + 2, &resynced);
    report.dropped_status(&wallet, &dropped, "A+2 re-sync");

    // A fresh wallet from the same seed rebuilds the history from the chain alone.
    let restored = wallet.restore("NU8 v0.0.69 restore", funded_birthday(&wallet));
    restored.sync();
    report.balance("restored from seed", latest_height(), &restored.balance());

    report.print(a, &funded);
}

// ---------------------------------------------------------------------------------------------
// Report

#[derive(Clone, Debug)]
struct Attempt {
    step: String,
    kind: &'static str,
    tip: u64,
    outcome: String,
    txid: Option<String>,
}

#[derive(Clone, Debug, Default)]
struct TxFacts {
    version: Option<u32>,
    branch: Option<u32>,
    expiry: Option<u64>,
    target: Option<u64>,
    mined: Option<u64>,
    fee: Option<u64>,
    raw_hex: Option<String>,
}

#[derive(Default)]
struct Report {
    rows: Vec<(Attempt, Option<TxFacts>, Option<u64>)>,
    balances: Vec<String>,
    notes: Vec<String>,
}

impl Report {
    fn attempt(&mut self, attempt: &Attempt) {
        log(&format!(
            "{} {} at tip {}: {} txid={}",
            attempt.step,
            attempt.kind,
            attempt.tip,
            attempt.outcome,
            attempt.txid.as_deref().unwrap_or("-")
        ));
        self.rows.push((attempt.clone(), None, None));
    }

    /// Fills in the attempt's facts from the wallet DB and the node after a block was mined.
    fn after_mining(&mut self, wallet: &Wallet, attempt: &Attempt, a: u64) {
        let Some(txid) = attempt.txid.as_deref() else {
            return;
        };
        let facts = wallet.tx_facts(txid);
        let node_height = node_mined_height(txid);
        log(&format!(
            "{} {} {txid}: {} node mined height {}",
            attempt.step,
            attempt.kind,
            describe_facts(facts.as_ref(), a),
            node_height.map_or("none".to_string(), |h| rel(h, a))
        ));
        if let Some(row) = self
            .rows
            .iter_mut()
            .find(|(row, _, _)| row.txid.as_deref() == Some(txid) && row.kind == attempt.kind)
        {
            row.1 = facts;
            row.2 = node_height;
        }
    }

    fn dropped_status(&mut self, wallet: &Wallet, dropped: &Attempt, at: &str) {
        let Some(txid) = dropped.txid.as_deref() else {
            return;
        };
        let facts = wallet.tx_facts(txid);
        let entry = wallet
            .history()
            .into_iter()
            .find(|tx| tx.txid_hex == txid || tx.txid_hex == reversed_hex(txid));
        let line = format!(
            "{at}: A-5 tx {txid}: wallet mined_height {:?} expiry {:?}; history {}; node has it: {}",
            facts.as_ref().and_then(|f| f.mined),
            facts.as_ref().and_then(|f| f.expiry),
            entry.map_or("absent".to_string(), |tx| format!(
                "mined_height={} expired_unmined={}",
                tx.mined_height, tx.expired_unmined
            )),
            try_rpc("getrawtransaction", &format!("[\"{txid}\", 1]")).is_ok()
        );
        log(&line);
        self.notes.push(line);
        if let Some(row) = self
            .rows
            .iter_mut()
            .find(|(row, _, _)| row.txid.as_deref() == Some(txid))
        {
            row.1 = facts;
        }
    }

    fn rebroadcast(&mut self, at: &str, tip: u64, raw_hex: &str) {
        let response = match try_rpc("sendrawtransaction", &format!("[\"{raw_hex}\"]")) {
            Ok(value) => format!("accepted: {value}"),
            Err(error) => format!("refused: {error}"),
        };
        let line = format!("{at} (tip {tip}): node sendrawtransaction of the A-5 tx: {response}");
        log(&line);
        self.notes.push(line);
    }

    fn balance(&mut self, at: &str, tip: u64, balance: &sync_api::WalletBalance) {
        let line = format!("{at} (tip {tip}): {}", describe(balance));
        log(&format!("balance {line}"));
        self.balances.push(line);
    }

    fn print(&self, a: u64, funded: &sync_api::WalletBalance) {
        eprintln!("\n===== v0.0.69 NU8 crossing (A = {a}) =====");
        eprintln!(
            "| step | kind | tip | outcome | branch | version | target | expiry | mined (wallet / node) | fee |"
        );
        eprintln!("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |");
        for (attempt, facts, node_height) in &self.rows {
            let f = facts.clone().unwrap_or_default();
            eprintln!(
                "| {} | {} | {} | {} | {} | {} | {} | {} | {} / {} | {} |",
                attempt.step,
                attempt.kind,
                rel(attempt.tip, a),
                attempt.outcome.replace('|', "/"),
                f.branch.map_or("-".to_string(), branch_name),
                f.version.map_or("-".to_string(), |v| format!("v{v}")),
                f.target.map_or("-".to_string(), |h| rel(h, a)),
                f.expiry.map_or("-".to_string(), |h| rel(h, a)),
                f.mined.map_or("none".to_string(), |h| rel(h, a)),
                node_height.map_or("none".to_string(), |h| rel(h, a)),
                f.fee.map_or("-".to_string(), |fee| fee.to_string()),
            );
        }
        let fees: u64 = self
            .rows
            .iter()
            .filter(|(_, facts, _)| facts.as_ref().and_then(|f| f.mined).is_some())
            .filter_map(|(_, facts, _)| facts.as_ref().and_then(|f| f.fee))
            .sum();
        eprintln!(
            "\nfunded total {}; fees of mined transactions {fees}; expected total after them {}",
            funded.total,
            funded.total.saturating_sub(fees)
        );
        eprintln!("\nbalances:");
        for line in &self.balances {
            eprintln!("  {line}");
        }
        eprintln!("\nA-5 transaction:");
        for line in &self.notes {
            eprintln!("  {line}");
        }
        eprintln!("===== end =====\n");
    }
}

fn branch_name(branch: u32) -> String {
    match branch {
        NU8_BRANCH_ID => format!("0x{branch:08x} (NU8)"),
        NU7_BRANCH_ID => format!("0x{branch:08x} (NU7)"),
        other => format!("0x{other:08x}"),
    }
}

/// `height` relative to A, for example `A-1` or `A+2`.
fn rel(height: u64, a: u64) -> String {
    match height.cmp(&a) {
        std::cmp::Ordering::Less => format!("A-{} ({height})", a - height),
        std::cmp::Ordering::Equal => format!("A ({height})"),
        std::cmp::Ordering::Greater => format!("A+{} ({height})", height - a),
    }
}

fn describe_facts(facts: Option<&TxFacts>, a: u64) -> String {
    let Some(f) = facts else {
        return "not in the wallet DB;".to_string();
    };
    format!(
        "branch {} version {} target {} expiry {} wallet mined height {} fee {};",
        f.branch.map_or("-".to_string(), branch_name),
        f.version.map_or("-".to_string(), |v| format!("v{v}")),
        f.target.map_or("-".to_string(), |h| rel(h, a)),
        f.expiry.map_or("-".to_string(), |h| rel(h, a)),
        f.mined.map_or("none".to_string(), |h| rel(h, a)),
        f.fee.map_or("-".to_string(), |fee| fee.to_string()),
    )
}

fn describe_window(tip: u64) -> String {
    match wallet_api::get_network_upgrade_window(NETWORK.into(), tip) {
        Ok(Some(window)) => format!(
            "next activation {} send hold from tip {}",
            window.next_activation_height, window.send_hold_from_tip
        ),
        Ok(None) => "none (no compiled upgrade ahead)".to_string(),
        Err(error) => format!("error: {error}"),
    }
}

fn log(line: &str) {
    eprintln!("nu8-v069: {line}");
}

fn log_lightd(at: &str) {
    log(&format!(
        "{at}: status.sh {}",
        run_harness("status.sh", &[]).replace('\n', " ")
    ));
}

// ---------------------------------------------------------------------------------------------
// Wallet

struct Heights {
    nu6_3: u64,
    nu7: u64,
    nu8: u64,
}

fn heights() -> Heights {
    let read = |name: &str, default: u64| {
        std::env::var(name)
            .ok()
            .map(|value| value.parse().expect("activation height must be a u64"))
            .unwrap_or(default)
    };
    Heights {
        nu6_3: read("NU8_REGTEST_NU63_HEIGHT", 2),
        nu7: read("NU8_REGTEST_NU7_HEIGHT", 3),
        nu8: read("NU8_REGTEST_NU8_HEIGHT", 300),
    }
}

/// Configures NU6.3 and NU7 through the calls an app test makes. v0.0.69 has no NU8 call: its
/// Regtest schedule ends at NU7, so sends learn NU8 from `GetLightdInfo`.
fn configure_wallet() -> Heights {
    let heights = heights();
    simple_api::configure_regtest_ironwood_activation_height(heights.nu6_3 as u32)
        .expect("configure wallet NU6.3");
    simple_api::configure_regtest_nu7_activation_height(heights.nu7 as u32)
        .expect("configure wallet NU7 (v0.0.69 needs NU7 > NU6.3)");
    heights
}

struct Wallet {
    _dir: tempfile::TempDir,
    db: String,
    mnemonic: String,
    account_uuid: String,
    unified_address: String,
    transparent_address: String,
    birthday: u64,
}

impl Wallet {
    fn create(name: &str) -> Self {
        Self::import(name, wallet_api::generate_mnemonic(), latest_height())
    }

    fn restore(&self, name: &str, birthday: u64) -> Self {
        Self::import(name, self.mnemonic.clone(), birthday)
    }

    fn import(name: &str, mnemonic: String, birthday: u64) -> Self {
        let dir = tempfile::tempdir().expect("wallet tempdir");
        let db = path_string(&dir.path().join("zcash_wallet.db"));
        let imported = wallet_api::import_wallet(
            mnemonic.clone(),
            String::new(),
            Some(birthday),
            NETWORK.to_string(),
            db.clone(),
            Some(name.to_string()),
        )
        .expect("import wallet");
        let transparent_address = wallet_api::get_transparent_receive_address(
            db.clone(),
            NETWORK.to_string(),
            Some(imported.account_uuid.clone()),
        )
        .expect("transparent address");
        Self {
            _dir: dir,
            db,
            mnemonic,
            account_uuid: imported.account_uuid,
            unified_address: imported.unified_address,
            transparent_address,
            birthday,
        }
    }

    fn sync(&self) {
        sync_api::run_full_sync_blocking(
            self.db.clone(),
            lightwalletd_url(),
            NETWORK.to_string(),
            1,
        )
        .expect("sync wallet");
    }

    fn balance(&self) -> sync_api::WalletBalance {
        sync_api::get_balance(
            self.db.clone(),
            NETWORK.to_string(),
            self.account_uuid.clone(),
        )
        .expect("wallet balance")
    }

    fn history(&self) -> Vec<sync_api::TransactionInfo> {
        sync_api::get_transaction_history(
            self.db.clone(),
            NETWORK.to_string(),
            None,
            self.account_uuid.clone(),
        )
        .expect("transaction history")
    }

    /// Proposes and sends `SEND_ZATOSHI` to the wallet's own address.
    fn send_to_self(&self, a: u64, step: &str) -> Attempt {
        let tip = latest_height();
        let flow_id = format!("nu8-send-{tip}-{}", step.replace(' ', "-"));
        let mut attempt = Attempt {
            step: step.to_string(),
            kind: "send",
            tip,
            outcome: String::new(),
            txid: None,
        };
        let proposal = match sync_api::propose_send(
            self.db.clone(),
            NETWORK.to_string(),
            self.account_uuid.clone(),
            flow_id.clone(),
            self.unified_address.clone(),
            SEND_ZATOSHI,
            None,
        ) {
            Ok(proposal) => proposal,
            Err(error) => {
                attempt.outcome = format!("refused at propose: {error}");
                return attempt;
            }
        };
        match sync_api::execute_proposal(
            self.db.clone(),
            lightwalletd_url(),
            proposal.proposal_id,
            flow_id,
            self.mnemonic.as_bytes().to_vec(),
            None,
            None,
        ) {
            Ok(result) => {
                attempt.txid = first_txid(&result.txids);
                attempt.outcome = broadcast_outcome(
                    &result.status,
                    result.broadcasted_count,
                    result.total_count,
                    result.broadcast_failure_kind.as_deref(),
                    result.message.as_deref(),
                );
            }
            Err(error) => {
                // v0.0.69 returns ApiWalletError and v0.0.68 a String; Debug fits both.
                attempt.outcome = format!("refused at execute (propose passed): {error:?}");
            }
        }
        self.describe_new_tx(&attempt, a);
        attempt
    }

    /// Shields the transparent balance.
    fn shield(&self, a: u64, step: &str) -> Attempt {
        let tip = latest_height();
        let mut attempt = Attempt {
            step: step.to_string(),
            kind: "shield",
            tip,
            outcome: String::new(),
            txid: None,
        };
        match sync_api::shield_transparent_balance(
            self.db.clone(),
            lightwalletd_url(),
            NETWORK.to_string(),
            self.account_uuid.clone(),
            self.mnemonic.as_bytes().to_vec(),
        ) {
            Ok(result) => {
                attempt.txid = first_txid(&result.txids);
                attempt.outcome = broadcast_outcome(
                    &result.status,
                    result.broadcasted_count,
                    result.total_count,
                    None,
                    result.message.as_deref(),
                );
            }
            Err(error) => {
                attempt.outcome = format!("refused: [{:?}] {}", error.code, error.message);
            }
        }
        self.describe_new_tx(&attempt, a);
        attempt
    }

    fn describe_new_tx(&self, attempt: &Attempt, a: u64) {
        if let Some(txid) = attempt.txid.as_deref() {
            log(&format!(
                "{} {} {txid} as signed: {} node mempool/chain has it: {}",
                attempt.step,
                attempt.kind,
                describe_facts(self.tx_facts(txid).as_ref(), a),
                try_rpc("getrawtransaction", &format!("[\"{txid}\", 1]")).is_ok()
            ));
        }
    }

    /// The transaction's row in the wallet DB. `txid` is in display order; the DB stores the
    /// internal byte order.
    fn tx_facts(&self, txid: &str) -> Option<TxFacts> {
        let conn = rusqlite::Connection::open_with_flags(
            &self.db,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
        )
        .ok()?;
        conn.busy_timeout(std::time::Duration::from_secs(10)).ok()?;
        let mut key = hex::decode(txid).ok()?;
        key.reverse();
        conn.query_row(
            "SELECT raw, expiry_height, target_height, mined_height, fee FROM transactions WHERE txid = ?1",
            rusqlite::params![key],
            |row| {
                let raw: Option<Vec<u8>> = row.get(0)?;
                let expiry: Option<i64> = row.get(1)?;
                let target: Option<i64> = row.get(2)?;
                let mined: Option<i64> = row.get(3)?;
                let fee: Option<i64> = row.get(4)?;
                let (version, branch) = raw.as_deref().map_or((None, None), header_fields);
                Ok(TxFacts {
                    version,
                    branch,
                    expiry: expiry.map(|h| h as u64),
                    target: target.map(|h| h as u64),
                    mined: mined.map(|h| h as u64),
                    fee: fee.map(|f| f as u64),
                    raw_hex: raw.as_deref().map(hex::encode),
                })
            },
        )
        .ok()
    }
}

fn funded_birthday(wallet: &Wallet) -> u64 {
    wallet.birthday
}

/// The version and, for v5 and later, the consensus branch ID (bytes 8..12) of a transaction.
fn header_fields(raw: &[u8]) -> (Option<u32>, Option<u32>) {
    if raw.len() < 12 {
        return (None, None);
    }
    let header = u32::from_le_bytes(raw[0..4].try_into().expect("four bytes"));
    let version = header & 0x7fff_ffff;
    let branch = (version >= 5)
        .then(|| u32::from_le_bytes(raw[8..12].try_into().expect("four bytes")));
    (Some(version), branch)
}

fn broadcast_outcome(
    status: &str,
    broadcasted: u32,
    total: u32,
    failure_kind: Option<&str>,
    message: Option<&str>,
) -> String {
    if total > 0 && broadcasted == total {
        format!("accepted ({status}, {broadcasted}/{total} broadcast)")
    } else {
        format!(
            "signed but not broadcast: {status} {broadcasted}/{total} kind={} message={}",
            failure_kind.unwrap_or("-"),
            message.unwrap_or("-")
        )
    }
}

fn first_txid(txids: &str) -> Option<String> {
    txids
        .split(',')
        .map(str::trim)
        .find(|txid| !txid.is_empty())
        .map(str::to_string)
}

fn describe(balance: &sync_api::WalletBalance) -> String {
    format!(
        "total {} spendable {} locked {} | transparent {} ironwood {} orchard {} | pending ironwood {} transparent {} change {} other {}",
        balance.total,
        balance.spendable,
        balance.locked,
        balance.transparent,
        balance.ironwood,
        balance.orchard,
        balance.ironwood_pending,
        balance.transparent_pending,
        balance.change_pending_confirmation,
        balance.value_pending_spendability,
    )
}

fn reversed_hex(txid: &str) -> String {
    let mut bytes = hex::decode(txid).expect("txid hex");
    bytes.reverse();
    hex::encode(bytes)
}

// ---------------------------------------------------------------------------------------------
// Harness

fn repo_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("rust crate must be inside the repository")
        .to_path_buf()
}

fn path_string(path: &Path) -> String {
    path.to_str().expect("UTF-8 path").to_string()
}

fn run_harness(script: &str, args: &[&str]) -> String {
    let heights = heights();
    let path = repo_root().join("scripts").join("nu8-regtest").join(script);
    let output = Command::new(path)
        .args(args)
        .current_dir(repo_root())
        .env("NU8_REGTEST_NU63_HEIGHT", heights.nu6_3.to_string())
        .env("NU8_REGTEST_NU7_HEIGHT", heights.nu7.to_string())
        .env("NU8_REGTEST_NU8_HEIGHT", heights.nu8.to_string())
        .output()
        .unwrap_or_else(|error| panic!("run {script}: {error}"));
    assert!(
        output.status.success(),
        "{script} failed\nstdout:\n{}\nstderr:\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8_lossy(&output.stdout).trim().to_string()
}

fn lane_dir() -> PathBuf {
    let lane: u16 = std::env::var("NU8_REGTEST_LANE")
        .ok()
        .map(|lane| lane.parse().expect("NU8_REGTEST_LANE must be a digit"))
        .unwrap_or(0);
    std::env::var("NU8_REGTEST_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            Path::new(env!("CARGO_MANIFEST_DIR")).join(format!("../.nu8-regtest/lane-{lane}"))
        })
}

/// A port that up.sh pinned in the lane's state directory; lib.sh does not export them.
fn lane_port(name: &str, default_base: u16) -> String {
    let lane: u16 = std::env::var("NU8_REGTEST_LANE")
        .ok()
        .map(|lane| lane.parse().expect("NU8_REGTEST_LANE must be a digit"))
        .unwrap_or(0);
    let key = format!("NU8_REGTEST_{name}_PORT");
    let pinned = std::fs::read_to_string(lane_dir().join("ports"))
        .ok()
        .and_then(|ports| {
            ports.lines().find_map(|line| {
                line.strip_prefix(&format!("{key}="))
                    .map(str::to_owned)
            })
        });
    std::env::var(&key)
        .ok()
        .or(pinned)
        .unwrap_or_else(|| (default_base + 100 * lane).to_string())
}

fn lightwalletd_url() -> String {
    format!("http://127.0.0.1:{}", lane_port("LIGHTWALLETD", 23067))
}

/// Calls a node RPC and returns its result, or the node's error text. Unlike `rpc.sh`, this
/// keeps the error body, so a refused `sendrawtransaction` shows the node's reason.
fn try_rpc(method: &str, params: &str) -> Result<serde_json::Value, String> {
    let body = format!("{{\"jsonrpc\":\"1.0\",\"id\":1,\"method\":\"{method}\",\"params\":{params}}}");
    let output = Command::new("curl")
        .args([
            "-s",
            "-m",
            "60",
            "-H",
            "content-type: text/plain",
            "--data-binary",
            &body,
            &format!("http://127.0.0.1:{}", lane_port("RPC", 21232)),
        ])
        .output()
        .map_err(|error| format!("curl: {error}"))?;
    let text = String::from_utf8_lossy(&output.stdout).to_string();
    let value: serde_json::Value =
        serde_json::from_str(&text).map_err(|_| format!("non-JSON response: {text}"))?;
    match value.get("error") {
        Some(error) if !error.is_null() => Err(error.to_string()),
        _ => Ok(value.get("result").cloned().unwrap_or(serde_json::Value::Null)),
    }
}

fn node_mined_height(txid: &str) -> Option<u64> {
    try_rpc("getrawtransaction", &format!("[\"{txid}\", 1]"))
        .ok()?
        .get("height")?
        .as_u64()
        .filter(|height| *height > 0)
}

fn latest_height() -> u64 {
    wallet_api::get_latest_block_height(lightwalletd_url(), NETWORK.into())
        .expect("read NU8 regtest tip")
}

fn mine(blocks: u64) {
    for _ in 0..blocks {
        run_harness("mine.sh", &["1"]);
    }
}

/// Mines one block. With `drop_mempool`, restarts zakurad first, so the block holds no
/// transaction that was in the mempool.
fn mine_next(drop_mempool: bool) {
    if drop_mempool {
        run_harness("fund-coinbase.sh", &[OP_TRUE_ADDRESS, "1", "0"]);
    } else {
        mine(1);
    }
}

/// Mines one block at a time until the tip reaches `height`.
fn mine_to(height: u64) {
    let tip = latest_height();
    assert!(tip <= height, "tip {tip} is already past {height}");
    mine(height - tip);
}
