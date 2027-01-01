//! Qualification: the coordinator through the Rust API that FRB exposes,
//! across the lifecycle a wallet moves through (public, private activation,
//! promotion, restart), with request capture on every lane that
//! could disclose a transparent address, script, outpoint, or txid.
//!
//! Recovery runs against the trusted fixture source: under `PrivateRequired`
//! the coordinator qualifies its revisions as it applies them, as it does the
//! transparent PIR source's, and an observed run only applies. The last test
//! also drives the real transparent PIR source, with the transport's request
//! observer standing in for the service. Nothing here reaches the live
//! service or qualifies production private authority.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

use transparent::keys::TransparentKeyScope;
use zcash_client_backend::data_api::{
    transparent_ledger::{AccountLifecycle, RecoveryBlocker, WatchOrigin},
    wallet::decrypt_and_store_transaction,
};
use zcash_keys::encoding::AddressCodec;
use zcash_primitives::transaction::Transaction;

use super::super::import_discovery::PrivateAccountDiscovery;
use super::super::pir::{test_transport, TransparentPirSource};
use super::activation::checkpoint_trees;
use super::pir::{
    assert_private, main_wallet, refusing, service, shard_map, MainWallet, BIRTHDAY, INIT, MAP, TOP,
};
use super::*;
use crate::wallet::sync::{
    await_shieldable_coins, get_shield_transparent_status, get_transaction_history,
};
use crate::wallet::sync::{TransactionFeeState, TransparentStopReason};
use crate::wallet::sync_engine::enhancement::EnhancementSession;
use crate::wallet::sync_engine::test_lwd::CapturingLwd;
use crate::wallet::sync_engine::transparent_recovery_tests::{
    downloaded, legacy_transaction, store_at_tip,
};
use crate::wallet::sync_engine::{
    ephemeral_checks, ledger_discovery, refresh_utxos, store_transparent_outputs,
    transparent_followup, TransparentAccountSelection, WalletDbReader,
};

/// Where public discovery found the legacy receipt.
const LEGACY_HEIGHT: u32 = 150;
/// Where public discovery found the mainnet lane wallet's legacy receipt.
const MAIN_LEGACY_HEIGHT: u32 = BIRTHDAY + 5;

/// Lightwalletd calls that disclose a transparent address, script, outpoint,
/// or txid.
const DISCLOSING_RPCS: &[&str] = &[
    "/GetAddressUtxos",
    "/GetAddressUtxosStream",
    "/GetTaddressTxids",
    "/GetTaddressTransactions",
    "/GetTaddressBalance",
    "/GetTaddressBalanceStream",
    "/GetTransaction",
];

pub(super) fn disclosing(lwd: &CapturingLwd) -> Vec<String> {
    lwd.requests()
        .into_iter()
        .filter(|path| DISCLOSING_RPCS.iter().any(|rpc| path.ends_with(rpc)))
        .collect()
}

/// A receipt to the account's first external address, as a real transaction
/// so that its payload can be stored and replayed.
fn receipt(wallet: &Wallet, prevout_tag: u8) -> Transaction {
    legacy_transaction(
        OutPoint::new([prevout_tag; 32], 0),
        external(wallet, 0),
        VALUE,
    )
}

/// The receive event a private source reports for `tx`, mined at `height`.
fn reported_at(address: TransparentAddress, tx: &Transaction, height: u32) -> ReceiveEvent {
    ReceiveEvent {
        // Neither the fixture nor the transparent PIR source carries metadata.
        metadata: None,
        outpoint: OutPoint::new(*tx.txid().as_ref(), 0),
        address,
        value: Zatoshis::const_from_u64(VALUE),
        coinbase: false,
        mined_height: BlockHeight::from_u32(height),
    }
}

fn reported(wallet: &Wallet, tx: &Transaction) -> ReceiveEvent {
    reported_at(external(wallet, 0), tx, LEGACY_HEIGHT)
}

/// Stores `tx` the way public discovery does: the UTXO refresh records the
/// output, and payload retrieval stores the transaction.
fn store_publicly(
    db: &mut WalletDatabase,
    network: WalletNetwork,
    uuid: &str,
    tx: &Transaction,
    height: u32,
) {
    store_at_tip(db, &[downloaded(uuid, tx, height)]);
    store_payload(db, network, tx, height);
}

fn store_payload(db: &mut WalletDatabase, network: WalletNetwork, tx: &Transaction, height: u32) {
    decrypt_and_store_transaction(&network, db, tx, Some(BlockHeight::from_u32(height))).unwrap();
}

fn replay_payload(wallet: &mut Wallet, tx: &Transaction) {
    store_payload(&mut wallet.db, NETWORK, tx, LEGACY_HEIGHT);
}

/// A wallet whose transparent receipt was found by public discovery.
fn legacy_wallet() -> (Wallet, Transaction) {
    let mut wallet = wallet();
    let tx = receipt(&wallet, 0xaa);
    store_publicly(&mut wallet.db, NETWORK, &wallet.uuid, &tx, LEGACY_HEIGHT);
    (wallet, tx)
}

/// History rows for `tx`, as `(kind, amount, fee state, provisional)`.
fn history_rows(
    wallet: &Wallet,
    tx: &Transaction,
) -> Vec<(String, u64, TransactionFeeState, bool)> {
    let txid = hex::encode(tx.txid().as_ref());
    get_transaction_history(&wallet.path, NETWORK, None, &wallet.uuid)
        .unwrap()
        .into_iter()
        .filter(|row| row.txid_hex == txid)
        .map(|row| {
            (
                row.tx_kind,
                row.display_amount,
                row.fee_state,
                row.provisional,
            )
        })
        .collect()
}

fn can_shield(wallet: &Wallet) -> (bool, String) {
    let status = get_shield_transparent_status(&wallet.path, NETWORK, &wallet.uuid).unwrap();
    (status.can_shield, status.reason)
}

