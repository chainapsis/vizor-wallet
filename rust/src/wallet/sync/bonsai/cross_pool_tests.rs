use super::*;
use zcash_client_backend::data_api::testing::{
    orchard::OrchardPoolTester, pool::ShieldedPoolTester, AddressType, IronwoodFvk, TestBuilder,
};
use zcash_client_sqlite::testing::{db::TestDbFactory, BlockCache};
use zcash_primitives::block::BlockHash;
use zcash_protocol::{
    consensus::{NetworkType, Parameters},
    local_consensus::LocalNetwork,
};

fn ironwood_fixture() -> Fixture {
    ironwood_fixture_with(1)
}

/// A software account with `notes` Ironwood notes of 1,000,000 zatoshis each, a provisioned
/// PQ key window and a fresh Quantum-Safe receiver as `address`.
fn ironwood_fixture_with(notes: usize) -> Fixture {
    use crate::wallet::network::{
        configure_bonsai, configure_regtest_nu6_3_activation_height,
        configure_regtest_nu7_activation_height,
    };
    configure_regtest_nu6_3_activation_height(2).unwrap();
    configure_regtest_nu7_activation_height(2).unwrap();
    configure_bonsai(2, 5).unwrap();
    let n = WalletNetwork::Regtest;
    use zcash_protocol::consensus::NetworkUpgrade::*;
    let network = LocalNetwork {
        overwinter: n.activation_height(Overwinter),
        sapling: n.activation_height(Sapling),
        blossom: n.activation_height(Blossom),
        heartwood: n.activation_height(Heartwood),
        canopy: n.activation_height(Canopy),
        nu5: n.activation_height(Nu5),
        nu6: n.activation_height(Nu6),
        nu6_1: n.activation_height(Nu6_1),
        nu6_2: n.activation_height(Nu6_2),
        nu6_3: n.activation_height(Nu6_3),
        nu7: n.activation_height(Nu7),
        nu8: n.activation_height(Nu8),
    };
    let mut st = TestBuilder::new()
        .with_network(network)
        .with_data_store_factory(TestDbFactory::default())
        .with_block_cache(BlockCache::new())
        .with_account_from_sapling_activation(BlockHash([0; 32]))
        .build();
    for _ in 0..10 {
        let (h, _) = st.generate_empty_block();
        st.scan_cached_blocks(h, 1);
    }
    let fvk = IronwoodFvk(OrchardPoolTester::test_account_fvk(&st));
    for _ in 0..notes {
        let (height, _, _) = st.generate_next_block(
            &fvk,
            AddressType::DefaultExternal,
            Zatoshis::const_from_u64(1_000_000),
        );
        st.scan_cached_blocks(height, 1);
    }
    let mut tip = BlockHeight::from(0);
    for _ in 0..12 {
        let (h, _) = st.generate_empty_block();
        st.scan_cached_blocks(h, 1);
        tip = h;
    }
    let id = st.test_account().unwrap().id();
    let seed = SecretVec::new(st.test_seed().unwrap().expose_secret().clone());
    let mut signer = SeedPqSigner::new(&seed, &network, tip + 1).unwrap();
    let db = st.wallet_mut().db_mut();
    let range = db.pq_transparent_refill_range(id).unwrap().unwrap();
    db.provision_pq_transparent_keys(id, &mut signer, range)
        .unwrap();
    let conn = st.wallet().conn();
    conn.execute("UPDATE pq_transparent_accounts SET initial_scan_required=0,target_height=?1,target_hash=(SELECT hash FROM blocks WHERE height=?1)",[u32::from(tip)]).unwrap();
    conn.execute("UPDATE pq_transparent_keys SET scanned_start=2,scanned_height=?1,scanned_hash=(SELECT hash FROM blocks WHERE height=?1)",[u32::from(tip)]).unwrap();
    let address = match st
        .wallet_mut()
        .db_mut()
        .issue_pq_transparent_receiver(id)
        .unwrap()
    {
        IssuedReceiver::Fresh(a) => a,
        _ => panic!(),
    };
    let file = tempfile::NamedTempFile::new().unwrap();
    st.wallet()
        .conn()
        .execute("VACUUM INTO ?1", [file.path().to_str().unwrap()])
        .unwrap();
    Fixture {
        file,
        uuid: id.expose_uuid().to_string(),
        seed,
        address,
    }
}

