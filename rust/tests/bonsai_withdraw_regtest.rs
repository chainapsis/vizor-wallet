//! Manual local-chain regression for the native pipeline used by Withdraw.
//! Requires an isolated NU8-at-2 Zakura/ztreamer and its pqnet-smoke faucet.
#![cfg(feature = "bonsai-regtest")]
use rust_lib_zcash_wallet::api::{simple, sync, wallet};
use serde_json::{json, Value};
use std::process::Command;

fn rpc(url: &str, method: &str, params: Value) -> Value {
    assert!(url.starts_with("http://127.0.0.1:"));
    let output = Command::new("curl")
        .args([
            "-fsS",
            "--max-time",
            "60",
            "-H",
            "Content-Type: application/json",
            "--data",
            &json!({"jsonrpc":"2.0","id":1,"method":method,"params":params}).to_string(),
            url,
        ])
        .output()
        .unwrap();
    assert!(output.status.success());
    let result: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert!(result["error"].is_null(), "{result}");
    result["result"].clone()
}

#[test]
#[ignore = "requires an isolated local NU8-at-2 Zakura and ztreamer"]
fn exact_and_max_withdraw_mine_into_own_ironwood_and_activity() {
    let rpc_url = std::env::var("WITHDRAW_REGTEST_RPC").unwrap();
    let lwd = std::env::var("WITHDRAW_REGTEST_LWD").unwrap();
    assert!(lwd.starts_with("http://127.0.0.1:"));
    assert_eq!(
        rpc(&rpc_url, "getblockhash", json!([0])),
        "029f11d80ef9765602235e1bc9727e3eb6ba20839319f761fee920d63401e327"
    );
    assert_eq!(
        rpc(&rpc_url, "getblockchaininfo", json!([]))["upgrades"]["42e13092"]["activationheight"],
        2
    );
    simple::configure_regtest_ironwood_activation_height(2).unwrap();
    simple::configure_regtest_nu7_activation_height(2).unwrap();
    simple::configure_bonsai_regtest(2, 2).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("withdraw.db").to_str().unwrap().to_string();
    let account = wallet::create_wallet("regtest".into(), db.clone(), Some(1), None).unwrap();
    let uuid = account.account_uuid;
    let scan = || {
        // The index follows mining asynchronously. Read its tip before syncing.
        let target = rpc(&rpc_url, "getblockcount", json!([])).as_u64().unwrap();
        for _ in 0..100 {
            let tip = wallet::get_latest_block_height(lwd.clone(), "regtest".into()).unwrap();
            if tip >= target {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        sync::run_full_sync_blocking(db.clone(), lwd.clone(), "regtest".into(), 1).unwrap();
        assert!(sync::refresh_bonsai_account(
            db.clone(),
            "regtest".into(),
            lwd.clone(),
            uuid.clone(),
            Some(account.mnemonic.as_bytes().to_vec()),
            None
        )
        .unwrap());
    };
    scan();
    let pq = wallet::get_bonsai_receive_address(
        db.clone(),
        "regtest".into(),
        uuid.clone(),
        Some(account.mnemonic.as_bytes().to_vec()),
    )
    .unwrap()
    .unwrap();
    let output = Command::new(std::env::var("WITHDRAW_REGTEST_FUNDER").unwrap())
        .args(["--rpc", &rpc_url, "--to", &pq, "--value", "100000000"])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "faucet: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    rpc(&rpc_url, "generate", json!([10]));
    scan();
    let mut before = sync::get_balance(db.clone(), "regtest".into(), uuid.clone()).unwrap();
    assert_eq!(before.quantum_safe_spendable, Some(100000000));
    let receiver =
        wallet::get_unified_address(db.clone(), "regtest".into(), Some(uuid.clone())).unwrap();
    for (i, exact) in [Some(30000000), None].into_iter().enumerate() {
        let estimate = sync::estimate_send_max(
            db.clone(),
            "regtest".into(),
            uuid.clone(),
            receiver.clone(),
            None,
            Some("quantum_safe_only".into()),
        )
        .unwrap();
        let amount = exact.unwrap_or(estimate.amount_zatoshi);
        if exact.is_none() {
            assert_eq!(
                amount + estimate.fee_zatoshi,
                before.quantum_safe_spendable.unwrap()
            );
        }
        let flow = format!("local-withdraw-{i}");
        let proposal = sync::propose_send(
            db.clone(),
            "regtest".into(),
            uuid.clone(),
            flow.clone(),
            receiver.clone(),
            amount,
            None,
            Some("quantum_safe_only".into()),
            None,
        )
        .unwrap();
        let result = sync::execute_proposal(
            db.clone(),
            lwd.clone(),
            proposal.proposal_id,
            flow,
            account.mnemonic.as_bytes().to_vec(),
            None,
            None,
        )
        .unwrap();
        assert_eq!(
            result.broadcasted_count, 1,
            "{} {:?}",
            result.status, result.message
        );
        rpc(&rpc_url, "generate", json!([10]));
        scan();
        let after = sync::get_balance(db.clone(), "regtest".into(), uuid.clone()).unwrap();
        assert_eq!(
            after.quantum_safe_total,
            Some(before.quantum_safe_total.unwrap() - amount - proposal.fee_zatoshi)
        );
        assert_eq!(after.ironwood, before.ironwood + amount);
        assert_eq!(after.transparent, before.transparent);
        let history =
            sync::get_transaction_history(db.clone(), "regtest".into(), None, uuid.clone())
                .unwrap();
        // Activity's existing API exposes the stored txid byte order, while
        // execute_proposal returns the display-order hash used by the node.
        let mut raw_txid = hex::decode(&result.txids).unwrap();
        raw_txid.reverse();
        let history_txid = hex::encode(raw_txid);
        let row = history
            .iter()
            .find(|r| r.txid_hex == history_txid)
            .expect("withdrawal appears in Activity");
        assert!(row.mined_height > 0);
        assert_eq!(row.tx_kind, "vault_withdrawal");
        assert_eq!(row.activity_pool.as_deref(), Some("ironwood"));
        assert_eq!(row.display_amount, amount);
        assert_eq!(row.fee, proposal.fee_zatoshi);
        assert_eq!(row.account_balance_delta, -(proposal.fee_zatoshi as i64));
        println!(
            "withdraw {i}: amount={amount} fee={} pq={} ironwood={} activity={} mined={}",
            proposal.fee_zatoshi,
            after.quantum_safe_total.unwrap(),
            after.ironwood,
            row.tx_kind,
            row.mined_height
        );
        before = after;
    }
    assert_eq!(before.quantum_safe_total, Some(0));
}
