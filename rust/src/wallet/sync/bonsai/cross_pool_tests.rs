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

/// Funds the account with `notes` Ironwood notes of 1,000,000 zatoshis each.
fn ironwood_fixture(notes: usize) -> Fixture {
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
fn ledger_ironwood_vault_max_caps_a_quotable_deposit() {
    let f = ironwood_fixture(33);
    let (full, full_fee) = quote_vault_max(f.path(), &f.uuid, &f.address, "ironwood").unwrap();
    assert_eq!(full + full_fee, 33_000_000);
    rusqlite::Connection::open(f.path())
        .unwrap()
        .execute(
            "UPDATE accounts SET key_source=?1",
            [keys::KEY_SOURCE_LEDGER],
        )
        .unwrap();
    let capped = quote_vault_max(f.path(), &f.uuid, &f.address, "ironwood").unwrap_err();
    let (amount, fee) = shielded::quote(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!(amount + fee, 32_000_000);
    let failure = shielded::quote(f.path(), &f.uuid, &f.address, Some(full)).unwrap_err();
    assert_eq!(capped.code, failure.code);
    assert_eq!(
        failure.code,
        Some(FailureCode::QuantumSafeSignerLimit(SignerLimit {
            device: "Ledger",
            coins: 32,
            needed: 33,
            sendable_zatoshi: amount,
        }))
    );
    let Err(refused) = shielded::propose(f.path(), &f.uuid, &f.address, full, "oversize") else {
        panic!("Oversized proposal accepted")
    };
    assert_eq!(refused, failure);
    // A failed attempt must release every note before Max can be quoted again.
    assert_eq!(
        shielded::quote(f.path(), &f.uuid, &f.address, Some(amount)).unwrap(),
        (amount, fee)
    );
}

#[cfg(feature = "bonsai-hardware")]
#[test]
fn oversized_ironwood_vault_preview_offers_a_signable_deposit() {
    let notes = payment::MAX_IRONWOOD_PAYMENT_NOTES + 1;
    let f = ironwood_fixture(notes);
    let conn = rusqlite::Connection::open(f.path()).unwrap();
    for (source, device) in [
        (keys::KEY_SOURCE_LEDGER, "Ledger"),
        (keys::KEY_SOURCE_KEYSTONE, "Keystone"),
    ] {
        conn.execute("UPDATE accounts SET key_source=?1", [source])
            .unwrap();
        let failure = quote_vault_max(f.path(), &f.uuid, &f.address, "ironwood").unwrap_err();
        let Some(FailureCode::QuantumSafeSignerLimit(limit)) = failure.code else {
            panic!("Missing {device} suggestion: {failure:?}");
        };
        assert_eq!(limit.device, device);
        assert_eq!(limit.needed as usize, notes);
        let (amount, fee) = shielded::quote(f.path(), &f.uuid, &f.address, None).unwrap();
        assert_eq!(limit.sendable_zatoshi, amount);
        assert_eq!(amount + fee, u64::from(limit.coins) * 1_000_000);
        assert_eq!(
            shielded::quote(f.path(), &f.uuid, &f.address, Some(amount)).unwrap(),
            (amount, fee)
        );
    }
}

#[cfg(feature = "bonsai-hardware")]
#[test]
fn ledger_ironwood_quotes_do_not_require_current_pq_discovery() {
    let f = ironwood_fixture(1);
    let conn = rusqlite::Connection::open(f.path()).unwrap();
    conn.execute(
        "UPDATE accounts SET key_source=?1",
        [keys::KEY_SOURCE_LEDGER],
    )
    .unwrap();
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_hash=?1",
        [[9u8; 32].as_slice()],
    )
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
    assert!(error.message.contains("Sync Quantum-Safe funds"), "{error}");
}

#[cfg(feature = "bonsai-hardware")]
#[tokio::test(flavor = "multi_thread")]
async fn ledger_independent_ironwood_funding() {
    let f = ironwood_fixture(1);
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
    check_transparent_funding("test").await;
}

#[cfg(feature = "bonsai-hardware")]
#[tokio::test(flavor = "multi_thread")]
async fn ledger_ble_transparent_deposit_with_remainder() {
    check_transparent_funding("ble-test").await;
}

#[cfg(feature = "bonsai-hardware")]
async fn check_transparent_funding(version: &str) {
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
        version.into(),
        Box::new(|_| {}),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    ledger::tests::assert_internal_change(&f, internal_change_index(&r).index());
    assert_eq!(server.peers_for("/SendTransaction").len(), 1);
}

#[test]
fn shielded_only_max_and_proposal_use_ironwood_without_legacy() {
    use crate::api::sync::{estimate_fee, estimate_send_max, propose_send};
    use zcash_keys::address::Address;

    let f = ironwood_fixture(1);
    f.add_legacy(2_000_000);
    let to = Address::Transparent(transparent::address::TransparentAddress::PublicKeyHash(
        [7; 20],
    ))
    .to_zcash_address(&WalletNetwork::Regtest)
    .to_string();
    let policy = || Some("shielded_only".to_string());
    let max = estimate_send_max(
        f.path().into(),
        "regtest".into(),
        f.uuid.clone(),
        to.clone(),
        None,
        policy(),
    )
    .unwrap();
    assert_eq!(max.amount_zatoshi + max.fee_zatoshi, 1_000_000);

    let fee = estimate_fee(
        f.path().into(),
        "regtest".into(),
        f.uuid.clone(),
        to.clone(),
        100_000,
        None,
        policy(),
    )
    .unwrap();
    let propose = || {
        propose_send(
            f.path().into(),
            "regtest".into(),
            f.uuid.clone(),
            "service".into(),
            to.clone(),
            100_000,
            None,
            policy(),
            None,
        )
    };
    let first = propose().unwrap();
    assert_eq!(first.fee_zatoshi, fee);
    // The reviewed note is locked. The remaining public funds cannot replace it.
    let error = propose().err().expect("reserved note must not be replaced");
    assert!(error.message.contains("Insufficient balance"), "{error:?}");
    super::super::super::pczt::discard_proposal(first.proposal_id, "service").unwrap();
}

#[test]
fn ironwood_quotes_skip_stale_pq_discovery_but_review_requires_it() {
    let f = ironwood_fixture(1);
    let quote = |amount| shielded::quote(f.path(), &f.uuid, &f.address, amount).unwrap();
    let exact = quote(Some(300_000));
    let max = quote(None);
    let conn = rusqlite::Connection::open(f.path()).unwrap();
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_hash=?1",
        [[9u8; 32].as_slice()],
    )
    .unwrap();
    assert_eq!(quote(Some(300_000)), exact);
    assert_eq!(quote(None), max);
    let Err(e) = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "stale-index") else {
        panic!("Proposal must still require complete PQ discovery");
    };
    assert_eq!(e, SYNC_REQUIRED.into());
    assert!(super::quote(f.path(), &f.uuid, &f.address, None).is_err());
}

