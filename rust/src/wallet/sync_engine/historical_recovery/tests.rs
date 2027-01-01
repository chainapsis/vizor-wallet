use super::*;
use zcash_client_backend::data_api::{
    testing::{AddressType, IronwoodFvk, TestBuilder, TestFvk},
    Account as _,
};
use zcash_client_sqlite::testing::{db::TestDbFactory, BlockCache};
use zcash_protocol::{local_consensus::LocalNetwork, value::Zatoshis};

fn network() -> LocalNetwork {
    let one = Some(BlockHeight::from_u32(1));
    LocalNetwork {
        overwinter: one,
        sapling: one,
        blossom: one,
        heartwood: one,
        canopy: one,
        nu5: one,
        nu6: one,
        nu6_1: one,
        nu6_2: one,
        nu6_3: Some(2u32.into()),
        nu7: None,
        nu8: None,
        nu9: None,
    }
}

fn replay<F: TestFvk>(
    pool: &str,
    spent: bool,
    choose: impl Fn(&zcash_keys::keys::UnifiedFullViewingKey) -> F,
) {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    let mut st = TestBuilder::new()
        .with_network(network())
        .with_data_store_factory(TestDbFactory::default())
        .with_block_cache(BlockCache::new())
        .with_account_from_sapling_activation(BlockHash([0; 32]))
        .build();
    st.generate_and_scan_empty_blocks(1);
    let prior = st.latest_cached_block().unwrap().chain_state().clone();
    let account = st.test_account().unwrap().id();
    let fvk = choose(
        st.wallet()
            .get_account(account)
            .unwrap()
            .unwrap()
            .ufvk()
            .unwrap(),
    );
    let value = Zatoshis::const_from_u64(100_000);
    let (height, _, nf) = st.generate_next_block(&fvk, AddressType::DefaultExternal, value);
    assert_eq!(u32::from(height), 2);
    st.scan_cached_blocks(height, 1);
    if spent {
        let other = sapling_crypto::zip32::ExtendedSpendingKey::master(&[99u8; 32])
            .default_address()
            .1;
        let (h, _) = st.generate_next_block_spending(
            &fvk,
            (nf, value),
            zcash_keys::address::Address::Sapling(Box::new(other)),
            Zatoshis::const_from_u64(10_000),
        );
        st.scan_cached_blocks(h, 1);
    }
    st.generate_and_scan_empty_blocks(
        6 - u32::from(st.latest_cached_block().unwrap().height()) as usize,
    );
    let account = st.test_account().unwrap().id();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db");
    let path = path.to_str().unwrap();
    st.wallet()
        .conn()
        .execute("VACUUM INTO ?1", [path])
        .unwrap();
    let other_seed =
        crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic()).unwrap();
    let (other_uuid, _) = crate::wallet::keys::add_account(
        path,
        WalletNetwork::Regtest,
        "unaffected",
        &other_seed,
        Some(5),
    )
    .unwrap();
    let other = crate::wallet::keys::parse_account_uuid(&other_uuid).unwrap();
    let conn = rusqlite::Connection::open(path).unwrap();
    // Reproduce a late-decrypted old receipt in an otherwise completed wallet.
    // The chain cache still contains its real encrypted output and later spend.
    conn.execute(
        "UPDATE accounts SET birthday_height=4 WHERE uuid=?1",
        [account.expose_uuid().as_bytes().as_slice()],
    )
    .unwrap();
    let id:i64=conn.query_row(&format!("SELECT n.id FROM {pool}_received_notes n JOIN transactions t ON t.id_tx=n.transaction_id WHERE t.mined_height=2"),[],|r|r.get(0)).unwrap();
    conn.execute(
        &format!("DELETE FROM {pool}_received_note_spends WHERE {pool}_received_note_id=?1"),
        [id],
    )
    .unwrap();
    shielded_history::initialize(&conn).unwrap();
    // An independent detail lookup commits a pre-birthday note after the
    // scanner last saw an empty queue, before it takes the completion lock.
    assert!(!needs_rewind(path).unwrap());
    conn.execute(&format!("UPDATE {pool}_received_notes SET nf=NULL,commitment_tree_position=NULL,witness_stabilized=0 WHERE id=?1"),[id]).unwrap();
    assert_eq!(finish(path, 6).unwrap(), HistoryCompletion::NeedsRewind);
    assert!(needs_rewind(path).unwrap());
    let request = shielded_history::requests(&conn).unwrap().pop().unwrap();
    assert_eq!(request.account, account);
    let mut db =
        open_wallet_db_with_timeout(path, WalletNetwork::Regtest, SYNC_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "INSERT OR REPLACE INTO ext_vizor_sync_meta VALUES (?1,'6'), ('progress_job_id','old')",
        [WITNESS_CHECK_LAST_CLEAN_HEIGHT_KEY],
    )
    .unwrap();
    assert!(apply_request(&mut db, &request, prior.clone(), 6).unwrap());
    assert_eq!(
        conn.query_row(
            "SELECT COUNT(*) FROM ext_vizor_sync_meta WHERE key IN (?1,'progress_job_id')",
            [WITNESS_CHECK_LAST_CLEAN_HEIGHT_KEY],
            |r| r.get::<_, i64>(0)
        )
        .unwrap(),
        0
    );
    assert_eq!(u32::from(db.get_account_birthday(account).unwrap()), 2);
    assert_eq!(u32::from(db.get_account_birthday(other).unwrap()), 5);
    drop(db);
    let mut db =
        open_wallet_db_with_timeout(path, WalletNetwork::Regtest, SYNC_DB_BUSY_TIMEOUT).unwrap();
    assert!(
        !apply_request(&mut db, &request, prior.clone(), 6).unwrap(),
        "one hint must not rewind twice"
    );
    assert!(db
        .suggest_scan_ranges()
        .unwrap()
        .iter()
        .any(|r| is_pending_scan_range(r) && r.block_range().start <= 2u32.into()));
    assert!(
        matches!(finish(path, 6), Err(SyncError::Db(_))),
        "unpositioned history cannot be declared recovered"
    );
    scan_cached_blocks(
        &WalletNetwork::Regtest,
        st.cache(),
        &mut db,
        2u32.into(),
        &prior,
        5,
    )
    .unwrap();
    assert_eq!(finish(path, 6).unwrap(), HistoryCompletion::Complete);
    assert!(!shielded_history::pending(&conn).unwrap());
    let has_spend:bool=conn.query_row(&format!("SELECT EXISTS(SELECT 1 FROM {pool}_received_note_spends WHERE {pool}_received_note_id=?1)"),[id],|r|r.get(0)).unwrap();
    assert_eq!(
        has_spend, spent,
        "a spend in previously scanned history must be linked after replay"
    );
    let (nf, position): (Option<Vec<u8>>, Option<i64>) = conn
        .query_row(
            &format!("SELECT nf,commitment_tree_position FROM {pool}_received_notes WHERE id=?1"),
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert!(nf.is_some() && position.is_some());
}