fn assert_current(wallet: &Wallet, value: u64) {
    let balance = balance(wallet, &wallet.uuid);
    assert_eq!(
        balance.transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_eq!(balance.transparent, value);
    assert_eq!(balance.transparent_last_known, None);
}

fn assert_last_known(wallet: &Wallet, value: u64) {
    let balance = balance(wallet, &wallet.uuid);
    assert_eq!(
        balance.transparent_authority,
        TransparentBalanceAuthority::LastKnown
    );
    assert_eq!(balance.transparent, 0, "nothing is spendable");
    assert_eq!(balance.transparent_last_known, Some(value));
    let (can_shield, reason) = can_shield(wallet);
    assert!(!can_shield);
    assert!(
        reason.contains("transparent funds are unavailable"),
        "reports recovery, not an empty balance: {reason}"
    );
}

/// A run an hour later, when every hold set now has lapsed.
fn after_the_hold() -> Instant {
    now() + HOLD
}

/// Public discovery, then activation, recovery and promotion: the balance is
/// public and exact before activation, last-known until the account is
/// promoted, and the same amount once it is.
#[tokio::test]
async fn public_to_private_keeps_the_same_funds_and_history() {
    let (mut wallet, tx) = legacy_wallet();
    assert_current(&wallet, VALUE);
    let public_history = history_rows(&wallet, &tx);
    assert_eq!(public_history.len(), 1);

    let source = FixtureSource::new(main_hash);
    source.receive(reported(&wallet, &tx)).trust();

    // Activation stops public authority at once; the prior amount is shown
    // as last-known until the account is promoted.
    let _mode = activate(&mut wallet).await;
    assert_last_known(&wallet, VALUE);
    let RunOutcome::Finished(stats) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert!(
        stats.qualified > 0,
        "the trusted source's revision qualified"
    );
    assert_eq!(stats.promoted, 1);
    assert_current(&wallet, VALUE);
    checkpoint_trees(&mut wallet, TIP);
    let (can_shield, reason) = can_shield(&wallet);
    assert!(can_shield, "{reason}");
    // Promotion adds no row and keeps the receipt's kind and amount. Public
    // discovery left the receipt provisional with an unknown fee: its input's
    // parent was still queued for retrieval and could have been the account's
    // own. Complete private coverage shows the account made no spend in it,
    // so the entry settles as a plain receive.
    let private_history = history_rows(&wallet, &tx);
    assert_eq!(private_history.len(), 1);
    assert_eq!(
        (&private_history[0].0, private_history[0].1),
        (&public_history[0].0, public_history[0].1)
    );
    assert_eq!(public_history[0].2, TransactionFeeState::Unknown);
    assert!(public_history[0].3);
    assert_eq!(private_history[0].2, TransactionFeeState::NotApplicable);
    assert!(!private_history[0].3);
}

/// A mined legacy UTXO the private source never reports is an unexplained
/// discrepancy: promotion stays blocked, and since retrying cannot explain
/// it, the account is held and shows recovery stopped, with the prior amount
/// for context. Once the source reports it, the run after the hold promotes.
#[tokio::test]
async fn an_unreported_legacy_utxo_blocks_promotion() {
    let (mut wallet, tx) = legacy_wallet();
    let _mode = activate(&mut wallet).await;
    let source = FixtureSource::new(main_hash);
    source.trust();

    let RunOutcome::Finished(stats) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 0);
    assert_eq!(
        lifecycle(&wallet, wallet.account),
        AccountLifecycle::Candidate
    );
    let snapshot = wallet
        .db
        .transparent_ledger_snapshot(wallet.account, crate::wallet::confirmations_policy())
        .unwrap();
    assert!(
        snapshot
            .blockers
            .contains(&RecoveryBlocker::LegacyDiscrepancy),
        "{:?}",
        snapshot.blockers
    );
    assert_eq!(
        recovery_hold(&wallet.path, wallet.account),
        Some(HoldCause::LegacyDiscrepancy)
    );
    let stopped = balance(&wallet, &wallet.uuid);
    assert_eq!(
        stopped.transparent_authority,
        TransparentBalanceAuthority::Stopped
    );
    assert_eq!(
        stopped.transparent_stop,
        Some(TransparentStopReason::LegacyDiscrepancy)
    );
    assert_eq!(stopped.transparent, 0, "nothing is spendable");
    assert_eq!(stopped.transparent_last_known, Some(VALUE));
    assert!(!can_shield(&wallet).0);

    // Once the source reports it, the discrepancy is explained.
    source.receive(reported(&wallet, &tx));
    let RunOutcome::Finished(stats) = run(
        &mut wallet.db,
        &wallet.path,
        NETWORK,
        required(),
        &source,
        None,
        after_the_hold,
        &|| false,
    )
    .await
    .unwrap() else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 1);
    assert_current(&wallet, VALUE);
}

/// Evidence from an observed run is reused, but only promotion's own recheck
/// makes it authoritative: once the chain has advanced, promotion refuses
/// until a trusted pass covers the new tip.
#[tokio::test]
async fn observed_state_is_reused_only_after_revalidation() {
    let (mut wallet, tx) = legacy_wallet();
    let _mode = activate(&mut wallet).await;
    let source = FixtureSource::new(main_hash);
    source.receive(reported(&wallet, &tx)).trust();
    recover(&mut wallet, &source).await;

    // The chain advanced after the observed run: its coverage no longer
    // reaches the tip, so promotion refuses.
    scan(&wallet.path, wallet.birthday, TIP + 1, TIP + 1, 0);
    let blocked = with_wallet_db_write_lock("test.transparent_ledger.promote", || {
        wallet.db.activate_transparent_ledger(wallet.account)
    });
    assert!(
        matches!(
            blocked,
            Err(SqliteClientError::TransparentActivationBlocked(_))
        ),
        "{blocked:?}"
    );
    assert_last_known(&wallet, VALUE);

    // A fresh pass covers the new tip, and promotion follows.
    let RunOutcome::Finished(stats) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 1);
    assert_current(&wallet, VALUE);
}