#[test]
fn ironwood_quote_is_read_only_and_review_locks_real_notes_until_cancel() {
    let f = ironwood_fixture(1);
    let conn = open_readonly_conn(f.path()).unwrap();
    let before = std::fs::read(f.path()).unwrap();
    let exact = shielded::quote(f.path(), &f.uuid, &f.address, Some(300_000)).unwrap();
    let max = shielded::quote(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!(max.0 + max.1, 1_000_000);
    assert_eq!(std::fs::read(f.path()).unwrap(), before);
    let p = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "ironwood-review").unwrap();
    let balance =
        crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone()).unwrap();
    assert_eq!(balance.ironwood_locked, 1_000_000);
    assert_eq!(balance.spendable, 0);
    assert_eq!(
        balance
            .vault_home
            .map_or(Some(balance.ironwood), |v| v.ironwood),
        Some(1_000_000)
    );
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
fn vault_review_keeps_unselected_notes_spendable_and_both_notes_in_home() {
    let f = ironwood_fixture(2);
    let read = || {
        crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone()).unwrap()
    };
    let p = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "two-notes").unwrap();
    let reserved = read();
    assert_eq!(reserved.spendable, 1_000_000);
    assert_eq!(reserved.ironwood_locked, 1_000_000);
    assert_eq!(
        reserved
            .vault_home
            .map_or(Some(reserved.ironwood), |v| v.ironwood),
        Some(2_000_000)
    );
    super::super::super::pczt::discard_proposal(p.proposal_id, "two-notes").unwrap();
    let released = read();
    assert_eq!(released.spendable, 2_000_000);
    assert_eq!(
        released
            .vault_home
            .map_or(Some(released.ironwood), |v| v.ironwood),
        Some(2_000_000)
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
    let f = ironwood_fixture(1);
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
    let balance =
        crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone()).unwrap();
    assert_eq!(balance.spendable, 0);
    let home = balance.vault_home.unwrap();
    assert_eq!(home.ironwood, Some(1_000_000));
    assert_eq!(home.quantum_safe, Some(0));
    assert_eq!(home.quantum_safe_confirming, None);
    // A successful retry credits the Vault only until expiry without mining.
    let write = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let proposal = conn
        .query_row(
            "SELECT proposal_id FROM ext_vizor_bonsai_payments",
            [],
            |row| row.get(0),
        )
        .unwrap();
    mark_submitted(&write, proposal).unwrap();
    let read = || {
        crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone())
            .unwrap()
            .vault_home
            .unwrap()
    };
    assert_eq!(read().quantum_safe_confirming, Some(300_000));
    write
        .execute(
            "UPDATE ext_vizor_bonsai_payments SET expiry_height=?1",
            [height],
        )
        .unwrap();
    assert_eq!(read().quantum_safe, Some(0));
    assert_eq!(read().ironwood, Some(1_000_000));
    assert!(shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "double-spend").is_err());
}

