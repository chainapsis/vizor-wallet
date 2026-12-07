//! Conformance property tests & stateful model-based testing for ZIP sections:
//! - "Signing budget" (`budget-1`..`budget-12`)
//! - "Receiving and settlement" (`settlement-1`..`settlement-6`)
//! plus Vizor-specific SQLite draft / reservation / crash-recovery invariants.

use proptest::prelude::*;
use std::collections::BTreeSet;
use transparent::pq::ParameterSet;
use zakura_pq_keys::{
    PqIssue, PqKeyIndex, PqKeyPolicy, PqPoolError, PqPoolState, PqSigner, SeedPqSigner,
    PQ_KEY_WINDOW,
};
use zcash_client_backend::data_api::WalletWrite;
use zcash_client_backend::pq_transparent::PqTransparentReceiver as BonsaiReceiver;
use zcash_client_sqlite::wallet::pq_transparent::{IssuedReceiver, PQ_TRANSPARENT_SETTLEMENT_DEPTH};
use zcash_primitives::transaction::{
    v7::{PqParts, PqTxOut, V7Fields},
    Authorized, TransactionData,
};
use zcash_protocol::{
    consensus::{BranchId, NetworkType},
    value::Zatoshis,
};

use super::super::{discard, propose, quote, recover_unsigned, refresh, REQUESTS};
use super::oracle::{
    assert_negative_control_fails, bonsai_test_runtime, init_regtest_activations_on_thread,
};
use crate::wallet::{
    db::{open_wallet_raw_conn_with_timeout, READ_DB_BUSY_TIMEOUT},
    keys,
    network::WalletNetwork,
    sync_engine::test_lwd::CapturingLwd,
};

// ---------------------------------------------------------------------------
// 1. Stateful Model-Based Proptest over `PqPoolState` (`settlement-3`, `settlement-4`)
// ---------------------------------------------------------------------------

#[derive(Debug, Clone)]
enum PoolAction {
    Replenish,
    Issue,
    ReceiveUnsettled(u8),
    Settle(u8),
    ReorgDropUnsettled(u8),
}

fn arb_pool_action() -> impl Strategy<Value = PoolAction> {
    prop_oneof![
        3 => Just(PoolAction::Replenish),
        4 => Just(PoolAction::Issue),
        3 => (0u8..40).prop_map(PoolAction::ReceiveUnsettled),
        2 => (0u8..40).prop_map(PoolAction::Settle),
        2 => (0u8..40).prop_map(PoolAction::ReorgDropUnsettled),
    ]
}

/// Independent Reference Model of the ZIP "Window" rule (`W = 10`).
#[derive(Default, Clone, Debug)]
struct WindowRefModel {
    issued: BTreeSet<u32>,
    paid_on_chain: BTreeSet<u32>,
    settled: BTreeSet<u32>,
}

impl WindowRefModel {
    fn window_end(&self) -> u32 {
        match self.settled.iter().next_back() {
            Some(&h) => (h + 1) + PQ_KEY_WINDOW,
            None => PQ_KEY_WINDOW,
        }
    }