/// Observed coverage at the current tip is reused, but an observed run only
/// applies, so its revision is unqualified and promotion refuses. One trusted
/// pass at the same tip replays that revision, which qualifies it, and the
/// account is promoted.
#[tokio::test]
async fn observed_coverage_at_the_current_tip_promotes_after_one_trusted_pass() {
    let (mut wallet, tx) = legacy_wallet();
    let _mode = activate(&mut wallet).await;
    let source = FixtureSource::new(main_hash);
    source.receive(reported(&wallet, &tx)).trust();
    recover(&mut wallet, &source).await;
    let revisions = count(&wallet.path, "SELECT COUNT(*) FROM tpir_revisions");

    let blocked = with_wallet_db_write_lock("test.transparent_ledger.promote", || {
        wallet.db.activate_transparent_ledger(wallet.account)
    });
    assert!(
        matches!(
            &blocked,
            Err(SqliteClientError::TransparentActivationBlocked(blockers))
                if blockers.contains(&RecoveryBlocker::UnqualifiedRevision)
        ),
        "{blocked:?}"
    );
    assert_last_known(&wallet, VALUE);

    let calls = source.calls();
    let RunOutcome::Finished(stats) = run_required_once(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(source.calls(), calls + 1, "one pass was enough");
    assert_eq!((stats.qualified, stats.promoted), (1, 1));
    assert_eq!(
        count(&wallet.path, "SELECT COUNT(*) FROM tpir_revisions"),
        revisions,
        "the observed revision was qualified, not replaced"
    );
    assert_current(&wallet, VALUE);
}

/// An activation interrupted before recovery, or during it, resumes under the
/// stricter policy: after a restart nothing reverts to public authority, and a
/// later run promotes.
#[tokio::test]
async fn interrupted_activation_resumes_under_the_stricter_policy() {
    let (mut wallet, tx) = legacy_wallet();
    let _mode = activate(&mut wallet).await;
    let source = FixtureSource::new(main_hash);
    source.receive(reported(&wallet, &tx)).trust();

    // The run is cancelled while the source answers its first call.
    let exit = Arc::new(AtomicBool::new(false));
    let flag = exit.clone();
    source.on_call(move || flag.store(true, Ordering::SeqCst));
    let outcome = run(
        &mut wallet.db,
        &wallet.path,
        NETWORK,
        required(),
        &source,
        None,
        now,
        &|| exit.load(Ordering::SeqCst),
    )
    .await
    .unwrap();
    assert_eq!(outcome, RunOutcome::Exited);
    assert_eq!(
        lifecycle(&wallet, wallet.account),
        AccountLifecycle::Candidate
    );

    // Restart: fresh handles on the same file.
    wallet.db = open_wallet_db_with_timeout(&wallet.path, NETWORK, SYNC_DB_BUSY_TIMEOUT).unwrap();
    assert_last_known(&wallet, VALUE);
    let lookups = EnhancementPolicy::current(NETWORK)
        .public_transparent_lookups(&wallet.db)
        .unwrap();
    assert!(
        !lookups.is_allowed(),
        "the durable policy withholds lookups"
    );

    let RunOutcome::Finished(stats) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 1);
    assert_current(&wallet, VALUE);
}

/// Every production table except Vizor's mined-history evidence. Replaying a
/// commit re-applies the transaction's placement, and that trigger records
/// the transaction as once mined; it only guards resubmission.
fn dump_without_mined_history(path: &str) -> Vec<(String, Vec<String>)> {
    production_dump(path)
        .into_iter()
        .filter(|(table, _)| table != "vizor_mined_transactions")
        .collect()
}

/// Promotion is durable: a restarted wallet keeps private authority without a
/// source call, and a later run changes nothing.
#[tokio::test]
async fn private_authority_survives_restart() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    assert_current(&wallet, VALUE);
    let before = dump_without_mined_history(&wallet.path);

    wallet.db = open_wallet_db_with_timeout(&wallet.path, NETWORK, SYNC_DB_BUSY_TIMEOUT).unwrap();
    assert_eq!(lifecycle(&wallet, wallet.account), AccountLifecycle::Active);
    assert_current(&wallet, VALUE);

    let restarted = funded_source(&wallet);
    let RunOutcome::Finished(stats) = run_required(&mut wallet, &restarted).await else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 0);
    assert_eq!(
        dump_without_mined_history(&wallet.path),
        before,
        "a replayed pass is idempotent"
    );
    assert_current(&wallet, VALUE);
}

/// What a user can see of one transaction: its balance, visible history, and
/// the rows that back them.
fn observed(
    wallet: &Wallet,
    tx: &Transaction,
) -> (u64, Vec<(String, u64, TransactionFeeState, bool)>, i64, i64) {
    let txid = tx.txid();
    (
        balance(wallet, &wallet.uuid).transparent,
        history_rows(wallet, tx),
        count(
            &wallet.path,
            &format!(
                "SELECT COUNT(*) FROM transactions WHERE txid = x'{}'",
                hex::encode(txid.as_ref())
            ),
        ),
        count(
            &wallet.path,
            "SELECT COUNT(*) FROM transparent_received_outputs",
        ),
    )
}

/// Both discovery orders, and a payload replayed afterwards, reach the same
/// balance, history, and rows: one transaction and one output.
#[tokio::test]
async fn both_discovery_orders_and_payload_replay_agree() {
    // Ledger first, then the payload.
    let mut ledger_first = wallet();
    let tx = receipt(&ledger_first, 0xbb);
    let _mode = activate(&mut ledger_first).await;
    let source = FixtureSource::new(main_hash);
    source.receive(reported(&ledger_first, &tx)).trust();
    run_required(&mut ledger_first, &source).await;
    replay_payload(&mut ledger_first, &tx);
    let a = observed(&ledger_first, &tx);

    // Payload first, then the ledger.
    let mut payload_first = wallet();
    let tx_b = receipt(&payload_first, 0xbb);
    let _mode_b = activate(&mut payload_first).await;
    replay_payload(&mut payload_first, &tx_b);
    let source_b = FixtureSource::new(main_hash);
    source_b.receive(reported(&payload_first, &tx_b)).trust();
    run_required(&mut payload_first, &source_b).await;
    let b = observed(&payload_first, &tx_b);

    assert_eq!(a.0, VALUE);
    assert_eq!(a.1.len(), 1, "one history row: {:?}", a.1);
    assert_eq!((a.2, a.3), (1, 1), "one transaction and one output");
    assert_eq!(a, b);

    // Replaying the payload again changes nothing.
    replay_payload(&mut payload_first, &tx_b);
    assert_eq!(observed(&payload_first, &tx_b), b);
}

/// Adding an account rescans from its birthday. That rewind clips every
/// account's coverage, so an active account pauses at its last-known amount
/// and stays active; the next recovery pass restores it, and the new account
/// is recovered and promoted on its own. Deleting the new account leaves the
/// active one current.
#[tokio::test]
async fn account_changes_pause_authority_only_until_the_next_pass() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    assert_current(&wallet, VALUE);

    let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
    let (other_uuid, _) =
        keys::add_account(&wallet.path, NETWORK, "other", &seed, Some(100)).unwrap();
    let other = keys::parse_account_uuid(&other_uuid).unwrap();
    scan(&wallet.path, wallet.birthday, wallet.birthday, TIP, 0);
    assert_eq!(lifecycle(&wallet, other), AccountLifecycle::Candidate);
    assert_eq!(lifecycle(&wallet, wallet.account), AccountLifecycle::Active);
    // The rescan un-mined the receipt and dropped its coverage, so nothing is
    // spendable. The snapshot then reports a last-known amount of 0 with no
    // chain point instead of the prior amount.
    let paused = balance(&wallet, &wallet.uuid);
    assert_ne!(
        paused.transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_eq!(paused.transparent, 0);
    assert!(!can_shield(&wallet).0);
    assert_ne!(
        balance(&wallet, &other_uuid).transparent_authority,
        TransparentBalanceAuthority::Current
    );

    let RunOutcome::Finished(stats) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 1, "only the new account is promoted");
    assert_current(&wallet, VALUE);
    assert_eq!(lifecycle(&wallet, other), AccountLifecycle::Active);

    keys::delete_account(&wallet.path, NETWORK, &other_uuid).unwrap();
    assert_eq!(lifecycle(&wallet, wallet.account), AccountLifecycle::Active);
    assert_current(&wallet, VALUE);
}