#[cfg(feature = "bonsai-hardware")]
#[test]
fn ledger_ironwood_quotes_do_not_require_the_next_pq_key() {
    let f = ironwood_fixture();
    let conn = rusqlite::Connection::open(f.path()).unwrap();
    conn.execute(
        "UPDATE accounts SET key_source=?1",
        [keys::KEY_SOURCE_LEDGER],
    )
    .unwrap();
    conn.execute("UPDATE pq_transparent_keys SET settled=1", [])
        .unwrap();
    let (amount, fee) = shielded::quote(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!(amount + fee, 1_000_000);
    assert_eq!(
        shielded::quote(f.path(), &f.uuid, &f.address, Some(amount)).unwrap(),
        (amount, fee)
    );
    let Err(error) = shielded::propose(f.path(), &f.uuid, &f.address, amount, "needs-discovery")
    else {
        panic!("Review must still require complete discovery")
    };
    assert!(error.contains("Sync Quantum-Safe funds"), "{error}");
}

#[cfg(feature = "bonsai-hardware")]
#[tokio::test(flavor = "multi_thread")]
async fn ledger_independent_ironwood_funding() {
    let f = ironwood_fixture();
    let conn = rusqlite::Connection::open(f.path()).unwrap();
    conn.execute(
        "UPDATE accounts SET key_source=?1",
        [keys::KEY_SOURCE_LEDGER],
    )
    .unwrap();
    ledger::tests::connect(f.path(), &f.uuid, &f.seed);
    let (height, hash): (u64, [u8; 32]) = conn
        .query_row(
            "SELECT height,hash FROM blocks ORDER BY height DESC LIMIT 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    let server =
        crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_at_tip(height, hash)
            .await;
    let p = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "shielded").unwrap();
    let result = execute_ledger(
        f.path(),
        &server.url,
        p.proposal_id,
        "shielded",
        "test".into(),
        Box::new(|_| {}),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    assert_eq!(server.peers_for("/SendTransaction").len(), 1);
}

#[cfg(feature = "bonsai-hardware")]
#[tokio::test(flavor = "multi_thread")]
async fn ledger_independent_transparent_funding() {
    let f = Fixture::ledger();
    f.add_legacy(500_000);
    let (max, fee) = quote_transparent(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!(max + fee, 500_000);
    let p = propose_transparent(f.path(), &f.uuid, &f.address, 100_000, "legacy").unwrap();
    let r = REQUESTS
        .lock()
        .unwrap()
        .get(&p.proposal_id)
        .cloned()
        .unwrap();
    assert!(r.pq_keys.is_empty());
    let server = serve_legacy_funding(&r).await;
    let result = execute_ledger(
        f.path(),
        &server.url,
        p.proposal_id,
        "legacy",
        "test".into(),
        Box::new(|_| {}),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    assert_eq!(server.peers_for("/SendTransaction").len(), 1);
}

#[test]
fn ironwood_quote_is_read_only_and_review_locks_real_notes_until_cancel() {
    let f = ironwood_fixture();
    let conn = open_readonly_conn(f.path()).unwrap();
    let before = std::fs::read(f.path()).unwrap();
    let exact = shielded::quote(f.path(), &f.uuid, &f.address, Some(300_000)).unwrap();
    let max = shielded::quote(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!(max.0 + max.1, 1_000_000);
    assert_eq!(std::fs::read(f.path()).unwrap(), before);
    let p = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "ironwood-review").unwrap();
    assert_eq!(p.fee_zatoshi, exact.1);
    assert!(shielded::quote(f.path(), &f.uuid, &f.address, Some(300_000)).is_err());
    assert!(propose(
        f.path(),
        &f.uuid,
        &f.address,
        300_000,
        "public-cannot-use-notes"
    )
    .is_err());
    super::super::super::pczt::discard_proposal(p.proposal_id, "ironwood-review").unwrap();
    assert_eq!(
        shielded::quote(f.path(), &f.uuid, &f.address, Some(300_000)).unwrap(),
        exact
    );
    assert_eq!(
        conn.query_row("SELECT count(*) FROM pq_transparent_proposals", [], |r| r
            .get::<_, u32>(
            0
        ))
        .unwrap(),
        0
    );
}

#[test]
fn self_shield_review_uses_only_pq_coins_and_has_no_change_key() {
    let f = Fixture::new();
    f.add_legacy(2_000_000);
    let (p, amount, to) = shielded::shield(f.path(), &f.uuid, "self-shield").unwrap();
    assert_eq!(amount + p.fee_zatoshi, 1_000_000);
    let request = REQUESTS
        .lock()
        .unwrap()
        .get(&p.proposal_id)
        .unwrap()
        .clone();
    let pczt = Pczt::parse(&request.envelope, &WalletNetwork::Regtest, 21.into()).unwrap();
    assert!(pczt.transparent().inputs().is_empty());
    assert!(request.change_index.is_none());
    assert!(
        matches!(zcash_keys::address::Address::decode(&WalletNetwork::Regtest,&to),Some(zcash_keys::address::Address::Unified(a)) if a.has_orchard())
    );
    super::super::super::pczt::discard_proposal(p.proposal_id, "self-shield").unwrap();
    assert_eq!(balance(f.path(), &f.uuid).unwrap().unwrap().1, 1_000_000);
}

#[tokio::test(flavor = "multi_thread")]
async fn ironwood_signing_persists_and_broadcasts_identical_bytes() {
    let f = ironwood_fixture();
    let p = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "ironwood-sign").unwrap();
    let conn = open_readonly_conn(f.path()).unwrap();
    let (height, hash): (u64, [u8; 32]) = conn
        .query_row(
            "SELECT height,hash FROM blocks ORDER BY height DESC LIMIT 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    let server =
        crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_rejecting_at_tip(
            height, hash,
        )
        .await;
    // The node rejects the submission. The signed transaction must remain recoverable, and the
    // result reports the node's rejection rather than a transport failure.
    let result = execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "ironwood-sign",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "pending_broadcast");
    assert_eq!(result.broadcast_failure_kind.as_deref(), Some("rejected"));
    let raw: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    let tx = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8).unwrap();
    assert_eq!(result.txids, tx.txid().to_string());
    assert!(tx.ironwood_bundle().is_some());
    assert_eq!(tx.pq_parts().unwrap().outputs().len(), 1);
    assert!(shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "double-spend").is_err());
}

#[tokio::test(flavor = "multi_thread")]
async fn recovered_ironwood_payment_retains_public_recipient_and_exact_account_delta() {
    for owned in [false, true] {
        let f = ironwood_fixture();
        let address = if owned {
            f.address.clone()
        } else {
            zcash_keys::address::UnifiedAddress::from_pq_transparent_receiver(
                zcash_address::unified::PqScheme::Bonsai,
                [42; 32],
                None,
                None,
            )
            .to_zcash_address(NetworkType::Regtest)
            .to_string()
        };
        let p =
            shielded::propose(f.path(), &f.uuid, &address, 300_000, "restore-ironwood").unwrap();
        let conn = open_readonly_conn(f.path()).unwrap();
        let (height, hash): (u64, [u8; 32]) = conn
            .query_row(
                "SELECT height,hash FROM blocks ORDER BY height DESC LIMIT 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_at_tip(
            height, hash,
        )
        .await;
        let result = execute(
            f.path(),
            &server.url,
            p.proposal_id,
            "restore-ironwood",
            SecretVec::new(f.seed.expose_secret().to_vec()),
        )
        .await
        .unwrap();
        assert_eq!(result.status, "broadcasted");
        let raw: Vec<u8> = conn
            .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
                r.get(0)
            })
            .unwrap();
        let tx =
            Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8).unwrap();
        let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
        zcash_client_backend::data_api::wallet::decrypt_and_store_transaction(
            &WalletNetwork::Regtest,
            &mut db,
            &tx,
            Some(BlockHeight::from_u32(height as u32)),
        )
        .unwrap();
        let write = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
        write
            .execute("DELETE FROM ext_vizor_bonsai_payments", [])
            .unwrap();
        write
            .execute(
                "UPDATE pq_transparent_accounts SET initial_scan_required=1",
                [],
            )
            .unwrap();
        assert!(history::rows(f.path(), &f.uuid).unwrap().is_empty());
        write
            .execute(
                "UPDATE pq_transparent_accounts SET initial_scan_required=0",
                [],
            )
            .unwrap();
        let storage_txid = hex::encode(tx.txid().as_ref());
        let info = history::rows(f.path(), &f.uuid)
            .unwrap()
            .into_iter()
            .find(|r| r.txid_hex == storage_txid)
            .unwrap();
        assert_eq!(info.display_pool, "quantum_safe");
        assert_eq!(info.display_amount, 300_000);
        assert_eq!(
            info.account_balance_delta,
            -(((if owned { 0 } else { 300_000 }) + p.fee_zatoshi) as i64)
        );
        assert_eq!(info.fee, p.fee_zatoshi);
        let detail = history::detail(f.path(), &f.uuid, &storage_txid)
            .unwrap()
            .unwrap();
        assert_eq!(detail.source_pool.as_deref(), Some("ironwood"));
        assert_eq!(detail.outputs[0].address.as_deref(), Some(address.as_str()));
        assert_eq!(detail.outputs[0].amount_zatoshi, 300_000);
        assert_eq!(detail.account_balance_delta, info.account_balance_delta);
        // An account contribution that no longer explains the public value must
        // not be promoted to a complete recovered payment.
        write.execute("UPDATE ironwood_received_notes SET value=value-1 WHERE id IN (SELECT ironwood_received_note_id FROM ironwood_received_note_spends)",[]).unwrap();
        assert!(history::rows(f.path(), &f.uuid).unwrap().is_empty());
    }
}