#[tokio::test(flavor = "multi_thread")]
async fn recovered_ironwood_payment_retains_public_recipient_and_exact_account_delta() {
    for (owned, unfamiliar) in [(false, false), (true, false), (true, true)] {
        let f = ironwood_fixture(1);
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
        let payment = if unfamiliar {
            unfamiliar_payment_branch(height.try_into().unwrap())
        } else {
            zcash_protocol::consensus::BranchId::Nu8.into()
        };
        *server.pq_branch.lock().unwrap() = payment.branch().raw();
        let p = tokio::task::block_in_place(|| {
            propose_for_pool(
                f.path(),
                &f.uuid,
                &address,
                300_000,
                "restore-ironwood",
                "ironwood",
                Some(&server.url),
            )
        })
        .unwrap();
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
        if owned {
            let balance =
                crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone())
                    .unwrap();
            let home = balance.vault_home.unwrap();
            assert_eq!(home.ironwood, Some(700_000 - p.fee_zatoshi));
            assert_eq!(home.quantum_safe, Some(300_000));
            assert_eq!(home.quantum_safe_confirming, Some(300_000));
            assert_eq!(balance.quantum_safe_spendable, Some(0));
        }
        let raw: Vec<u8> = conn
            .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
                r.get(0)
            })
            .unwrap();
        let tx = Transaction::read_for_branch(raw.as_slice(), payment.branch()).unwrap();
        let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
        zcash_client_backend::data_api::wallet::decrypt_and_store_transaction(
            &WalletNetwork::Regtest,
            &mut db,
            &tx,
            Some(BlockHeight::from_u32(height as u32)),
        )
        .unwrap();
        let write = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
        let read = || {
            crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone())
                .unwrap()
        };
        if owned {
            let partial = read();
            let home = partial.vault_home.unwrap();
            assert_eq!(home.ironwood, Some(700_000 - p.fee_zatoshi));
            assert_eq!(home.quantum_safe_confirming, Some(300_000));
            let account = keys::parse_account_uuid(&f.uuid).unwrap();
            write.execute("INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES(?1,?2,?3)",params![tx.txid().as_ref(),height,raw]).unwrap();
            write.execute("INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat)
            SELECT ?2,0,id,0,0,300000 FROM accounts WHERE uuid=?1",params![account.expose_uuid(),tx.txid().as_ref()]).unwrap();
            let indexed = read();
            let rows = indexed.vault_home.unwrap();
            assert_eq!(rows.ironwood, Some(700_000 - p.fee_zatoshi));
            assert_eq!(rows.quantum_safe, Some(300_000));
            assert_eq!(indexed.quantum_safe_spendable, Some(0));
            assert_eq!(rows.quantum_safe_confirming, Some(300_000));
            // Rewind the PQ index before testing recovery without local history.
            write
                .execute(
                    "DELETE FROM pq_transparent_receipts WHERE txid=?1",
                    [tx.txid().as_ref()],
                )
                .unwrap();
            write
                .execute(
                    "DELETE FROM pq_transparent_transactions WHERE txid=?1",
                    [tx.txid().as_ref()],
                )
                .unwrap();
            let rewound = read().vault_home.unwrap();
            assert_eq!(rewound.ironwood, Some(700_000 - p.fee_zatoshi));
            assert_eq!(rewound.quantum_safe, Some(300_000));
        } else {
            assert!(read().vault_home.is_none());
        }
        write
            .execute("DELETE FROM ext_vizor_bonsai_payments", [])
            .unwrap();
        // Recovery must still recognize owned and external outputs after settlement.
        write
            .execute("UPDATE pq_transparent_keys SET settled=1", [])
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
        assert_eq!(info.tx_kind, if owned { "vault_deposit" } else { "sent" });
        assert_eq!(
            info.activity_pool.as_deref(),
            Some(if owned { "ironwood" } else { "quantum_safe" })
        );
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
fn concurrent_commits_invalidate_home_rows_but_keep_live_vault_funds() {
    let f = Fixture::new();
    f.add_legacy(2_000_000);
    let (p, _, _) = conversion::propose(f.path(), &f.uuid, "read-retry", "transparent").unwrap();
    let writer = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    writer
        .execute("CREATE TABLE read_retry_test (attempt INTEGER)", [])
        .unwrap();
    let mut attempts = 0;
    let (_, _, quantum, home) =
        holdings::read_checked(f.path(), WalletNetwork::Regtest, &f.uuid, |inspection| {
            attempts += 1;
            writer
                .execute("INSERT INTO read_retry_test VALUES (?1)", [attempts])
                .unwrap();
            inspection.still_current().map_err(error)
        })
        .unwrap();
    assert_eq!(attempts, 2);
    assert_eq!(quantum, Some((1_000_000, 1_000_000)));
    let rows = home.unwrap();
    assert_eq!(
        (rows.ironwood, rows.transparent, rows.quantum_safe),
        (None, None, None)
    );
    super::super::super::pczt::discard_proposal(p.proposal_id, "read-retry").unwrap();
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
    let balance =
        crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone()).unwrap();
    let rows = balance.vault_home.unwrap();
    assert_eq!(rows.transparent, Some(2_000_000));
    assert_eq!(rows.quantum_safe, Some(1_000_000));
    assert!(conversion::propose(f.path(), &f.uuid, "cannot-double-spend", "transparent").is_err());
    super::super::super::pczt::discard_proposal(p.proposal_id, "convert-legacy").unwrap();
    let (retry, _, _) =
        conversion::propose(f.path(), &f.uuid, "legacy-retry", "transparent").unwrap();
    super::super::super::pczt::discard_proposal(retry.proposal_id, "legacy-retry").unwrap();
}

