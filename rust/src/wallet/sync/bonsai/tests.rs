use super::*;
use zcash_client_backend::data_api::WalletWrite;
use zcash_primitives::transaction::{
    v7::{PqParts, PqTxOut, V7Fields},
    Authorized, TransactionData,
};

#[test]
fn only_external_zip333_paths_select_a_wallet_key() {
    use zcash_primitives::transaction::pq::pczt::KeyOrigin;

    let coin = bonsai_network().coin_type();
    let key = |zip, path| external_pq_key(&KeyOrigin::new([1; 32], zip, path, 1, 0));
    assert_eq!(key(333, vec![coin, 2, 0, 7]), Some((2, 7)));
    assert_eq!(key(333, vec![coin, 2, 1, 7]), None);
    assert_eq!(key(333, vec![coin, 2, 7]), None);
    assert_eq!(key(333, vec![coin, 2, 0, 7, 0]), None);
    assert_eq!(key(333, vec![coin, 2, 0, 1 << 31]), None);
    assert_eq!(key(333, vec![coin + 1, 2, 0, 7]), None);
    assert_eq!(key(48, vec![coin, 2, 133273, 0, 7]), None);
    assert_eq!(key(999, vec![coin, 2, 0, 7]), None);
}

pub(super) struct Fixture {
    file: tempfile::NamedTempFile,
    pub(super) uuid: String,
    seed: SecretVec<u8>,
    pub(super) address: String,
}
impl Fixture {
    pub(super) fn path(&self) -> &str {
        self.file.path().to_str().unwrap()
    }
    /// Encodes the account's first external Ironwood receiver.
    fn ironwood_address(&self) -> String {
        let id = keys::parse_account_uuid(&self.uuid).unwrap();
        let db = open_wallet_db_for_read(self.path(), WalletNetwork::Regtest).unwrap();
        let address = shielded::fvk(&db, id)
            .unwrap()
            .address_at(0u32, orchard::keys::Scope::External);
        zcash_keys::address::UnifiedAddress::from_receivers(Some(address), None, None, None, None)
            .unwrap()
            .to_zcash_address(bonsai_network().network_type())
            .to_string()
    }

    fn add_legacy(&self, value: u64) {
        self.add_legacy_spending(value, OutPoint::new([9; 32], 0));
    }
    /// Adds a legacy coin whose funding transaction spends `prevout`. The null outpoint
    /// makes it a coinbase.
    fn add_legacy_spending(&self, value: u64, prevout: OutPoint) {
        use zcash_client_backend::wallet::WalletTransparentOutput;
        let id = keys::parse_account_uuid(&self.uuid).unwrap();
        let mut db = open_wallet_db_for_read(self.path(), WalletNetwork::Regtest).unwrap();
        let receivers = db.get_transparent_receivers(id, true, false).unwrap();
        let address = *receivers
            .iter()
            .find(|(_, m)| m.scope().is_some() && m.address_index().is_some())
            .unwrap()
            .0;
        let coin = transparent::bundle::TxOut::new(
            Zatoshis::from_u64(value).unwrap(),
            address.script().into(),
        );
        let funding = TransactionData::<Authorized>::from_parts(
            zcash_primitives::transaction::TxVersion::V5,
            zcash_protocol::consensus::BranchId::Nu8,
            0,
            0.into(),
            Some(transparent::bundle::Bundle {
                vin: vec![transparent::bundle::TxIn::from_parts(
                    prevout,
                    transparent::address::Script::default(),
                    u32::MAX,
                )],
                vout: vec![coin.clone()],
                authorization: transparent::bundle::Authorized,
            }),
            None,
            None,
            None,
        )
        .freeze()
        .unwrap();
        let point = OutPoint::new(*funding.txid().as_ref(), 0);
        db.put_received_transparent_utxo(
            &WalletTransparentOutput::from_parts(point, coin, Some(10.into()), None, None, None)
                .unwrap(),
        )
        .unwrap();
        let mut raw = vec![];
        funding.write(&mut raw).unwrap();
        let conn = open_wallet_raw_conn_with_timeout(self.path(), READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute(
            "UPDATE transactions SET raw=?2 WHERE txid=?1",
            params![funding.txid().as_ref(), raw],
        )
        .unwrap();
    }
    fn new() -> Self {
        Self::build(false)
    }

    /// The same coin held by a Ledger account, its keys set up by the
    /// stand-in device in `ledger::tests`.
    #[cfg(feature = "bonsai-hardware")]
    pub(super) fn ledger() -> Self {
        Self::build(true)
    }

    fn build(ledger: bool) -> Self {
        Self::with_coins(ledger, 1)
    }

    pub(super) fn with_coins(ledger: bool, coins: u32) -> Self {
        use crate::wallet::network::{
            configure_bonsai, configure_regtest_nu6_3_activation_height,
            configure_regtest_nu7_activation_height,
        };
        configure_regtest_nu6_3_activation_height(2).unwrap();
        configure_regtest_nu7_activation_height(2).unwrap();
        configure_bonsai(2, 5).unwrap();
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let mnemonic = keys::generate_mnemonic();
        let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();
        let (uuid, _) = if ledger {
            let ufvk = UnifiedSpendingKey::from_seed(
                &WalletNetwork::Regtest,
                seed.expose_secret(),
                zip32::AccountId::ZERO,
            )
            .unwrap()
            .to_unified_full_viewing_key()
            .encode(&WalletNetwork::Regtest)
            .unwrap();
            keys::import_hardware_account(
                path,
                WalletNetwork::Regtest,
                "Ledger",
                &ufvk,
                &[7; 32],
                0,
                Some(2),
                keys::HardwareSignerKind::Ledger,
            )
            .unwrap()
        } else {
            keys::init_db_and_create_account(path, WalletNetwork::Regtest, &seed, None, "Test")
                .unwrap()
        };
        let id = keys::parse_account_uuid(&uuid).unwrap();
        let mut db = open_wallet_db_for_read(path, WalletNetwork::Regtest).unwrap();
        db.update_chain_tip(20.into()).unwrap();
        let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, 21.into()).unwrap();
        let range = db.pq_transparent_refill_range(id).unwrap().unwrap();
        let keys = signer
            .keygen_public(
                zip32::AccountId::ZERO,
                PqKeyPolicy::first_slice(),
                range.clone(),
            )
            .unwrap();
        if ledger {
            #[cfg(feature = "bonsai-hardware")]
            {
                super::ledger::tests::connect(path, &uuid, &seed);
                super::ledger::provision(path, &mut db, id, range, "test").unwrap();
            }
        } else {
            db.provision_pq_transparent_keys(id, &mut signer, range)
                .unwrap();
        }
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute("UPDATE pq_transparent_accounts SET initial_scan_required=0,target_height=20,target_hash=?1",[vec![0u8;32]]).unwrap();
        let address = match db.issue_pq_transparent_receiver(id).unwrap() {
            IssuedReceiver::Fresh(a) => a,
            _ => panic!(),
        };
        let receiver =
            BonsaiReceiver::from_provisioned_key(&WalletNetwork::Regtest, &keys[0], 21.into())
                .unwrap();
        // A synthetic ancestor: the spent output is fully encoded and checked. Its earlier
        // input's consensus validity belongs to the node, outside these wallet unit tests.
        let funding = TransactionData::<Authorized>::from_parts_v7_with_pq(
            zcash_protocol::consensus::BranchId::Nu8,
            0,
            0.into(),
            Some(transparent::bundle::Bundle {
                vin: vec![transparent::bundle::TxIn::from_parts(
                    OutPoint::new([7; 32], 0),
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
                (0..coins)
                    .map(|_| {
                        PqTxOut::new(
                            Zatoshis::const_from_u64(1_000_000),
                            transparent::pq::ParameterSet::Bonsai,
                            *receiver.commitment(),
                        )
                    })
                    .collect(),
            )),
        )
        .unwrap()
        .freeze()
        .unwrap();
        let mut raw = vec![];
        funding.write(&mut raw).unwrap();
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(20,?1,1000,X'000000')",
            [vec![0u8; 32]],
        )
        .unwrap();
        conn.execute(
            "UPDATE pq_transparent_keys SET scanned_start=MAX(2,(SELECT birthday_height FROM accounts WHERE accounts.id=account_id)),scanned_height=20,scanned_hash=?1",
            [vec![0u8; 32]],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES(?1,10,?2)",
            params![funding.txid().as_ref(), raw],
        )
        .unwrap();
        for index in 0..coins {
            conn.execute("INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat) SELECT ?2,?3,id,0,0,1000000 FROM accounts WHERE uuid=?1",params![id.expose_uuid(),funding.txid().as_ref(),index]).unwrap();
        }
        Self {
            file,
            uuid,
            seed,
            address,
        }
    }
}

#[test]
fn has_pq_keys_finds_provisioned_accounts_only() {
    let f = Fixture::new();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let provisioned = keys::parse_account_uuid(&f.uuid).unwrap();
    let unknown = keys::parse_account_uuid(&Uuid::new_v4().to_string()).unwrap();
    assert!(has_pq_keys(&conn, provisioned).unwrap());
    assert!(!has_pq_keys(&conn, unknown).unwrap());
}

/// The sync refreshes an inactive account only while this holds, so it must find
/// an unsent payment for its own account until it expires or is seen mined, and
/// drop what a key saw once a rewind clears that key's checkpoint.
#[tokio::test(flavor = "multi_thread")]
async fn awaiting_rebroadcast_tracks_an_unsent_payment() {
    let f = Fixture::new();
    let account = keys::parse_account_uuid(&f.uuid).unwrap();
    let other = keys::parse_account_uuid(&Uuid::new_v4().to_string()).unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let tip = db.chain_height().unwrap().unwrap();
    let awaiting = |id| awaiting_rebroadcast(&conn, id, tip).unwrap();
    assert!(!awaiting(account));

    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "unsent").unwrap();
    // Keep the signed payment unsent, as in `rebroadcast_skips_a_payment_that_has_expired`.
    conn.execute_batch("CREATE TRIGGER reject_receipt BEFORE UPDATE OF txid ON ext_vizor_bonsai_payments BEGIN SELECT RAISE(ABORT,'injected receipt failure'); END").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "unsent",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    conn.execute_batch("DROP TRIGGER reject_receipt").unwrap();
    assert!(awaiting(account));
    assert!(!awaiting(other));