/// Incomplete transparent recovery gates transparent inputs only. A send to a
/// transparent address is funded from shielded pools, so it is refused for
/// lack of shielded funds, never as "transparent funds are unavailable". The
/// library's own tests cover such an unshielding succeeding.
#[tokio::test]
async fn incomplete_recovery_does_not_gate_shielded_funded_sends() {
    let (mut wallet, _tx) = legacy_wallet();
    let _mode = activate(&mut wallet).await;
    assert_last_known(&wallet, VALUE);
    checkpoint_trees(&mut wallet, TIP);

    let recipient = external(&wallet, 1).encode(&NETWORK);
    let refused = crate::wallet::sync::propose_send(
        &wallet.path,
        NETWORK,
        &wallet.uuid,
        "qualification-unshield",
        &recipient,
        10_000,
        None,
    )
    .err()
    .expect("the wallet has no shielded funds")
    .message;
    assert!(
        !refused.contains("transparent funds are unavailable")
            && !refused.contains("TransparentAuthorityUnavailable"),
        "a shielded-funded send is not gated on transparent recovery: {refused}"
    );
}

/// `account`'s first external address, from its watch set.
fn first_external(db: &WalletDatabase, account: AccountUuid) -> TransparentAddress {
    db.transparent_watch_set(account)
        .unwrap()
        .addresses
        .into_iter()
        .find_map(|watched| match watched.origin {
            WatchOrigin::Derived { scope, index }
                if scope == TransparentKeyScope::EXTERNAL && index.index() == 0 =>
            {
                Some(watched.address)
            }
            _ => None,
        })
        .expect("the first external address is watched")
}

/// The key or script hash of every address `account` watches: what a request
/// carrying one of its scripts would carry.
fn watched_hashes(db: &WalletDatabase, account: AccountUuid) -> Vec<Vec<u8>> {
    db.transparent_watch_set(account)
        .unwrap()
        .addresses
        .into_iter()
        .map(|watched| match watched.address {
            TransparentAddress::PublicKeyHash(hash) | TransparentAddress::ScriptHash(hash) => {
                hash.to_vec()
            }
        })
        .collect()
}

/// Imports a Ledger account into the mainnet wallet at `path`. Returns its
/// UUID text.
pub(super) fn import_main_ledger(path: &str) -> String {
    use secrecy::ExposeSecret;
    let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
    let ufvk = zcash_keys::keys::UnifiedSpendingKey::from_seed(
        &WalletNetwork::Main,
        seed.expose_secret(),
        zip32::AccountId::ZERO,
    )
    .unwrap()
    .to_unified_full_viewing_key();
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
        .unwrap()
        .to_bytes();
    keys::import_hardware_account(
        path,
        WalletNetwork::Main,
        "Ledger",
        &ufvk.encode(&WalletNetwork::Main).unwrap(),
        &fingerprint,
        0,
        Some(u64::from(BIRTHDAY)),
        HardwareSignerKind::Ledger,
    )
    .unwrap()
    .0
}

/// A mainnet wallet with a Ledger account beside its software one, scanned
/// through [`TOP`], and a legacy receipt to the software account's first
/// external address stored the way public discovery stores it, which leaves
/// public follow-on work queued. Returns the wallet, that address, and the
/// receipt.
fn lane_wallet() -> (MainWallet, TransparentAddress, Transaction) {
    let wallet = main_wallet(1);
    let (uuid, account) = wallet.accounts[0].clone();
    import_main_ledger(&wallet.path);
    let floor: u32 = count(&wallet.path, "SELECT MIN(birthday_height) FROM accounts")
        .try_into()
        .unwrap();
    scan(&wallet.path, floor, floor, TOP, 0);
    let mut db =
        open_wallet_db_with_timeout(&wallet.path, WalletNetwork::Main, SYNC_DB_BUSY_TIMEOUT)
            .unwrap();
    let address = first_external(&db, account);
    let tx = legacy_transaction(OutPoint::new([0xaa; 32], 0), address, VALUE);
    store_publicly(&mut db, WalletNetwork::Main, &uuid, &tx, MAIN_LEGACY_HEIGHT);
    (wallet, address, tx)
}

/// Lightwalletd answering any request that reaches it with a payment to
/// `address`, at a tip of [`TOP`].
async fn lightwalletd_paying(address: TransparentAddress) -> CapturingLwd {
    let mut history_tx = Vec::new();
    legacy_transaction(OutPoint::new([0xcc; 32], 0), address, VALUE)
        .write(&mut history_tx)
        .unwrap();
    CapturingLwd::start_with(history_tx, u64::from(TOP), |_| {}).await
}