#[test]
fn transparent_conversion_excludes_pq_funds_and_cancel_releases_legacy_inputs() {
    let f = Fixture::new();
    f.add_legacy(2_000_000);
    let (p, amount, to) =
        conversion::propose(f.path(), &f.uuid, "convert-legacy", "transparent").unwrap();
    assert_eq!(amount + p.fee_zatoshi, 2_000_000);
    assert!(to.starts_with("turegtest1"));
    let request = REQUESTS
        .lock()
        .unwrap()
        .get(&p.proposal_id)
        .unwrap()
        .clone();
    assert!(request.pq_keys.is_empty());
    assert_eq!(request.legacy.len(), 1);
    assert!(request.change_index.is_none());
    assert_eq!(balance(f.path(), &f.uuid).unwrap().unwrap().1, 1_000_000);
    assert!(conversion::propose(f.path(), &f.uuid, "cannot-double-spend", "transparent").is_err());
    super::super::super::pczt::discard_proposal(p.proposal_id, "convert-legacy").unwrap();
    let (retry, _, _) =
        conversion::propose(f.path(), &f.uuid, "legacy-retry", "transparent").unwrap();
    super::super::super::pczt::discard_proposal(retry.proposal_id, "legacy-retry").unwrap();
}

#[test]
fn ironwood_conversion_excludes_legacy_and_uses_an_owned_pq_receiver() {
    let f = ironwood_fixture();
    f.add_legacy(2_000_000);
    let (p, amount, to) =
        conversion::propose(f.path(), &f.uuid, "convert-ironwood", "ironwood").unwrap();
    assert_eq!(amount + p.fee_zatoshi, 1_000_000);
    let request = REQUESTS
        .lock()
        .unwrap()
        .get(&p.proposal_id)
        .unwrap()
        .clone();
    assert!(request.pq_keys.is_empty());
    assert!(request.legacy.is_empty());
    let row = history::rows(f.path(), &f.uuid).unwrap();
    // Unsigned proposals do not appear as completed Activity.
    assert!(row.is_empty());
    let conn = open_readonly_conn(f.path()).unwrap();
    let (owned, source): (bool, String) = conn
        .query_row(
            "SELECT recipient_owned,source_pool FROM ext_vizor_bonsai_payments",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert!(owned);
    assert_eq!(source, "ironwood");
    assert!(to.starts_with("turegtest1"));
    super::super::super::pczt::discard_proposal(p.proposal_id, "convert-ironwood").unwrap();
    assert_eq!(
        shielded::quote(f.path(), &f.uuid, &to, None).unwrap().0 + p.fee_zatoshi,
        1_000_000
    );
}

#[test]
fn unavailable_source_never_borrows_or_issues_a_conversion_receiver() {
    let f = Fixture::new();
    let conn = open_readonly_conn(f.path()).unwrap();
    let before: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM pq_transparent_keys WHERE scope=0 AND issued=1",
            [],
            |r| r.get(0),
        )
        .unwrap();
    for source in ["transparent", "ironwood", "mixed", "invalid"] {
        assert!(conversion::propose(f.path(), &f.uuid, "no-source", source).is_err());
    }
    let after: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM pq_transparent_keys WHERE scope=0 AND issued=1",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(before, after);
    assert_eq!(balance(f.path(), &f.uuid).unwrap().unwrap().1, 1_000_000);
}