    let expire = |height: u32| {
        conn.execute(
            "UPDATE pq_transparent_proposals SET expiry_height=?1",
            [height],
        )
        .unwrap()
    };
    expire(u32::from(tip));
    assert!(!awaiting(account));
    expire(0);

    let txid = [0xaa; 32];
    conn.execute(
        "UPDATE ext_vizor_bonsai_payments SET txid=?1",
        [hex::encode(txid)],
    )
    .unwrap();
    // As a rewind below the payment's block does to a key that read past it.
    let rewind = |key: u32| {
        conn.execute(
            "UPDATE pq_transparent_keys SET scanned_start=NULL,scanned_height=NULL,scanned_hash=NULL WHERE key_index=?1",
            [key],
        )
        .unwrap()
    };
    conn.execute(
        "UPDATE pq_transparent_keys SET settled=1 WHERE scope=0 AND key_index=0",
        [],
    )
    .unwrap();
    let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let mut signer = SeedPqSigner::new(&f.seed, &WalletNetwork::Regtest, tip + 1).unwrap();
    let range = db.pq_transparent_refill_range(account).unwrap().unwrap();
    db.provision_pq_transparent_keys(account, &mut signer, range)
        .unwrap();
    conn.execute("UPDATE pq_transparent_keys SET scanned_start=2,scanned_height=20,scanned_hash=zeroblob(32) WHERE scope=0 AND key_index=1", []).unwrap();
    // Key 1 receives from the payment, as another account's key would from an
    // internal transfer.
    conn.execute(
        "INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES (?1,?2,x'00')",
        params![txid, u32::from(tip)],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat)
         SELECT ?2,0,id,0,1,1000 FROM accounts WHERE uuid=?1",
        params![account.expose_uuid(), txid],
    )
    .unwrap();
    assert!(!awaiting(account));
    rewind(1);
    assert!(awaiting(account));
    // Key 0's checkpoint still stands, so its record of the spend counts.
    conn.execute(
        "UPDATE pq_transparent_receipts SET spent_by=?1 WHERE key_index=0",
        [txid],
    )
    .unwrap();
    assert!(!awaiting(account));
    rewind(0);
    assert!(awaiting(account));
    conn.execute(
        "INSERT INTO transactions(txid,mined_height,min_observed_height) VALUES (?1,?2,?2)",
        params![txid, u32::from(tip)],
    )
    .unwrap();
    assert!(!awaiting(account));
}

#[test]
fn ordinary_balance_total_excludes_separately_reported_bonsai_funds() {
    let f = Fixture::new();
    let b =
        crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone()).unwrap();
    assert_eq!(b.quantum_safe_total, Some(1_000_000));
    assert_eq!(b.quantum_safe_spendable, Some(1_000_000));
    assert_eq!(b.total, 0);
}

#[test]
fn quotes_do_not_issue_change_or_lock_inputs() {
    let f = Fixture::new();
    let conn = open_readonly_conn(f.path()).unwrap();
    let before: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM pq_transparent_keys WHERE scope=0 AND issued=1",
            [],
            |r| r.get(0),
        )
        .unwrap();
    let (a, fee) = quote(f.path(), &f.uuid, &f.address, Some(100_000)).unwrap();
    assert_eq!(a, 100_000);
    assert_eq!(fee, 10_000);
    let (max, max_fee) = quote(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!((max, max_fee), (990_000, 10_000));
    assert_eq!(
        conn.query_row(
            "SELECT COUNT(*) FROM pq_transparent_keys WHERE scope=0 AND issued=1",
            [],
            |r| r.get::<_, u32>(0)
        )
        .unwrap(),
        before
    );
    assert_eq!(
        conn.query_row(
            "SELECT count(*) FROM transparent_outpoint_reservations",
            [],
            |r| r.get::<_, u32>(0)
        )
        .unwrap(),
        0
    );
}

