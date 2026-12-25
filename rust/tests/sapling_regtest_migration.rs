//! Moves Sapling funds to Ironwood on a real chain, before and after the
//! Sapling pool is frozen, and sends around what is left in it.
//!
//! `scripts/sapling-regtest/run-rust-test.sh` starts the chain and runs this.
//! NU8 stops new value from entering Sapling, so the wallet is funded before
//! it: Zebra mines coinbases to the wallet's Sapling address.

use std::process::Command;
use std::time::{Duration, Instant};

use rust_lib_zcash_wallet::{
    api::{pool_migration, simple, sync, wallet},
    wallet::{keys, network::WalletNetwork},
};
use secrecy::ExposeSecret;
use serde_json::{json, Value};
use zcash_address::{ToAddress, ZcashAddress};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_protocol::consensus::NetworkType;

const NETWORK: &str = "regtest";
const CROSSING: &str = "sapling_to_ironwood";
/// One more note than a desktop batch holds.
const NOTES: u64 = 25;

struct Chain {
    rpc_url: String,
    lwd_url: String,
}

impl Chain {
    fn from_env() -> Self {
        let url = |name| {
            let url = std::env::var(name).unwrap_or_else(|_| panic!("{name} is not set"));
            assert!(url.starts_with("http://127.0.0.1:"), "{name} must be local");
            url
        };
        Self {
            rpc_url: url("SAPLING_REGTEST_RPC_URL"),
            lwd_url: url("SAPLING_REGTEST_LIGHTWALLETD_URL"),
        }
    }

    fn rpc(&self, method: &str, params: Value) -> Value {
        let request = json!({"jsonrpc": "2.0", "id": 1, "method": method, "params": params});
        let output = Command::new("curl")
            .args(["-fsS", "--max-time", "60"])
            .args(["-H", "content-type: application/json"])
            .args(["--data", &request.to_string(), &self.rpc_url])
            .output()
            .expect("run curl");
        assert!(output.status.success(), "{method}: {output:?}");
        let mut reply: Value = serde_json::from_slice(&output.stdout).expect("JSON-RPC reply");
        assert!(reply["error"].is_null(), "{method}: {reply}");
        reply["result"].take()
    }

    fn height(&self) -> u64 {
        self.rpc("getblockcount", json!([])).as_u64().unwrap()
    }

    fn mine_to(&self, height: u64) {
        let blocks = height.checked_sub(self.height()).expect("already past");
        if blocks > 0 {
            self.rpc("generate", json!([blocks]));
        }
        self.await_server();
    }

    /// lightwalletd follows the node asynchronously.
    fn await_server(&self) {
        let (height, started) = (self.height(), Instant::now());
        while wallet::get_latest_block_height(self.lwd_url.clone(), NETWORK.into())
            .map_or(true, |served| served < height)
        {
            assert!(
                started.elapsed() < Duration::from_secs(60),
                "server stalled"
            );
            std::thread::sleep(Duration::from_millis(200));
        }
    }

    fn activation(&self, upgrade: &str) -> u64 {
        self.rpc("getblockchaininfo", json!([]))["upgrades"]
            .as_object()
            .unwrap()
            .values()
            .find(|entry| entry["name"] == upgrade)
            .and_then(|entry| entry["activationheight"].as_u64())
            .unwrap_or_else(|| panic!("{upgrade} is not scheduled"))
    }

    fn sapling_freeze(&self) -> Option<u64> {
        self.rpc("getblockchaininfo", json!([]))["shieldedPoolFreezes"]["sapling"]["height"]
            .as_u64()
    }
}

struct Wallet<'a> {
    chain: &'a Chain,
    _dir: tempfile::TempDir,
    db: String,
    mnemonic: String,
    account: String,
    flow: std::cell::Cell<u32>,
}

impl<'a> Wallet<'a> {
    fn new(chain: &'a Chain) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("wallet.db").to_str().unwrap().to_string();
        let created =
            wallet::create_wallet(NETWORK.into(), db.clone(), Some(1), Some("Move".into()))
                .unwrap();
        Self {
            chain,
            _dir: dir,
            db,
            mnemonic: created.mnemonic,
            account: created.account_uuid,
            flow: Default::default(),
        }
    }