/// A mainnet wallet with private queries
/// on, with public follow-on work queued before activation and a Ledger
/// account beside the software one: startup, every sync lane, import,
/// preview, the private recovery follow-up with the real transparent PIR
/// source, and the iOS observe ABI either withhold or fail closed, send
/// lightwalletd nothing that discloses a transparent address, script,
/// outpoint, or txid, and leave the queued work durable. The source's
/// requests use only the service's routes and carry no script. Turning
/// private queries off then sends public UTXO lookups again: the capture
/// would have seen a disclosure.
#[tokio::test(flavor = "multi_thread")]
async fn an_activated_wallet_discloses_nothing_through_any_lane_including_the_pir_source() {
    const MAIN: WalletNetwork = WalletNetwork::Main;
    let _route = crate::network_privacy::test_route_policy::lock_route_policy();
    let (wallet, address, tx) = lane_wallet();
    let path = wallet.path.clone();
    let (uuid, account) = wallet.accounts[0].clone();

    let queued = || count(&path, "SELECT COUNT(*) FROM tx_retrieval_queue");
    let unchecked_history = || count(&path, "SELECT COUNT(*) FROM transparent_spend_search_queue");
    let (queued_before, history_before) = (queued(), unchecked_history());
    assert!(
        queued_before > 0,
        "the payload left public follow-on work queued"
    );

    // Private queries on, read from storage.
    let mode = test_mode::set(&path, TransparentLedgerMode::PrivateRequired);
    let required = EnhancementPolicy::for_preference(MAIN, false)
        .with_transparent_mode(TransparentLedgerMode::PrivateRequired);

    // Startup reconciles the setting: it raises the wallet, which sends
    // nothing anywhere.
    let raised = set_transparent_policy(&path, MAIN, true)
        .await
        .unwrap()
        .expect("startup raises the public wallet");
    assert_eq!(raised.mode, TransparentLedgerMode::PrivateRequired);
    let mut db = open_wallet_db_with_timeout(&path, MAIN, SYNC_DB_BUSY_TIMEOUT).unwrap();

    // A trusted recovery promotes both software and Ledger accounts.
    let fixture = FixtureSource::new(main_hash);
    fixture
        .receive(reported_at(address, &tx, MAIN_LEGACY_HEIGHT))
        .trust();
    let RunOutcome::Finished(stats) = run(
        &mut db,
        &path,
        MAIN,
        required,
        &fixture,
        Some(account),
        now,
        &|| false,
    )
    .await
    .unwrap() else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 2);
    let ledger_uuid: String = rusqlite::Connection::open(&path)
        .unwrap()
        .query_row(
            "SELECT lower(hex(uuid)) FROM accounts WHERE key_source = ?1",
            [keys::KEY_SOURCE_LEDGER],
            |row| row.get(0),
        )
        .unwrap();
    let ledger = AccountUuid::from_uuid(uuid::Uuid::parse_str(&ledger_uuid).unwrap());
    assert!(fixture.calls_for(ledger) > 0);
    let current = || get_wallet_balance(&path, MAIN, &uuid).unwrap();
    assert_eq!(
        (current().transparent_authority, current().transparent),
        (TransparentBalanceAuthority::Current, VALUE)
    );

    let mut lwd = lightwalletd_paying(address).await;
    let tip = BlockHeight::from_u32(TOP);

    // Both a public captured policy and a private one: once the
    // wallet is raised, its durable policy withholds lookups in every build.
    for policy in [EnhancementPolicy::for_preference(MAIN, false), required] {
        let mut db = open_wallet_db_with_timeout(&path, MAIN, SYNC_DB_BUSY_TIMEOUT).unwrap();

        // Sync: Ledger discovery, the UTXO refresh, and the deferred refresh
        // of inactive accounts.
        ledger_discovery::run(&mut lwd.client, &mut db, &path, MAIN, policy, tip, &|| {
            false
        })
        .await
        .unwrap();
        for selection in [
            TransparentAccountSelection::All,
            TransparentAccountSelection::Except(&uuid),
        ] {
            let mut received = false;
            let refreshed = refresh_utxos(
                &mut lwd.client,
                &mut WalletDbReader::new(&path),
                &mut db,
                MAIN,
                policy,
                tip,
                selection,
                None,
                &mut received,
                None,
                &|| false,
            )
            .await
            .unwrap();
            assert!(refreshed.withheld);
            assert!(!received);
        }

        // Enhancement: queued payloads, parents, status, and address history,
        // then the ZIP 320 ephemeral checks.
        let mut session = EnhancementSession::with_policy(MAIN, &path, policy);
        let _ = session
            .run_payload_recovery(&mut db, &mut lwd.client, None, &|| false)
            .await;
        let _ = session
            .run_checkpoint(&mut db, &mut lwd.client, None, &|| false)
            .await;
        let mut changed = false;
        ephemeral_checks::run(
            &lwd.url,
            &mut db,
            &path,
            MAIN,
            policy,
            tip,
            &mut changed,
            &|| false,
        )
        .await
        .unwrap();
        assert!(!changed);
    }

    // Import into the existing wallet: account discovery and the balance
    // preview, each on its own runtime as FRB runs them. Discovery asks the
    // transparent PIR service, which publishes a map from below the birthday
    // and its schema and refuses the rest, so it fails after its first filter.
    let mnemonic = keys::generate_mnemonic();
    let candidates: Vec<Vec<u8>> = {
        let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();
        (1..=20)
            .map(|index| {
                match keys::software_account_first_external_transparent_receiver(MAIN, &seed, index)
                    .unwrap()
                {
                    transparent::address::TransparentAddress::PublicKeyHash(hash) => hash.to_vec(),
                    transparent::address::TransparentAddress::ScriptHash(hash) => hash.to_vec(),
                }
            })
            .collect()
    };
    let discovery_seam = test_transport::set(
        &path,
        service(Arc::new(Mutex::new(shard_map(BIRTHDAY - 20_000)))),
    );
    let (url, wallet_path) = (lwd.url.clone(), path.clone());
    let (discovered, preview) = tokio::task::spawn_blocking(move || {
        use crate::api::wallet;
        let discovered = wallet::discover_software_wallet_import_accounts(
            mnemonic.clone(),
            String::new(),
            Some(u64::from(BIRTHDAY)),
            "main".into(),
            wallet_path.clone(),
            url.clone(),
            false,
        );
        let preview = wallet::preview_software_account_transparent_balance(
            mnemonic,
            String::new(),
            "main".into(),
            wallet_path,
            url,
            0,
            false,
        );
        (discovered, preview)
    })
    .await
    .unwrap();
    // Into an existing wallet, whose Settings can turn Private queries off.
    assert_eq!(
        discovered.err(),
        Some(crate::api::wallet::SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED_IN_WALLET.to_string()),
        "a failed private discovery is not an empty one"
    );
    let requests = discovery_seam.seam.observer.requests();
    assert_eq!(
        requests
            .iter()
            .map(|request| request.path.as_str())
            .collect::<Vec<_>>(),
        [
            // Discovery reuses the map that reached the chain tip.
            MAP,
            INIT,
            "/transparent/v1/filters/shards/0/filter"
        ],
        "only the service's routes, and no candidate in any of them"
    );
    assert_private(&requests, &candidates);
    drop(discovery_seam);
    let preview = preview.expect_err("a withheld preview is not a balance");
    assert!(preview.contains("unavailable"), "{preview}");

    // The private recovery follow-up of a completed sync, with the real
    // transparent PIR source. The service publishes a map and its schema
    // and refuses the rest, so the pass fails after its first filter.
    let seam = test_transport::set(
        &path,
        service(Arc::new(Mutex::new(shard_map(BIRTHDAY - 100)))),
    );
    let events = Mutex::new(Vec::<SyncProgressEvent>::new());
    let progress = |event: SyncProgressEvent| events.lock().unwrap().push(event);
    let source = TransparentPirSource::new(&path, MAIN);
    let mut followup_db = open_wallet_db_with_timeout(&path, MAIN, SYNC_DB_BUSY_TIMEOUT).unwrap();
    transparent_followup(
        1,
        &mut followup_db,
        &path,
        MAIN,
        required,
        &source,
        || Some(account),
        &|| false,
        &progress,
        (u64::from(TOP), u64::from(TOP) + 1),
    )
    .await;
    drop(source);
    {
        let events = events.lock().unwrap();
        assert_eq!(events.len(), 1, "a follow-up update is reported");
        assert_eq!(events[0].kind, SyncEventKind::FollowupUpdated);
    }
    // The deferred refresh after it is withheld too.
    let mut received = false;
    let deferred = refresh_utxos(
        &mut lwd.client,
        &mut WalletDbReader::new(&path),
        &mut followup_db,
        MAIN,
        required,
        tip,
        TransparentAccountSelection::Except(&uuid),
        None,
        &mut received,
        None,
        &|| false,
    )
    .await
    .unwrap();
    assert!(deferred.withheld && !received);

    // The iOS observe ABI, on its own runtime.
    let (url, wallet_path, txid) = (lwd.url.clone(), path.clone(), *tx.txid().as_ref());
    let observed = tokio::task::spawn_blocking(move || {
        let url = std::ffi::CString::new(url).unwrap();
        let wallet_path = std::ffi::CString::new(wallet_path).unwrap();
        let network = std::ffi::CString::new("main").unwrap();
        let mut output = crate::ffi::CLightwalletdTransactionObservation {
            state: 99,
            mined_height: 99,
        };
        // With the preference off: the wallet's durable policy withholds it.
        let code = crate::ffi::zcash_lightwalletd_observe_transaction(
            url.as_ptr(),
            false,
            wallet_path.as_ptr(),
            network.as_ptr(),
            false,
            txid.as_ptr(),
            txid.len(),
            &mut output,
            std::ptr::null(),
        );
        (code, output.state)
    })
    .await
    .unwrap();
    assert_eq!(observed, (crate::ffi::STATUS_RESULT_UNSUPPORTED, 99));

    assert_eq!(disclosing(&lwd), Vec::<String>::new());
    assert_eq!(queued(), queued_before, "queued work stays durable");
    assert_eq!(unchecked_history(), history_before);
    assert_eq!(
        (current().transparent_authority, current().transparent),
        (TransparentBalanceAuthority::Current, VALUE)
    );

    // The source sent only service routes, on the wallet's route, and no
    // script or txid. One complete refusal and at most one in-flight peer.
    let requests = seam.seam.observer.requests();
    let paths: Vec<_> = requests
        .iter()
        .map(|request| request.path.as_str())
        .collect();
    let (mut maps, mut schemas, mut filters) = (0, 0, 0);
    for path in paths {
        match path {
            MAP => maps += 1,
            INIT => schemas += 1,
            super::pir::FILTER => filters += 1,
            _ => panic!("unexpected route"),
        }
        assert!(filters <= schemas && schemas <= maps && maps <= 2);
    }
    assert!(filters >= 1);
    assert!((maps..=2).contains(&seam.seam.transports()));
    let mut secrets: Vec<_> = db
        .get_account_ids()
        .unwrap()
        .into_iter()
        .flat_map(|id| watched_hashes(&db, id))
        .collect();
    secrets.push(txid.to_vec());
    assert_private(&requests, &secrets);

    // Positive control: turning private queries off lowers the wallet in
    // every build, and the next UTXO refresh discloses its addresses.
    let lowered = set_transparent_policy(&path, MAIN, false)
        .await
        .unwrap()
        .expect("toggle-off lowers the private wallet");
    assert_eq!(lowered.mode, TransparentLedgerMode::Public);
    drop(mode);
    let mut db = open_wallet_db_with_timeout(&path, MAIN, SYNC_DB_BUSY_TIMEOUT).unwrap();
    let mut received = false;
    let refreshed = refresh_utxos(
        &mut lwd.client,
        &mut WalletDbReader::new(&path),
        &mut db,
        MAIN,
        EnhancementPolicy::for_preference(MAIN, false),
        tip,
        TransparentAccountSelection::All,
        None,
        &mut received,
        None,
        &|| false,
    )
    .await
    .unwrap();
    assert!(!refreshed.withheld);
    assert!(
        lwd.requests()
            .iter()
            .any(|path| path.ends_with("/GetAddressUtxos")
                || path.ends_with("/GetAddressUtxosStream")),
        "the control sends public UTXO lookups"
    );
}