#[test]
fn cancelled_review_releases_inputs_and_unexposed_change() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "flow").unwrap();
    assert!(propose(f.path(), &f.uuid, &f.address, 100_000, "other").is_err());
    assert!(request_context(p.proposal_id, "other").is_err());
    super::super::pczt::discard_proposal(p.proposal_id, "flow").unwrap();
    let conn = open_readonly_conn(f.path()).unwrap();
    // Repeated cancellations must leave the spent key available for change.
    for _ in 0..12 {
        let next = propose(f.path(), &f.uuid, &f.address, 100_000, "next").unwrap();
        let issued: u32 = conn
            .query_row(
                "SELECT COUNT(*) FROM pq_transparent_keys WHERE scope=0 AND issued=1",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(issued, 1, "an unsigned draft must not issue its change key");
        super::super::pczt::discard_proposal(next.proposal_id, "next").unwrap();
    }
    assert_eq!(
        conn.query_row(
            "SELECT COUNT(*) FROM pq_transparent_keys WHERE scope=0 AND issued=1",
            [],
            |r| r.get::<_, u32>(0)
        )
        .unwrap(),
        1
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn software_send_persists_verified_v7_and_retains_signed_reservations() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "send").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let result = execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "send",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    assert_eq!(server.count("/GetBlockHeaderRange"), 0);
    assert_eq!(server.count("/GetConsensusBranchProof"), 0);
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let raw: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    let tx = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8).unwrap();
    assert_eq!(tx.pq_parts().unwrap().inputs().len(), 1);
    assert_eq!(tx.pq_parts().unwrap().outputs().len(), 2);
    assert!(propose(f.path(), &f.uuid, &f.address, 100_000, "repeat").is_err());
    let rows = history::rows(f.path(), &f.uuid).unwrap();
    assert!(rows
        .iter()
        .any(|r| r.tx_kind == "sent" && r.display_amount == 100_000));
    let expiry: u32 = conn
        .query_row(
            "SELECT expiry_height FROM ext_vizor_bonsai_payments",
            [],
            |r| r.get(0),
        )
        .unwrap();
    conn.execute(
        "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(?1,?2,1200,X'000000')",
        params![expiry + 1, vec![3u8; 32]],
    )
    .unwrap();
    conn.execute("DELETE FROM pq_transparent_proposals", [])
        .unwrap();
    assert!(history::rows(f.path(), &f.uuid)
        .unwrap()
        .iter()
        .any(|r| r.tx_kind == "sent" && r.expired_unmined));
}

#[test]
fn corrupt_funding_and_stale_discovery_cannot_authorize_spending() {
    let f = Fixture::new();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE pq_transparent_receipts SET value_zat=value_zat+1",
        [],
    )
    .unwrap();
    assert!(quote(f.path(), &f.uuid, &f.address, Some(100_000))
        .unwrap_err()
        .message
        .contains("funding"));
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_hash=?1",
        [vec![3u8; 32]],
    )
    .unwrap();
    assert!(quote(f.path(), &f.uuid, &f.address, Some(100_000))
        .unwrap_err()
        .message
        .contains("Sync"));
}

#[test]
fn exact_payment_leaves_unneeded_legacy_inputs_untouched() {
    let f = Fixture::new();
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let mut source = inputs_with_source(f.path(), &db, id, 21.into(), true, true, false).unwrap();
    let usk = UnifiedSpendingKey::from_seed(
        &WalletNetwork::Regtest,
        f.seed.expose_secret(),
        zip32::AccountId::ZERO,
    )
    .unwrap();
    let public_key = usk
        .transparent()
        .to_account_pubkey()
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
        .unwrap();
    let point = OutPoint::new([8; 32], 0);
    source.selected.push(SelectedCoin::Legacy {
        outpoint: point.clone(),
        coin: transparent::bundle::TxOut::new(
            Zatoshis::const_from_u64(2_000_000),
            transparent::address::TransparentAddress::from_pubkey(&public_key)
                .script()
                .into(),
        ),
        public_key,
    });
    source.funding.push(source.funding[0].clone());
    source
        .legacy
        .push((TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO));
    source
        .locks
        .push(OutputRef::new(*point.txid(), PoolType::Transparent, 0));
    let to = Destination::from_payment_address(&WalletNetwork::Regtest, 21.into(), &f.address)
        .unwrap()
        .unwrap();
    let rule = fee_rule(21.into());
    let value = Zatoshis::const_from_u64(100_000);
    let quote = select_quote(&mut source, Some(value), None, |coins, amount| {
        payment::propose(
            &WalletNetwork::Regtest,
            21.into(),
            coins,
            &to,
            amount,
            None,
            &rule,
        )
    })
    .unwrap();
    assert_eq!(quote.recipient_value.into_u64(), 100_000);
    assert_eq!(source.selected.len(), 1);
    assert!(source.legacy.is_empty());
    assert!(source.locks.is_empty());
    assert_eq!(source.funding.len(), 1);
}

/// A payment to a Quantum-Safe address has a transparent output, which a coinbase coin
/// cannot fund.
#[test]
fn a_payment_to_a_quantum_safe_address_leaves_out_coinbase_coins() {
    let f = Fixture::new();
    f.add_legacy_spending(2_000_000, OutPoint::NULL);
    assert!(quote_transparent(f.path(), &f.uuid, &f.address, None).is_err());
    f.add_legacy(2_000_000);
    let (max, fee) = quote_transparent(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!(max + fee, 2_000_000);
}

/// A Max payment to an Ironwood address has no transparent output, so coinbase coins
/// fund both its quote and the proposal that reserves it.
#[test]
fn a_max_payment_to_ironwood_spends_coinbase_coins() {
    let f = Fixture::new();
    f.add_legacy_spending(2_000_000, OutPoint::NULL);
    let ironwood = f.ironwood_address();
    // The fixture's PQ coin and the coinbase coin.
    let (max, fee) = quote(f.path(), &f.uuid, &ironwood, None).unwrap();
    assert_eq!((max, fee), (2_987_000, 13_000));
    propose(f.path(), &f.uuid, &ironwood, max, "max").unwrap();
}

#[test]
fn explicit_transparent_funding_never_reuses_quantum_safe_coins() {
    let f = Fixture::new();
    f.add_legacy(2_000_000);
    let (max, fee) = quote_transparent(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!(max + fee, 2_000_000);
    let p = propose_transparent(f.path(), &f.uuid, &f.address, 100_000, "vault-in").unwrap();
    let request = REQUESTS
        .lock()
        .unwrap()
        .get(&p.proposal_id)
        .cloned()
        .unwrap();
    assert!(request.pq_keys.is_empty());
    assert_eq!(request.legacy.len(), 1);
    let envelope = Pczt::parse(&request.envelope, &WalletNetwork::Regtest, 21.into()).unwrap();
    assert_eq!(envelope.pq_transparent().outputs().len(), 1);
    assert_eq!(envelope.transparent().outputs().len(), 1);
    assert_eq!(
        envelope.transparent().outputs()[0].value().into_u64(),
        2_000_000 - 100_000 - p.fee_zatoshi
    );
    assert_eq!(request.change_index, None);
    super::super::pczt::discard_proposal(p.proposal_id, "vault-in").unwrap();
    // Ordinary Send retains the existing mixed-input Max behavior.
    let (max, fee) = quote(f.path(), &f.uuid, &f.address, None).unwrap();
    assert_eq!((max, fee), (2_989_000, 11_000));
}

#[test]
fn transparent_source_does_not_borrow_an_available_quantum_safe_balance() {
    let f = Fixture::new();
    assert!(quote_transparent(f.path(), &f.uuid, &f.address, None).is_err());
    assert!(propose_transparent(f.path(), &f.uuid, &f.address, 100_000, "no-legacy").is_err());
    assert!(quote(f.path(), &f.uuid, &f.address, None).is_ok());
}

#[test]
fn failed_metadata_commit_unwinds_the_complete_draft() {
    let f = Fixture::new();
    schema(f.path()).unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute_batch("CREATE TRIGGER reject_draft_commit BEFORE UPDATE OF proposal_id ON ext_vizor_bonsai_payments BEGIN SELECT RAISE(ABORT,'injected draft commit failure'); END").unwrap();
    assert!(propose(f.path(), &f.uuid, &f.address, 100_000, "fail")
        .err()
        .unwrap()
        .message
        .contains("injected"));
    assert_eq!(
        conn.query_row(
            "SELECT count(*) FROM transparent_outpoint_reservations",
            [],
            |r| r.get::<_, u32>(0)
        )
        .unwrap(),
        0
    );
    assert_eq!(
        conn.query_row("SELECT count(*) FROM pq_transparent_proposals", [], |r| r
            .get::<_, u32>(
            0
        ))
        .unwrap(),
        0
    );
    assert_eq!(
        conn.query_row(
            "SELECT COUNT(*) FROM pq_transparent_keys WHERE scope=0 AND issued=1",
            [],
            |r| r.get::<_, u32>(0)
        )
        .unwrap(),
        1
    );
    conn.execute_batch("DROP TRIGGER reject_draft_commit")
        .unwrap();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "retry").unwrap();
    super::super::pczt::discard_proposal(p.proposal_id, "retry").unwrap();
}

#[test]
fn activity_snapshot_rejects_changed_quantum_safe_effects() {
    let f = Fixture::new();
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let index =
        super::super::transactions::history_pages::index(f.path(), WalletNetwork::Regtest, id)
            .unwrap();
    assert_eq!(index.summaries.len(), 1);
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE pq_transparent_receipts SET value_zat=value_zat+1",
        [],
    )
    .unwrap();
    let page = super::super::transactions::history_pages::rows(
        f.path(),
        WalletNetwork::Regtest,
        id,
        &index.snapshot_id,
        &[index.summaries[0].txid_hex.clone()],
    )
    .unwrap();
    assert!(page.stale);
    assert!(page.transactions.is_empty());
}