#[tokio::test(flavor = "multi_thread")]
async fn restored_self_shield_receipt_preserves_internal_ironwood_output() {
    let f = Fixture::new();
    let (p, amount, to) =
        conversion::propose(f.path(), &f.uuid, "restore-shield-output", "quantum_safe").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "restore-shield-output",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let raw: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    let tx = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8).unwrap();
    let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    zcash_client_backend::data_api::wallet::decrypt_and_store_transaction(
        &WalletNetwork::Regtest,
        &mut db,
        &tx,
        Some(20.into()),
    )
    .unwrap();
    conn.execute(
        "UPDATE pq_transparent_receipts SET spent_by=?1",
        [tx.txid().as_ref()],
    )
    .unwrap();
    conn.execute("DELETE FROM ext_vizor_bonsai_payments", [])
        .unwrap();
    let detail = history::detail(f.path(), &f.uuid, &hex::encode(tx.txid().as_ref()))
        .unwrap()
        .unwrap();
    assert_eq!(detail.source_pool.as_deref(), Some("quantum_safe"));
    assert_eq!(detail.outputs.len(), 1);
    assert_eq!(detail.outputs[0].amount_zatoshi, amount);
    assert_eq!(detail.outputs[0].address.as_deref(), Some(to.as_str()));
    assert_eq!(detail.account_balance_delta, -(p.fee_zatoshi as i64));
    assert_eq!(detail.network_fee, Some(p.fee_zatoshi));
    assert!(detail.details_complete);
    assert!(!detail.provisional);
    let rows = history::rows(f.path(), &f.uuid).unwrap();
    let row = rows.iter().find(|r| r.txid_hex == detail.txid_hex).unwrap();
    assert_eq!(row.tx_kind, "shielded");
    assert!(row.details_complete);
    assert!(!row.provisional);
    assert_eq!(row.display_amount, amount);
    // Missing ownership evidence must never promote an unexplained movement.
    conn.execute("UPDATE pq_transparent_receipts SET spent_by=NULL", [])
        .unwrap();
    assert!(history::detail(f.path(), &f.uuid, &detail.txid_hex)
        .unwrap()
        .is_none());
}

