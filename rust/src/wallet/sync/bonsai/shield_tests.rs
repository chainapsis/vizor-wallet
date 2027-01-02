//! Moves of vault and transparent funds to the account's own shielded address around NU9.

use super::{cross_pool_tests::ironwood_fixture, *};
use crate::{
    api::sync,
    wallet::{network::REGTEST_NU9_ACTIVATION_HEIGHT, sync::key_switch},
};

/// The height of the next block in a [`Fixture`].
const NEXT: u32 = 21;

/// The fee of a payment that spends one transparent coin into a 2x2 JoinSplit.
const SHIELD_FEE: u64 = 64_400;

/// What `f` pays to move `amount`, or all for `None`, from `pool` to its own shielded address,
/// through the calls that the app makes.
fn quote_move(f: &Fixture, to: &str, pool: &str, amount: Option<u64>) -> (u64, u64) {
    let pool = Some(pool.to_string());
    let (path, network, account) = (f.path().to_string(), "regtest".into(), f.uuid.clone());
    match amount {
        Some(amount) => {
            let to = to.to_string();
            let fee = sync::estimate_fee(path, network, account, to, amount, None, pool);
            (amount, fee.unwrap())
        }
        None => {
            let to = to.to_string();
            let most = sync::estimate_send_max(path, network, account, to, None, pool).unwrap();
            (most.amount_zatoshi, most.fee_zatoshi)
        }
    }
}

/// Reviews a move of `amount` from `pool`, as the app does.
fn review(
    f: &Fixture,
    to: &str,
    pool: &str,
    amount: u64,
) -> Result<(u64, u64), sync::ApiWalletError> {
    let reviewed = sync::propose_send(
        f.path().into(),
        "regtest".into(),
        f.uuid.clone(),
        "move".into(),
        to.into(),
        amount,
        None,
        Some(pool.into()),
    )?;
    Ok((reviewed.proposal_id, reviewed.fee_zatoshi))
}

/// Activates NU9 at `height`, and gives the software account of `f` its new keys, as the first
/// sync after the update does.
fn activate_nu9(f: &Fixture, height: u32) {
    REGTEST_NU9_ACTIVATION_HEIGHT.set(Some(height));
    key_switch::store_seed_keys(f.path(), WalletNetwork::Regtest, &f.uuid, &f.seed).unwrap();
}

/// An account that scanned its whole chain and has this many vault coins of 1,000,000 zatoshi.
/// Also returns the height of its next block.
fn vault_fixture(coins: u32) -> (Fixture, u32) {
    let f = ironwood_fixture(0);
    let next = target(&open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap()).unwrap();
    receive_vault(f.path(), &f.uuid, &vault_receiver(&f.seed, next), coins);
    (f, next.into())
}

/// Whether the payment `id` is one that this module signs, and not a JoinSplit.
fn is_signed_here(id: u64) -> bool {
    REQUESTS.lock().unwrap().contains_key(&id)
}

/// From NU9 on a vault withdrawal is a JoinSplit, and its review shows the quoted fee. Before
/// NU9 nothing changes.
#[test]
fn a_vault_withdrawal_becomes_a_joinsplit_at_nu9() {
    let (f, next) = vault_fixture(3);
    let own = f.ironwood_address();
    let vault = "quantum_safe_only";
    let (_, before) = quote_move(&f, &own, vault, Some(500_000));
    let (id, fee) = review(&f, &own, vault, 500_000).unwrap();
    assert_eq!(fee, before);
    assert!(is_signed_here(id));
    sync::discard_proposal(id, "move".into()).unwrap();

    activate_nu9(&f, next);
    for amount in [500_000, 1_500_000] {
        let (_, after) = quote_move(&f, &own, vault, Some(amount));
        assert!(after > before);
        let (id, fee) = review(&f, &own, vault, amount).unwrap();
        assert_eq!(fee, after);
        assert!(!is_signed_here(id));
        sync::discard_proposal(id, "move".into()).unwrap();
    }
    let (most, fee) = quote_move(&f, &own, vault, None);
    assert_eq!(most + fee, 3_000_000);
    let (id, reviewed) = review(&f, &own, vault, most).unwrap();
    assert_eq!(reviewed, fee);
    sync::discard_proposal(id, "move".into()).unwrap();
    review(&f, &own, vault, most + 1).unwrap_err();
}