async fn serve_legacy_funding(r: &Request) -> crate::wallet::sync_engine::test_lwd::CapturingLwd {
    let served = r
        .funding
        .iter()
        .map(|tx| {
            let mut raw = vec![];
            tx.write(&mut raw).unwrap();
            (*tx.txid().as_ref(), raw, 10)
        })
        .collect();
    let server =
        crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_serving(20, served)
            .await;
    use zcash_client_backend::proto::service::GetAddressUtxosReply;
    let replies = r
        .funding
        .iter()
        .flat_map(|tx| {
            tx.transparent_bundle().into_iter().flat_map(move |b| {
                b.vout
                    .iter()
                    .enumerate()
                    .map(move |(i, out)| GetAddressUtxosReply {
                        address: String::new(),
                        txid: tx.txid().as_ref().to_vec(),
                        index: i as i32,
                        script: out.script_pubkey().0 .0.clone(),
                        value_zat: out.value().into_u64() as i64,
                        height: 10,
                        pq: None,
                    })
            })
        })
        .collect();
    server.set_utxos(replies);
    server
}

#[tokio::test(flavor = "multi_thread")]
async fn legacy_funding_and_mixed_funding_use_the_ordinary_software_signer() {
    for (legacy_only, explicit_transparent) in [(false, false), (true, false), (false, true)] {
        let f = Fixture::new();
        f.add_legacy(2_000_000);
        if legacy_only {
            let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
            conn.execute("DELETE FROM pq_transparent_receipts", [])
                .unwrap();
            conn.execute("DELETE FROM pq_transparent_transactions", [])
                .unwrap();
        }
        let amount = if legacy_only || explicit_transparent {
            100_000
        } else {
            1_500_000
        };
        let p = if explicit_transparent {
            propose_transparent(f.path(), &f.uuid, &f.address, amount, "legacy")
        } else {
            propose(f.path(), &f.uuid, &f.address, amount, "legacy")
        }
        .unwrap();
        let r = REQUESTS
            .lock()
            .unwrap()
            .get(&p.proposal_id)
            .cloned()
            .unwrap();
        assert_eq!(r.legacy.len(), 1);
        assert_eq!(
            r.pq_keys.len(),
            usize::from(!legacy_only && !explicit_transparent)
        );
        let server = serve_legacy_funding(&r).await;
        let result = execute(
            f.path(),
            &server.url,
            p.proposal_id,
            "legacy",
            SecretVec::new(f.seed.expose_secret().to_vec()),
        )
        .await
        .unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        let conn = open_readonly_conn(f.path()).unwrap();
        let raw: Vec<u8> = conn
            .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
                r.get(0)
            })
            .unwrap();
        let tx =
            Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8).unwrap();
        assert_eq!(tx.transparent_bundle().unwrap().vin.len(), 1);
        assert_eq!(
            tx.pq_parts().unwrap().inputs().len(),
            usize::from(!legacy_only && !explicit_transparent)
        );
        if explicit_transparent {
            assert_eq!(tx.pq_parts().unwrap().outputs().len(), 1);
            assert_eq!(tx.transparent_bundle().unwrap().vout.len(), 1);
            assert_eq!(
                tx.transparent_bundle().unwrap().vout[0].value().into_u64(),
                2_000_000 - amount - p.fee_zatoshi
            );
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn signed_metadata_failure_stays_pending_and_retries_identical_bytes() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "stored").unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute_batch("CREATE TRIGGER reject_receipt BEFORE UPDATE OF txid ON ext_vizor_bonsai_payments BEGIN SELECT RAISE(ABORT,'injected receipt failure'); END").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let result = execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "stored",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "pending_broadcast");
    let before: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert!(!server
        .requests()
        .iter()
        .any(|p| p.ends_with("/SendTransaction")));
    conn.execute_batch("DROP TRIGGER reject_receipt").unwrap();
    let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    rebroadcast_pending(
        f.path(),
        &mut server.client.clone(),
        &server.url,
        &mut db,
        keys::parse_account_uuid(&f.uuid).unwrap(),
    )
    .await
    .unwrap();
    let after: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(before, after);
    assert!(server
        .requests()
        .iter()
        .any(|p| p.ends_with("/SendTransaction")));
    let txid: Option<String> = conn
        .query_row("SELECT txid FROM ext_vizor_bonsai_payments", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert!(txid.is_some());
}

#[tokio::test(flavor = "multi_thread")]
async fn rebroadcast_skips_a_payment_it_cannot_reach_the_server_for() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "offline").unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    // Keep the signed payment unsent, as in the test above.
    conn.execute_batch("CREATE TRIGGER reject_receipt BEFORE UPDATE OF txid ON ext_vizor_bonsai_payments BEGIN SELECT RAISE(ABORT,'injected receipt failure'); END").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "offline",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    conn.execute_batch("DROP TRIGGER reject_receipt").unwrap();
    let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();

    // Nothing listens on port 9, so the retry fails in transit. Like legacy
    // resubmission, that skips the payment rather than failing the refresh.
    let url = "http://127.0.0.1:9";
    let mut offline =
        zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient::new(
            tonic::transport::Endpoint::from_static(url).connect_lazy(),
        );
    rebroadcast_pending(
        f.path(),
        &mut offline,
        url,
        &mut db,
        keys::parse_account_uuid(&f.uuid).unwrap(),
    )
    .await
    .unwrap();
    let txid: Option<String> = conn
        .query_row("SELECT txid FROM ext_vizor_bonsai_payments", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert!(txid.is_none());
}