#[test]
fn ironwood_conversion_excludes_legacy_and_uses_an_owned_pq_receiver() {
    let f = ironwood_fixture(1);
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
    assert_eq!(row.tx_kind, "vault_withdrawal");
    assert_eq!(row.activity_pool.as_deref(), Some("ironwood"));
    assert_eq!(detail.tx_kind, row.tx_kind);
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

#[tokio::test(flavor = "multi_thread")]
async fn vault_withdrawals_with_change_survive_loss_of_local_payment_metadata() {
    use zcash_client_backend::wallet::WalletTransparentOutput;
    use zcash_keys::address::Address;
    for (pool, unfamiliar) in [
        ("transparent", false),
        ("ironwood", false),
        ("transparent", true),
        ("ironwood", true),
    ] {
        let f = Fixture::new();
        let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
        let id = keys::parse_account_uuid(&f.uuid).unwrap();
        let to = if pool == "transparent" {
            let receiver = *db
                .get_transparent_receivers(id, true, false)
                .unwrap()
                .keys()
                .next()
                .unwrap();
            Address::Transparent(receiver)
                .to_zcash_address(&WalletNetwork::Regtest)
                .to_string()
        } else {
            let address = shielded::fvk(&db, id)
                .unwrap()
                .address_at(0u32, orchard::keys::Scope::External);
            zcash_keys::address::UnifiedAddress::from_receivers(
                Some(address),
                None,
                None,
                None,
                None,
            )
            .unwrap()
            .to_zcash_address(NetworkType::Regtest)
            .to_string()
        };
        let payment = if unfamiliar {
            unfamiliar_payment_branch(20)
        } else {
            zcash_protocol::consensus::BranchId::Nu8.into()
        };
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
        *server.pq_branch.lock().unwrap() = payment.branch().raw();
        let proposal = tokio::task::block_in_place(|| {
            propose_for_pool(
                f.path(),
                &f.uuid,
                &to,
                200_000,
                "partial",
                "quantum_safe_only",
                Some(&server.url),
            )
        })
        .unwrap();
        execute(
            f.path(),
            &server.url,
            proposal.proposal_id,
            "partial",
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
        let tx = Transaction::read_for_branch(raw.as_slice(), payment.branch()).unwrap();
        let txid = hex::encode(tx.txid().as_ref());
        assert_eq!(tx.pq_parts().unwrap().outputs().len(), 1);
        let check = || {
            let rows = history::rows(f.path(), &f.uuid).unwrap();
            let row = rows.iter().find(|r| r.txid_hex == txid).unwrap();
            assert_eq!(row.tx_kind, "vault_withdrawal", "{pool}");
            assert_eq!(row.display_pool, pool);
            assert_eq!(row.display_amount, 200_000);
            assert_eq!(row.account_balance_delta, -(proposal.fee_zatoshi as i64));
            let detail = history::detail(f.path(), &f.uuid, &txid).unwrap().unwrap();
            assert_eq!(detail.source_pool.as_deref(), Some("quantum_safe"));
            assert_eq!(detail.outputs.len(), 1);
            assert_eq!(detail.outputs[0].amount_zatoshi, 200_000);
            assert_eq!(detail.outputs[0].pool, pool);
        };
        check();
        zcash_client_backend::data_api::wallet::decrypt_and_store_transaction(
            &WalletNetwork::Regtest,
            &mut db,
            &tx,
            Some(20.into()),
        )
        .unwrap();
        if pool == "transparent" {
            let output = tx.transparent_bundle().unwrap().vout[0].clone();
            let coin = WalletTransparentOutput::from_parts(
                OutPoint::new(*tx.txid().as_ref(), 0),
                output,
                Some(20.into()),
                None,
                None,
                None,
            )
            .unwrap();
            db.put_received_transparent_utxo(&coin).unwrap();
        }
        // The ordinary destination has arrived, but the PQ input is still
        // reserved and its change has not been indexed yet.
        let home = || {
            crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone())
                .unwrap()
        };
        let credited = home();
        assert_eq!(credited.quantum_safe_total, Some(1_000_000), "{pool}");
        assert_eq!(credited.total, 200_000, "{pool}");
        let check_rows = |balance: crate::api::sync::WalletBalance, ordinary, pq| {
            let rows = balance.vault_home.unwrap();
            assert_eq!(
                if pool == "transparent" {
                    rows.transparent
                } else {
                    rows.ironwood
                },
                Some(ordinary),
                "{pool}"
            );
            assert_eq!(rows.quantum_safe, Some(pq), "{pool}");
        };
        check_rows(credited, 0, 1_000_000);
        conn.execute(
            "UPDATE pq_transparent_receipts SET spent_by=?1",
            [tx.txid().as_ref()],
        )
        .unwrap();
        check_rows(home(), 0, 1_000_000);
        let change = tx.pq_parts().unwrap().outputs()[0].value().into_u64();
        conn.execute(
            "INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES(?1,20,?2)",
            params![tx.txid().as_ref(), raw],
        )
        .unwrap();
        conn.execute("INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat)
            SELECT ?2,0,id,0,0,?3 FROM accounts WHERE uuid=?1",
            params![id.expose_uuid(),tx.txid().as_ref(),change]).unwrap();
        assert_eq!(change, 800_000 - proposal.fee_zatoshi);
        check_rows(home(), 200_000, change);
        conn.execute("DELETE FROM ext_vizor_bonsai_payments", [])
            .unwrap();
        check();
    }
}

#[cfg(feature = "bonsai-hardware")]
mod keystone_payments {
    use super::*;
    use crate::wallet::sync_engine::test_lwd::CapturingLwd;
    use zakura_pq_keys::{PqKeyOrigin, PqKeyScope};

    /// Uses the fixture seed as the device seed.
    fn as_keystone(f: Fixture) -> Fixture {
        rusqlite::Connection::open(f.path())
            .unwrap()
            .execute(
                "UPDATE accounts SET key_source=?1",
                [keys::KEY_SOURCE_KEYSTONE],
            )
            .unwrap();
        f
    }

    /// Signs the request on the host. Only this stand-in accepts the fixture's Regtest network.
    fn sign(
        request: &[u8],
        seed: &SecretVec<u8>,
        branch: zcash_primitives::transaction::TransactionBranch,
    ) -> Vec<u8> {
        #[derive(serde::Deserialize)]
        struct Request {
            envelope: Vec<u8>,
            network: u8,
            seed_fingerprint: [u8; 32],
            account: u32,
            legacy_keys: Vec<(bool, u32)>,
            pq_keys: Vec<u32>,
        }
        let (r, rest) =
            postcard::take_from_bytes::<Request>(request.strip_prefix(b"ZBRQ\x01").unwrap())
                .unwrap();
        assert!(rest.is_empty());
        assert_eq!(r.network, 2);
        assert_eq!(
            r.seed_fingerprint,
            zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
                .unwrap()
                .to_bytes()
        );
        let account = zip32::AccountId::try_from(r.account).unwrap();
        let mut pczt = Pczt::parse_on_device_with_branch(&r.envelope, NetworkType::Regtest, |id| {
            (id == branch.raw()).then_some(branch)
        })
        .unwrap();
        assert_eq!(r.legacy_keys.len(), pczt.transparent().inputs().len());
        assert_eq!(r.pq_keys.len(), pczt.pq_transparent().inputs().len());
        let usk =
            UnifiedSpendingKey::from_seed(&WalletNetwork::Regtest, seed.expose_secret(), account)
                .unwrap();
        pczt.sign_ironwood(&orchard::keys::SpendAuthorizingKey::from(usk.orchard()))
            .unwrap();
        for (i, (internal, index)) in r.legacy_keys.into_iter().enumerate() {
            let scope = if internal {
                TransparentKeyScope::INTERNAL
            } else {
                TransparentKeyScope::EXTERNAL
            };
            let key = usk
                .transparent()
                .derive_secret_key(scope, NonHardenedChildIndex::from_index(index).unwrap())
                .unwrap();
            pczt.sign_legacy(i, &key).unwrap();
        }
        let mut signer = SeedPqSigner::new(seed, &WalletNetwork::Regtest, 21.into()).unwrap();
        pczt.sign_bonsai(|request| {
            let origin = PqKeyOrigin {
                network: NetworkType::Regtest,
                account,
                policy: PqKeyPolicy::first_slice(),
                scope: PqKeyScope::External,
                index: PqKeyIndex::new(r.pq_keys[request.pq_input()]).unwrap(),
            };
            let mut signature = signer.sign(&[PqSignRequest {
                origin,
                message: request.digest().to_vec(),
                ctx: request.signing_context().into(),
            }])?;
            Ok::<_, zakura_pq_keys::PqSignerError>(Some(signature.pop().unwrap().0))
        })
        .unwrap();
        pczt.serialize()
    }

    /// Completes one QR round and reads back the transaction accepted by the SDK.
    async fn broadcast(f: &Fixture, handle: u64, server: &CapturingLwd) -> Transaction {
        let request = keystone::sign_request(f.path(), &server.url, handle, "send", None)
            .await
            .unwrap()
            .unwrap();
        let branch = REQUESTS.lock().unwrap()[&handle].branch;
        let signed = sign(&request, &f.seed, branch);
        let result = keystone::finish(f.path(), &server.url, handle, "send", signed, None)
            .await
            .unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        assert_eq!(server.count("/SendTransaction"), 1);
        let raw: Vec<u8> = open_readonly_conn(f.path())
            .unwrap()
            .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
                r.get(0)
            })
            .unwrap();
        let tx = Transaction::read_for_branch(raw.as_slice(), branch).unwrap();
        assert!(tx.ironwood_bundle().is_some());
        tx
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn keystone_rechecks_the_branch_before_and_after_the_qr_round() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let f = as_keystone(ironwood_fixture(1));
        let tip = shielded::tip(f.path(), keys::parse_account_uuid(&f.uuid).unwrap()).unwrap();
        let server =
            CapturingLwd::start_for_bonsai_at_tip(tip.height, tip.hash.try_into().unwrap()).await;
        let branch = unfamiliar_payment_branch(tip.height.try_into().unwrap()).branch();
        *server.pq_branch.lock().unwrap() = branch.raw();
        let p = tokio::task::block_in_place(|| {
            propose_for_pool(
                f.path(),
                &f.uuid,
                &f.address,
                300_000,
                "send",
                "ironwood",
                Some(&server.url),
            )
        })
        .unwrap();
        let handle = p.proposal_id;
        assert!(keystone::signing_time(f.path(), handle, "send")
            .unwrap()
            .is_some());
        *server.pq_branch.lock().unwrap() = branch.raw() + 1;
        let refused = keystone::sign_request(f.path(), &server.url, handle, "send", None)
            .await
            .unwrap_err();
        assert_eq!(refused.code, Some(FailureCode::PaymentBranchChanged));
        *server.pq_branch.lock().unwrap() = branch.raw();
        let qr = keystone::sign_request(f.path(), &server.url, handle, "send", None)
            .await
            .unwrap()
            .unwrap();
        let signed = sign(&qr, &f.seed, branch);
        *server.pq_branch.lock().unwrap() = branch.raw() + 1;
        let refused = keystone::finish(f.path(), &server.url, handle, "send", signed, None)
            .await
            .err()
            .expect("the branch changed while the QR was in flight");
        assert_eq!(
            refused.message,
            "Payment branch changed. Review a new payment."
        );
        assert_eq!(server.count("/SendTransaction"), 0);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn keystone_vault_round_trips_the_rpc_branch_in_both_directions() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        for deposit in [true, false] {
            let f = as_keystone(if deposit {
                ironwood_fixture(1)
            } else {
                Fixture::new()
            });
            let (server, address, pool) = if deposit {
                let tip =
                    shielded::tip(f.path(), keys::parse_account_uuid(&f.uuid).unwrap()).unwrap();
                (
                    CapturingLwd::start_for_bonsai_at_tip(tip.height, tip.hash.try_into().unwrap())
                        .await,
                    f.address.clone(),
                    "ironwood",
                )
            } else {
                (
                    CapturingLwd::start_for_bonsai(20).await,
                    f.ironwood_address(),
                    "quantum_safe_only",
                )
            };
            *server.pq_branch.lock().unwrap() = 0x12345678;
            let p = tokio::task::block_in_place(|| {
                propose_for_pool(
                    f.path(),
                    &f.uuid,
                    &address,
                    300_000,
                    "send",
                    pool,
                    Some(&server.url),
                )
            })
            .unwrap();
            let tx = broadcast(&f, p.proposal_id, &server).await;
            assert_eq!(tx.transaction_branch().raw(), 0x12345678);
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn keystone_checks_expiry_before_releasing_the_qr() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let f = as_keystone(ironwood_fixture(1));
        let p = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "send").unwrap();
        let offline =
            keystone::sign_request(f.path(), "http://127.0.0.1:0", p.proposal_id, "send", None)
                .await;
        assert_eq!(
            offline.unwrap_err().code,
            Some(FailureCode::RetryAfterRecovery)
        );
        let server = CapturingLwd::start_for_bonsai(10_000).await;
        let result =
            keystone::sign_request(f.path(), &server.url, p.proposal_id, "send", None).await;
        assert_eq!(result.unwrap_err().code, Some(FailureCode::PaymentExpired));
        assert!(server.count("/GetLightdInfo") > 0);
        assert_eq!(server.count("/SendTransaction"), 0);
        assert!(REQUESTS.lock().unwrap()[&p.proposal_id].state == RequestState::Ready);
        discard(p.proposal_id, "send").unwrap();
    }

    /// The SDK accepts the device's Ironwood signature and Vizor's proof with change.
    #[tokio::test(flavor = "multi_thread")]
    async fn pays_a_quantum_safe_recipient_from_ironwood() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let f = as_keystone(ironwood_fixture(1));
        let tip = shielded::tip(f.path(), keys::parse_account_uuid(&f.uuid).unwrap()).unwrap();
        let server =
            CapturingLwd::start_for_bonsai_at_tip(tip.height, tip.hash.try_into().unwrap()).await;
        let p = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "send").unwrap();
        let tx = broadcast(&f, p.proposal_id, &server).await;
        assert_eq!(tx.pq_parts().unwrap().outputs().len(), 1);
    }

    /// A failed connection stores and sends nothing, so the device's signature
    /// can be sent again.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_failed_connection_keeps_the_signature() {
        let f = as_keystone(ironwood_fixture(1));
        let tip = shielded::tip(f.path(), keys::parse_account_uuid(&f.uuid).unwrap()).unwrap();
        let server =
            CapturingLwd::start_for_bonsai_at_tip(tip.height, tip.hash.try_into().unwrap()).await;
        let p = shielded::propose(f.path(), &f.uuid, &f.address, 300_000, "send").unwrap();
        let request = keystone::sign_request(f.path(), &server.url, p.proposal_id, "send", None)
            .await
            .unwrap()
            .unwrap();
        let branch = REQUESTS.lock().unwrap()[&p.proposal_id].branch;
        let signed = sign(&request, &f.seed, branch);
        let offline = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", offline.local_addr().unwrap());
        drop(offline);
        let Err(failure) =
            keystone::finish(f.path(), &url, p.proposal_id, "send", signed.clone(), None).await
        else {
            panic!("Sent without a connection")
        };
        assert_eq!(failure.code, Some(FailureCode::RetryAfterRecovery));
        let result = keystone::finish(f.path(), &server.url, p.proposal_id, "send", signed, None)
            .await
            .unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    }

    /// Public funding spends a PQ coin alone or with a legacy coin, with PQ change.
    #[tokio::test(flavor = "multi_thread")]
    async fn shields_public_coins_into_ironwood() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        for legacy in [false, true] {
            let f = as_keystone(Fixture::new());
            if legacy {
                f.add_legacy(2_000_000);
            }
            let amount = if legacy { 1_500_000 } else { 500_000 };
            let p = propose(f.path(), &f.uuid, &f.ironwood_address(), amount, "send").unwrap();
            let r = REQUESTS.lock().unwrap()[&p.proposal_id].clone();
            let server = serve_legacy_funding(&r).await;
            let tx = broadcast(&f, p.proposal_id, &server).await;
            assert_eq!(tx.transparent_bundle().is_some(), legacy);
            assert_eq!(tx.pq_parts().unwrap().inputs().len(), 1);
            assert_eq!(tx.pq_parts().unwrap().outputs().len(), 1);
        }
    }

    /// The reply still names the keys of the wallet's legacy outputs, and the wallet sends it:
    /// deposit change back at the input's address, then a Vault payment to its own t-address.
    #[tokio::test(flavor = "multi_thread")]
    async fn sends_a_reply_that_names_the_wallets_legacy_outputs() {
        use zcash_keys::encoding::AddressCodec;
        for deposit in [true, false] {
            let f = as_keystone(Fixture::new());
            let p = if deposit {
                f.add_legacy(500_000);
                propose_transparent(f.path(), &f.uuid, &f.address, 100_000, "send").unwrap()
            } else {
                let id = keys::parse_account_uuid(&f.uuid).unwrap();
                let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
                let own = db.get_transparent_receivers(id, false, false).unwrap();
                let own = own.keys().next().unwrap().encode(&WalletNetwork::Regtest);
                propose_pq(f.path(), &f.uuid, &own, 100_000, "send").unwrap()
            };
            let r = REQUESTS.lock().unwrap()[&p.proposal_id].clone();
            let server = serve_legacy_funding(&r).await;
            let request =
                keystone::sign_request(f.path(), &server.url, p.proposal_id, "send", None)
                    .await
                    .unwrap()
                    .unwrap();
            let branch = REQUESTS.lock().unwrap()[&p.proposal_id].branch;
            let signed = sign(&request, &f.seed, branch);
            let reply = Pczt::parse_on_device(&signed, NetworkType::Regtest).unwrap();
            let [output] = reply.transparent().outputs().as_slice() else {
                panic!("expected one legacy output");
            };
            assert_eq!(output.bip32_derivation().len(), 1);
            let result =
                keystone::finish(f.path(), &server.url, p.proposal_id, "send", signed, None)
                    .await
                    .unwrap();
            assert_eq!(result.status, "broadcasted", "{:?}", result.message);
            assert_eq!(server.count("/SendTransaction"), 1);
        }
    }

    /// A Vault payment to TEX takes two rounds: the Bonsai request for leg A, then
    /// the ordinary PCZT for leg B, built from the signed leg A.
    #[tokio::test(flavor = "multi_thread")]
    async fn pays_a_tex_address_in_two_rounds() {
        use zcash_address::ToAddress;
        let f = as_keystone(Fixture::new());
        let to = zcash_address::ZcashAddress::from_tex(NetworkType::Regtest, [5; 20]).to_string();
        let p = propose_pq(f.path(), &f.uuid, &to, 100_000, "send").unwrap();
        let server = CapturingLwd::start_for_bonsai(20).await;
        let request = keystone::sign_request(f.path(), &server.url, p.proposal_id, "send", None)
            .await
            .unwrap()
            .unwrap();
        let branch = REQUESTS.lock().unwrap()[&p.proposal_id].branch;
        let signed = sign(&request, &f.seed, branch);
        let payment =
            keystone::sign_request(f.path(), &server.url, p.proposal_id, "send", Some(&signed))
                .await
                .unwrap()
                .unwrap();
        // The device signs leg B with the account's first ephemeral key.
        let usk = UnifiedSpendingKey::from_seed(
            &WalletNetwork::Regtest,
            f.seed.expose_secret(),
            zip32::AccountId::ZERO,
        )
        .unwrap();
        let key = usk
            .transparent()
            .derive_secret_key(TransparentKeyScope::EPHEMERAL, NonHardenedChildIndex::ZERO)
            .unwrap();
        let mut signer =
            ::pczt::roles::signer::Signer::new(::pczt::Pczt::parse(&payment).unwrap()).unwrap();
        signer.sign_transparent(0, &key).unwrap();
        let payment = signer.finish().serialize().unwrap();

        let result = keystone::finish(
            f.path(),
            &server.url,
            p.proposal_id,
            "send",
            signed,
            Some(payment),
        )
        .await
        .unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        assert_eq!((result.broadcasted_count, result.total_count), (2, 2));
        assert_eq!(server.count("/SendTransaction"), 2);
    }

    /// The shielding reply also carries the Ironwood signatures, so it fits seven PQ coins.
    #[test]
    fn shielding_caps_max_at_seven_pq_coins() {
        let f = as_keystone(Fixture::with_coins(false, 8));
        let to = f.ironwood_address();
        let (amount, fee) = quote(f.path(), &f.uuid, &to, None).unwrap();
        assert_eq!(amount + fee, 7_000_000);
        let failure = quote(f.path(), &f.uuid, &to, Some(7_500_000)).unwrap_err();
        assert_eq!(
            failure.code,
            Some(FailureCode::QuantumSafeSignerLimit(SignerLimit {
                device: "Keystone",
                coins: 7,
                needed: 8,
                sendable_zatoshi: amount,
            }))
        );
    }

    /// An oversized proposal must release its notes so the quoted Max still works.
    #[tokio::test(flavor = "multi_thread")]
    async fn request_fits_fourteen_ironwood_notes_but_not_fifteen() {
        let f = as_keystone(ironwood_fixture(15));
        let (amount, fee) = shielded::quote(f.path(), &f.uuid, &f.address, None).unwrap();
        assert_eq!(amount + fee, 14_000_000);
        let failure = shielded::quote(f.path(), &f.uuid, &f.address, Some(14_500_000)).unwrap_err();
        assert_eq!(
            failure.code,
            Some(FailureCode::QuantumSafeSignerLimit(SignerLimit {
                device: "Keystone",
                coins: 14,
                needed: 15,
                sendable_zatoshi: amount,
            }))
        );
        let Err(refused) = shielded::propose(f.path(), &f.uuid, &f.address, 14_500_000, "oversize")
        else {
            panic!("Oversized proposal accepted")
        };
        assert_eq!(refused, failure);
        let p = shielded::propose(f.path(), &f.uuid, &f.address, amount, "send").unwrap();
        let time = keystone::signing_time(f.path(), p.proposal_id, "send")
            .unwrap()
            .unwrap();
        assert_eq!(time.coins, 14);
        let tip = shielded::tip(f.path(), keys::parse_account_uuid(&f.uuid).unwrap()).unwrap();
        let server =
            CapturingLwd::start_for_bonsai_at_tip(tip.height, tip.hash.try_into().unwrap()).await;
        let request = keystone::sign_request(f.path(), &server.url, p.proposal_id, "send", None)
            .await
            .unwrap()
            .unwrap();
        let cbor: Vec<u8> = ur_registry::zcash::zcash_pczt::ZcashPczt::new(request.clone())
            .try_into()
            .unwrap();
        assert!(cbor.len() <= 32 * 1024);
        assert!(
            sign(
                &request,
                &f.seed,
                zcash_protocol::consensus::BranchId::Nu8.into()
            )
            .len()
                <= 64 * 1024
        );
    }
}