    /// The app never shows a Sapling address, so derive one from the seed.
    fn sapling_address(&self) -> String {
        let seed = keys::mnemonic_to_seed(&self.mnemonic).unwrap();
        let usk = UnifiedSpendingKey::from_seed(
            &WalletNetwork::Regtest,
            seed.expose_secret(),
            zip32::AccountId::ZERO,
        )
        .unwrap();
        let ufvk = usk.to_unified_full_viewing_key();
        let address = ufvk.sapling().unwrap().default_address().1;
        ZcashAddress::from_sapling(NetworkType::Regtest, address.to_bytes()).encode()
    }

    fn sync(&self) {
        self.chain.await_server();
        sync::run_full_sync_blocking(
            self.db.clone(),
            self.chain.lwd_url.clone(),
            NETWORK.into(),
            1,
        )
        .unwrap();
    }

    fn balance(&self) -> sync::WalletBalance {
        sync::get_balance(self.db.clone(), NETWORK.into(), self.account.clone()).unwrap()
    }

    fn plan(&self) -> Vec<pool_migration::PoolMigrationBatch> {
        pool_migration::get_pool_migration_plan(
            self.db.clone(),
            NETWORK.into(),
            self.account.clone(),
            CROSSING.into(),
        )
        .unwrap()
    }

    /// Runs the first batch of the current plan exactly as the app does.
    fn move_one_batch(&self) -> sync::ExecuteProposalResult {
        let batch = &self.plan()[0];
        self.flow.set(self.flow.get() + 1);
        let flow = format!("move-{}", self.flow.get());
        let proposal = pool_migration::propose_pool_migration_batch(
            self.db.clone(),
            NETWORK.into(),
            self.account.clone(),
            CROSSING.into(),
            flow.clone(),
            batch.input_zatoshi,
            batch.fee_zatoshi,
        )
        .unwrap();
        let params = std::path::PathBuf::from(
            std::env::var("REGTEST_SAPLING_PARAMS_DIR").expect("REGTEST_SAPLING_PARAMS_DIR"),
        );
        let param = |name: &str| Some(params.join(name).to_str().unwrap().to_string());
        sync::execute_proposal(
            self.db.clone(),
            self.chain.lwd_url.clone(),
            proposal.proposal_id,
            flow,
            self.mnemonic.clone().into_bytes(),
            param("sapling-spend.params"),
            param("sapling-output.params"),
        )
        .unwrap_or_else(|e| panic!("execute the move: {}", e.message))
    }

    fn send_max(&self) -> sync::SendMaxEstimateResult {
        sync::estimate_send_max(
            self.db.clone(),
            NETWORK.into(),
            self.account.clone(),
            send_recipient(),
            None,
            Some("shielded_only".into()),
        )
        .unwrap_or_else(|e| panic!("estimate Max: {}", e.message))
    }

    /// An ordinary send. It never gets the Sapling parameters.
    fn send(&self, amount: u64) -> Result<sync::ExecuteProposalResult, String> {
        self.flow.set(self.flow.get() + 1);
        let flow = format!("send-{}", self.flow.get());
        let proposal = sync::propose_send(
            self.db.clone(),
            NETWORK.into(),
            self.account.clone(),
            flow.clone(),
            send_recipient(),
            amount,
            None,
            Some("shielded_only".into()),
        )
        .map_err(|e| e.message)?;
        assert!(!proposal.needs_sapling_params);
        sync::execute_proposal(
            self.db.clone(),
            self.chain.lwd_url.clone(),
            proposal.proposal_id,
            flow,
            self.mnemonic.clone().into_bytes(),
            None,
            None,
        )
        .map_err(|e| e.message)
    }

    fn moves(&self) -> Vec<sync::TransactionInfo> {
        self.history("migration")
    }

    fn history(&self, kind: &str) -> Vec<sync::TransactionInfo> {
        sync::get_transaction_history(
            self.db.clone(),
            NETWORK.into(),
            Some(100),
            self.account.clone(),
        )
        .unwrap()
        .into_iter()
        .filter(|row| row.tx_kind == kind)
        .collect()
    }
}

fn send_recipient() -> String {
    ZcashAddress::from_transparent_p2pkh(NetworkType::Regtest, [9; 20]).encode()
}