#[tokio::test(flavor = "multi_thread")]
async fn rebroadcast_skips_a_payment_that_has_expired() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "expired").unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    // Keep the signed payment unsent, as in the test above.
    conn.execute_batch("CREATE TRIGGER reject_receipt BEFORE UPDATE OF txid ON ext_vizor_bonsai_payments BEGIN SELECT RAISE(ABORT,'injected receipt failure'); END").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "expired",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    conn.execute_batch("DROP TRIGGER reject_receipt").unwrap();
    let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let tip = u32::from(db.chain_height().unwrap().unwrap());
    // The payment can be mined at most at the wallet's tip, which has passed.
    conn.execute(
        "UPDATE pq_transparent_proposals SET expiry_height=?1",
        [tip],
    )
    .unwrap();

    let retry = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    rebroadcast_pending(
        f.path(),
        &mut retry.client.clone(),
        &retry.url,
        &mut db,
        keys::parse_account_uuid(&f.uuid).unwrap(),
    )
    .await
    .unwrap();
    assert!(retry.requests().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn another_tip_hash_is_rejected_before_signing_or_submission() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "fork").unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute("UPDATE blocks SET hash=?1 WHERE height=20", [vec![9u8; 32]])
        .unwrap();
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_hash=?1",
        [vec![9u8; 32]],
    )
    .unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    assert!(execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "fork",
        SecretVec::new(f.seed.expose_secret().to_vec())
    )
    .await
    .err()
    .unwrap()
    .contains("Quantum-Safe"));
    let raw: Option<Vec<u8>> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert!(raw.is_none());
    assert!(!server
        .requests()
        .iter()
        .any(|p| p.ends_with("/SendTransaction")));
    super::super::pczt::discard_proposal(p.proposal_id, "fork").unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn seedless_discovery_retains_signed_bytes_while_new_keys_are_needed() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "window").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "window",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let before: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    conn.execute("UPDATE ext_vizor_bonsai_payments SET last_attempt=0", [])
        .unwrap();
    conn.execute(
        "UPDATE pq_transparent_keys SET issued=1,settled=1 WHERE scope=0 AND key_index=0",
        [],
    )
    .unwrap();
    let sent = server.count("/SendTransaction");
    assert!(!refresh_at(f.path(), &server.url, &f.uuid, None)
        .await
        .unwrap());
    assert_eq!(server.count("/SendTransaction"), sent);
    let after: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(before, after);
}

/// A sync that moves the wallet's tip while discovery reads history fails
/// discovery with the text Dart's `isQuantumSafeTipRace` retries on.
#[tokio::test(flavor = "multi_thread")]
async fn discovery_reports_a_wallet_tip_that_moves_mid_scan() {
    use std::sync::atomic::{AtomicBool, Ordering};
    let f = Fixture::new();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_start=NULL,scanned_height=NULL,scanned_hash=NULL",
        [],
    )
    .unwrap();
    let path = f.path().to_owned();
    let moved = AtomicBool::new(false);
    let server =
        crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_with(20, move |rpc| {
            if rpc.ends_with("/GetTaddressTransactions") && !moved.swap(true, Ordering::SeqCst) {
                open_wallet_db_for_read(&path, WalletNetwork::Regtest)
                    .unwrap()
                    .update_chain_tip(21.into())
                    .unwrap();
            }
        })
        .await;
    let error = refresh_at(f.path(), &server.url, &f.uuid, None)
        .await
        .unwrap_err();
    assert!(
        error.contains("the chain or the wallet changed during the operation"),
        "{error}"
    );
}

#[path = "cross_pool_tests.rs"]
mod cross_pool_tests;

#[test]
fn pq_receipt_admission_queues_parents_once_without_inventing_ownership() {
    use zcash_client_backend::data_api::transparent_ledger::TransparentLedgerMode;
    let f = Fixture::new();
    f.add_legacy(2_000_000);
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let conn = open_readonly_conn(f.path()).unwrap();
    let before: u32 = conn
        .query_row("SELECT COUNT(*) FROM transactions", [], |r| r.get(0))
        .unwrap();
    let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    db.set_transparent_ledger_mode(TransparentLedgerMode::PrivateRequired);
    legacy_recovery::enqueue(f.path(), &mut db, id).unwrap();
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM transactions", [], |r| r
            .get::<_, u32>(0))
            .unwrap(),
        before
    );
    db.set_transparent_ledger_mode(TransparentLedgerMode::Public);
    legacy_recovery::enqueue(f.path(), &mut db, id).unwrap();
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM transactions", [], |r| r
            .get::<_, u32>(0))
            .unwrap(),
        before + 1
    );
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM tx_retrieval_queue", [], |r| r
            .get::<_, u32>(0))
            .unwrap(),
        1
    );
    assert_eq!(
        conn.query_row(
            "SELECT COUNT(*) FROM transparent_received_output_spends",
            [],
            |r| r.get::<_, u32>(0)
        )
        .unwrap(),
        0
    );
    legacy_recovery::enqueue(f.path(), &mut db, id).unwrap();
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM tx_retrieval_queue", [], |r| r
            .get::<_, u32>(0))
            .unwrap(),
        1
    );
    let received = history::rows(f.path(), &f.uuid).unwrap();
    assert_eq!(received.len(), 1);
    assert_eq!(received[0].tx_kind, "received");
    assert_eq!(received[0].account_balance_delta, 1_000_000);
}

#[test]
fn incomplete_pq_balance_is_unknown_even_when_partial_receipts_exist() {
    let f = Fixture::new();
    assert_eq!(balance(f.path(), &f.uuid).unwrap().unwrap().0, 1_000_000);
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_hash=?1",
        [vec![9u8; 32]],
    )
    .unwrap();
    assert_eq!(balance(f.path(), &f.uuid).unwrap(), None);
    let api =
        crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone()).unwrap();
    assert_eq!(api.quantum_safe_total, None);
    assert_eq!(api.quantum_safe_spendable, None);
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_hash=zeroblob(32)",
        [],
    )
    .unwrap();
    conn.execute("DELETE FROM pq_transparent_receipts", [])
        .unwrap();
    assert_eq!(balance(f.path(), &f.uuid).unwrap(), Some((0, 0)));
}

