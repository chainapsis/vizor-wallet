//! Pays a new wallet on the public NU9 devnet, restores it by private lookup and by a full scan,
//! and spends from the restored one, all through the functions that the app calls.
//!
//! The steps are separate tests, since blocks have to pass between them. They share the folder
//! `NU9_ROUND_TRIP_DIR`, whose `state.json` holds the phrases of its two new wallets. These are for
//! worthless coins only. `NU9_LIGHTWALLETD` names the block server.
#![cfg(feature = "bonsai-regtest")]
use rust_lib_zcash_wallet::api::{
    simple,
    sync::{self, ApiPqDiscoveryMode as Mode},
    wallet,
};
use serde_json::{json, Value};
use std::{
    path::PathBuf,
    process::Command,
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant},
};

const NETWORK: &str = "test";
const NU9: u32 = 4_795_153;
const STATUS: &str = "https://nu9-devnet.valargroup.dev/api/status";
const FAUCET: &str = "https://nu9-devnet.valargroup.dev/api/faucet";
/// A restored wallet reads this much of the chain from before its first payment.
const BEFORE: u64 = 300;
const PAYMENTS: [u64; 2] = [30_000_000, 20_000_000];
const RETURNED: u64 = 10_000_000;

fn dir() -> PathBuf {
    std::env::var("NU9_ROUND_TRIP_DIR").unwrap().into()
}

fn server() -> String {
    std::env::var("NU9_LIGHTWALLETD").unwrap()
}

fn load() -> Value {
    serde_json::from_slice(&std::fs::read(dir().join("state.json")).unwrap()).unwrap()
}

fn save(state: &Value) {
    use std::{io::Write, os::unix::fs::OpenOptionsExt};
    let path = dir().join("state.json");
    let mut options = std::fs::OpenOptions::new();
    let mut file = (options.create(true).truncate(true).write(true).mode(0o600))
        .open(path)
        .unwrap();
    file.write_all(state.to_string().as_bytes()).unwrap();
}

fn http(url: &str, body: Option<Value>) -> Value {
    let mut curl = Command::new("curl");
    curl.args(["-sS", "--max-time", "120", url]);
    if let Some(body) = body {
        curl.args(["-H", "Content-Type: application/json", "--data"]);
        curl.arg(body.to_string());
    }
    let output = curl.output().unwrap();
    assert!(output.status.success());
    serde_json::from_slice(&output.stdout).unwrap()
}

/// Prints the wallet's warnings, such as why a lookup failed.
struct Warnings;

impl log::Log for Warnings {
    fn enabled(&self, line: &log::Metadata) -> bool {
        line.level() <= log::Level::Warn && line.target().starts_with("rust_lib_zcash_wallet")
    }
    fn log(&self, line: &log::Record) {
        if self.enabled(line.metadata()) {
            eprintln!("{}", line.args());
        }
    }
    fn flush(&self) {}
}

fn start(mode: Mode) {
    if log::set_logger(&Warnings).is_ok() {
        log::set_max_level(log::LevelFilter::Warn);
    }
    simple::configure_testnet_nu9_activation_height(NU9).unwrap();
    sync::set_pq_discovery_mode(mode);
}

struct Account {
    db: String,
    uuid: String,
    phrase: String,
}

impl Account {
    fn open(state: &Value, name: &str) -> Self {
        let text = |key: &str| state[name][key].as_str().unwrap().to_string();
        Self {
            db: text("db"),
            uuid: text("uuid"),
            phrase: text("phrase"),
        }
    }

    fn new(state: &mut Value, name: &str, tip: u64) -> Self {
        let db = dir().join(format!("{name}.db")).display().to_string();
        let made = wallet::create_wallet(NETWORK.into(), db.clone(), Some(tip), None).unwrap();
        state[name] = json!({"db": db, "uuid": made.account_uuid, "phrase": made.mnemonic});
        save(state);
        Self::open(state, name)
    }