/// The window before private queries raises the wallet: private queries are on
/// but not yet read from storage, so nothing may raise the wallet, and its
/// durable policy is still `Public`. As for a new wallet before its first
/// follow-up, only the policy each lane captured withholds its lookups.
///
/// Under the private policy, Ledger discovery, the UTXO refresh and the
/// deferred refresh, ephemeral checks, import discovery and the preview, the
/// follow-up with the real transparent PIR source, and the iOS observe ABI
/// send lightwalletd nothing that discloses a transparent address, script,
/// outpoint, or txid. The follow-up does not raise the wallet, so it sends the
/// service nothing, creates no companion, and reports nothing again. The
/// queued work stays durable.
#[tokio::test(flavor = "multi_thread")]
async fn private_queries_discloses_nothing_before_it_raises_the_wallet() {
    use crate::api::wallet::{
        discover_used_software_accounts, import_gate, preview_transparent_balance_for_addresses,
    };
    const MAIN: WalletNetwork = WalletNetwork::Main;
    let _route = crate::network_privacy::test_route_policy::lock_route_policy();
    let (wallet, address, tx) = lane_wallet();
    let path = wallet.path.clone();
    let (uuid, account) = wallet.accounts[0].clone();
    let queued = || count(&path, "SELECT COUNT(*) FROM tx_retrieval_queue");
    let unchecked_history = || count(&path, "SELECT COUNT(*) FROM transparent_spend_search_queue");
    let (queued_before, history_before) = (queued(), unchecked_history());
    assert!(queued_before > 0);
    let before = applied(&path, MAIN);
    assert_eq!(before.mode, TransparentLedgerMode::Public);

    // Private queries on, the preference unread.
    let _mode = test_mode::set_with(&path, TransparentLedgerMode::PrivateRequired, false);
    let selected = EnhancementPolicy::for_preference(MAIN, true);
    assert_eq!(
        selected.transparent_mode(),
        TransparentLedgerMode::PrivateRequired
    );
    let mut lwd = lightwalletd_paying(address).await;
    let tip = BlockHeight::from_u32(TOP);
    let mut db = open_wallet_db_with_timeout(&path, MAIN, SYNC_DB_BUSY_TIMEOUT).unwrap();

    // Sync: Ledger discovery and the UTXO refresh.
    ledger_discovery::run(
        &mut lwd.client,
        &mut db,
        &path,
        MAIN,
        selected,
        tip,
        &|| false,
    )
    .await
    .unwrap();
    let mut received = false;
    let refreshed = refresh_utxos(
        &mut lwd.client,
        &mut WalletDbReader::new(&path),
        &mut db,
        MAIN,
        selected,
        tip,
        TransparentAccountSelection::All,
        None,
        &mut received,
        None,
        &|| false,
    )
    .await
    .unwrap();
    assert!(refreshed.withheld && !received);

    // Payload recovery and the status and history checkpoint, under the private
    // build's transparent mode. Its private payload and status routes would
    // reach the live services, so these run with public routes instead, which
    // only adds requests lightwalletd could see.
    let public_routes = EnhancementPolicy::for_preference(MAIN, false)
        .with_transparent_mode(TransparentLedgerMode::PrivateRequired);
    let mut session = EnhancementSession::with_policy(MAIN, &path, public_routes);
    let _ = session
        .run_payload_recovery(&mut db, &mut lwd.client, None, &|| false)
        .await;
    let _ = session
        .run_checkpoint(&mut db, &mut lwd.client, None, &|| false)
        .await;
    let mut changed = false;
    ephemeral_checks::run(
        &lwd.url,
        &mut db,
        &path,
        MAIN,
        selected,
        tip,
        &mut changed,
        &|| false,
    )
    .await
    .unwrap();
    assert!(!changed);

    // Import into this wallet and as a first account: discovery and preview.
    let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
    for first_account in [false, true] {
        let gate = import_gate(MAIN, &path, first_account, selected).unwrap();
        assert!(!gate.is_allowed());
        // With no server selected there is no private discovery, and nothing
        // is sent anywhere.
        assert_eq!(
            discover_used_software_accounts(
                MAIN,
                &seed,
                Some(u64::from(BIRTHDAY)),
                &lwd.url,
                &gate,
                &PrivateAccountDiscovery::new(&path, MAIN),
            )
            .await
            .err(),
            Some(crate::api::wallet::SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE.to_string()),
        );
        // Discovery goes to the selected transparent PIR service, which
        // refuses here: it fails, never a shorter list.
        let _seam = test_transport::set(&path, refusing());
        assert_eq!(
            discover_used_software_accounts(
                MAIN,
                &seed,
                Some(u64::from(BIRTHDAY)),
                &lwd.url,
                &gate,
                &PrivateAccountDiscovery::new(&path, MAIN),
            )
            .await
            .err(),
            Some(crate::api::wallet::SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED.to_string()),
            "a failed private discovery is not an empty one"
        );
        let addresses = keys::software_account_transparent_addresses(MAIN, &seed, 0, 2).unwrap();
        assert!(
            preview_transparent_balance_for_addresses(&lwd.url, addresses, &gate)
                .await
                .is_err(),
            "a withheld preview is not a balance"
        );
    }

    // The private recovery follow-up with the real source, then the deferred
    // refresh after it.
    let seam = test_transport::set(
        &path,
        service(Arc::new(Mutex::new(shard_map(BIRTHDAY - 100)))),
    );
    let events = Mutex::new(Vec::<SyncProgressEvent>::new());
    let progress = |event: SyncProgressEvent| events.lock().unwrap().push(event);
    let source = TransparentPirSource::new(&path, MAIN);
    transparent_followup(
        1,
        &mut db,
        &path,
        MAIN,
        selected,
        &source,
        || Some(account),
        &|| false,
        &progress,
        (u64::from(TOP), u64::from(TOP) + 1),
    )
    .await;
    drop(source);
    assert!(
        events.lock().unwrap().is_empty(),
        "nothing is reported again"
    );
    assert!(seam.seam.observer.requests().is_empty());
    assert!(!std::path::Path::new(&format!("{path}.tpir")).exists());
    let mut received = false;
    let deferred = refresh_utxos(
        &mut lwd.client,
        &mut WalletDbReader::new(&path),
        &mut db,
        MAIN,
        selected,
        tip,
        TransparentAccountSelection::Except(&uuid),
        None,
        &mut received,
        None,
        &|| false,
    )
    .await
    .unwrap();
    assert!(deferred.withheld && !received);

    // The iOS observe ABI, on its own runtime.
    let (url, wallet_path, txid) = (lwd.url.clone(), path.clone(), tx.txid());
    let observed = tokio::task::spawn_blocking(move || {
        let mut output = crate::ffi::CLightwalletdTransactionObservation {
            state: 99,
            mined_height: 99,
        };
        let code = crate::ffi::observe_public_transaction(
            &url,
            false,
            &wallet_path,
            MAIN,
            selected,
            txid,
            &mut output,
            None,
        );
        (code, output.state)
    })
    .await
    .unwrap();
    assert_eq!(observed, (crate::ffi::STATUS_RESULT_UNSUPPORTED, 99));

    assert_eq!(disclosing(&lwd), Vec::<String>::new());
    assert_eq!(applied(&path, MAIN), before, "nothing raised the wallet");
    assert_eq!(queued(), queued_before, "queued work stays durable");
    assert_eq!(unchecked_history(), history_before);
}