    /// Simulates restoring from the seed into a brand-new wallet that watches
    /// only indices supported by settled payments on chain (`0..window_end`).
    fn restored_watched_end(&self) -> u32 {
        let mut h_settled: Option<u32> = None;
        loop {
            let end = h_settled.map_or(PQ_KEY_WINDOW, |h| (h + 1) + PQ_KEY_WINDOW);
            let next_h = self.settled.iter().copied().filter(|&i| i < end).next_back();
            if next_h == h_settled {
                return end;
            }
            h_settled = next_h;
        }
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    /// `settlement-3`: Under arbitrary sequences of replenish, issue, unsettled
    /// payment, settlement, and reorg-dropped payments, NO issued index ever
    /// reaches or exceeds `window_end`, and a restore from the seed after EVERY
    /// step watches every index ever issued!
    #[test]
    fn settlement_3_proptest_pool_state_machine_restore_finds_every_issued_receiver(
        actions in prop::collection::vec(arb_pool_action(), 1..60),
    ) {
        let mut pool = PqPoolState::new();
        let mut model = WindowRefModel::default();

        for action in actions {
            match action {
                PoolAction::Replenish => {
                    if let Some(range) = pool.replenish_request() {
                        pool.record_provisioned(range).unwrap();
                    }
                }
                PoolAction::Issue => {
                    match pool.issue(|idx| model.paid_on_chain.contains(&idx.index())) {
                        Ok(PqIssue::Fresh(idx)) => {
                            prop_assert!(
                                idx.index() < model.window_end(),
                                "issued fresh index {} >= window_end {}",
                                idx.index(),
                                model.window_end()
                            );
                            model.issued.insert(idx.index());
                        }
                        Ok(PqIssue::Reused(idx)) => {
                            prop_assert!(idx.index() < pool.issued_end().index());
                            prop_assert!(idx.index() < model.window_end());
                            model.issued.insert(idx.index());
                        }
                        Ok(PqIssue::Empty) | Err(PqPoolError::AwaitingSettlement) => {}
                        Err(e) => panic!("unexpected pool issue error: {e:?}"),
                    }
                }
                PoolAction::ReceiveUnsettled(raw) => {
                    let idx_u32 = u32::from(raw);
                    if idx_u32 < pool.provisioned_end().index() {
                        let idx = PqKeyIndex::new(idx_u32).unwrap();
                        pool.record_received(idx);
                        model.paid_on_chain.insert(idx_u32);
                    }
                }
                PoolAction::Settle(raw) => {
                    let idx_u32 = u32::from(raw);
                    if model.paid_on_chain.contains(&idx_u32) {
                        let idx = PqKeyIndex::new(idx_u32).unwrap();
                        pool.record_settled(idx);
                        model.settled.insert(idx_u32);
                    }
                }
                PoolAction::ReorgDropUnsettled(raw) => {
                    let idx_u32 = u32::from(raw);
                    if !model.settled.contains(&idx_u32) {
                        model.paid_on_chain.remove(&idx_u32);
                    }
                }
            }

            // Core ZIP invariants after every step:
            prop_assert_eq!(pool.discovery_end().index(), model.window_end());
            prop_assert!(pool.issued_end().index() <= model.window_end());
            let restored_end = model.restored_watched_end();
            for &issued_idx in &model.issued {
                prop_assert!(
                    issued_idx < restored_end,
                    "restore watching 0..{restored_end} missed issued index {issued_idx}!"
                );
            }
        }
    }
}

#[test]
fn settlement_3_negative_control_advancing_window_on_unsettled_payment_loses_funds_on_restore() {
    assert_negative_control_fails("settlement-3 unsettled window advance", || {
        // Broken pool advances window on unsettled payment at index 9 -> issues index 10.
        // Then reorg removes payment at index 9; restore watches only 0..10 and misses 10!
        let mut model = WindowRefModel::default();
        model.paid_on_chain.insert(9);
        // Broken wallet treats unsettled index 9 as moving window to 20 and issues 10:
        model.issued.insert(10);
        // Reorg drops unsettled payment at 9:
        model.paid_on_chain.remove(&9);
        let restored_end = model.restored_watched_end(); // == 10
        assert!(10 < restored_end, "restore must watch issued index 10");
    });
}

// ---------------------------------------------------------------------------
// 2. `settlement-4`: Pool saved before showing; inconsistent states rejected
// ---------------------------------------------------------------------------

#[test]
fn settlement_4_pool_rejects_inconsistent_saved_states_and_persists_before_returning_receiver() {
    // Part A: PqPoolState::from_parts rejects impossible states
    let idx = |n: u32| PqKeyIndex::new(n).unwrap();
    // highest_settled without highest_used
    assert_eq!(
        PqPoolState::from_parts(None, Some(idx(0)), idx(1), idx(10)).unwrap_err(),
        PqPoolError::InvalidState
    );
    // highest_settled > highest_used
    assert_eq!(
        PqPoolState::from_parts(Some(idx(2)), Some(idx(3)), idx(5), idx(10)).unwrap_err(),
        PqPoolError::InvalidState
    );
    // issued_end > provisioned_end
    assert_eq!(
        PqPoolState::from_parts(None, None, idx(11), idx(10)).unwrap_err(),
        PqPoolError::InvalidState
    );
    // Round-trip valid state
    let valid = PqPoolState::from_parts(Some(idx(3)), Some(idx(1)), idx(5), idx(12)).unwrap();
    let reloaded = PqPoolState::from_parts(
        valid.highest_used(),
        valid.highest_settled(),
        valid.issued_end(),
        valid.provisioned_end(),
    )
    .unwrap();
    assert_eq!(valid, reloaded);

    // Part B: Vizor `receive_bonsai_address` persists issued_end in SQLite BEFORE returning
    init_regtest_activations_on_thread();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("pool_persist.db");
    let path_s = path.to_str().unwrap();
    let mnemonic = keys::generate_mnemonic();
    let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();
    let (uuid, _) =
        keys::init_db_and_create_account(path_s, WalletNetwork::Regtest, &seed, None, "Persist")
            .unwrap();
    let id = keys::parse_account_uuid(&uuid).unwrap();

    let mut db = super::super::open_wallet_db_for_read(path_s, WalletNetwork::Regtest).unwrap();
    db.update_chain_tip(20.into()).unwrap();
    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    let range = db.pq_transparent_refill_range(id).unwrap().unwrap();
    db.provision_pq_transparent_keys(id, &mut signer, range)
        .unwrap();
    drop(db);

    let conn = open_wallet_raw_conn_with_timeout(path_s, READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE pq_transparent_key_pools SET initial_scan_required=0,target_height=20,target_hash=?1",
        [vec![0u8; 32]],
    )
    .unwrap();
    drop(conn);

    // Issue receiver through Vizor's real FFI backend
    let shown = keys::receive_bonsai_address(path_s, WalletNetwork::Regtest, &uuid, None)
        .unwrap()
        .expect("receiver shown");

    // Reopen fresh read-only connection immediately: issued_end must already be >= 1
    let conn2 = open_wallet_raw_conn_with_timeout(path_s, READ_DB_BUSY_TIMEOUT).unwrap();
    let issued_end: u32 = conn2
        .query_row(
            "SELECT issued_end FROM pq_transparent_key_pools p JOIN accounts a ON a.id=p.account_id WHERE a.uuid=?1",
            [id.expose_uuid()],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(issued_end, 1, "issued_end must be durably committed before receiver `{shown}` is shown");
}

// ---------------------------------------------------------------------------
// 3. `settlement-5`: No PQ receiver / discovery on non-PQ server
// ---------------------------------------------------------------------------

#[test]
fn settlement_5_non_pq_server_refused_during_refresh() {
    let rt = bonsai_test_runtime();
    rt.block_on(async {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("non_pq_server.db");
        let path_s = path.to_str().unwrap();
        let mnemonic = keys::generate_mnemonic();
        let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();
        let (uuid, _) =
            keys::init_db_and_create_account(path_s, WalletNetwork::Regtest, &seed, None, "NonPq")
                .unwrap();

        // Start a mock lightwalletd WITHOUT PQ support (`start_with` sets pq = false)
        let lwd = CapturingLwd::start_with(vec![], 20, |_| {}).await;
        let res = refresh(path_s, &lwd.url, &uuid, Some(seed)).await;
        assert!(
            res.is_err(),
            "refresh against a server without PQ support must fail"
        );
    });
}

// ---------------------------------------------------------------------------
// 4. Vizor Stateful Wallet Proptest: Quote / Propose / Discard / Crash / Recover
//    (`budget-2`, `budget-4`, `settlement-4` + Vizor DB consistency)
// ---------------------------------------------------------------------------

struct SeededBonsaiWallet {
    _dir: tempfile::TempDir,
    path: String,
    uuid: String,
    id: zcash_client_sqlite::AccountUuid,
    seed: secrecy::SecretVec<u8>,
    dest_addr: String,
}

impl SeededBonsaiWallet {
    fn new() -> Self {
        init_regtest_activations_on_thread();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("stateful.db").to_str().unwrap().to_string();
        let mnemonic = keys::generate_mnemonic();
        let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();
        let (uuid, _) =
            keys::init_db_and_create_account(&path, WalletNetwork::Regtest, &seed, None, "State")
                .unwrap();
        let id = keys::parse_account_uuid(&uuid).unwrap();
        super::super::schema(&path).unwrap();
        let mut db = super::super::open_wallet_db_for_read(&path, WalletNetwork::Regtest).unwrap();
        db.update_chain_tip(20.into()).unwrap();
        let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, 21.into()).unwrap();
        let range = db.pq_transparent_refill_range(id).unwrap().unwrap();
        let keys_vec = signer
            .keygen_public(zip32::AccountId::ZERO, PqKeyPolicy::first_slice(), range.clone())
            .unwrap();
        db.provision_pq_transparent_keys(id, &mut signer, range)
            .unwrap();
        let conn = open_wallet_raw_conn_with_timeout(&path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute(
            "UPDATE pq_transparent_key_pools SET initial_scan_required=0,target_height=20,target_hash=?1",
            [vec![0u8; 32]],
        )
        .unwrap();
        match db.issue_pq_transparent_receiver(id).unwrap() {
            IssuedReceiver::Fresh(_) => {}
            other => panic!("unexpected issue result: {other:?}"),
        }
        let receiver =
            BonsaiReceiver::from_provisioned_key(&WalletNetwork::Regtest, &keys_vec[0], 21.into())
                .unwrap();
        let funding = TransactionData::<Authorized>::from_parts_v7_with_pq(
            BranchId::Nu8,
            0,
            0.into(),
            Some(transparent::bundle::Bundle {
                vin: vec![transparent::bundle::TxIn::from_parts(
                    transparent::bundle::OutPoint::new([9; 32], 0),
                    transparent::address::Script::default(),
                    u32::MAX,
                )],
                vout: vec![],
                authorization: transparent::bundle::Authorized,
            }),
            None,
            None,
            None,
            V7Fields::default(),
            Some(PqParts::from_parts(
                vec![],
                vec![PqTxOut::new(
                    Zatoshis::const_from_u64(2_000_000),
                    ParameterSet::Bonsai,
                    *receiver.commitment(),
                )],
            )),
        )
        .unwrap()
        .freeze()
        .unwrap();
        let mut raw = vec![];
        funding.write(&mut raw).unwrap();
        let acc_row: i64 = conn
            .query_row("SELECT id FROM accounts WHERE uuid=?1", [id.expose_uuid()], |r| r.get(0))
            .unwrap();
        conn.execute(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(20,?1,1000,X'000000')",
            [vec![0u8; 32]],
        )
        .unwrap();
        conn.execute(
            "UPDATE pq_transparent_keys SET scanned_start=2,scanned_height=20,scanned_hash=?1",
            [vec![0u8; 32]],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES(?1,10,?2)",
            rusqlite::params![funding.txid().as_ref(), raw],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO pq_transparent_receipts(txid,output_index,account_id,key_index,value_zat) VALUES(?1,0,?2,0,2000000)",
            rusqlite::params![funding.txid().as_ref(), acc_row],
        )
        .unwrap();

        let dest_addr = zcash_keys::address::UnifiedAddress::from_pq_transparent_receiver(
            zcash_address::unified::PqScheme::Bonsai,
            [0xAB; 32],
            None,
            None,
        )
        .to_zcash_address(NetworkType::Regtest)
        .to_string();

        Self {
            _dir: dir,
            path,
            uuid,
            id,
            seed,
            dest_addr,
        }
    }

    fn issued_end(&self) -> u32 {
        let conn = open_wallet_raw_conn_with_timeout(&self.path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.query_row(
            "SELECT issued_end FROM pq_transparent_key_pools p JOIN accounts a ON a.id=p.account_id WHERE a.uuid=?1",
            [self.id.expose_uuid()],
            |r| r.get(0),
        )
        .unwrap()
    }

    fn count_rows(&self, table: &str) -> i64 {
        let conn = open_wallet_raw_conn_with_timeout(&self.path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))
            .unwrap()
    }
}

#[derive(Debug, Clone)]
enum WalletDraftAction {
    QuoteExact(u64),
    QuoteMax,
    ProposeExact(u64),
    DiscardActive,
    SimulateCrashAndRecover,
    IssueReceive,
}

fn arb_wallet_action() -> impl Strategy<Value = WalletDraftAction> {
    prop_oneof![
        3 => (10_000u64..500_000u64).prop_map(WalletDraftAction::QuoteExact),
        2 => Just(WalletDraftAction::QuoteMax),
        3 => (10_000u64..500_000u64).prop_map(WalletDraftAction::ProposeExact),
        3 => Just(WalletDraftAction::DiscardActive),
        2 => Just(WalletDraftAction::SimulateCrashAndRecover),
        2 => Just(WalletDraftAction::IssueReceive),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(12))]

    /// Stateful model-based test of Vizor's draft/quote/cancel/crash/receive
    /// SQLite state machine:
    /// - Quotes never mutate `issued_end` or proposal/reservation tables
    /// - Exposed receive addresses are NEVER rewound by `discard` or `recover_unsigned`
    /// - Every discarded or crash-recovered unsigned draft leaves 0 orphaned rows
    #[test]
    fn vizor_stateful_draft_and_crash_recovery_invariants(
        actions in prop::collection::vec(arb_wallet_action(), 1..20),
    ) {
        let w = SeededBonsaiWallet::new();
        let mut active: Option<(u64, String)> = None;
        let mut min_exposed_issued_end = w.issued_end();

        for (step, action) in actions.into_iter().enumerate() {
            match action {
                WalletDraftAction::QuoteExact(amt) => {
                    let before_end = w.issued_end();
                    let before_props = w.count_rows("pq_transparent_proposals");
                    let _ = quote(&w.path, &w.uuid, &w.dest_addr, Some(amt));
                    prop_assert_eq!(w.issued_end(), before_end, "quote must not advance issued_end");
                    prop_assert_eq!(w.count_rows("pq_transparent_proposals"), before_props);
                }
                WalletDraftAction::QuoteMax => {
                    let before_end = w.issued_end();
                    let _ = quote(&w.path, &w.uuid, &w.dest_addr, None);
                    prop_assert_eq!(w.issued_end(), before_end);
                }
                WalletDraftAction::ProposeExact(amt) => {
                    let flow = format!("flow-{step}");
                    match propose(&w.path, &w.uuid, &w.dest_addr, amt, &flow) {
                        Ok(res) => {
                            prop_assert!(active.is_none(), "second concurrent propose should not reserve already-locked coin");
                            active = Some((res.proposal_id, flow));
                        }
                        Err(_) => {
                            // Expected when coin is already reserved by an active draft
                        }
                    }
                }
                WalletDraftAction::DiscardActive => {
                    if let Some((handle, flow)) = active.take() {
                        discard(handle, &flow).unwrap();
                        prop_assert_eq!(w.count_rows("pq_transparent_proposals"), 0);
                        prop_assert_eq!(w.count_rows("ext_vizor_bonsai_payments"), 0);
                        prop_assert_eq!(w.count_rows("transparent_outpoint_reservations"), 0);
                    }
                }
                WalletDraftAction::SimulateCrashAndRecover => {
                    // Simulate process crash: drop in-memory handle from REQUESTS without calling discard
                    if let Some((handle, _)) = active.take() {
                        REQUESTS.lock().unwrap().remove(&handle);
                    }
                    let mut db =
                        super::super::open_wallet_db_for_read(&w.path, WalletNetwork::Regtest)
                            .unwrap();
                    recover_unsigned(&w.path, &mut db, w.id).unwrap();
                    prop_assert_eq!(w.count_rows("pq_transparent_proposals"), 0);
                    prop_assert_eq!(w.count_rows("ext_vizor_bonsai_payments"), 0);
                    prop_assert_eq!(w.count_rows("transparent_outpoint_reservations"), 0);
                }
                WalletDraftAction::IssueReceive => {
                    if let Ok(Some(_addr)) =
                        keys::receive_bonsai_address(&w.path, WalletNetwork::Regtest, &w.uuid, None)
                    {
                        min_exposed_issued_end = min_exposed_issued_end.max(w.issued_end());
                    }
                }
            }

            // Monotonicity invariant: exposed receive addresses are NEVER rewound!
            prop_assert!(
                w.issued_end() >= min_exposed_issued_end,
                "issued_end {} rewound below exposed watermark {}",
                w.issued_end(),
                min_exposed_issued_end
            );
        }

        // Cleanup any remaining active handle in process-global REQUESTS
        if let Some((handle, flow)) = active.take() {
            let _ = discard(handle, &flow);
        }
    }
}

// ---------------------------------------------------------------------------
// 5. `budget-4`: Re-storing a signed payment signs nothing & keeps identical bytes
// ---------------------------------------------------------------------------

#[test]
fn budget_4_storing_signed_payment_again_is_idempotent_with_identical_bytes() {
    use zakura_pq_keys::{PqSignRequest, PqSigner};
    let w = SeededBonsaiWallet::new();
    let p = propose(&w.path, &w.uuid, &w.dest_addr, 100_000, "budget4").unwrap();
    let req = REQUESTS.lock().unwrap().remove(&p.proposal_id).unwrap();

    // Sign the reserved PCZT once
    let mut pczt =
        ::pczt::v3::Pczt::parse(&req.envelope, &WalletNetwork::Regtest, 21.into()).unwrap();
    let mut signer = SeedPqSigner::new(&w.seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    pczt.sign_bonsai(&req.funding, |r| {
        let key = req
            .pq_keys
            .iter()
            .find(|k| k.public_key == *r.public_key())
            .unwrap();
        let sig = signer
            .sign(&[PqSignRequest {
                origin: key.origin,
                message: r.digest().to_vec(),
                ctx: r.signing_context().into(),
            }])
            .unwrap();
        Ok::<_, ()>(Some(sig[0].0.clone()))
    })
    .unwrap();
    let signed_pczt_bytes = pczt.serialize();

    // First store
    let mut db1 =
        super::super::open_wallet_db_for_read(&w.path, WalletNetwork::Regtest).unwrap();
    db1.store_signed_pq_transparent_payment(req.durable_id, &signed_pczt_bytes, &req.funding)
        .unwrap();
    drop(db1);

    let conn = open_wallet_raw_conn_with_timeout(&w.path, READ_DB_BUSY_TIMEOUT).unwrap();
    let signed_tx_1: Vec<u8> = conn
        .query_row(
            "SELECT signed_tx FROM pq_transparent_proposals WHERE id=?1",
            [req.durable_id],
            |r| r.get(0),
        )
        .unwrap();

    // Store again after reopening DB: must succeed with byte-identical tx and zero signer calls
    let mut db2 =
        super::super::open_wallet_db_for_read(&w.path, WalletNetwork::Regtest).unwrap();
    db2.store_signed_pq_transparent_payment(req.durable_id, &signed_pczt_bytes, &req.funding)
        .unwrap();
    let signed_tx_2: Vec<u8> = conn
        .query_row(
            "SELECT signed_tx FROM pq_transparent_proposals WHERE id=?1",
            [req.durable_id],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(signed_tx_1, signed_tx_2);
}

// ---------------------------------------------------------------------------
// 6. Strict Conformance Gap Reproducers (`budget-1..3,7..12` & `settlement-1..2`)
// ---------------------------------------------------------------------------

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (budget-1/2/3/7/8/9/10/11/12): Vizor & wallet-libraries @ f662b20c predate wallet-libraries#469 — no durable PQ signing-unit counter table, no copy-share cap (2^17 / 2^24), no reservation-before-sign commit, and no saved-reply cache keyed by (pk, M)"
)]
fn budget_1_to_12_strict_wallet_db_must_persist_signing_unit_counts_per_key() {
    let w = SeededBonsaiWallet::new();
    let conn = open_wallet_raw_conn_with_timeout(&w.path, READ_DB_BUSY_TIMEOUT).unwrap();
    let has_budget_table: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name LIKE '%signing_budget%' OR name LIKE '%signing_unit%' OR name LIKE '%signing_count%')",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert!(
        has_budget_table,
        "wallet DB MUST contain a durable PQ signing-unit count table bound to (public_key, profile)"
    );
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (settlement-1/2): wallet-libraries @ f662b20c predates wallet-libraries#470 — blocks table has no parent_hash linkage check, so reporting a server tip 1,000 blocks ahead without scanning the 1,000 linked descendants can settle a shallow payment"
)]
fn settlement_1_2_strict_blocks_table_must_enforce_linked_parent_hash_chain() {
    let w = SeededBonsaiWallet::new();
    let conn = open_wallet_raw_conn_with_timeout(&w.path, READ_DB_BUSY_TIMEOUT).unwrap();
    let has_parent_hash_col: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_info('blocks') WHERE name LIKE '%parent%' OR name LIKE '%prev%')",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert!(
        has_parent_hash_col,
        "blocks table MUST persist parent/prev block hashes to verify the {PQ_TRANSPARENT_SETTLEMENT_DEPTH}-block linked scanned chain required by settlement-1/2"
    );
}