/// Makes the fixture's account a Keystone account of the same seed.
#[cfg(feature = "bonsai-hardware")]
fn keystone_account(path: &str) {
    rusqlite::Connection::open(path)
        .unwrap()
        .execute(
            "UPDATE accounts SET key_source=?1",
            [keys::KEY_SOURCE_KEYSTONE],
        )
        .unwrap();
}

/// Signs a Keystone request as the firmware's `app_zcash_bonsai` crate does: it decodes the
/// request with no bytes left over, then signs the account's Ironwood spends and each PQ
/// input with the key the request names. The signers refuse an unfinalized PCZT.
#[cfg(feature = "bonsai-hardware")]
fn keystone_device(request: &[u8], seed: &SecretVec<u8>) -> Vec<u8> {
    use serde::Deserialize;
    use zakura_pq_keys::{PqKeyOrigin, PqKeyScope};
    #[derive(Deserialize, PartialEq, Debug)]
    enum Network {
        Main,
        Test,
        Regtest,
    }
    #[derive(Deserialize)]
    struct Request {
        envelope: Vec<u8>,
        network: Network,
        seed_fingerprint: [u8; 32],
        account: u32,
        legacy_keys: Vec<(bool, u32)>,
        pq_keys: Vec<u32>,
    }
    assert!(request.len() <= 32 * 1024 - 8);
    let (r, rest) =
        postcard::take_from_bytes::<Request>(request.strip_prefix(b"ZBRQ\x01").unwrap()).unwrap();
    assert!(rest.is_empty());
    assert_eq!(r.network, Network::Regtest);
    assert_eq!(
        Some(r.seed_fingerprint),
        zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret()).map(|f| f.to_bytes())
    );
    assert!(r.legacy_keys.is_empty());
    let account = zip32::AccountId::try_from(r.account).unwrap();
    let mut pczt = Pczt::parse_on_device(&r.envelope, NetworkType::Regtest).unwrap();
    let usk = UnifiedSpendingKey::from_seed(&WalletNetwork::Regtest, seed.expose_secret(), account)
        .unwrap();
    pczt.sign_ironwood(&orchard::keys::SpendAuthorizingKey::from(usk.orchard()))
        .unwrap();
    let mut signer = SeedPqSigner::new(seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    pczt.sign_bonsai(|request| {
        let origin = PqKeyOrigin {
            network: NetworkType::Regtest,
            account,
            policy: PqKeyPolicy::first_slice(),
            scope: PqKeyScope::External,
            index: PqKeyIndex::new(r.pq_keys[request.pq_input()]).unwrap(),
        };
        let signature = signer.sign(&[PqSignRequest {
            origin,
            message: request.digest().to_vec(),
            ctx: request.signing_context().into(),
        }])?;
        Ok::<_, zakura_pq_keys::PqSignerError>(Some(signature.into_iter().next().unwrap().0))
    })
    .unwrap();
    pczt.serialize()
}

