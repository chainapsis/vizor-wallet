//! Shared helpers for the NU8 regtest tests (`scripts/nu8-regtest`). Each test file
//! that crosses NU8 includes this module with `mod nu8_regtest;`.
#![allow(dead_code)]

use std::path::{Path, PathBuf};
use std::process::Command;

use rust_lib_zcash_wallet::api::{simple as simple_api, sync as sync_api, wallet as wallet_api};

pub const NETWORK: &str = "regtest";
pub const NU8_BRANCH_ID: u32 = 0x42e1_3092;
pub const NU7_BRANCH_ID: u32 = 0x7719_0ad9;
pub const SEND_ZATOSHI: u64 = 1_000_000;
/// The refusal `ensure_send_outside_upgrade_edge` returns, as the wallet words it.
pub const SEND_HOLD_TEXT: &str = "can't be sent this close to the network upgrade";
/// The ZIP 219 refusal (`FailureCode::SaplingDepositAfterNu8`), as the wallet words it.
pub const SAPLING_DEPOSIT_TEXT: &str = "Sapling addresses can't receive new funds after NU8";

pub struct Heights {
    pub nu6_3: u64,
    pub nu7: u64,
    pub nu8: u64,
}

pub fn heights() -> Heights {
    let read = |name: &str, default: u64| {
        std::env::var(name)
            .ok()
            .map(|value| value.parse().expect("activation height must be a u64"))
            .unwrap_or(default)
    };
    Heights {
        nu6_3: read("NU8_REGTEST_NU63_HEIGHT", 2),
        nu7: read("NU8_REGTEST_NU7_HEIGHT", 2),
        nu8: read("NU8_REGTEST_NU8_HEIGHT", 300),
    }
}

/// Gives the wallet the chain's schedule through the same calls an app test makes
/// (`configureBonsaiRegtest` in Dart), so the compiled NU8 path runs, not the RPC path.
/// True when `NU8_REGTEST_WALLET_NU8=rpc`: the wallet gets no NU8 height and must
/// learn NU8 from GetLightdInfo, as a build with no compiled NU8 height does
/// (catalog U-RPC-01 and U-RPC-02). The default, `compiled`, configures it.
pub fn nu8_from_rpc() -> bool {
    std::env::var("NU8_REGTEST_WALLET_NU8").is_ok_and(|mode| mode == "rpc")
}

pub fn configure_wallet() -> Heights {
    let heights = heights();
    simple_api::configure_regtest_ironwood_activation_height(heights.nu6_3 as u32)
        .expect("configure wallet NU6.3");
    simple_api::configure_regtest_nu7_activation_height(heights.nu7 as u32)
        .expect("configure wallet NU7");
    if !nu8_from_rpc() {
        simple_api::configure_bonsai_regtest(heights.nu8 as u32, heights.nu8 as u32)
            .expect("configure wallet NU8");
    }
    heights
}

pub struct Wallet {
    _dir: tempfile::TempDir,
    pub db: String,
    pub mnemonic: String,
    pub account_uuid: String,
    pub unified_address: String,
    pub transparent_address: String,
}

impl Wallet {
    pub fn create(name: &str) -> Self {
        let dir = tempfile::tempdir().expect("wallet tempdir");
        let db = path_string(&dir.path().join("zcash_wallet.db"));
        let mnemonic = wallet_api::generate_mnemonic();
        let imported = wallet_api::import_wallet(
            mnemonic.clone(),
            String::new(),
            Some(latest_height()),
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
        }
    }

    pub fn sync(&self) {
        sync_api::run_full_sync_blocking(
            self.db.clone(),
            lightwalletd_url(),
            NETWORK.to_string(),
            1,
        )
        .expect("sync wallet");
    }

    pub fn balance(&self) -> sync_api::WalletBalance {
        sync_api::get_balance(
            self.db.clone(),
            NETWORK.to_string(),
            self.account_uuid.clone(),
        )
        .expect("wallet balance")
    }

    pub fn history_txids(&self) -> Vec<String> {
        let mut txids: Vec<String> = sync_api::get_transaction_history(
            self.db.clone(),
            NETWORK.to_string(),
            None,
            self.account_uuid.clone(),
        )
        .expect("transaction history")
        .into_iter()
        .map(|tx| tx.txid_hex)
        .collect();
        txids.sort();
        txids
    }

    /// Proposes and sends `SEND_ZATOSHI` to the wallet's own address. Returns the first txid.
    pub fn send_to_self(&self) -> Result<String, String> {
        self.send_to(&self.unified_address)
    }

    /// Proposes and sends `SEND_ZATOSHI` to `address`. Returns the first txid.
    pub fn send_to(&self, address: &str) -> Result<String, String> {
        let flow_id = format!("nu8-send-{}", latest_height());
        let proposal = sync_api::propose_send(
            self.db.clone(),
            NETWORK.to_string(),
            self.account_uuid.clone(),
            flow_id.clone(),
            address.to_string(),
            SEND_ZATOSHI,
            None,
            None,
        )
        // main returns a String error, bonsai an ApiWalletError; Debug fits both.
        .map_err(|e| format!("{e:?}"))?;
        let result = sync_api::execute_proposal(
            self.db.clone(),
            lightwalletd_url(),
            proposal.proposal_id,
            flow_id,
            self.mnemonic.as_bytes().to_vec(),
            None,
            None,
        )
        .map_err(|e| format!("{e:?}"))?;
        first_txid(&result.txids)
    }