#[test]
fn sapling_history_replay_recovers_later_spends() {
    replay("sapling", true, |u| u.sapling().unwrap().clone());
}
#[test]
fn orchard_history_replay_recovers_later_spends() {
    replay("orchard", true, |u| u.orchard().unwrap().clone());
}
#[test]
fn ironwood_history_replay_recovers_later_spends() {
    replay("ironwood", true, |u| {
        IronwoodFvk(u.orchard().unwrap().clone())
    });
}
#[test]
fn orchard_history_replay_preserves_genuinely_unspent_funds() {
    replay("orchard", false, |u| u.orchard().unwrap().clone());
}

#[tokio::test]
async fn normal_wallet_recovery_check_makes_no_network_requests_or_writes() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("normal.db");
    let path = path.to_str().unwrap();
    let seed =
        crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic()).unwrap();
    crate::wallet::keys::init_db_and_create_account(
        path,
        WalletNetwork::Main,
        &seed,
        Some(3_380_001),
        "normal",
    )
    .unwrap();
    crate::wallet::keys::ensure_db_initialized(path, WalletNetwork::Main).unwrap();
    let mut db =
        open_wallet_db_with_timeout(path, WalletNetwork::Main, SYNC_DB_BUSY_TIMEOUT).unwrap();
    let lwd = super::super::test_lwd::CapturingLwd::start(Vec::new()).await;
    let mut client = lwd.client.clone();
    let conn = rusqlite::Connection::open(path).unwrap();
    let before = conn
        .query_row("PRAGMA data_version", [], |r| r.get::<_, i64>(0))
        .unwrap();
    let started = std::time::Instant::now();
    for _ in 0..100 {
        assert!(!apply(
            path,
            WalletNetwork::Main,
            &mut db,
            &mut client,
            3_533_448,
            &|| false
        )
        .await
        .unwrap());
    }
    eprintln!(
        "100 healthy historical-work checks: {:?}",
        started.elapsed()
    );
    assert_eq!(
        conn.query_row("PRAGMA data_version", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        before
    );
    assert!(lwd.requests().is_empty());
}

#[tokio::test]
async fn native_owner_continues_late_work_without_a_dart_listener() {
    let runs = std::cell::Cell::new(0);
    continue_runs(
        || {
            runs.set(runs.get() + 1);
            std::future::ready(Ok(()))
        },
        || Ok(runs.get() == 1),
        || false,
    )
    .await
    .unwrap();
    assert_eq!(runs.get(), 2);
}

#[tokio::test]
async fn continuation_respects_cancellation_and_preserves_read_errors() {
    continue_runs(
        || std::future::ready(Ok(())),
        || panic!("cancelled work must stay pending"),
        || true,
    )
    .await
    .unwrap();
    let failure = continue_runs(
        || std::future::ready(Ok(())),
        || Err(SyncError::db("pending-work read failed")),
        || false,
    )
    .await;
    assert!(failure.is_err());
}