    /// What the restore screen does with the phrase of `from`.
    fn restored(state: &mut Value, name: &str, from: &str, birthday: u64) -> Self {
        let db = dir().join(format!("{name}.db")).display().to_string();
        let phrase = Self::open(state, from).phrase;
        let made = wallet::import_software_wallet_with_account_discovery(
            phrase.clone(),
            String::new(),
            Some(birthday),
            NETWORK.into(),
            db.clone(),
            None,
            true,
            1,
            vec![],
        )
        .unwrap();
        let uuid = made.accounts[0].account_uuid.clone();
        state[name] = json!({"db": db, "uuid": uuid, "phrase": phrase});
        save(state);
        Self::open(state, name)
    }

    fn seed(&self) -> Vec<u8> {
        self.phrase.as_bytes().to_vec()
    }

    fn sync(&self) {
        sync::run_full_sync_blocking(self.db.clone(), server(), NETWORK.into(), 1).unwrap();
        let (db, seed) = (self.db.clone(), Some(self.seed()));
        let uuid = self.uuid.clone();
        let known =
            sync::refresh_bonsai_account(db, NETWORK.into(), server(), uuid, seed, None).unwrap();
        assert!(known);
    }

    fn balance(&self) -> sync::WalletBalance {
        sync::get_balance(self.db.clone(), NETWORK.into(), self.uuid.clone()).unwrap()
    }

    /// Confirmed or not, and spendable now.
    fn ironwood(&self) -> (u64, u64) {
        let balance = self.balance();
        (
            balance.ironwood + balance.ironwood_pending,
            balance.ironwood,
        )
    }

    fn address(&self) -> String {
        let (db, uuid) = (self.db.clone(), self.uuid.clone());
        let address = wallet::get_hybrid_receive_address(db, NETWORK.into(), uuid, true);
        address.unwrap().unwrap()
    }

    fn propose(
        &self,
        pool: Option<&str>,
        flow: &str,
        to: &str,
        amount: u64,
    ) -> Result<sync::ProposalResult, String> {
        sync::propose_send(
            self.db.clone(),
            NETWORK.into(),
            self.uuid.clone(),
            flow.into(),
            to.into(),
            amount,
            None,
            pool.map(Into::into),
        )
        .map_err(|e| format!("{e:?}"))
    }

    /// Sends, and returns the transaction with its fee.
    fn pay(&self, flow: &str, to: &str, amount: u64) -> (String, u64) {
        self.pay_from(None, flow, to, amount)
    }

    fn pay_from(&self, pool: Option<&str>, flow: &str, to: &str, amount: u64) -> (String, u64) {
        self.try_pay(pool, flow, to, amount).unwrap()
    }

    fn try_pay(
        &self,
        pool: Option<&str>,
        flow: &str,
        to: &str,
        amount: u64,
    ) -> Result<(String, u64), String> {
        let proposal = self.propose(pool, flow, to, amount)?;
        let (db, id, seed) = (self.db.clone(), proposal.proposal_id, self.seed());
        // A payment waits until the wallet has the newest block, so sync goes on as in the app.
        let done = AtomicBool::new(false);
        let sent = std::thread::scope(|threads| {
            threads.spawn(|| {
                while !done.load(Ordering::Relaxed) {
                    let db = self.db.clone();
                    let synced = sync::run_full_sync_blocking(db, server(), NETWORK.into(), 1);
                    if let Err(error) = synced {
                        eprintln!("sync during a payment: {error}");
                    }
                    std::thread::sleep(Duration::from_secs(3));
                }
            });
            let sent = sync::execute_proposal(db, server(), id, flow.into(), seed, None, None);
            done.store(true, Ordering::Relaxed);
            sent
        });
        let sent = sent.map_err(|e| format!("{e:?}"))?;
        assert_eq!(
            sent.broadcasted_count, 1,
            "{} {:?}",
            sent.status, sent.message
        );
        eprintln!(
            "{flow}: sent {amount}, fee {}, {}",
            proposal.fee_zatoshi, sent.txids
        );
        Ok((sent.txids, proposal.fee_zatoshi))
    }