    /// Shields the transparent balance. Returns the first txid.
    pub fn shield(&self) -> Result<String, String> {
        let result = sync_api::shield_transparent_balance(
            self.db.clone(),
            lightwalletd_url(),
            NETWORK.to_string(),
            self.account_uuid.clone(),
            self.mnemonic.as_bytes().to_vec(),
        )
        .map_err(|e| format!("{e:?}"))?;
        first_txid(&result.txids).map_err(|e| format!("{e}: {:?}", result.message))
    }
}

pub fn first_txid(txids: &str) -> Result<String, String> {
    txids
        .split(',')
        .map(str::trim)
        .find(|txid| !txid.is_empty())
        .map(str::to_string)
        .ok_or_else(|| "no txid".to_string())
}

pub fn describe(balance: &sync_api::WalletBalance) -> String {
    format!(
        "transparent {} ironwood {} orchard {} pending {} total {}",
        balance.transparent,
        balance.ironwood,
        balance.orchard,
        balance.ironwood_pending + balance.transparent_pending,
        balance.total
    )
}

pub fn reversed_hex(txid: &str) -> String {
    let mut bytes = hex::decode(txid).expect("txid hex");
    bytes.reverse();
    hex::encode(bytes)
}

pub fn repo_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("rust crate must be inside the repository")
        .to_path_buf()
}

pub fn path_string(path: &Path) -> String {
    path.to_str().expect("UTF-8 path").to_string()
}

pub fn run_harness(script: &str, args: &[&str]) -> String {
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

pub fn rpc(method: &str, params: &str) -> serde_json::Value {
    serde_json::from_str(&run_harness("rpc.sh", &[method, params])).expect("rpc returns JSON")
}

pub fn lightwalletd_url() -> String {
    let lane: u16 = std::env::var("NU8_REGTEST_LANE")
        .ok()
        .map(|lane| lane.parse().expect("NU8_REGTEST_LANE must be a digit"))
        .unwrap_or(0);
    // up.sh pins the lane's ports in its state directory; lib.sh does not export them.
    let lane_dir = std::env::var("NU8_REGTEST_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            Path::new(env!("CARGO_MANIFEST_DIR")).join(format!("../.nu8-regtest/lane-{lane}"))
        });
    let pinned = std::fs::read_to_string(lane_dir.join("ports"))
        .ok()
        .and_then(|ports| {
            ports.lines().find_map(|line| {
                line.strip_prefix("NU8_REGTEST_LIGHTWALLETD_PORT=")
                    .map(str::to_owned)
            })
        });
    let port = std::env::var("NU8_REGTEST_LIGHTWALLETD_PORT")
        .ok()
        .or(pinned)
        .unwrap_or_else(|| (23067 + 100 * lane).to_string());
    format!("http://127.0.0.1:{port}")
}

pub fn latest_height() -> u64 {
    wallet_api::get_latest_block_height(lightwalletd_url(), NETWORK.into())
        .expect("read NU8 regtest tip")
}

pub fn mine(blocks: u64) {
    run_harness("mine.sh", &[&blocks.to_string()]);
}

pub fn mine_to(height: u64) {
    let tip = latest_height();
    assert!(tip <= height, "tip {tip} is already past {height}");
    mine(height - tip);
}

/// The consensus branch ID in a transaction's header (v5 and later: bytes 8..12).
pub fn branch_id(txid: &str) -> u32 {
    let raw = rpc("getrawtransaction", &format!("[\"{txid}\", 0]"));
    let hex = raw.as_str().expect("raw transaction hex");
    let bytes: Vec<u8> = (8..12)
        .map(|i| u8::from_str_radix(&hex[2 * i..2 * i + 2], 16).expect("hex byte"))
        .collect();
    u32::from_le_bytes(bytes.try_into().expect("four bytes"))
}

pub fn expiry_height(txid: &str) -> u64 {
    rpc("getrawtransaction", &format!("[\"{txid}\", 1]"))["expiryheight"]
        .as_u64()
        .expect("expiry height")
}

pub fn mined_height(txid: &str) -> Option<u64> {
    rpc("getrawtransaction", &format!("[\"{txid}\", 1]"))["height"]
        .as_u64()
        .filter(|height| *height > 0)
}

/// A valid regtest Sapling address that belongs to no test wallet.
pub fn sapling_address() -> String {
    use zcash_address::ToAddress;
    let (_, address) =
        sapling_crypto::zip32::ExtendedSpendingKey::master(&[7; 32]).default_address();
    zcash_address::ZcashAddress::from_sapling(
        zcash_protocol::consensus::NetworkType::Regtest,
        address.to_bytes(),
    )
    .encode()
}
