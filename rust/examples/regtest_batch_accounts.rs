//! Disposable Regtest helper: creates N seed phrases and funds each account's
//! default unified address from a funder seed in one batch transaction.
//! Never use the generated seeds outside a disposable Regtest chain.
use rust_lib_zcash_wallet::api::{simple, sync, wallet};
use serde_json::json;
use std::path::Path;

const NETWORK: &str = "regtest";
const ACTIVATION_HEIGHT: u32 = 2;

fn net() -> String {
    NETWORK.to_string()
}

fn configure() -> Result<(), String> {
    simple::configure_regtest_ironwood_activation_height(ACTIVATION_HEIGHT)?;
    simple::configure_regtest_nu7_activation_height(ACTIVATION_HEIGHT)?;
    simple::configure_bonsai_regtest(ACTIVATION_HEIGHT, ACTIVATION_HEIGHT)
}

fn funder_account(db: &str, url: &str, mnemonic: &str, birthday: u32) -> Result<String, String> {
    if !Path::new(db).exists() {
        wallet::import_wallet(
            mnemonic.into(), String::new(), Some(birthday.into()), net(), db.into(), Some("Funder".into()),
        )?;
    }
    sync::run_full_sync_blocking(db.into(), url.into(), net(), 1)?;
    let accounts = wallet::list_accounts(db.into(), net())?;
    let [account] = accounts.as_slice() else {
        return Err("Funder DB must hold exactly one account".into());
    };
    Ok(account.uuid.clone())
}

fn run(args: &[String]) -> Result<serde_json::Value, String> {
    let [work, url, funder_mnemonic, funder_birthday, count, amount, rest @ ..] = args else {
        return Err("usage: regtest_batch_accounts <work-dir> <lightwalletd-url> <funder-mnemonic> <funder-birthday> <count> <zatoshi-each> [--balance-only]".into());
    };
    let funder_birthday = funder_birthday.parse::<u32>().map_err(|e| e.to_string())?;
    let count = count.parse::<usize>().map_err(|e| e.to_string())?;
    let amount = amount.parse::<u64>().map_err(|e| e.to_string())?;
    if count == 0 || amount == 0 {
        return Err("count and amount must be positive".into());
    }
    configure()?;
    std::fs::create_dir_all(work).map_err(|e| e.to_string())?;
    if rest.iter().any(|a| a == "--verify") {
        return verify(work, url, amount);
    }

    let funder_db = format!("{work}/funder.db");
    let funder = funder_account(&funder_db, url, funder_mnemonic, funder_birthday)?;
    let balance = sync::get_balance(funder_db.clone(), net(), funder.clone())?;
    eprintln!(
        "funder spendable={} total={} ironwood={} orchard={}",
        balance.spendable, balance.total, balance.ironwood, balance.orchard
    );
    if rest.iter().any(|a| a == "--balance-only") {
        return Ok(json!({"spendable": balance.spendable, "total": balance.total}));
    }
    let needed = amount * count as u64;
    if balance.spendable <= needed {
        return Err(format!("Funder has {} spendable zatoshi, needs more than {needed}", balance.spendable));
    }

    let birthday = wallet::get_latest_block_height(url.clone(), net())?;
    let accounts_path = format!("{work}/accounts.json");
    // --reuse re-funds the seeds already in accounts.json (e.g. after a chain reset).
    let reused: Vec<String> = if rest.iter().any(|a| a == "--reuse") {
        let saved = std::fs::read_to_string(&accounts_path).map_err(|e| e.to_string())?;
        let saved: Vec<serde_json::Value> = serde_json::from_str(&saved).map_err(|e| e.to_string())?;
        if saved.len() != count {
            return Err(format!("accounts.json holds {} seeds, expected {count}", saved.len()));
        }
        saved.iter().map(|a| a["mnemonic"].as_str().unwrap().to_string()).collect()
    } else {
        Vec::new()
    };
    let mut accounts = Vec::with_capacity(count);
    for index in 1..=count {
        let mnemonic = reused.get(index - 1).cloned().unwrap_or_else(wallet::generate_mnemonic);
        let dir = tempfile::tempdir().map_err(|e| e.to_string())?;
        let db = dir.path().join("zcash_wallet.db").to_string_lossy().into_owned();
        let created = wallet::import_wallet(
            mnemonic.clone(), String::new(), Some(birthday), net(), db, Some(format!("Test {index}")),
        )?;
        accounts.push(json!({
            "index": index, "mnemonic": mnemonic,
            "unified_address": created.unified_address, "birthday_height": birthday,
        }));
    }
    // Saved before funding, so a failed send never loses the seeds.
    std::fs::write(&accounts_path, serde_json::to_string_pretty(&accounts).unwrap())
        .map_err(|e| e.to_string())?;

    let addresses = accounts
        .iter()
        .map(|a| a["unified_address"].as_str().unwrap().to_string())
        .collect();
    let flow = "regtest-batch-accounts".to_string();
    let proposal = sync::propose_payment_link_batch(
        funder_db.clone(), net(), funder, flow.clone(), addresses, amount,
    )
    .map_err(|e| format!("propose batch: {e:?}"))?;
    let result = sync::execute_proposal(
        funder_db, url.clone(), proposal.proposal_id, flow,
        funder_mnemonic.as_bytes().to_vec(), None, None,
    )?;
    if result.status != "broadcasted" || result.broadcasted_count != result.total_count {
        return Err(format!("Batch did not fully broadcast: {} {:?}", result.status, result.message));
    }
    Ok(json!({
        "accounts_path": accounts_path, "birthday_height": birthday,
        "fee_zatoshi": proposal.fee_zatoshi, "txids": result.txids,
    }))
}

/// Restores every saved seed at its birthday and checks it received `amount`.
fn verify(work: &str, url: &str, amount: u64) -> Result<serde_json::Value, String> {
    let saved = std::fs::read_to_string(format!("{work}/accounts.json")).map_err(|e| e.to_string())?;
    let accounts: Vec<serde_json::Value> = serde_json::from_str(&saved).map_err(|e| e.to_string())?;
    let mut wrong = Vec::new();
    for account in &accounts {
        let dir = tempfile::tempdir().map_err(|e| e.to_string())?;
        let db = dir.path().join("zcash_wallet.db").to_string_lossy().into_owned();
        let created = wallet::import_wallet(
            account["mnemonic"].as_str().unwrap().into(), String::new(),
            account["birthday_height"].as_u64(), net(), db.clone(), None,
        )?;
        if created.unified_address != account["unified_address"].as_str().unwrap() {
            wrong.push(json!({"index": account["index"], "error": "address mismatch"}));
            continue;
        }
        sync::run_full_sync_blocking(db.clone(), url.into(), net(), 1)?;
        let balance = sync::get_balance(db, net(), created.account_uuid)?;
        if balance.total != amount {
            wrong.push(json!({"index": account["index"], "total": balance.total}));
        }
    }
    Ok(json!({"checked": accounts.len(), "wrong": wrong}))
}

fn main() {
    match run(&std::env::args().skip(1).collect::<Vec<_>>()) {
        Ok(result) => println!("{result}"),
        Err(error) => {
            eprintln!("{error}");
            std::process::exit(1);
        }
    }
}