/// The fixture account's first external Ironwood address.
#[cfg(feature = "bonsai-hardware")]
fn own_ironwood_address(f: &Fixture) -> String {
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let address = shielded::fvk(&db, id)
        .unwrap()
        .address_at(0u32, orchard::keys::Scope::External);
    zcash_keys::address::UnifiedAddress::from_receivers(Some(address), None, None, None, None)
        .unwrap()
        .to_zcash_address(NetworkType::Regtest)
        .to_string()
}

/// The stored payment of the fixture's only proposal.
#[cfg(feature = "bonsai-hardware")]
fn stored_payment(path: &str) -> Transaction {
    let raw: Vec<u8> = open_readonly_conn(path)
        .unwrap()
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8).unwrap()
}

/// A Keystone signs the Ironwood spend that pays a Quantum-Safe recipient. Vizor proves
/// the reply and broadcasts it.
#[cfg(feature = "bonsai-hardware")]
#[tokio::test(flavor = "multi_thread")]
async fn keystone_pays_a_quantum_safe_recipient_from_ironwood() {
    let f = ironwood_fixture();
    keystone_account(f.path());
    let (height, hash): (u64, [u8; 32]) = open_readonly_conn(f.path())
        .unwrap()
        .query_row(
            "SELECT height,hash FROM blocks ORDER BY height DESC LIMIT 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    let p = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "keystone-out").unwrap();
    let request = keystone::sign_request(f.path(), p.proposal_id, "keystone-out")
        .unwrap()
        .unwrap();
    let server =
        crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_at_tip(height, hash)
            .await;
    let result = keystone::finish(
        f.path(),
        &server.url,
        p.proposal_id,
        "keystone-out",
        keystone_device(&request, &f.seed),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    let tx = stored_payment(f.path());
    assert!(tx.ironwood_bundle().is_some());
    assert_eq!(tx.pq_parts().unwrap().outputs().len(), 1);
}

/// A Keystone signs the Quantum-Safe coin that pays an Ironwood receiver, with change
/// back to the coin's key. Vizor proves the reply and broadcasts it.
#[cfg(feature = "bonsai-hardware")]
#[tokio::test(flavor = "multi_thread")]
async fn keystone_shields_quantum_safe_coins_into_ironwood() {
    let f = Fixture::new();
    keystone_account(f.path());
    let p = propose(
        f.path(),
        &f.uuid,
        &own_ironwood_address(&f),
        500_000,
        "keystone-in",
    )
    .unwrap();
    let request = keystone::sign_request(f.path(), p.proposal_id, "keystone-in")
        .unwrap()
        .unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let result = keystone::finish(
        f.path(),
        &server.url,
        p.proposal_id,
        "keystone-in",
        keystone_device(&request, &f.seed),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    let tx = stored_payment(f.path());
    assert!(tx.ironwood_bundle().is_some());
    assert_eq!(tx.pq_parts().unwrap().inputs().len(), 1);
    assert_eq!(tx.pq_parts().unwrap().outputs().len(), 1);
}

/// A Keystone's reply also carries the Ironwood action's signature, so it shields seven
/// Quantum-Safe coins at once, one fewer than it pays to a Quantum-Safe recipient.
#[cfg(feature = "bonsai-hardware")]
#[test]
fn keystone_shields_seven_quantum_safe_coins_but_not_eight() {
    let f = Fixture::new();
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let to = shielded::destination(&db, id, &own_ironwood_address(&f), 21.into()).unwrap();
    let rule = FeeRule::non_standard(
        Zatoshis::from_u64(crate::wallet::fees::marginal_fee(
            &WalletNetwork::Regtest,
            21.into(),
        ))
        .unwrap(),
        2,
        150,
        34,
    )
    .unwrap();
    let coins = pq_coins(8);
    let quote = |count: usize| {
        payment::propose(
            &WalletNetwork::Regtest,
            21.into(),
            &coins[..count],
            &to,
            PaymentAmount::Max,
            None,
            &rule,
        )
        .unwrap()
        .pczt
    };
    assert!(keystone::signs(&quote(7), true));
    assert!(!keystone::signs(&quote(8), false));
}

/// A Keystone request fits 14 Ironwood notes in the firmware's 32 KiB scan budget. Max
/// spends the 14 largest, and an amount that needs more is refused before review.
#[cfg(feature = "bonsai-hardware")]
#[test]
fn keystone_spends_fourteen_ironwood_notes_but_not_fifteen() {
    let f = ironwood_fixture_with(15);
    keystone_account(f.path());
    let (amount, fee) = shielded::quote(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!(amount + fee, 14_000_000);
    assert_eq!(
        shielded::quote(f.path(), &f.uuid, &f.address, Some(14_500_000)),
        Err(shielded::KEYSTONE_NOTE_LIMIT.into())
    );
    let p = shielded::propose(f.path(), &f.uuid, &f.address, amount, "keystone-max").unwrap();
    let request = keystone::sign_request(f.path(), p.proposal_id, "keystone-max")
        .unwrap()
        .unwrap();
    keystone_device(&request, &f.seed);
}
