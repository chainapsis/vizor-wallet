mod common;
#[path = "common/nu7.rs"]
mod nu7;

use common::{
    add_account_with_birthday, create_wallet, exclusive_regtest, execute_send_via, get_balance,
    get_transaction_history, path_str,
};
use rust_lib_zcash_wallet::api::simple;
use std::sync::Once;

// The legacy zcashd chain ends at NU6.2. The current proving library only
// builds transactions from NU6.3. Use the same node and consensus settings
// as the upgrade tests, after both scheduled upgrades.
fn ensure_send_chain() {
    static START: Once = Once::new();
    START.call_once(|| {
        let (ironwood, nu7) = nu7::configured_heights();
        simple::configure_regtest_ironwood_activation_height(ironwood.try_into().unwrap()).unwrap();
        simple::configure_regtest_nu7_activation_height(nu7.try_into().unwrap()).unwrap();
        nu7::run_harness("up.sh", &[]);
        nu7::mine_to(nu7 + 1);
    });
}

fn fund_sender(address: &str) {
    // Four post-NU7 regtest subsidies cover at least 2 ZEC.
    nu7::run_harness("fund.sh", &[address, "4"]);
    nu7::mine(110); // Coinbase maturity plus the wallet confirmation window.
}

#[test]
#[ignore = "requires the Dockerized NU7 regtest stack (scripts/nu7-regtest)"]
fn funded_wallet_can_send_to_second_wallet() {
    let _guard = exclusive_regtest();
    ensure_send_chain();

    let (sender_dir, sender_wallet) = create_wallet("Sender");
    let sender_db = sender_dir.path().join("zcash_wallet.db");
    let (receiver_dir, receiver_wallet) = create_wallet("Receiver");
    let receiver_db = receiver_dir.path().join("zcash_wallet.db");

    fund_sender(&sender_wallet.unified_address);
    nu7::sync(&path_str(&sender_db));

    let sender_before = get_balance(&sender_db, &sender_wallet.account_uuid);
    assert!(
        sender_before.spendable >= 200_000_000,
        "expected sender to have at least 2 ZEC before send, got {}",
        sender_before.spendable
    );

    let txid = execute_send_via(
        &nu7::lightwalletd_url(),
        &sender_db,
        &sender_wallet.account_uuid,
        &sender_wallet.mnemonic,
        &receiver_wallet.unified_address,
        50_000_000,
    );
    assert!(!txid.is_empty(), "execute_proposal should return a txid");

    nu7::mine(10);
    nu7::sync(&path_str(&sender_db));
    nu7::sync(&path_str(&receiver_db));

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

    let receiver_history = get_transaction_history(&receiver_db, &receiver_wallet.account_uuid);
    assert!(
        receiver_history
            .iter()
            .any(|tx| tx.account_balance_delta > 0),
        "receiver should record an inbound transaction"
    );
}

#[test]
#[ignore = "requires the Dockerized NU7 regtest stack (scripts/nu7-regtest)"]
fn imported_second_account_can_send_using_its_own_seed() {
    let _guard = exclusive_regtest();
    ensure_send_chain();

    let (main_dir, primary_wallet) = create_wallet("Primary");
    let main_db = main_dir.path().join("zcash_wallet.db");
    let (_secondary_source_dir, secondary_source_wallet) = create_wallet("Secondary Source");
    let (receiver_dir, receiver_wallet) = create_wallet("Receiver");
    let receiver_db = receiver_dir.path().join("zcash_wallet.db");

    let second_account = add_account_with_birthday(
        &main_db,
        "Secondary",
        &secondary_source_wallet.mnemonic,
        Some(1),
    );

    fund_sender(&second_account.unified_address);
    nu7::sync(&path_str(&main_db));

    let primary_before = get_balance(&main_db, &primary_wallet.account_uuid);
    let second_before = get_balance(&main_db, &second_account.account_uuid);
    assert_eq!(
        primary_before.spendable, 0,
        "primary account should remain unfunded in this scenario"
    );
    assert!(
        second_before.spendable >= 160_000_000,
        "second account should have spendable funds before send, got {}",
        second_before.spendable
    );

    let txid = execute_send_via(
        &nu7::lightwalletd_url(),
        &main_db,
        &second_account.account_uuid,
        &secondary_source_wallet.mnemonic,
        &receiver_wallet.unified_address,
        60_000_000,
    );
    assert!(!txid.is_empty(), "second account send should return a txid");

    nu7::mine(10);
    nu7::sync(&path_str(&main_db));
    nu7::sync(&path_str(&receiver_db));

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
        receiver_after.spendable >= 60_000_000,
        "receiver should see at least 0.6 ZEC after imported-account send, got {}",
        receiver_after.spendable
    );
}