#[test]
#[ignore = "requires the Dockerized chain from scripts/sapling-regtest"]
fn sapling_moves_to_ironwood_until_the_pool_freezes() {
    let chain = Chain::from_env();
    let nu8 = chain.activation("NU8");
    let freeze = chain.sapling_freeze();
    simple::configure_regtest_ironwood_activation_height(chain.activation("NU6.3") as u32).unwrap();
    simple::configure_regtest_nu7_activation_height(chain.activation("NU7") as u32).unwrap();
    simple::configure_bonsai_regtest(nu8 as u32, nu8 as u32).unwrap();

    let wallet = Wallet::new(&chain);
    chain.mine_to(2);
    chain.rpc(
        "generatetoaddress",
        json!([NOTES, wallet.sapling_address()]),
    );
    chain.mine_to(nu8 + 1);
    wallet.sync();
    let funded = wallet.balance().sapling;
    assert!(funded > 0, "coinbases reached the wallet's Sapling pool");
    let balance = wallet.balance();
    assert_eq!(
        (balance.ironwood, balance.spendable, balance.total),
        (0, 0, 0)
    );

    // Before the freeze: the first batch is accepted, mined and recorded.
    let plan = wallet.plan();
    let counts: Vec<_> = plan.iter().map(|batch| batch.note_count).collect();
    assert_eq!(counts, [24, 1]);
    let (first, last) = (&plan[0], &plan[1]);
    let sent = wallet.move_one_batch();
    assert_eq!(sent.status, "broadcasted", "{:?}", sent.message);
    assert_eq!(
        (sent.broadcast_failure_kind, sent.frozen_pool),
        (None, None)
    );
    chain.mine_to(chain.height() + 4);
    wallet.sync();
    let moved = first.input_zatoshi - first.fee_zatoshi;
    let balance = wallet.balance();
    assert_eq!(
        (balance.ironwood, balance.sapling),
        (moved, last.input_zatoshi)
    );
    // A send can use what has moved and nothing of the rest.
    assert_eq!((balance.spendable, balance.total), (moved, moved));
    let max = wallet.send_max();
    assert_eq!(max.amount_zatoshi + max.fee_zatoshi, moved);
    let short = wallet.send(max.amount_zatoshi + 1).err().unwrap();
    assert!(short.contains("Insufficient"), "{short}");
    let rows = wallet.moves();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].migration_source_pool.as_deref(), Some("sapling"));
    assert!(rows[0].mined_height > nu8);
    assert_eq!(
        (rows[0].display_amount, rows[0].fee),
        (moved, first.fee_zatoshi)
    );

    let Some(freeze) = freeze else {
        // A node without the freeze takes the rest too.
        assert_eq!(wallet.move_one_batch().status, "broadcasted");
        chain.mine_to(chain.height() + 4);
        wallet.sync();
        assert_eq!(wallet.balance().sapling, 0);
        assert!(wallet.plan().is_empty());
        return;
    };

    // The next block is the first frozen one: the node refuses the move and
    // says why, and the funds stay in Sapling.
    chain.mine_to(freeze - 1);
    wallet.sync();
    let refused = wallet.move_one_batch();
    println!("frozen refusal: {:?}", refused.message);
    assert_eq!(refused.status, "pending_broadcast");
    assert_eq!(refused.broadcast_failure_kind.as_deref(), Some("rejected"));
    assert_eq!(refused.frozen_pool.as_deref(), Some("sapling"));
    assert!(wallet.plan().is_empty(), "the refused move holds its note");

    // The same node still takes an ordinary send.
    let amount = max.amount_zatoshi / 2;
    let sent = wallet.send(amount).unwrap();
    assert_eq!(sent.status, "broadcasted", "{:?}", sent.message);

    // It expires unmined and the note is spendable again.
    let expiry = freeze + 120;
    chain.mine_to(expiry + 1);
    wallet.sync();
    let expired: Vec<_> = wallet
        .moves()
        .into_iter()
        .filter(|row| row.expired_unmined)
        .collect();
    assert_eq!(expired.len(), 1);
    let balance = wallet.balance();
    assert_eq!(balance.sapling, last.input_zatoshi);
    let sends = wallet.history("sent");
    assert_eq!(sends.len(), 1);
    assert!(sends[0].mined_height >= freeze);
    assert_eq!(balance.spendable, moved - amount - sends[0].fee);
    assert_eq!(wallet.plan().len(), 1);
}