    /// Each payment that Activity shows, by transaction, with the change of the balance.
    fn history(&self) -> Vec<(String, i64)> {
        let (db, uuid) = (self.db.clone(), self.uuid.clone());
        let rows = sync::get_transaction_history(db, NETWORK.into(), None, uuid).unwrap();
        let mut rows: Vec<_> = rows
            .into_iter()
            .map(|row| (row.txid_hex, row.account_balance_delta))
            .collect();
        rows.sort();
        rows
    }
}

fn tip() -> u64 {
    wallet::get_latest_block_height(server(), NETWORK.into()).unwrap()
}

/// Syncs until `done`, for at most an hour.
fn wait(account: &Account, what: &str, done: impl Fn(&Account) -> bool) {
    let began = Instant::now();
    loop {
        account.sync();
        if done(account) {
            eprintln!(
                "{what}: after {} s, at {}",
                began.elapsed().as_secs(),
                tip()
            );
            return;
        }
        assert!(began.elapsed() < Duration::from_secs(3_600), "{what}");
        std::thread::sleep(Duration::from_secs(20));
    }
}

fn searched() -> u32 {
    let status = sync::pq_discovery_status();
    assert!(!status.failed && status.differences == 0);
    status.searched_to.unwrap()
}

#[test]
#[ignore = "asks the public devnet for coins"]
fn step_1_fund_a_new_wallet() {
    start(Mode::Scanning);
    let mut state = json!({});
    let payer = Account::new(&mut state, "payer", tip());
    payer.sync();
    let to = wallet::get_bonsai_receive_address(
        payer.db.clone(),
        NETWORK.into(),
        payer.uuid.clone(),
        Some(payer.seed()),
    );
    let generation = http(STATUS, None)["network"]["generation"].clone();
    let claim = json!({
        "generation": generation, "address": to.unwrap().unwrap(), "amount": 1,
        "id": payer.uuid.replace('-', ""),
    });
    let paid = http(FAUCET, Some(claim));
    assert!(paid["error"].is_null(), "{paid}");
    eprintln!("faucet: {} in {}", paid["sent"], paid["txids"]);
    wait(&payer, "coin arrived", |payer| {
        payer.balance().quantum_safe_spendable.unwrap_or(0) > 0
    });
}

#[test]
#[ignore = "needs step 1"]
fn step_2_shield_it() {
    start(Mode::Scanning);
    let payer = Account::open(&load(), "payer");
    payer.sync();
    // The vault screen moves all that it can to the account's own shielded address.
    let own =
        wallet::get_unified_address(payer.db.clone(), NETWORK.into(), Some(payer.uuid.clone()));
    let (own, vault) = (own.unwrap(), Some("quantum_safe_only"));
    let most = sync::estimate_vault_max(
        payer.db.clone(),
        NETWORK.into(),
        payer.uuid.clone(),
        own.clone(),
        vault.unwrap().into(),
    );
    let most = most.map_err(|e| format!("{e:?}")).unwrap().amount_zatoshi;
    payer.pay_from(vault, "round-trip-shield", &own, most);
    wait(&payer, "shielded", |payer| {
        payer.ironwood().1 > PAYMENTS[0] * 2
    });
}

#[test]
#[ignore = "needs step 2"]
fn step_3_pay_a_new_wallet_twice() {
    start(Mode::Scanning);
    let mut state = load();
    let payer = Account::open(&state, "payer");
    let before = tip();
    let receiver = Account::new(&mut state, "receiver", before);
    state["before"] = before.into();
    save(&state);
    sync::set_pq_discovery_mode(Mode::Pir);
    receiver.sync();
    let to = receiver.address();
    let mut expected = 0;
    for (n, amount) in PAYMENTS.into_iter().enumerate() {
        sync::set_pq_discovery_mode(Mode::Scanning);
        // The second one waits for the change of the first.
        wait(&payer, "payer can pay", |payer| {
            payer.ironwood().1 > amount * 2
        });
        payer.pay(&format!("round-trip-payment-{n}"), &to, amount);
        expected += amount;
        // The receiver is in use while the payment comes in.
        sync::set_pq_discovery_mode(Mode::Pir);
        wait(&receiver, "receiver found it by lookup", |receiver| {
            receiver.ironwood().0 == expected
        });
        eprintln!("searched to {}", searched());
    }
}