/// A withdrawal of all but a few zatoshi has no change that nodes would relay, so the shielded
/// balance gets the rest too.
#[test]
fn change_too_small_to_relay_is_shielded() {
    let f = Fixture::with_coins(false, 1);
    activate_nu9(&f, NEXT);
    let own = f.ironwood_address();
    let (most, fee) = quote_move(&f, &own, "quantum_safe_only", None);
    let (_, close) = quote_move(&f, &own, "quantum_safe_only", Some(most - 10));
    assert_eq!(close, fee);
    let (_, less) = quote_move(&f, &own, "quantum_safe_only", Some(most - 10_000));
    assert!(less >= fee);
}

/// The vault also pays someone else's shielded address, but a Ledger can't sign for that yet.
#[test]
fn the_vault_pays_someone_elses_shielded_address() {
    let (f, next) = vault_fixture(1);
    let someone = Fixture::with_coins(false, 1).ironwood_address();
    let (id, _) = review(&f, &someone, "quantum_safe_only", 500_000).unwrap();
    assert!(is_signed_here(id));
    sync::discard_proposal(id, "move".into()).unwrap();
    activate_nu9(&f, next);
    let (id, _) = review(&f, &someone, "quantum_safe_only", 500_000).unwrap();
    assert!(!is_signed_here(id));
    sync::discard_proposal(id, "move".into()).unwrap();

    #[cfg(feature = "bonsai-hardware")]
    {
        REGTEST_NU9_ACTIVATION_HEIGHT.set(Some(NEXT));
        let ledger = Fixture::ledger();
        let own = ledger.ironwood_address();
        let refusal = review(&ledger, &own, "quantum_safe_only", 500_000).unwrap_err();
        let hardware = sync::ApiWalletErrorCode::HardwareShieldingAfterNu9;
        assert_eq!(refusal.code, hardware);
    }
}

/// From NU9 on a payment of notes at old addresses is a key switch, which can't pay the vault.
/// The app leads to the upgrade then.
#[test]
fn funds_at_old_addresses_pay_only_shielded_addresses_from_nu9_on() {
    let f = ironwood_fixture(2);
    let someone = Fixture::with_coins(false, 1).ironwood_address();
    let shielded = "shielded_only";
    let spendable = || {
        let balance =
            transactions::get_wallet_balance(f.path(), WalletNetwork::Regtest, &f.uuid).unwrap();
        (balance.spendable, balance.ironwood)
    };
    assert_eq!(spendable(), (2_000_000, 2_000_000));
    let (most, fee) = quote_move(&f, &someone, shielded, None);
    assert_eq!(most + fee, 2_000_000);
    shielded::quote(f.path(), &f.uuid, &f.address, Some(500_000)).unwrap();

    let next = target(&open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap()).unwrap();
    activate_nu9(&f, next.into());
    assert_eq!(spendable(), (2_000_000, 2_000_000));
    let (most, fee) = quote_move(&f, &someone, shielded, None);
    assert_eq!((most + fee, fee), (2_000_000, 120_000));
    let (id, reviewed) = review(&f, &someone, shielded, most).unwrap();
    assert_eq!(reviewed, fee);
    sync::discard_proposal(id, "move".into()).unwrap();

    let quote = shielded::quote(f.path(), &f.uuid, &f.address, Some(500_000));
    assert!(quote.unwrap_err().message.starts_with("Insufficient funds"));
    let deposit = shielded::propose(f.path(), &f.uuid, &f.address, 500_000, "deposit");
    assert!(deposit
        .err()
        .unwrap()
        .message
        .starts_with("Insufficient funds"));
}

/// A Vizor Vault can't sign the payment. The Shield action stays, so that trying it says so. A
/// Keystone can, once the wallet has the account's new keys.
#[test]
fn a_hardware_account_learns_why_it_cannot_shield() {
    let (f, next) = vault_fixture(1);
    f.add_legacy(2_000_000);
    let network = WalletNetwork::Regtest;
    REGTEST_NU9_ACTIVATION_HEIGHT.set(Some(next));
    let status = |device: &str| {
        let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute("UPDATE accounts SET key_source=?1", [device])
            .unwrap();
        let status = send::get_shield_transparent_status(f.path(), network, &f.uuid).unwrap();
        assert!(status.can_shield, "{}", status.reason);
        status
    };
    let vault = status(keys::KEY_SOURCE_VAULT);
    assert!(vault.reason.contains("this hardware wallet can't sign"));
    let keystone = status(keys::KEY_SOURCE_KEYSTONE);
    assert_eq!(keystone.fee_zatoshi, SHIELD_FEE);
    let refusal = key_switch::shield::propose_transparent(f.path(), network, &f.uuid, "shield");
    let code = refusal.err().unwrap().code;
    assert_eq!(code, Some(FailureCode::KeystoneNewKeysMissing));
}