#[tokio::test(flavor = "multi_thread")]
async fn changed_pq_inputs_stop_before_signing_or_submission() {
    for spent in [false, true] {
        let f = Fixture::new();
        let p = propose(f.path(), &f.uuid, &f.address, 100_000, "changed").unwrap();
        let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
        if spent {
            conn.execute(
                "UPDATE pq_transparent_receipts SET spent_by=?1",
                [vec![8u8; 32]],
            )
            .unwrap();
        } else {
            assert_eq!(
                conn.execute("DELETE FROM transparent_outpoint_reservations", [])
                    .unwrap(),
                1
            );
        }
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
        let failure = execute(
            f.path(),
            &server.url,
            p.proposal_id,
            "changed",
            SecretVec::new(f.seed.expose_secret().to_vec()),
        )
        .await
        .err()
        .unwrap();
        assert!(failure.contains("coins changed"), "{failure}");
        let unsigned: bool = conn
            .query_row(
                "SELECT signed_tx IS NULL FROM pq_transparent_proposals",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert!(unsigned);
        assert_eq!(server.count("/SendTransaction"), 0);
        super::super::pczt::discard_proposal(p.proposal_id, "changed").unwrap();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn change_key_mismatch_stops_before_signing_or_submission() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "wrong-change").unwrap();
    let original = {
        let mut requests = REQUESTS.lock().unwrap();
        let r = requests.get_mut(&p.proposal_id).unwrap();
        let original = r.change_index.unwrap();
        r.change_index = Some(original + 1);
        original
    };
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let failure = execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "wrong-change",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .err()
    .unwrap();
    assert!(failure.contains("Change does not belong"), "{failure}");
    let conn = open_readonly_conn(f.path()).unwrap();
    let unsigned: bool = conn
        .query_row(
            "SELECT signed_tx IS NULL FROM pq_transparent_proposals",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert!(unsigned);
    assert_eq!(server.count("/SendTransaction"), 0);
    REQUESTS
        .lock()
        .unwrap()
        .get_mut(&p.proposal_id)
        .unwrap()
        .change_index = Some(original);
    super::super::pczt::discard_proposal(p.proposal_id, "wrong-change").unwrap();
}

#[test]
fn unknown_format_zero_pq_scheme_routes_through_bonsai() {
    use zcash_address::unified::PqScheme;
    use zcash_keys::address::UnifiedAddress;
    use zcash_protocol::consensus::NetworkType;

    let _ = crate::wallet::network::configure_regtest_nu6_3_activation_height(2);
    let _ = crate::wallet::network::configure_regtest_nu7_activation_height(2);
    let _ = crate::wallet::network::configure_bonsai(2, 5);

    let commitment = [0x42u8; 32];
    let unknown_scheme_ua = UnifiedAddress::from_pq_transparent_receiver(
        PqScheme::Unknown(0x7f),
        commitment,
        None,
        None,
    )
    .to_zcash_address(NetworkType::Regtest)
    .to_string();

    assert!(is_receiver(&unknown_scheme_ua, WalletNetwork::Regtest));
    assert!(
        should_route("", WalletNetwork::Regtest, "", &unknown_scheme_ua)
            .expect("activated Regtest should route unknown PQ scheme"),
    );

    let bonsai_ua =
        UnifiedAddress::from_pq_transparent_receiver(PqScheme::Bonsai, commitment, None, None)
            .to_zcash_address(NetworkType::Regtest)
            .to_string();
    assert!(is_receiver(&bonsai_ua, WalletNetwork::Regtest));
    let dest = Destination::from_payment_address(
        &WalletNetwork::Regtest,
        BlockHeight::from_u32(25),
        &bonsai_ua,
    )
    .expect("valid destination")
    .expect("PQ destination");
    match dest {
        Destination::PqTransparent(r) => {
            assert_eq!(r.scheme(), PqScheme::Bonsai);
            assert_eq!(r.commitment(), &commitment);
        }
        other => panic!("expected PqTransparent destination, got {other:?}"),
    }

    let orchard_addr = orchard::keys::SpendingKey::from_bytes([0x11u8; 32]).unwrap();
    let fvk = orchard::keys::FullViewingKey::from(&orchard_addr);
    let paired_ua = UnifiedAddress::from_receivers(
        Some(fvk.address_at(0u32, orchard::keys::Scope::External)),
        None,
        None,
        None,
        None,
    )
    .unwrap()
    .with_pq_transparent_receiver(PqScheme::Unknown(0x7f), commitment)
    .unwrap()
    .to_zcash_address(NetworkType::Regtest)
    .to_string();
    assert!(!is_receiver(&paired_ua, WalletNetwork::Regtest));
}

#[tokio::test(flavor = "multi_thread")]
async fn completed_discovery_publishes_one_persistent_receive_slot() {
    let f = Fixture::new();
    let network = WalletNetwork::Regtest;
    assert!(
        keys::cached_bonsai_receive_address(f.path(), network, &f.uuid)
            .unwrap()
            .is_none()
    );
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    assert!(refresh_at(f.path(), &server.url, &f.uuid, None)
        .await
        .unwrap());
    let first = keys::cached_bonsai_receive_address(f.path(), network, &f.uuid)
        .unwrap()
        .unwrap();
    let conn = open_readonly_conn(f.path()).unwrap();
    let issued = || {
        conn.query_row(
            "SELECT COUNT(*) FROM pq_transparent_keys WHERE scope=0 AND issued=1",
            [],
            |r| r.get::<_, u32>(0),
        )
        .unwrap()
    };
    let before = issued();
    assert!(refresh_at(f.path(), &server.url, &f.uuid, None)
        .await
        .unwrap());
    assert_eq!(
        keys::cached_bonsai_receive_address(f.path(), network, &f.uuid).unwrap(),
        Some(first)
    );
    assert_eq!(issued(), before);
    assert!(!server
        .requests()
        .iter()
        .any(|p| p.ends_with("/GetTaddressTransactions")));
}

/// PQ transparent coins of 0.1 TAZ each, with fixed test keys the wallet doesn't hold.
#[cfg(feature = "bonsai-hardware")]
fn pq_coins(count: u8) -> Vec<SelectedCoin> {
    use transparent::pq::{single_key, ParameterSet};
    use zcash_primitives::transaction::pq::pczt::KeyOrigin;
    (0..count)
        .map(|index| {
            let public_key = [index + 7; 40];
            SelectedCoin::PqTransparent {
                outpoint: OutPoint::new([index + 1; 32], 0),
                coin: PqTxOut::new(
                    Zatoshis::const_from_u64(10_000_000),
                    ParameterSet::Bonsai,
                    single_key::commitment(ParameterSet::Bonsai, &public_key).unwrap(),
                ),
                public_key,
                origin: KeyOrigin::new(
                    [1; 32],
                    333,
                    vec![bonsai_network().coin_type(), 2, 0, index.into()],
                    1,
                    0,
                ),
            }
        })
        .collect()
}

/// Quotes a payment of `coins` to the fixture's address at the fee rule [`plan`] uses.
#[cfg(feature = "bonsai-hardware")]
fn quote_coins(
    f: &Fixture,
    coins: &[SelectedCoin],
    amount: PaymentAmount,
) -> Result<QuotedPayment, payment::PaymentError> {
    let rule = fee_rule(21.into());
    let to = Destination::from_payment_address(&WalletNetwork::Regtest, 21.into(), &f.address)
        .unwrap()
        .unwrap();
    payment::propose(
        &WalletNetwork::Regtest,
        21.into(),
        coins,
        &to,
        amount,
        None,
        &rule,
    )
}

#[cfg(feature = "bonsai-hardware")]
#[test]
fn pq_fees_round_once_for_max_and_change() {
    let f = Fixture::new();
    let coins = pq_coins(32);
    for (count, expected) in [(1, 10_000), (5, 50_000), (32, 317_000)] {
        for amount in [
            PaymentAmount::Max,
            PaymentAmount::Exact(Zatoshis::const_from_u64(100_000)),
        ] {
            let q = quote_coins(&f, &coins[..count], amount).unwrap();
            assert_eq!(q.fee.into_u64(), expected);
            assert_eq!(q.pczt.fee().unwrap(), q.fee);
            assert_eq!(
                q.recipient_value.into_u64() + q.change_value.into_u64() + expected,
                count as u64 * 10_000_000
            );
        }
    }
}

/// A Keystone signs eight Quantum-Safe coins in one 64 KiB reply, as the firmware's own
/// tests find, with or without change. Nine don't fit.
#[cfg(feature = "bonsai-hardware")]
#[test]
fn keystone_signs_eight_quantum_safe_coins_but_not_nine() {
    let f = Fixture::new();
    let coins = pq_coins(9);
    let quote = |count, amount| quote_coins(&f, &coins[..count], amount).unwrap();
    let with_change = quote(
        8,
        PaymentAmount::Exact(Zatoshis::const_from_u64(70_000_001)),
    );
    assert!(with_change.change_value.is_positive());
    // Each coin reserves its 40-byte public key and 7,812-byte signature.
    let max = quote(8, PaymentAmount::Max).pczt;
    assert_eq!(
        keystone::signing_sizes(&max).map(|size| size.reply),
        Some(8 * 7_852 + max.serialize().len())
    );
    assert!(keystone::signs(&quote(8, PaymentAmount::Max).pczt, true));
    assert!(keystone::signs(&with_change.pczt, false));
    assert!(!keystone::signs(&quote(9, PaymentAmount::Max).pczt, false));
}

/// Only a `bonsai-hardware` build supports a Keystone or Ledger account, so another
/// build's sync skips discovery for one whose keys a build with the switch stored.
#[test]
fn only_a_bonsai_hardware_build_supports_a_keystone_account() {
    assert!(supports(None));
    assert_eq!(
        supports(Some(keys::HardwareSignerKind::Keystone)),
        cfg!(feature = "bonsai-hardware")
    );
    assert_eq!(
        supports(Some(keys::HardwareSignerKind::Ledger)),
        cfg!(feature = "bonsai-hardware")
    );
}

/// Max and exact payments use the same device limit. The next coin triggers a coded refusal.
#[cfg(feature = "bonsai-hardware")]
#[test]
fn hardware_payments_spend_only_the_coins_the_device_signs() {
    let f = Fixture::new();
    let quote = |coins: &[SelectedCoin], amount| quote_coins(&f, coins, amount);
    for (device, name, limit) in [
        (Device::Keystone, "Keystone", 8u8),
        (Device::Ledger, "Ledger", 32),
    ] {
        let source = || Inputs {
            selected: pq_coins(limit + 1),
            funding: vec![],
            legacy: vec![],
            pq_keys: vec![],
            locks: vec![],
        };
        let device = Some(device);
        let total = u64::from(limit) * 10_000_000;
        let mut max_source = source();
        let max = select_quote(&mut max_source, None, device, quote).unwrap();
        assert_eq!(max_source.selected.len(), usize::from(limit), "{name}");
        assert_eq!(max.recipient_value.into_u64() + max.fee.into_u64(), total);

        let mut covered = source();
        select_quote(&mut covered, Some(max.recipient_value), device, quote).unwrap();
        assert_eq!(covered.selected.len(), usize::from(limit), "{name}");

        let Err(refused) = select_quote(
            &mut source(),
            Some(Zatoshis::from_u64(total).unwrap()),
            device,
            quote,
        ) else {
            panic!("{name} should refuse a payment above its input limit");
        };
        assert_eq!(
            refused.code,
            Some(FailureCode::QuantumSafeSignerLimit(SignerLimit {
                device: name,
                coins: u32::from(limit),
                needed: u32::from(limit) + 1,
                sendable_zatoshi: max.recipient_value.into_u64(),
            }))
        );
        assert!(refused.message.starts_with(&format!(
            "Your {name} can sign up to {limit} coins in one payment. This one needs {}. You can send up to ",
            limit + 1
        )));
        if name == "Keystone" {
            assert!(refused.message.ends_with("0.7992 TAZ now."));
        } else {
            assert!(refused.message.ends_with("3.19683 TAZ now."));
        }
    }
}

/// `plan()` finds a Ledger account's device, so its payments spend only the coins the
/// Ledger signs.
#[cfg(feature = "bonsai-hardware")]
#[test]
fn a_ledger_account_signs_with_its_device() {
    let f = Fixture::ledger();
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    assert!(matches!(Device::of(&db, id), Ok(Some(Device::Ledger))));
}

/// Choose a branch only after compiling the wallet. The local service supplies
/// a synthetic commitment and Regtest headers. It does not validate blocks.
#[tokio::test(flavor = "multi_thread")]
async fn unknown_upgrade_resumes_and_signs_a_software_payment() {
    use crate::wallet::{
        branch_discovery,
        sync_engine::test_lwd::{CapturingLwd, Upgrade},
    };
    use zakura_chain::{block::genesis::regtest_genesis_block, serialization::ZcashSerialize};
    use zcash_client_backend::proto::service::{BlockHeader, ConsensusBranchProof};
    use zcash_protocol::consensus::BranchId;

    let f = Fixture::new();
    let branch = std::iter::repeat_with(rand::random::<u32>)
        .find(|id| BranchId::try_from(*id).is_err())
        .unwrap();
    fn commitment(branch: u32, height: u32) -> (Vec<u8>, [u8; 32]) {
        let coinbase_header: Vec<_> = [
            0x80000007u32,
            zcash_protocol::constants::V7_VERSION_GROUP_ID,
            branch,
            height,
        ]
        .into_iter()
        .flat_map(u32::to_le_bytes)
        .collect();
        let digest = blake2b_simd::Params::new()
            .hash_length(32)
            .personal(b"ZTxIdHeadersH_v7")
            .hash(&coinbase_header);
        let mut domain = *b"ZcashTxHash_0000";
        domain[12..].copy_from_slice(&branch.to_le_bytes());
        let mut root = blake2b_simd::Params::new()
            .hash_length(32)
            .personal(&domain)
            .to_state();
        root.update(digest.as_bytes()).update(&[0; 64]);
        (
            coinbase_header,
            root.finalize().as_bytes().try_into().unwrap(),
        )
    }
    let (coinbase_header, root) = commitment(branch, 20);
    let mut header = *regtest_genesis_block().header;
    let mut headers = Vec::new();
    for height in 0..=20 {
        if height > 0 {
            header.previous_block_hash = header.hash();
            header.time += std::time::Duration::from_secs(75);
        }
        if height == 20 {
            header.merkle_root.0.copy_from_slice(&root);
        }
        headers.push(BlockHeader {
            height,
            header: header.zcash_serialize_to_vec().unwrap(),
        });
    }
    let tip = header.hash().0;
    let server = CapturingLwd::start_for_bonsai_at_tip(20, tip).await;
    let proof = ConsensusBranchProof {
        block_header: headers.last().unwrap().header.clone(),
        coinbase_header,
        txid_component_digests: vec![vec![0; 32]; 2],
        merkle_siblings: vec![],
    };
    *server.upgrade.lock().unwrap() = Some(std::sync::Arc::new(Upgrade {
        branch,
        headers,
        proof,
    }));
    let db = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    for sql in [
        "UPDATE blocks SET hash=? WHERE height=20",
        "UPDATE pq_transparent_accounts SET target_hash=?",
        "UPDATE pq_transparent_keys SET scanned_hash=? WHERE scanned_height=20",
    ] {
        db.execute(sql, [tip.as_slice()]).unwrap();
    }
    drop(db);

    let network = WalletNetwork::Regtest;
    let interrupted =
        branch_discovery::resolve(f.path(), &server.url, network, 20, &[], |done, _| done < 20)
            .await;
    assert_eq!(interrupted.unwrap_err(), "verification interrupted");
    assert_eq!(server.count("/GetConsensusBranchProof"), 0);
    assert_eq!(
        branch_discovery::snapshot(f.path(), network, 21.into())
            .unwrap()
            .branch(),
        BranchId::Nu8
    );
    let resumed = branch_discovery::resolve(f.path(), &server.url, network, 20, &[], |_, _| true)
        .await
        .unwrap();
    assert_eq!(u32::from(resumed.branch()), branch);
    assert_eq!(server.count("/GetBlockHeaderRange"), 3);
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "upgrade").unwrap();
    let result = execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "upgrade",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    let db = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let raw: Vec<u8> = db
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    let tx = zcash_client_backend::data_api::read_history_transaction(&raw, BranchId::Nu8).unwrap();
    assert_eq!(u32::from(tx.consensus_branch_id()), branch);
    assert_eq!(tx.pq_parts().unwrap().inputs().len(), 1);
    assert_eq!(server.count("/GetBlockHeaderRange"), 3);
    assert_eq!(server.count("/GetConsensusBranchProof"), 1);
    assert_eq!(server.count("/SendTransaction"), 1);

    // A subsequent unknown upgrade starts at the accepted tip. The shorter
    // endpoint cannot replace it. An invalid proof leaves the previous branch intact.
    let next = std::iter::repeat_with(rand::random::<u32>)
        .find(|id| *id != branch && BranchId::try_from(*id).is_err())
        .unwrap();
    let (coinbase_header, root) = commitment(next, 21);
    header.previous_block_hash = zakura_chain::block::Hash(tip);
    header.time += std::time::Duration::from_secs(75);
    header.merkle_root.0 = root;
    let next_tip = header.hash().0;
    let mut headers = server
        .upgrade
        .lock()
        .unwrap()
        .as_ref()
        .unwrap()
        .headers
        .clone();
    let block_header = header.zcash_serialize_to_vec().unwrap();
    headers.push(BlockHeader {
        height: 21,
        header: block_header.clone(),
    });
    let proof = ConsensusBranchProof {
        block_header,
        coinbase_header,
        txid_component_digests: vec![vec![0; 32]; 2],
        merkle_siblings: vec![],
    };
    let mut successor = CapturingLwd::start_for_bonsai_at_tip(21, next_tip).await;
    db.execute(
        "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(21,?,1200,X'000000')",
        [next_tip.as_slice()],
    )
    .unwrap();
    let mut invalid = proof.clone();
    invalid.coinbase_header[8] ^= 1;
    *successor.upgrade.lock().unwrap() = Some(std::sync::Arc::new(Upgrade {
        branch: next,
        headers: headers.clone(),
        proof: invalid,
    }));
    let failed =
        branch_discovery::resolve(f.path(), &successor.url, network, 21, &[], |_, _| true).await;
    assert_eq!(failed.unwrap_err(), "invalid coinbase branch proof");
    assert_eq!(
        branch_discovery::snapshot(f.path(), network, 22.into())
            .unwrap()
            .branch(),
        resumed.branch()
    );
    *successor.upgrade.lock().unwrap() = Some(std::sync::Arc::new(Upgrade {
        branch: next,
        headers,
        proof,
    }));
    let verified = branch_discovery::resolve(
        f.path(),
        &successor.url,
        network,
        21,
        &[server.url.clone()],
        |_, _| true,
    )
    .await
    .unwrap();
    assert_eq!(u32::from(verified.branch()), next);
    assert_eq!(successor.count("/GetBlockHeaderRange"), 3);
    assert!(
        branch_discovery::check_broadcast(&mut successor.client, &raw)
            .await
            .is_err()
    );
    assert_eq!(successor.count("/SendTransaction"), 0);
    db.execute("UPDATE blocks SET hash=zeroblob(32) WHERE height=21", [])
        .unwrap();
    assert!(branch_discovery::snapshot(f.path(), network, 22.into()).is_err());
}

/// Runs against an isolated NU8-compatible node and indexer whose branch ID was
/// chosen after building this test. Only loopback addresses are accepted.
/// For unoptimized builds use RUST_MIN_STACK=67108864 for the test thread.
#[tokio::test(flavor = "multi_thread")]
#[ignore = "requires the isolated upgrade Regtest stack and its PQ funder"]
async fn mine_and_reconcile_an_unfamiliar_branch_payment() {
    use crate::wallet::{
        branch_discovery,
        network::{
            configure_bonsai, configure_regtest_nu6_3_activation_height,
            configure_regtest_nu7_activation_height,
        },
        sync_engine,
    };
    use std::{
        process::Command,
        sync::{
            atomic::{AtomicBool, AtomicU8},
            Arc,
        },
    };
    use zcash_protocol::consensus::BranchId;
    const URL: &str = "http://127.0.0.1:43294";
    const RPC: &str = "http://127.0.0.1:43292";
    const NETWORK: WalletNetwork = WalletNetwork::Regtest;
    async fn scan(path: &str) {
        sync_engine::run_sync_inner(
            path,
            URL,
            NETWORK,
            Arc::new(AtomicBool::new(false)),
            1,
            &AtomicU8::new(1),
            None,
            false,
            |_| {},
        )
        .await
        .unwrap();
    }
    async fn mine() {
        let mut client = sync_engine::open_lwd_channel(URL).await.unwrap();
        let old = sync_engine::get_latest_block(&mut client).await.unwrap();
        let result = Command::new("curl")
            .args([
                "--max-time",
                "60",
                "-fsS",
                "-H",
                "content-type: text/plain",
                "--data-binary",
                r#"{"jsonrpc":"1.0","id":1,"method":"generate","params":[12]}"#,
                RPC,
            ])
            .output()
            .unwrap();
        assert!(result.status.success());
        for _ in 0..120 {
            if sync_engine::get_latest_block(&mut client)
                .await
                .unwrap()
                .height
                >= old.height + 12
            {
                return;
            }
            tokio::time::sleep(std::time::Duration::from_millis(250)).await;
        }
        panic!("local indexer did not advance");
    }
    let funder = std::env::var_os("BONSAI_FUNDER").unwrap();
    configure_regtest_nu6_3_activation_height(2).unwrap();
    configure_regtest_nu7_activation_height(2).unwrap();
    configure_bonsai(2, 5).unwrap();
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let phrase = keys::generate_mnemonic();
    let seed = keys::mnemonic_to_seed(&phrase).unwrap();
    let (uuid, _) =
        keys::init_db_and_create_account(path, NETWORK, &seed, None, "Upgrade").unwrap();
    scan(path).await;
    let tip = open_wallet_db_for_read(path, NETWORK)
        .unwrap()
        .chain_height()
        .unwrap()
        .unwrap();
    let payment = branch_discovery::resolve(path, URL, NETWORK, tip.into(), &[], |_, _| true)
        .await
        .unwrap();
    assert!(matches!(payment.branch(), BranchId::Compatible(_)));
    assert!(refresh_at(
        path,
        URL,
        &uuid,
        Some(SecretVec::new(seed.expose_secret().to_vec()))
    )
    .await
    .unwrap());
    let address = keys::receive_bonsai_address(path, NETWORK, &uuid, None)
        .unwrap()
        .unwrap();
    assert!(Command::new(funder)
        .args(["--rpc", RPC, "--to", &address])
        .status()
        .unwrap()
        .success());
    mine().await;
    scan(path).await;
    assert!(refresh_at(
        path,
        URL,
        &uuid,
        Some(SecretVec::new(seed.expose_secret().to_vec()))
    )
    .await
    .unwrap());
    let public = keys::get_transparent_receive_address_from_db(path, NETWORK, Some(&uuid)).unwrap();
    let ironwood = {
        let db = open_wallet_db_for_read(path, NETWORK).unwrap();
        let receiver = shielded::fvk(&db, keys::parse_account_uuid(&uuid).unwrap())
            .unwrap()
            .address_at(0u32, orchard::keys::Scope::External);
        zcash_keys::address::UnifiedAddress::from_receivers(Some(receiver), None, None, None, None)
            .unwrap()
            .to_zcash_address(NETWORK.network_type())
            .to_string()
    };
    // Move most of the original 10M zatoshis to a legacy receiver. The next
    // payment can only succeed by spending both kinds of transparent input.
    for (flow, to, value) in [
        ("pq", &address, 100_000),
        ("transparent", &public, 8_000_000),
        ("mixed", &address, 9_000_000),
        ("ironwood", &ironwood, 500_000),
        ("from_ironwood", &address, 250_000),
    ] {
        let proposal = if flow == "from_ironwood" {
            shielded::propose(path, &uuid, to, value, flow).unwrap()
        } else {
            propose(path, &uuid, to, value, flow).unwrap()
        };
        if flow == "mixed" {
            let requests = REQUESTS.lock().unwrap();
            let request = requests.get(&proposal.proposal_id).unwrap();
            assert!(!request.pq_keys.is_empty() && !request.legacy.is_empty());
        }
        let sent = execute(
            path,
            URL,
            proposal.proposal_id,
            flow,
            SecretVec::new(seed.expose_secret().to_vec()),
        )
        .await
        .unwrap();
        assert_eq!(sent.status, "broadcasted", "{flow}: {:?}", sent.message);
        mine().await;
        scan(path).await;
        assert!(refresh_at(path, URL, &uuid, None).await.unwrap());
        let received = history::rows(path, &uuid)
            .unwrap()
            .into_iter()
            .find(|row| {
                row.display_amount == value && matches!(row.tx_kind.as_str(), "sent" | "shielded")
            })
            .unwrap();
        assert!(received.mined_height > u64::from(u32::from(tip)));
        let mut stored = hex::decode(received.txid_hex).unwrap();
        stored.reverse();
        assert_eq!(hex::encode(stored), sent.txids);
        eprintln!(
            "Mined and reconciled {flow} at height {}",
            received.mined_height
        );
    }
}