#[test]
#[ignore = "needs step 3"]
fn step_4_restore_by_lookup_and_by_scan() {
    let mut state = load();
    let birthday = state["before"].as_u64().unwrap() - BEFORE;
    let expected: u64 = PAYMENTS.iter().sum();
    start(Mode::Pir);
    state["restored_at"] = tip().into();
    let found = Account::restored(&mut state, "found", "receiver", birthday);
    // The server can be away for some seconds after a payment. Then the next sync asks again.
    wait(&found, "restored by lookup", |_| {
        !sync::pq_discovery_status().failed
    });
    eprintln!("searched to {}: {:?}", searched(), found.ironwood());
    assert_eq!(found.ironwood().0, expected);

    sync::set_pq_discovery_mode(Mode::Scanning);
    let scanned = Account::restored(&mut state, "scanned", "receiver", birthday);
    scanned.sync();
    eprintln!("restored by a full scan: {:?}", scanned.ironwood());
    assert_eq!(scanned.ironwood().0, expected);
    assert_eq!(found.history(), scanned.history());
    assert_eq!(found.history().len(), PAYMENTS.len());

    // The phrase may have been in use elsewhere, so it can't send in this mode yet.
    sync::set_pq_discovery_mode(Mode::Pir);
    let payer = Account::open(&state, "payer").address();
    let refused = found.try_pay(None, "round-trip-early", &payer, RETURNED);
    eprintln!("sending at once: {refused:?}");
    // A block that arrives while the wallet reads its history stops the payment as well.
    let refused = refused.unwrap_err();
    assert!(refused.contains("must sync") || refused.contains("Chain changed during replay"));
}

#[test]
#[ignore = "needs step 4, and about an hour after it"]
fn step_5_spend_from_the_restored_wallet() {
    let state = load();
    let found = Account::open(&state, "found");
    let payer = Account::open(&state, "payer");
    // What the settings screen asks for after a restore.
    start(Mode::Scanning);
    found.sync();
    assert_eq!(found.ironwood().0, PAYMENTS.iter().sum::<u64>());

    sync::set_pq_discovery_mode(Mode::Pir);
    found.sync();
    let before = found.ironwood().0;
    let (_, fee) = found.pay("round-trip-return", &payer.address(), RETURNED);
    wait(&found, "change found by lookup", |found| {
        let (all, spendable) = found.ironwood();
        all == before - RETURNED - fee && spendable == all
    });
    eprintln!("searched to {}", searched());

    // A second payment has to continue the counters of the first.
    let before = found.ironwood().0;
    let (_, fee) = found.pay("round-trip-return-again", &payer.address(), RETURNED);
    wait(&found, "change of the second", |found| {
        found.ironwood().0 == before - RETURNED - fee
    });

    sync::set_pq_discovery_mode(Mode::Scanning);
    let before = payer.ironwood().0;
    wait(&payer, "payer got both back", |payer| {
        payer.ironwood().0 == before + 2 * RETURNED
    });
}

#[test]
#[ignore = "needs step 5"]
fn step_6_compare_with_a_full_scan_again() {
    let state = load();
    let found = Account::open(&state, "found");
    let scanned = Account::open(&state, "scanned");
    start(Mode::Pir);
    // The change of the last payment has to be mined, and found by lookup.
    wait(&found, "all change is spendable", |found| {
        let (all, spendable) = found.ironwood();
        spendable == all
    });
    let searched = searched();
    sync::set_pq_discovery_mode(Mode::Scanning);
    scanned.sync();
    eprintln!("searched to {searched}: {:?}", found.ironwood());
    assert_eq!(found.ironwood(), scanned.ironwood());
    assert_eq!(found.history(), scanned.history());
    assert_eq!(found.history().len(), PAYMENTS.len() + 2);
}
