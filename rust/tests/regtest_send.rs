mod common;

use zcash_protocol::TxId;

use common::{
    add_account_with_birthday, create_wallet, default_birthday, ensure_regtest_up,
    exclusive_regtest, execute_send, fund_spendable, get_balance, get_transaction_history,
    mine_blocks, sync_wallet,
};

#[test]
#[ignore = "requires Docker-based regtest and lightwalletd"]
fn funded_wallet_can_send_to_second_wallet() {
    let _guard = exclusive_regtest();
    ensure_regtest_up();

    let (sender_dir, sender_wallet) = create_wallet("Sender");
    let sender_db = sender_dir.path().join("zcash_wallet.db");
    let (receiver_dir, receiver_wallet) = create_wallet("Receiver");
    let receiver_db = receiver_dir.path().join("zcash_wallet.db");

    const MINIMUM: u64 = 200_000_000;
    fund_spendable(&sender_wallet.unified_address, MINIMUM);
    sync_wallet(&sender_db);

    let sender_before = get_balance(&sender_db, &sender_wallet.account_uuid);
    assert!(
        sender_before.spendable >= MINIMUM,
        "expected sender to have at least 2 ZEC before send, got {}",
        sender_before.spendable
    );

    let amount_zatoshi = 50_000_000;
    let txid = execute_send(
        &sender_db,
        &sender_wallet.account_uuid,
        &sender_wallet.mnemonic,
        &receiver_wallet.unified_address,
        amount_zatoshi,
    );
    mine_blocks(10);
    sync_wallet(&sender_db);
    sync_wallet(&receiver_db);

    let sender_after = get_balance(&sender_db, &sender_wallet.account_uuid);
    let receiver_after = get_balance(&receiver_db, &receiver_wallet.account_uuid);

    assert!(
        sender_after.spendable < sender_before.spendable,
        "sender spendable balance should decrease after sending"
    );
    assert!(
        receiver_after.spendable >= 50_000_000,
        "receiver should see at least 0.5 ZEC after send, got {}",
        receiver_after.spendable
    );

    assert_confirmed_send(
        &receiver_db,
        &receiver_wallet.account_uuid,
        &txid,
        amount_zatoshi,
    );
}

fn assert_confirmed_send(
    receiver_db: &std::path::Path,
    account: &str,
    txid: &str,
    amount_zatoshi: u64,
) {
    let txid = TxId::from_hex(txid).expect("an ordinary send should return one transaction ID");
    // Broadcast returns the RPC form. History encodes the stored txid bytes.
    let history_txid = hex::encode(txid.as_ref());

    let receiver_history = get_transaction_history(receiver_db, account);
    let received: Vec<_> = receiver_history
        .iter()
        .filter(|tx| tx.txid_hex == history_txid)
        .collect();
    assert_eq!(
        received.len(),
        1,
        "receiver should record the sent transaction once"
    );
    assert!(
        received[0].mined_height > 0,
        "receiver did not confirm the transaction"
    );
    assert_eq!(received[0].account_balance_delta, amount_zatoshi as i64);
    println!(
        "confirmed send {txid} at height {} after syncing both wallets: received {amount_zatoshi} zatoshi",
        received[0].mined_height
    );
}

#[test]
#[ignore = "requires Docker-based regtest and lightwalletd"]
fn imported_second_account_can_send_using_its_own_seed() {
    let _guard = exclusive_regtest();
    ensure_regtest_up();

    let (main_dir, primary_wallet) = create_wallet("Primary");
    let main_db = main_dir.path().join("zcash_wallet.db");
    let (_secondary_source_dir, secondary_source_wallet) = create_wallet("Secondary Source");
    let (receiver_dir, receiver_wallet) = create_wallet("Receiver");
    let receiver_db = receiver_dir.path().join("zcash_wallet.db");

    let second_account = add_account_with_birthday(
        &main_db,
        "Secondary",
        &secondary_source_wallet.mnemonic,
        Some(default_birthday()),
    );

    assert_ne!(primary_wallet.account_uuid, second_account.account_uuid);
    const MINIMUM: u64 = 160_000_000;
    fund_spendable(&second_account.unified_address, MINIMUM);
    sync_wallet(&main_db);

    let primary_before = get_balance(&main_db, &primary_wallet.account_uuid);
    let second_before = get_balance(&main_db, &second_account.account_uuid);
    assert_eq!(
        primary_before.spendable, 0,
        "primary account should remain unfunded in this scenario"
    );
    assert!(
        second_before.spendable >= MINIMUM,
        "second account should have spendable funds before send, got {}",
        second_before.spendable
    );

    let amount_zatoshi = 60_000_000;
    let txid = execute_send(
        &main_db,
        &second_account.account_uuid,
        &secondary_source_wallet.mnemonic,
        &receiver_wallet.unified_address,
        amount_zatoshi,
    );

    mine_blocks(10);
    sync_wallet(&main_db);
    sync_wallet(&receiver_db);

    let primary_after = get_balance(&main_db, &primary_wallet.account_uuid);
    let second_after = get_balance(&main_db, &second_account.account_uuid);
    let receiver_after = get_balance(&receiver_db, &receiver_wallet.account_uuid);

    assert_eq!(
        primary_after.spendable, 0,
        "sending from second account must not credit or debit the primary account"
    );
    assert!(
        second_after.spendable < second_before.spendable,
        "second account spendable balance should decrease after sending"
    );
    assert!(
        receiver_after.spendable >= amount_zatoshi,
        "receiver should see at least 0.6 ZEC after imported-account send, got {}",
        receiver_after.spendable
    );
    assert_eq!(primary_before.total, 0);
    assert_eq!(primary_after.total, primary_before.total);
    assert_confirmed_send(
        &receiver_db,
        &receiver_wallet.account_uuid,
        &txid,
        amount_zatoshi,
    );
    println!(
        "primary={} -> {}, secondary={} -> {} zatoshi",
        primary_before.total, primary_after.total, second_before.spendable, second_after.spendable
    );
}
