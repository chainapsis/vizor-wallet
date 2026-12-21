mod common;

use common::{
    assert_confirmed_receives, create_wallet, ensure_regtest_up, exclusive_regtest, fund_spendable,
    get_balance, get_transaction_history, sync_wallet,
};

#[test]
#[ignore = "requires Docker-based regtest and lightwalletd services"]
fn create_wallet_receives_funds_and_syncs_balance() {
    let _guard = exclusive_regtest();
    ensure_regtest_up();

    let (tempdir, wallet) = create_wallet("Regtest Account");
    let db_path = tempdir.path().join("zcash_wallet.db");

    const MINIMUM: u64 = 100_000_000;
    let txids = fund_spendable(&wallet.unified_address, MINIMUM);

    sync_wallet(&db_path);

    let balance = get_balance(&db_path, &wallet.account_uuid);
    println!(
        "post-sync balance spendable={} total={} orchard={} sapling={} transparent={}",
        balance.spendable, balance.total, balance.orchard, balance.sapling, balance.transparent
    );
    assert!(
        balance.spendable >= MINIMUM,
        "expected at least 1 ZEC after funding, got spendable={} total={}",
        balance.spendable,
        balance.total
    );

    let history = get_transaction_history(&db_path, &wallet.account_uuid);
    assert_confirmed_receives(&history, &txids);
}