/// Coinbase coins can't have transparent change, so only a payment of everything spends them.
#[test]
fn only_a_payment_of_everything_shields_coinbase_coins() {
    let f = Fixture::with_coins(false, 1);
    f.add_legacy_spending(2_000_000, transparent::bundle::OutPoint::NULL);
    activate_nu9(&f, NEXT);
    let own = f.ironwood_address();
    let (most, fee) = quote_move(&f, &own, "quantum_safe", None);
    assert_eq!(most + fee, 3_000_000);
    let (_, vault_only) = quote_move(&f, &own, "quantum_safe_only", Some(500_000));
    let (_, fee) = quote_move(&f, &own, "quantum_safe", Some(500_000));
    assert_eq!(fee, vault_only);
    review(&f, &own, "quantum_safe", 1_500_000).unwrap_err();
}

/// The Shield action takes every transparent coin and leaves the notes alone. At NU9 it becomes
/// a JoinSplit.
#[test]
fn shield_moves_the_transparent_funds_before_and_after_nu9() {
    let f = ironwood_fixture(1);
    f.add_legacy(2_000_000);
    let status = || {
        let account = f.uuid.clone();
        let status =
            sync::get_shield_transparent_status(f.path().into(), "regtest".into(), account);
        let status = status.unwrap();
        assert!(status.can_shield, "{}", status.reason);
        assert_eq!(status.shielded_zatoshi + status.fee_zatoshi, 2_000_000);
        status.fee_zatoshi
    };
    assert!(status() < SHIELD_FEE);
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    activate_nu9(&f, target(&db).unwrap().into());
    assert_eq!(status(), SHIELD_FEE);
    let most = quote_move(&f, &f.ironwood_address(), "transparent", None);
    assert_eq!(most, (2_000_000 - SHIELD_FEE, SHIELD_FEE));
}

/// The wallet library doesn't count a vault withdrawal as the account's until it is mined.
/// Vizor still shows it, and sends it again until it expires.
#[test]
fn a_withdrawal_that_is_not_mined_shows_and_is_sent_again() {
    let f = Fixture::with_coins(false, 1);
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let txid = zcash_protocol::TxId::from_bytes([5; 32]);
    conn.execute(
        "INSERT INTO transactions(txid,created,expiry_height,raw,min_observed_height)
         VALUES(?1,'2026-12-28 00:00:00+00:00',41,X'07000080',20)",
        [txid.as_ref()],
    )
    .unwrap();
    let resent = |height| {
        let found = transactions::get_resubmittable_txs(f.path(), height).unwrap();
        found.len()
    };
    assert_eq!(resent(20), 0);
    conn.execute(
        "INSERT INTO transparent_spend_map
         SELECT t.id_tx,r.txid,r.output_index FROM transactions t, pq_transparent_receipts r
         WHERE t.txid=?1",
        [txid.as_ref()],
    )
    .unwrap();
    assert_eq!(resent(20), 1);
    assert_eq!(resent(41), 0);

    let account = keys::parse_account_uuid(&f.uuid).unwrap();
    let own = f.ironwood_address();
    record_withdrawal(
        f.path(),
        account,
        (&own, true),
        900_000,
        68_000,
        false,
        &txid,
    )
    .unwrap();
    let rows =
        sync::get_transaction_history(f.path().into(), "regtest".into(), None, f.uuid.clone());
    let rows = rows.unwrap();
    let row = (rows.iter())
        .find(|row| row.tx_kind == "vault_withdrawal")
        .unwrap();
    assert_eq!((row.display_amount, row.fee), (900_000, 68_000));
    assert_eq!(row.mined_height, 0);
    assert_eq!(row.activity_pool.as_deref(), Some("ironwood"));
}