/// Import discovery finds used accounts through a real transparent PIR
/// service: wallet-pir's shard server, in process, publishes receives to the
/// first addresses of accounts 1, 7 and 16 above the birthday. Discovery, for
/// a first account under Private queries, downloads the filters, confirms the
/// matches by private retrieval and offers accounts 1 and 7, the public batch
/// rule stopping before 16; lightwalletd is asked only for the chain tip, and
/// no candidate reaches the service in any request. The service trails the tip
/// by one block, which holds account 7's only receipt: discovery waits for it,
/// through a failed request, and fails without a private query when it never
/// arrives. A block published
/// while discovery reads does not fail it.
///
/// Runs alone in a fresh process: discovery's routed request is then the
/// process's first TLS use, as on an app launch that imports before any sync,
/// so it must select a rustls provider itself.
#[test]
fn import_discovery_finds_used_accounts_through_the_transparent_pir_service() {
    if crate::wallet::db::isolated_test(
        module_path!(),
        "import_discovery_finds_used_accounts_through_the_transparent_pir_service",
    ) {
        return;
    }
    use super::shard_service::{noise, receive, script, ShardService, ShardSpec};
    use crate::api::wallet::{discover_used_software_accounts, import_gate};
    const MAIN: WalletNetwork = WalletNetwork::Main;
    let _route = crate::network_privacy::test_route_policy::lock_route_policy();
    let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
    let candidates: Vec<_> = (1..=20)
        .map(|index| {
            keys::software_account_first_external_transparent_receiver(MAIN, &seed, index).unwrap()
        })
        .collect();
    let first = |index: u32| candidates[index as usize - 1];
    // The birthday rounds down to at most 3,410,001; the publication starts
    // below it, and every receive lies above it.
    let (start, birthday) = (3_400_000, 3_420_001);
    let mut sealed = noise(start, 3_420_499, 1);
    sealed.push((script(first(1)), receive(3_420_100, 1)));
    let tip = 3_420_600;
    let mut tail = noise(3_420_500, tip - 1, 2);
    tail.push((script(first(16)), receive(3_420_550, 16)));
    let trailing = ShardService::publish(&[
        ShardSpec::first(start, 3_420_499, true, sealed.clone()),
        ShardSpec::first(3_420_500, tip - 1, false, tail.clone()),
    ]);
    let orphan = ShardService::publish_forked(
        &[
            ShardSpec::first(start, 3_420_499, true, sealed.clone()),
            ShardSpec::first(3_420_500, tip, false, tail.clone()),
        ],
        tip,
    );
    tail.push((script(first(7)), receive(tip, 7)));
    let later = ShardService::publish(&[
        ShardSpec::first(start, 3_420_499, true, sealed.clone()),
        ShardSpec::first(3_420_500, tip + 1, false, tail.clone()),
    ]);
    let service = ShardService::publish(&[
        ShardSpec::first(start, 3_420_499, true, sealed),
        ShardSpec::first(3_420_500, tip, false, tail),
    ]);
    // A first account: the wallet does not exist yet.
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
    let private_queries = EnhancementPolicy::for_preference(MAIN, true)
        .with_transparent_mode(TransparentLedgerMode::PrivateRequired);
    let gate = import_gate(MAIN, &path, true, private_queries).unwrap();
    assert!(!gate.is_allowed());
    let runtime = tokio::runtime::Runtime::new().unwrap();
    let lwd = runtime.block_on(CapturingLwd::start_at_tip(
        tip,
        super::main_hash(tip as u32).0,
    ));
    let discover = || {
        runtime.block_on(discover_used_software_accounts(
            MAIN,
            &seed,
            Some(birthday),
            &lwd.url,
            &gate,
            &PrivateAccountDiscovery::new(&path, MAIN),
        ))
    };

    let seam = test_transport::set(&path, trailing.observer());
    assert_eq!(
        discover().err().as_deref(),
        Some(crate::api::wallet::SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED),
        "a list that may miss an account is not an answer"
    );
    assert!(seam
        .seam
        .observer
        .requests()
        .iter()
        .all(|request| request.path == MAP));
    drop(seam);

    let fork_seam = test_transport::set(&path, orphan.observer());
    assert_eq!(
        discover().err().as_deref(),
        Some(crate::api::wallet::SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED),
        "an orphan at the same height would omit account 7"
    );
    drop(fork_seam);

    let block_seam = test_transport::set(&path, service.observer_superseded(&later));
    assert_eq!(
        discover()
            .expect("a block that arrives during the pass does not fail it")
            .iter()
            .map(|account| account.zip32_account_index)
            .collect::<Vec<_>>(),
        [1, 7]
    );
    drop(block_seam);
    let seam = test_transport::set(&path, trailing.observer_then(&service));
    let discovered = discover().expect("a complete private discovery");

    let address = |index| {
        keys::software_account_first_external_transparent_address(MAIN, &seed, index).unwrap()
    };
    assert_eq!(
        discovered
            .iter()
            .map(|account| (
                account.zip32_account_index,
                account.first_transparent_address.clone()
            ))
            .collect::<Vec<_>>(),
        vec![(1, address(1)), (7, address(7))]
    );
    let requests = seam.seam.observer.requests();
    assert!(
        requests
            .iter()
            .any(|request| request.method == "POST" && !request.body.is_empty()),
        "the filter matches were confirmed by private queries"
    );
    let secrets: Vec<Vec<u8>> = candidates
        .iter()
        .map(|address| match address {
            transparent::address::TransparentAddress::PublicKeyHash(hash) => hash.to_vec(),
            transparent::address::TransparentAddress::ScriptHash(hash) => hash.to_vec(),
        })
        .collect();
    assert_private(&requests, &secrets);
    assert_eq!(
        lwd.requests().len(),
        lwd.count("/GetLatestBlock"),
        "lightwalletd is asked only for the tip"
    );
    assert!(
        !std::path::Path::new(&path).exists(),
        "no wallet was created"
    );
}

/// Under public authority a coin is shielded only once it was seen unspent
/// through the latest block. A block that lands first leaves Shield waiting,
/// and saying so, until a refresh at the new tip sees the coin again.
#[test]
fn public_shielding_waits_until_the_coin_is_seen_at_the_latest_block() {
    let (mut wallet, tx) = legacy_wallet();
    checkpoint_trees(&mut wallet, TIP);
    assert!(can_shield(&wallet).0);

    scan(&wallet.path, wallet.birthday, TIP + 1, TIP + 1, 0);
    checkpoint_trees(&mut wallet, TIP + 1);
    let status = get_shield_transparent_status(&wallet.path, NETWORK, &wallet.uuid).unwrap();
    assert!(
        !status.can_shield && status.catching_up,
        "{}",
        status.reason
    );
    // The app maps this to its sync-first copy, not to "too small".
    assert!(status.reason.contains("sync"), "{}", status.reason);

    // Shield tapped in that gap waits for the refresh instead of failing.
    let (path, uuid) = (wallet.path.clone(), wallet.uuid.clone());
    std::thread::scope(|scope| {
        let tapped = scope.spawn(|| {
            tokio::runtime::Runtime::new()
                .unwrap()
                .block_on(await_shieldable_coins(&path, NETWORK, &uuid))
        });
        std::thread::sleep(Duration::from_millis(300));
        assert!(!tapped.is_finished(), "the tap waits");
        store_transparent_outputs(
            &mut wallet.db,
            &[downloaded(&wallet.uuid, &tx, LEGACY_HEIGHT)],
            BlockHeight::from_u32(TIP + 1),
        )
        .unwrap();
        tapped.join().unwrap();
    });
    let (can_shield, reason) = can_shield(&wallet);
    assert!(can_shield, "{reason}");
}
