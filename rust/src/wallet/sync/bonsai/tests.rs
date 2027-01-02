use super::*;
use transparent::bundle::OutPoint;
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

/// Vault payments are signed and checked under the branch of the block they target, and from NU9
/// on the ones built here no longer go to a shielded address.
#[test]
fn vault_payments_follow_the_network_into_nu9() {
    use crate::wallet::network::{configure_testnet_nu9_activation_height, enter_pq_network};
    use zcash_client_backend::proto::service::BlockId;

    let nu9 = 4_795_153;
    let _network = enter_pq_network(WalletNetwork::Test);
    configure_testnet_nu9_activation_height(nu9).unwrap();
    let branch_after = |height: u32| {
        let tip = BlockId {
            height: height.into(),
            ..Default::default()
        };
        next_block_branch(&tip).rules()
    };
    assert_eq!(branch_after(nu9 - 2), BranchId::Nu8);
    assert_eq!(branch_after(nu9 - 1), BranchId::Nu9);

    let network = WalletNetwork::Test.network_type();
    let key = orchard::keys::SpendingKey::from_bytes([7; 32]).unwrap();
    let shielded = Destination::Ironwood {
        network,
        address: orchard::keys::FullViewingKey::from(&key)
            .address_at(0u32, orchard::keys::Scope::External),
        ovk: None,
        user_address: None,
    };
    let transparent = Destination::Legacy {
        network,
        address: transparent::address::TransparentAddress::PublicKeyHash([1; 20]),
    };
    refuse_shielding_after_nu9(&shielded, (nu9 - 1).into()).unwrap();
    refuse_shielding_after_nu9(&transparent, nu9.into()).unwrap();
    let refusal = refuse_shielding_after_nu9(&shielded, nu9.into()).unwrap_err();
    assert_eq!(refusal.code, Some(FailureCode::HardwareShieldingAfterNu9));
}

/// Gives the account a transparent coin of `value`, whose funding transaction spends `prevout`.
/// The null outpoint makes it a coinbase.
pub(in crate::wallet::sync) fn receive_transparent(
    path: &str,
    uuid: &str,
    value: u64,
    prevout: OutPoint,
) {
    use zcash_client_backend::wallet::WalletTransparentOutput;
    let id = keys::parse_account_uuid(uuid).unwrap();
    let mut db = open_wallet_db_for_read(path, WalletNetwork::Regtest).unwrap();
    let receivers = db.get_transparent_receivers(id, true, false).unwrap();
    let address = *receivers
        .iter()
        .find(|(_, m)| {
            m.scope() == Some(TransparentKeyScope::EXTERNAL)
                && m.address_index().is_some_and(|i| i.index() == 0)
        })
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
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE transactions SET raw=?2 WHERE txid=?1",
        params![funding.txid().as_ref(), raw],
    )
    .unwrap();
}

/// The first vault receiver of the wallet with this `seed`, whose next block is at `next`.
pub(in crate::wallet::sync) fn vault_receiver(
    seed: &SecretVec<u8>,
    next: BlockHeight,
) -> BonsaiReceiver {
    let network = WalletNetwork::Regtest;
    let [first, end] = [0, 1].map(|index| PqKeyIndex::new(index).unwrap());
    let mut signer = SeedPqSigner::new(seed, &network, next).unwrap();
    let policy = PqKeyPolicy::first_slice();
    let keys = signer.keygen_public(zip32::AccountId::ZERO, policy, first..end);
    BonsaiReceiver::from_provisioned_key(&network, &keys.unwrap()[0], next).unwrap()
}

/// Gives the account this many vault coins of 1,000,000 zatoshi at its first `receiver`.
pub(in crate::wallet::sync) fn receive_vault(
    path: &str,
    uuid: &str,
    receiver: &BonsaiReceiver,
    coins: u32,
) {
    let id = keys::parse_account_uuid(uuid).unwrap();
    let funding = Fixture::funding(receiver, coins);
    let mut raw = vec![];
    funding.write(&mut raw).unwrap();
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES(?1,10,?2)",
        params![funding.txid().as_ref(), raw],
    )
    .unwrap();
    for index in 0..coins {
        conn.execute("INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat) SELECT ?2,?3,id,0,0,1000000 FROM accounts WHERE uuid=?1",params![id.expose_uuid(),funding.txid().as_ref(),index]).unwrap();
    }
}

/// Marks the vault as searched up to the scanned block at `tip`.
pub(in crate::wallet::sync) fn index_vault(conn: &rusqlite::Connection, tip: u32) {
    conn.execute("UPDATE pq_transparent_accounts SET initial_scan_required=0,target_height=?1,target_hash=(SELECT hash FROM blocks WHERE height=?1)",[tip]).unwrap();
    let first = WalletNetwork::Regtest.activation_height(NetworkUpgrade::Nu8);
    conn.execute("UPDATE pq_transparent_keys SET scanned_start=?2,scanned_height=?1,scanned_hash=(SELECT hash FROM blocks WHERE height=?1)",[tip, first.unwrap().into()]).unwrap();
}

pub(super) struct Fixture {
    file: tempfile::NamedTempFile,
    pub(super) uuid: String,
    seed: SecretVec<u8>,
    pub(super) address: String,
}
impl Fixture {
    pub(super) fn funding(receiver: &BonsaiReceiver, coins: u32) -> Transaction {
        // A synthetic ancestor: the spent output is fully encoded and checked. Its earlier
        // input's consensus validity belongs to the node, outside these wallet unit tests.
        TransactionData::<Authorized>::from_parts_v7_with_pq(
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
        .unwrap()
    }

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
        receive_transparent(self.path(), &self.uuid, value, prevout);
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
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        Self::from_seed(ledger, coins, seed)
    }

    fn from_seed(ledger: bool, coins: u32, seed: SecretVec<u8>) -> Self {
        use crate::wallet::network::{
            configure_bonsai, configure_regtest_nu6_3_activation_height,
            configure_regtest_nu7_activation_height,
        };
        configure_regtest_nu6_3_activation_height(2).unwrap();
        configure_regtest_nu7_activation_height(2).unwrap();
        configure_bonsai(2, 5).unwrap();
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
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
                super::ledger::provision(path, &mut db, id, range, Some("test")).unwrap();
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
        receive_vault(path, &uuid, &receiver, coins);
        Self {
            file,
            uuid,
            seed,
            address,
        }
    }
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
    // Emulate an earlier build that already stored a second receiver. Its
    // checkpoint must still be tracked independently of the first receiver.
    let mut signer = SeedPqSigner::new(&f.seed, &WalletNetwork::Regtest, tip + 1).unwrap();
    let keys = signer
        .keygen_public(
            zip32::AccountId::ZERO,
            PqKeyPolicy::first_slice(),
            PqKeyIndex::new(1).unwrap()..PqKeyIndex::new(2).unwrap(),
        )
        .unwrap();
    let receiver =
        BonsaiReceiver::from_provisioned_key(&WalletNetwork::Regtest, &keys[0], tip + 1).unwrap();
    conn.execute(
        "INSERT INTO pq_transparent_keys
         (account_id,scope,key_index,public_key,commitment,scanned_start,scanned_height,scanned_hash)
         SELECT id,0,1,?2,?3,2,20,zeroblob(32) FROM accounts WHERE uuid=?1",
        params![account.expose_uuid(), keys[0].public_key.as_slice(), receiver.commitment().as_slice()],
    )
    .unwrap();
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
fn vault_receipts_wait_for_their_amount_tier_confirmation() {
    let f = Fixture::new();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    // Fixture holds a 0.01 ZEC (< 10 ZEC) PQ transparent receipt at tip 20 => 2 confirmations.
    for (height, remaining) in [(20, 1), (19, 0)] {
        conn.execute(
            "UPDATE pq_transparent_transactions SET mined_height=?1",
            [height],
        )
        .unwrap();
        let b = crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone())
            .unwrap();
        assert_eq!(b.quantum_safe_total, Some(1_000_000));
        if remaining == 0 {
            assert!(b.pending_spendable.is_empty());
            assert_eq!(b.quantum_safe_spendable, Some(1_000_000));
        } else {
            assert_eq!(b.quantum_safe_spendable, Some(0));
            assert_eq!(b.pending_spendable.len(), 1);
            let entry = &b.pending_spendable[0];
            assert_eq!(entry.pool, "quantum_safe");
            assert!(!entry.is_change);
            assert_eq!(entry.value, 1_000_000);
            assert_eq!(entry.blocks_until_spendable, remaining);
            assert_eq!(entry.confirmations, 2 - remaining);
        }
    }
}

#[test]
fn vault_countdown_tracks_legacy_receipts_leaving_the_window() {
    let f = Fixture::new();
    f.add_legacy(100_000_000_000);
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    // At tip 20 the older 1000 ZEC legacy receipt is one block short of
    // leaving the window. Advance both receipts' ages together.
    for (legacy, pq) in [(16, 20), (15, 19)] {
        conn.execute(
            "UPDATE transactions SET mined_height=?1
             WHERE id_tx IN (SELECT transaction_id FROM transparent_received_outputs)",
            [legacy],
        )
        .unwrap();
        conn.execute(
            "UPDATE pq_transparent_transactions SET mined_height=?1",
            [pq],
        )
        .unwrap();
        let b = crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone())
            .unwrap();
        if pq == 20 {
            assert_eq!(b.quantum_safe_spendable, Some(0));
            assert_eq!(b.pending_spendable.len(), 1);
            assert_eq!(b.pending_spendable[0].blocks_until_spendable, 1);
        } else {
            assert_eq!(b.quantum_safe_spendable, Some(1_000_000));
            assert!(b.pending_spendable.is_empty());
        }
    }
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

fn internal_change_index(request: &Request) -> NonHardenedChildIndex {
    match request.legacy_change {
        Some(LegacyChange::Internal(index, _)) => index,
        _ => panic!("expected reserved internal change"),
    }
}

#[test]
fn legacy_deposit_repeated_cancellation_only_consumes_exported_change() {
    let f = Fixture::new();
    f.add_legacy(500_000);
    let conn = open_readonly_conn(f.path()).unwrap();
    let exposed =
        || {
            conn.query_row(
        "SELECT COUNT(*) FROM addresses WHERE key_scope=1 AND exposed_at_height IS NOT NULL",
        [], |row| row.get::<_, u32>(0)).unwrap()
        };
    let before = exposed();
    let (max, _) = quote_transparent(f.path(), &f.uuid, &f.address, None).unwrap();
    quote_transparent(f.path(), &f.uuid, &f.address, Some(100_000)).unwrap();
    let reserve = |amount, export| {
        let p = propose_transparent(f.path(), &f.uuid, &f.address, amount, "deposit").unwrap();
        let r = REQUESTS.lock().unwrap()[&p.proposal_id].clone();
        if export {
            expose_legacy_change(f.path(), r.durable_id).unwrap();
        }
        super::super::pczt::discard_proposal(p.proposal_id, "deposit").unwrap();
        r
    };
    assert!(reserve(max, false).legacy_change.is_none());
    assert_eq!(exposed(), before);
    // The sixth review used to fail after consuming the five internal addresses.
    for _ in 0..25 {
        let r = reserve(100_000, false);
        assert_eq!(internal_change_index(&r).index(), 0);
        assert_eq!(exposed(), before);
    }
    let first = reserve(100_000, true);
    let second = reserve(100_000, false);
    assert_eq!(exposed(), before + 1);
    assert_ne!(
        internal_change_index(&first),
        internal_change_index(&second)
    );
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let pczt = Pczt::parse(&first.envelope, &bonsai_network(), 21.into()).unwrap();
    assert!(signing_checks::legacy_change(&db, &first, &pczt)
        .unwrap()
        .is_some());
    assert!(signing_checks::legacy_change(&db, &second, &pczt).is_err());
}

#[cfg(feature = "bonsai-hardware")]
#[tokio::test(flavor = "multi_thread")]
async fn legacy_deposit_keystone_reuses_the_input_while_ledger_protects_internal_change() {
    for keystone in [false, true] {
        let f = Fixture::ledger();
        f.add_legacy(500_000);
        if keystone {
            // Use the imported hardware account for a Keystone QR request.
            open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT)
                .unwrap()
                .execute(
                    "UPDATE accounts SET key_source=?1",
                    [keys::KEY_SOURCE_KEYSTONE],
                )
                .unwrap();
        }
        let review = || {
            let p = propose_transparent(f.path(), &f.uuid, &f.address, 100_000, "deposit").unwrap();
            let r = REQUESTS.lock().unwrap()[&p.proposal_id].clone();
            (p.proposal_id, r)
        };
        let (id, r) = review();
        if keystone {
            let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
            let pczt = Pczt::parse(&r.envelope, &bonsai_network(), 21.into()).unwrap();
            let [output] = pczt.transparent().outputs().as_slice() else {
                panic!("expected one transparent change output");
            };
            let input = &pczt.transparent().inputs()[0];
            let input_address = transparent::address::TransparentAddress::from_script_from_chain(
                input.script_pubkey(),
            )
            .unwrap();
            assert_eq!(
                transparent::address::TransparentAddress::from_script_pubkey(
                    output.script_pubkey()
                ),
                Some(input_address)
            );
            assert_eq!(
                output.value().into_u64() + pczt.fee().unwrap().into_u64(),
                400_000
            );
            let mut wrong = r.clone();
            wrong.legacy_change = Some(LegacyChange::KeystoneInput(Zatoshis::ZERO));
            assert!(signing_checks::legacy_change(&db, &wrong, &pczt).is_err());
            wrong.legacy_change = r.legacy_change;
            wrong.legacy[0].0 = TransparentKeyScope::INTERNAL;
            assert!(signing_checks::legacy_change(&db, &wrong, &pczt).is_err());
            let server = serve_legacy_funding(&r).await;
            let qr = || keystone::sign_request(f.path(), &server.url, id, "deposit", None);
            let request = qr().await.unwrap().unwrap();
            assert_eq!(request, qr().await.unwrap().unwrap());
            // The change pays the input's key, so the request names it for the device.
            let (envelope, _) = postcard::take_from_bytes::<Vec<u8>>(&request[5..]).unwrap();
            let sent = Pczt::parse(&envelope, &bonsai_network(), 21.into()).unwrap();
            let derivations = sent.transparent().outputs()[0].bip32_derivation();
            let (key, derivation) = derivations.iter().next().expect("the change names its key");
            let account = db.get_account(r.account).unwrap().unwrap();
            let origin = account.source().key_derivation().unwrap();
            let (scope, index) = r.legacy[0];
            let viewing = db.get_unified_full_viewing_keys().unwrap();
            let expected = viewing[&r.account]
                .p2pkh()
                .unwrap()
                .derive_address_pubkey(scope, index)
                .unwrap();
            assert_eq!(derivations.len(), 1);
            assert_eq!(*key, expected.serialize());
            assert_eq!(
                derivation.seed_fingerprint(),
                &origin.seed_fingerprint().to_bytes()
            );
            let hardened = |i: u32| i | (1 << 31);
            assert_eq!(
                derivation
                    .derivation_path()
                    .iter()
                    .map(|&n| u32::from(n))
                    .collect::<Vec<_>>(),
                [
                    hardened(44),
                    hardened(bonsai_network().coin_type()),
                    hardened(origin.account_index().into()),
                    u32::from(scope == TransparentKeyScope::INTERNAL),
                    index.index(),
                ]
            );
        } else {
            ledger::tests::refuse_review(&f);
            let server = serve_legacy_funding(&r).await;
            let error = execute_ledger(
                f.path(),
                &server.url,
                id,
                "deposit",
                "test".into(),
                Box::new(|_| {}),
            )
            .await
            .err()
            .expect("the device refused the payment");
            assert!(error.starts_with("ledger_status_6985"), "{error}");
            assert!(server.peers_for("/SendTransaction").is_empty());
        }
        super::super::pczt::discard_proposal(id, "deposit").unwrap();
        let (next, other) = review();
        if keystone {
            for request in [&r, &other] {
                assert!(matches!(
                    request.legacy_change,
                    Some(LegacyChange::KeystoneInput(_))
                ));
            }
        } else {
            assert_ne!(internal_change_index(&r), internal_change_index(&other));
        }
        super::super::pczt::discard_proposal(next, "deposit").unwrap();
    }
}

#[test]
fn abandoned_legacy_reviews_recover_only_unexported_change() {
    let f = Fixture::new();
    f.add_legacy(500_000);
    let abandon = |export| {
        let p = propose_transparent(f.path(), &f.uuid, &f.address, 100_000, "deposit").unwrap();
        // Simulate process loss with the unsigned proposal still on disk.
        let r = REQUESTS.lock().unwrap().remove(&p.proposal_id).unwrap();
        if export {
            expose_legacy_change(f.path(), r.durable_id).unwrap();
        }
        let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
        recover_unsigned(f.path(), &mut db, r.account).unwrap();
        assert!(db.expose_pq_transparent_change(r.durable_id).is_err());
        super::super::pczt::discard_proposal(p.proposal_id, "deposit").unwrap();
        internal_change_index(&r)
    };
    let first = abandon(false);
    assert_eq!(abandon(true), first);
    assert_ne!(abandon(false), first);
}

#[test]
fn cancelled_review_releases_inputs_and_unexposed_change() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "flow").unwrap();
    assert!(propose(f.path(), &f.uuid, &f.address, 100_000, "other").is_err());
    assert!(claim_execution(f.path(), p.proposal_id, "other").is_err());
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

async fn wait_for_broadcast(
    server: &crate::wallet::sync_engine::test_lwd::CapturingLwd,
    work: impl std::future::Future,
) {
    tokio::select! {
        _ = work => panic!("broadcast gate was bypassed"),
        _ = async {
            while server.count("/SendTransaction") == 0 {
                tokio::time::sleep(std::time::Duration::from_millis(5)).await;
            }
        } => {},
        _ = tokio::time::sleep(std::time::Duration::from_secs(30)) => panic!("broadcast did not start"),
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn execution_claim_blocks_reentry_and_discard_during_sync() {
    let f = Fixture::new();
    let id = propose(f.path(), &f.uuid, &f.address, 100_000, "busy")
        .unwrap()
        .proposal_id;
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let gate = server.hold_responses("/SendTransaction");
    let loads = std::cell::Cell::new(0);
    let run = || {
        super::super::send::execute_proposal_with_seed_loader(
            f.path(),
            &server.url,
            id,
            "busy",
            |_, _| {
                loads.set(loads.get() + 1);
                assert!(claim_execution(f.path(), id, "busy").is_err());
                Ok(SecretVec::new(f.seed.expose_secret().to_vec()))
            },
            None,
            None,
        )
    };
    let mut winner = Box::pin(run());
    assert!(futures::poll!(&mut winner).is_pending());
    assert_eq!(loads.get(), 1);
    assert!(run().await.is_err());
    assert!(super::super::pczt::discard_proposal(id, "busy").is_err());
    let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    recover_unsigned(
        f.path(),
        &mut db,
        keys::parse_account_uuid(&f.uuid).unwrap(),
    )
    .unwrap();
    assert!(super::super::stored_proposal_lock(id, "busy").is_ok());
    wait_for_broadcast(&server, &mut winner).await;
    assert!(run().await.is_err());
    assert!(super::super::pczt::discard_proposal(id, "busy").is_err());
    gate.notify_one();
    assert_eq!(winner.await.unwrap().status, "broadcasted");
    assert!(run().await.is_err());
    assert_eq!(loads.get(), 1);
    assert_eq!(server.count("/SendTransaction"), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn cancelled_execution_and_seed_failure_only_allow_cleanup() {
    let f = Fixture::new();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    for cancel in [false, true] {
        let id = propose(f.path(), &f.uuid, &f.address, 100_000, "cancel")
            .unwrap()
            .proposal_id;
        let mut work = Box::pin(super::super::send::execute_proposal_with_seed_loader(
            f.path(),
            &server.url,
            id,
            "cancel",
            |_, _| {
                if cancel {
                    Ok(SecretVec::new(f.seed.expose_secret().to_vec()))
                } else {
                    Err("synthetic seed failure".into())
                }
            },
            None,
            None,
        ));
        if cancel {
            assert!(futures::poll!(&mut work).is_pending());
            drop(work);
        } else {
            assert!(work.await.is_err());
        }
        assert!(claim_execution(f.path(), id, "cancel").is_err());
        if cancel {
            let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
            recover_unsigned(
                f.path(),
                &mut db,
                keys::parse_account_uuid(&f.uuid).unwrap(),
            )
            .unwrap();
            assert!(super::super::stored_proposal_lock(id, "cancel").is_err());
            assert!(claim_execution(f.path(), id, "cancel").unwrap().is_none());
        }
        super::super::pczt::discard_proposal(id, "cancel").unwrap();
        super::super::pczt::discard_proposal(id, "cancel").unwrap();
        assert!(super::super::stored_proposal_lock(id, "cancel").is_err());
    }
    assert_eq!(server.count("/SendTransaction"), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn dropped_broadcast_keeps_the_signed_payment_for_recovery() {
    let f = Fixture::new();
    let id = propose(f.path(), &f.uuid, &f.address, 100_000, "signed")
        .unwrap()
        .proposal_id;
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let gate = server.hold_responses("/SendTransaction");
    let mut work = Box::pin(execute(
        f.path(),
        &server.url,
        id,
        "signed",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    ));
    wait_for_broadcast(&server, &mut work).await;
    drop(work);
    gate.notify_one();
    let conn = open_readonly_conn(f.path()).unwrap();
    let signed = || {
        conn.query_row(
            "SELECT signed_tx FROM pq_transparent_proposals",
            [],
            |row| row.get::<_, Vec<u8>>(0),
        )
        .unwrap()
    };
    let raw = signed();
    let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    recover_unsigned(
        f.path(),
        &mut db,
        keys::parse_account_uuid(&f.uuid).unwrap(),
    )
    .unwrap();
    assert_eq!(signed(), raw);
    assert!(claim_execution(f.path(), id, "signed").unwrap().is_none());
    assert!(propose(f.path(), &f.uuid, &f.address, 100_000, "reuse").is_err());
}

#[tokio::test(flavor = "multi_thread")]
async fn tip_races_reopen_only_the_unsigned_request() {
    let f = Fixture::new();
    let id = propose(f.path(), &f.uuid, &f.address, 100_000, "retry")
        .unwrap()
        .proposal_id;
    for (height, hash) in [(21, 0), (20, 1), (20, 0)] {
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_at_tip(
            height, [hash; 32],
        )
        .await;
        let result = execute(
            f.path(),
            &server.url,
            id,
            "retry",
            SecretVec::new(f.seed.expose_secret().to_vec()),
        )
        .await;
        if height == 20 && hash == 0 {
            assert_eq!(result.unwrap().status, "broadcasted");
            assert_eq!(server.count("/SendTransaction"), 1);
        } else {
            let e = result.err().unwrap();
            assert!(matches!(e.as_str(), SYNC_REQUIRED | TIP_MISMATCH), "{e}");
            assert_eq!(server.count("/SendTransaction"), 0);
        }
    }
    assert!(claim_execution(f.path(), id, "retry").unwrap().is_none());
}

/// Discovery can index the live tip before the wallet scans that block.
#[test]
fn an_unscanned_live_tip_needs_sync() {
    let f = Fixture::new();
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let live = zcash_client_backend::proto::service::BlockId {
        height: 20,
        hash: vec![0; 32],
    };
    require_live_index(f.path(), id, &live).unwrap();
    open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT)
        .unwrap()
        .execute("DELETE FROM blocks WHERE height=20", [])
        .unwrap();
    require_index(f.path(), id, 21.into()).unwrap();
    assert_eq!(
        require_live_index(f.path(), id, &live),
        Err(SYNC_REQUIRED.into())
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
fn mainnet_nu8_quotes_and_signs_with_zip317_revision_3() {
    let network = WalletNetwork::Main;
    let _scope = crate::wallet::network::enter_pq_network(network);
    let activation = BlockHeight::from_u32(3_685_000);
    let seed = SecretVec::new(vec![0x42; 64]);
    let fp = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret()).unwrap();
    let account = zip32::AccountId::ZERO;
    assert!(SeedPqSigner::new(&seed, &network, activation - 1).is_err());
    let mut signer = SeedPqSigner::new(&seed, &network, activation).unwrap();
    let key = signer
        .keygen_public(
            account,
            PqKeyPolicy::first_slice(),
            PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
        )
        .unwrap()
        .remove(0);
    let receiver = BonsaiReceiver::from_provisioned_key(&network, &key, activation).unwrap();
    let address = receiver.address();
    assert!(is_receiver(&address, network));
    assert!(!is_receiver(&address, WalletNetwork::Test));
    let height = activation + 10;
    let to = Destination::from_payment_address(&network, height, &address)
        .unwrap()
        .unwrap();
    // A synthetic, local input. Exercise the wallet's actual signature profile.
    let inputs = [SelectedCoin::PqTransparent {
        outpoint: OutPoint::new([7; 32], 0),
        coin: PqTxOut::new(
            Zatoshis::const_from_u64(1_000_000),
            transparent::pq::ParameterSet::Bonsai,
            *receiver.commitment(),
        ),
        public_key: key.public_key,
        origin: pq_key_origin(&fp, account, &key),
    }];
    let rule = shielded::rule(height).unwrap();
    for amount in [
        PaymentAmount::Max,
        PaymentAmount::Exact(Zatoshis::const_from_u64(100_000)),
    ] {
        let quote = payment::propose(&network, height, &inputs, &to, amount, None, &rule).unwrap();
        assert_eq!(quote.fee.into_u64(), 10_000);
        assert_eq!(
            quote.recipient_value.into_u64() + quote.change_value.into_u64(),
            990_000
        );
        let mut pczt = Pczt::parse(&quote.pczt.serialize(), &network, height).unwrap();
        pczt.finalize_io().unwrap();
        pczt.sign_bonsai(|request| {
            assert_eq!(request.public_key(), &key.public_key);
            let sig = signer.sign(&[PqSignRequest {
                origin: key.origin,
                message: request.digest().to_vec(),
                ctx: request.signing_context().into(),
            }])?;
            Ok::<_, zakura_pq_keys::PqSignerError>(Some(sig.into_iter().next().unwrap().0))
        })
        .unwrap();
        assert_eq!(pczt.fee().unwrap(), quote.fee);
        let tx = pczt.finalize().unwrap().extract().unwrap();
        assert_eq!(
            tx.consensus_branch_id(),
            zcash_protocol::consensus::BranchId::Nu8
        );
    }
}

#[test]
fn test_networks_quote_quantum_safe_inputs_at_zip317_revision_3() {
    let f = Fixture::new();
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let source = inputs_with_source(f.path(), &db, id, 21.into(), true, false, false).unwrap();
    let to = Destination::from_payment_address(&WalletNetwork::Regtest, 21.into(), &f.address)
        .unwrap()
        .unwrap();
    let mut coins = vec![source.selected[0].clone(); 8];
    for (i, coin) in coins.iter_mut().enumerate() {
        let SelectedCoin::PqTransparent { outpoint, .. } = coin else {
            panic!()
        };
        *outpoint = OutPoint::new([i as u8; 32], 0);
    }
    let rule = shielded::rule(21.into()).unwrap();
    for amount in [
        PaymentAmount::Max,
        PaymentAmount::Exact(Zatoshis::const_from_u64(100_000)),
    ] {
        let q = payment::propose(
            &WalletNetwork::Regtest,
            21.into(),
            &coins,
            &to,
            amount,
            None,
            &rule,
        )
        .unwrap();
        assert_eq!(q.fee.into_u64(), 80_000);
        assert_eq!(q.pczt.fee().unwrap(), q.fee);
    }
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
    let quote = select_quote(
        &mut source,
        Some(Zatoshis::const_from_u64(100_000)),
        None,
        MaxScope::Signable,
        |coins, _| {
            payment::propose(
                &WalletNetwork::Regtest,
                21.into(),
                coins,
                &to,
                PaymentAmount::Exact(Zatoshis::const_from_u64(100_000)),
                None,
                &shielded::rule(21.into()).unwrap(),
            )
        },
    )
    .unwrap();
    assert_eq!(quote.recipient_value.into_u64(), 100_000);
    assert_eq!(quote.fee.into_u64(), 10_000);
    assert_eq!(quote.pczt.fee().unwrap(), quote.fee);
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
    let ironwood = {
        let id = keys::parse_account_uuid(&f.uuid).unwrap();
        let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
        let address = shielded::fvk(&db, id)
            .unwrap()
            .address_at(0u32, orchard::keys::Scope::External);
        // A second receiver distinguishes the entered address from an Ironwood-only encoding.
        zcash_keys::address::UnifiedAddress::from_receivers(
            Some(address),
            None,
            Some(transparent::address::TransparentAddress::PublicKeyHash(
                [7; 20],
            )),
            None,
            None,
        )
        .unwrap()
        .to_zcash_address(bonsai_network().network_type())
        .to_string()
    };
    // The fixture's PQ coin and the coinbase coin.
    let (max, fee) = quote(f.path(), &f.uuid, &ironwood, None).unwrap();
    assert_eq!((max, fee), (2_987_000, 13_000));
    let proposal = propose(f.path(), &f.uuid, &ironwood, max, "max").unwrap();
    let request = REQUESTS
        .lock()
        .unwrap()
        .get(&proposal.proposal_id)
        .cloned()
        .unwrap();
    let mut envelope = Pczt::parse(&request.envelope, &WalletNetwork::Regtest, 21.into()).unwrap();
    envelope.finalize_io().unwrap();
    let review = envelope.review_shielded().unwrap();
    let shown: Vec<_> = review
        .ironwood
        .iter()
        .filter_map(|action| action.user_address)
        .collect();
    assert_eq!(shown, [ironwood.as_str()]);
    super::super::pczt::discard_proposal(proposal.proposal_id, "max").unwrap();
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
fn shielded_only_never_falls_back_to_public_inputs() {
    use crate::api::sync::{estimate_fee, estimate_send_max, propose_send};
    use zcash_client_backend::data_api::WalletCommitmentTrees;
    use zcash_keys::address::Address;

    let f = Fixture::new();
    let network = WalletNetwork::Regtest;
    // Anchor an empty set of shielded notes, as after spending the last note
    // between a service quote and submission.
    let mut db = open_wallet_db_for_read(f.path(), network).unwrap();
    let anchor = BlockHeight::from_u32(15);
    db.with_sapling_tree_mut(|tree| tree.checkpoint(anchor))
        .unwrap();
    db.with_orchard_tree_mut(|tree| tree.checkpoint(anchor))
        .unwrap();
    db.with_ironwood_tree_mut(|tree| tree.checkpoint(anchor))
        .unwrap();
    drop(db);
    open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT)
        .unwrap()
        .execute_batch(
            "DELETE FROM scan_queue;
             INSERT INTO scan_queue(block_range_start,block_range_end,priority) VALUES(1,21,10);",
        )
        .unwrap();

    let legacy = Address::Transparent(transparent::address::TransparentAddress::PublicKeyHash(
        [7; 20],
    ))
    .to_zcash_address(&network)
    .to_string();
    for to in [&legacy, &f.address] {
        if to == &f.address {
            f.add_legacy(2_000_000);
        }
        let fee = |pool| {
            estimate_fee(
                f.path().into(),
                "regtest".into(),
                f.uuid.clone(),
                to.clone(),
                100_000,
                None,
                pool,
            )
        };
        let max = |pool| {
            estimate_send_max(
                f.path().into(),
                "regtest".into(),
                f.uuid.clone(),
                to.clone(),
                None,
                pool,
            )
        };
        let propose = |pool| {
            propose_send(
                f.path().into(),
                "regtest".into(),
                f.uuid.clone(),
                "service".into(),
                to.clone(),
                100_000,
                None,
                pool,
            )
        };

        // Ordinary Send can pay both recipients from these exact same coins.
        fee(None).unwrap();
        assert!(max(None).unwrap().amount_zatoshi >= 100_000);
        let proposal = propose(None).unwrap();
        discard(proposal.proposal_id, "service").unwrap();

        let policy = || Some("shielded_only".to_string());
        let error = fee(policy()).unwrap_err();
        let proposal_error = propose(policy()).err().expect("public inputs forbidden");
        let max_error = max(policy()).err().expect("public Max forbidden");
        if to == &legacy {
            assert!(
                max_error.message.contains("Insufficient shielded balance"),
                "{max_error:?}"
            );
            assert!(error.message.contains("Insufficient balance"), "{error:?}");
            assert!(
                proposal_error.message.contains("Insufficient balance"),
                "{proposal_error:?}"
            );
        }
    }
}

#[test]
fn explicit_pq_funding_never_borrows_legacy_inputs() {
    let f = Fixture::new();
    f.add_legacy(2_000_000);
    let estimate = crate::api::sync::estimate_send_max(
        f.path().into(),
        "regtest".into(),
        f.uuid.clone(),
        f.address.clone(),
        None,
        Some("quantum_safe_only".into()),
    )
    .unwrap();
    assert_eq!(estimate.amount_zatoshi + estimate.fee_zatoshi, 1_000_000);
    let mixed = crate::api::sync::estimate_send_max(
        f.path().into(),
        "regtest".into(),
        f.uuid.clone(),
        f.address.clone(),
        None,
        Some("quantum_safe".into()),
    )
    .unwrap();
    assert_eq!(mixed.amount_zatoshi + mixed.fee_zatoshi, 3_000_000);
    assert!(propose_pq(f.path(), &f.uuid, &f.address, 1_500_000, "pq-only").is_err());
    let p = crate::api::sync::propose_send(
        f.path().into(),
        "regtest".into(),
        f.uuid.clone(),
        "pq-only".into(),
        f.address.clone(),
        100_000,
        None,
        Some("quantum_safe_only".into()),
    )
    .unwrap();
    let request = REQUESTS
        .lock()
        .unwrap()
        .get(&p.proposal_id)
        .cloned()
        .unwrap();
    assert!(request.legacy.is_empty());
    assert!(!request.pq_keys.is_empty());
    discard(p.proposal_id, "pq-only").unwrap();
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
fn ordinary_and_pq_receipts_are_not_vault_moves_without_ownership_evidence() {
    let f = Fixture::new();
    let pq = history::rows(f.path(), &f.uuid).unwrap().remove(0);
    let mut ordinary = pq.clone();
    ordinary.display_pool = "ironwood".into();
    ordinary.activity_pool = Some("ironwood".into());
    ordinary.display_amount = 100_000;
    ordinary.account_balance_delta = 100_000;
    let combined = history::combine(vec![ordinary.clone()], vec![pq.clone()], None).unwrap();
    assert_eq!(combined.len(), 1);
    assert_eq!(combined[0].tx_kind, "received");
    assert_eq!(combined[0].display_amount, 1_100_000);
    assert!(!combined[0].amount_includes_fee);
    assert!(!combined[0].provisional);

    // A credit with an unexplained offsetting debit is not a confirmed receive.
    let mut partial = ordinary.clone();
    partial.tx_kind = "sent".into();
    partial.account_balance_delta = -100_000;
    let unverified = history::combine(vec![partial], vec![pq.clone()], None).unwrap();
    assert_eq!(unverified[0].tx_kind, "unknown");
    assert_eq!(unverified[0].display_amount, 900_000);
    assert!(unverified[0].amount_includes_fee);

    // A PQ debit and a shielded credit do not by themselves identify a withdrawal.
    let mut debit = pq;
    debit.tx_kind = "sent".into();
    debit.fee_state = super::super::transactions::TransactionFeeState::Unknown;
    debit.account_balance_delta = -110_000;
    let combined = history::combine(vec![ordinary], vec![debit], None).unwrap();
    assert_eq!(combined[0].display_amount, 10_000);
    assert!(combined[0].amount_includes_fee);
    assert!(combined[0].provisional);
    assert_ne!(combined[0].tx_kind, "shielded");
    assert_ne!(combined[0].tx_kind, "vault_withdrawal");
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
            r.legacy_change.is_some(),
            legacy_only || explicit_transparent
        );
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
        if let Some(LegacyChange::Internal(index, _)) = r.legacy_change {
            let exposed: bool = conn
                .query_row(
                    "SELECT exposed_at_height IS NOT NULL FROM addresses
                 WHERE key_scope=1 AND transparent_child_index=?1",
                    [index.index()],
                    |row| row.get(0),
                )
                .unwrap();
            assert!(exposed);
        }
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
        let txid = hex::encode(tx.txid().as_ref());
        let check_history = || {
            let rows = history::rows(f.path(), &f.uuid).unwrap();
            let row = rows.iter().find(|r| r.txid_hex == txid).unwrap();
            assert_eq!(row.display_amount, amount);
            if explicit_transparent || legacy_only {
                assert_eq!(row.tx_kind, "vault_deposit");
                assert_eq!(row.activity_pool.as_deref(), Some("transparent"));
                assert_eq!(row.account_balance_delta, -(p.fee_zatoshi as i64));
            } else {
                assert_eq!(row.tx_kind, "sent");
            }
        };
        check_history();
        if explicit_transparent {
            // Existing Vault funds stay spendable while the newly submitted
            // deposit is only a display credit. Debit the source just once.
            let balance =
                crate::api::sync::get_balance(f.path().into(), "regtest".into(), f.uuid.clone())
                    .unwrap();
            let home = balance.vault_home.unwrap();
            assert_eq!(home.transparent, Some(2_000_000 - amount - p.fee_zatoshi));
            assert_eq!(home.quantum_safe, Some(1_000_000 + amount));
            assert_eq!(home.quantum_safe_confirming, Some(amount));
            assert_eq!(balance.quantum_safe_spendable, Some(1_000_000));
            let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
            zcash_client_backend::data_api::wallet::decrypt_and_store_transaction(
                &WalletNetwork::Regtest,
                &mut db,
                &tx,
                Some(20.into()),
            )
            .unwrap();
            let write = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
            write
                .execute("DELETE FROM ext_vizor_bonsai_payments", [])
                .unwrap();
            check_history();
            assert_eq!(tx.pq_parts().unwrap().outputs().len(), 1);
            assert_eq!(tx.transparent_bundle().unwrap().vout.len(), 1);
            assert_eq!(
                tx.transparent_bundle().unwrap().vout[0].value().into_u64(),
                2_000_000 - amount - p.fee_zatoshi
            );
            // Restore just the seed and the two on-chain transactions. No local
            // address reservation, proposal, or send receipt survives this restore.
            let restored =
                Fixture::from_seed(false, 1, SecretVec::new(f.seed.expose_secret().to_vec()));
            restored.add_legacy(2_000_000);
            let mut db = open_wallet_db_for_read(restored.path(), WalletNetwork::Regtest).unwrap();
            zcash_client_backend::data_api::wallet::decrypt_and_store_transaction(
                &WalletNetwork::Regtest,
                &mut db,
                &tx,
                Some(20.into()),
            )
            .unwrap();
            let rows = history::rows(restored.path(), &restored.uuid).unwrap();
            let row = rows.iter().find(|r| r.txid_hex == txid).unwrap();
            assert_eq!(row.tx_kind, "vault_deposit");
            assert_eq!(row.display_amount, amount);
            assert_eq!(row.account_balance_delta, -(p.fee_zatoshi as i64));
            // Activity reads must recognize change stored as a Mainnet address.
            let change = tx.transparent_bundle().unwrap().vout[0]
                .recipient_address()
                .unwrap();
            let encode = |network: WalletNetwork| {
                zcash_keys::encoding::encode_transparent_address_p(&network, &change)
            };
            let write =
                open_wallet_raw_conn_with_timeout(restored.path(), READ_DB_BUSY_TIMEOUT).unwrap();
            let rename = |from: WalletNetwork, to: WalletNetwork| {
                let changed = write
                    .execute(
                        "UPDATE addresses SET cached_transparent_receiver_address=?2
                         WHERE cached_transparent_receiver_address=?1",
                        params![encode(from), encode(to)],
                    )
                    .unwrap();
                assert_eq!(changed, 1);
            };
            rename(WalletNetwork::Regtest, WalletNetwork::Main);
            let rows = super::super::transactions::get_transaction_history(
                restored.path(),
                WalletNetwork::Main,
                None,
                &restored.uuid,
            )
            .unwrap();
            rename(WalletNetwork::Main, WalletNetwork::Regtest);
            let row = rows.iter().find(|r| r.txid_hex == txid).unwrap();
            assert_eq!(row.tx_kind, "vault_deposit");
            assert_eq!(row.display_amount, amount);
            // A sync's spend search would see the restored change unspent through the tip.
            write
                .execute(
                    "UPDATE transparent_received_outputs SET max_observed_unspent_height = 20",
                    [],
                )
                .unwrap();
            let (remaining, fee) =
                quote_transparent(restored.path(), &restored.uuid, &restored.address, None)
                    .unwrap();
            assert_eq!(remaining + fee, 2_000_000 - amount - p.fee_zatoshi);
            let next = propose_transparent(
                restored.path(),
                &restored.uuid,
                &restored.address,
                remaining,
                "restored",
            )
            .unwrap();
            let request = REQUESTS.lock().unwrap()[&next.proposal_id].clone();
            assert_eq!(
                request.legacy,
                [(TransparentKeyScope::INTERNAL, internal_change_index(&r))]
            );
            let server = serve_legacy_funding(&request).await;
            let result = execute(
                restored.path(),
                &server.url,
                next.proposal_id,
                "restored",
                SecretVec::new(restored.seed.expose_secret().to_vec()),
            )
            .await
            .unwrap();
            assert_eq!(result.status, "broadcasted", "{:?}", result.message);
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
async fn seedless_discovery_retries_the_same_signed_bytes_after_settlement() {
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
    assert!(refresh_at(f.path(), &server.url, &f.uuid, None)
        .await
        .unwrap());
    assert_eq!(server.count("/SendTransaction"), sent + 1);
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

/// Pays `amount` of the fixture's 1,000,000-zatoshi coin to another wallet, or all of it,
/// then leaves the database as discovery does once block 21 has mined the payment: a
/// spender is indexed even when no output belongs to us. Read history before
/// and after the scan advances beyond expiry.
async fn mined_payment_rows(
    amount: Option<u64>,
) -> (
    crate::wallet::sync::transactions::TransactionInfo,
    crate::wallet::sync::transactions::TransactionInfo,
) {
    let f = Fixture::new();
    let account = keys::parse_account_uuid(&f.uuid).unwrap();
    let recipient = Fixture::new().address;
    let amount = match amount {
        Some(amount) => amount,
        None => quote(f.path(), &f.uuid, &recipient, None).unwrap().0,
    };
    let p = propose(f.path(), &f.uuid, &recipient, amount, "pay").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let result = execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "pay",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let raw: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    let tx = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8).unwrap();
    let txid = *tx.txid().as_ref();
    // The payment is unmined and due for a retry.
    conn.execute("UPDATE ext_vizor_bonsai_payments SET last_attempt=0", [])
        .unwrap();
    assert!(awaiting_rebroadcast(&conn, account, 20.into()).unwrap());

    conn.execute(
        "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(21,?1,1100,X'000000')",
        [vec![1u8; 32]],
    )
    .unwrap();
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_height=21,scanned_hash=?1",
        [vec![1u8; 32]],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES(?1,21,?2)",
        params![txid, raw],
    )
    .unwrap();
    // Only the optional change pays one of our keys.
    if let Some(change) = tx.pq_parts().unwrap().outputs().get(1) {
        conn.execute(
            "INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat)
             SELECT ?2,1,id,0,0,?3 FROM accounts WHERE uuid=?1",
            params![account.expose_uuid(), txid, change.value().into_u64()],
        )
        .unwrap();
    }
    conn.execute(
        "UPDATE pq_transparent_receipts SET spent_by=?1 WHERE txid<>?1",
        [txid],
    )
    .unwrap();
    // The wallet stops retrying the payment: it has seen it mined.
    assert!(!awaiting_rebroadcast(&conn, account, 21.into()).unwrap());

    let row = || {
        history::rows(f.path(), &f.uuid)
            .unwrap()
            .into_iter()
            .find(|r| r.txid_hex == hex::encode(txid))
            .unwrap()
    };
    let mined = row();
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
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_height=?1",
        [expiry + 1],
    )
    .unwrap();
    (mined, row())
}

#[tokio::test(flavor = "multi_thread")]
async fn a_mined_payment_with_change_is_reported_mined() {
    let (mined, later) = mined_payment_rows(Some(100_000)).await;
    assert_eq!(mined.mined_height, 21);
    assert_eq!(later.mined_height, 21);
    assert!(!later.expired_unmined);
}

#[tokio::test(flavor = "multi_thread")]
async fn spend_only_height_does_not_follow_the_scan_tip() {
    let (mined, later) = mined_payment_rows(None).await;
    assert_eq!(mined.mined_height, 21);
    assert_eq!(later.mined_height, 21);
    assert!(!later.expired_unmined);
}

#[path = "cross_pool_tests.rs"]
mod cross_pool_tests;
#[path = "shield_tests.rs"]
mod shield_tests;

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
    assert!(claim_execution(f.path(), p.proposal_id, "wrong-change").is_err());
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

#[tokio::test(flavor = "multi_thread")]
async fn wrong_database_is_rejected_before_loading_pq_seed() {
    let f = Fixture::new();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "owner").unwrap();
    let loaded = std::sync::atomic::AtomicBool::new(false);
    let result = super::super::send::execute_proposal_with_seed_loader(
        "other-wallet.db",
        "http://127.0.0.1:1",
        p.proposal_id,
        "owner",
        |_, _| {
            loaded.store(true, std::sync::atomic::Ordering::SeqCst);
            Err("must not load a seed".into())
        },
        None,
        None,
    )
    .await;
    assert!(result.is_err());
    assert!(!loaded.load(std::sync::atomic::Ordering::SeqCst));
    discard(p.proposal_id, "owner").unwrap();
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
        &shielded::rule(21.into()).unwrap(),
    )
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
        let max = select_quote(&mut max_source, None, device, MaxScope::Signable, quote).unwrap();
        assert_eq!(max_source.selected.len(), usize::from(limit), "{name}");
        assert_eq!(max.recipient_value.into_u64() + max.fee.into_u64(), total);

        let mut covered = source();
        select_quote(
            &mut covered,
            Some(max.recipient_value),
            device,
            MaxScope::Signable,
            quote,
        )
        .unwrap();
        assert_eq!(covered.selected.len(), usize::from(limit), "{name}");

        let Err(refused) = select_quote(
            &mut source(),
            Some(Zatoshis::from_u64(total).unwrap()),
            device,
            MaxScope::Signable,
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
        let displayed = refused
            .message
            .split("send up to ")
            .last()
            .unwrap()
            .strip_suffix(" TAZ now.")
            .unwrap();
        let (whole, fraction) = displayed.split_once('.').unwrap_or((displayed, ""));
        assert!(fraction.len() <= 8);
        assert_eq!(
            format!("{whole}{fraction:0<8}").parse::<u64>().unwrap(),
            max.recipient_value.into_u64()
        );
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

#[cfg(feature = "bonsai-hardware")]
#[test]
fn oversized_withdrawal_offers_the_highest_net_amount_that_requotes() {
    let f = Fixture::new();
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let height = 21.into();
    let to = shielded::destination(&db, id, &f.ironwood_address(), height).unwrap();
    let rule = shielded::rule(height).unwrap();
    let quote = |coins: &[SelectedCoin], amount| {
        payment::propose(
            &WalletNetwork::Regtest,
            height,
            coins,
            &to,
            amount,
            None,
            &rule,
        )
    };
    for (device, second, rest, count, expected) in [
        // Revision 3 rounds the combined input size. At 9,903 zats per
        // extra coin the best prefix has 25 inputs. Using all 32 leaves
        // 7 zats of dust when the amount is re-quoted against one coin.
        (Device::Ledger, 9_903, 9_903, 25, 988_672),
        // Within Keystone's limit only the second coin adds net value.
        (Device::Keystone, 10_010, 9_996, 2, 988_010),
        // Every extra coin costs more to spend than it contributes.
        (Device::Ledger, 9_000, 9_000, 1, 988_000),
        (Device::Keystone, 9_000, 9_000, 1, 988_000),
        // The second coin exactly covers its additional fee. Prefer one.
        (Device::Ledger, 10_000, 9_000, 1, 988_000),
    ] {
        let mut inputs = Inputs {
            selected: pq_coins(51),
            funding: vec![],
            legacy: vec![],
            pq_keys: vec![],
            locks: vec![],
        };
        for (i, input) in inputs.selected.iter_mut().enumerate() {
            let SelectedCoin::PqTransparent { coin, .. } = input else {
                unreachable!()
            };
            let value = match i {
                0 => 1_000_000,
                1 => second,
                _ => rest,
            };
            *coin = PqTxOut::new(
                Zatoshis::from_u64(value).unwrap(),
                coin.parameters(),
                *coin.commitment(),
            );
        }
        let error = select_quote(&mut inputs, None, Some(device), MaxScope::Vault, quote)
            .err()
            .unwrap();
        let Some(FailureCode::QuantumSafeSignerLimit(limit)) = error.code else {
            panic!("missing withdrawal suggestion: {error:?}");
        };
        assert_eq!(inputs.selected.len(), 51);
        let amount = Zatoshis::from_u64(limit.sendable_zatoshi).unwrap();
        let exact = select_quote(
            &mut inputs,
            Some(amount),
            Some(device),
            MaxScope::Signable,
            quote,
        )
        .unwrap();
        assert_eq!(exact.recipient_value.into_u64(), expected);
        assert_eq!(limit.coins as usize, count);
        assert_eq!(inputs.selected.len(), count);
        assert_eq!(exact.change_value, Zatoshis::ZERO);
    }
}

#[cfg(feature = "bonsai-hardware")]
#[test]
fn hardware_max_requotes_one_large_and_fifty_small_outputs() {
    use transparent::pq::{single_key, ParameterSet};
    let f = Fixture::new();
    let source = || {
        let mut selected = pq_coins(51);
        for (index, input) in selected.iter_mut().enumerate() {
            let SelectedCoin::PqTransparent {
                coin,
                public_key,
                outpoint,
                origin,
            } = input
            else {
                unreachable!()
            };
            *public_key = [7; 40];
            *origin = zcash_primitives::transaction::pq::pczt::KeyOrigin::new(
                [1; 32],
                333,
                vec![bonsai_network().coin_type(), 2, 0, 0],
                1,
                0,
            );
            if index > 0 {
                *outpoint = OutPoint::new([2; 32], index as u32 - 1);
            }
            *coin = PqTxOut::new(
                Zatoshis::const_from_u64(if index == 0 { 12_490_000 } else { 1_000_000 }),
                ParameterSet::Bonsai,
                single_key::commitment(ParameterSet::Bonsai, public_key).unwrap(),
            );
        }
        Inputs {
            selected,
            funding: vec![],
            legacy: vec![],
            pq_keys: vec![],
            locks: vec![],
        }
    };
    let quote = |coins: &[SelectedCoin], amount| quote_coins(&f, coins, amount);
    for (device, limit) in [(Device::Keystone, 8), (Device::Ledger, 32)] {
        let mut inputs = source();
        let max = select_quote(&mut inputs, None, Some(device), MaxScope::Signable, quote).unwrap();
        assert_eq!(inputs.selected.len(), limit);
        assert_eq!(
            max.recipient_value.into_u64() + max.fee.into_u64(),
            12_490_000 + (limit as u64 - 1) * 1_000_000
        );
        let mut at_limit = source();
        at_limit.truncate(limit);
        let full = select_quote(&mut at_limit, None, Some(device), MaxScope::Vault, quote).unwrap();
        assert_eq!(full.recipient_value, max.recipient_value);

        // The SDK rejects all 51 inputs before the device can inspect a payment.
        let mut oversized = source();
        assert!(matches!(
            quote(&oversized.selected, PaymentAmount::Max),
            Err(payment::PaymentError::TooLarge)
        ));
        let failure = select_quote(&mut oversized, None, Some(device), MaxScope::Vault, quote)
            .err()
            .unwrap();
        assert_eq!(oversized.selected.len(), 51);
        assert_eq!(
            failure.code,
            Some(FailureCode::QuantumSafeSignerLimit(SignerLimit {
                device: device.name(),
                coins: limit as u32,
                needed: 51,
                sendable_zatoshi: max.recipient_value.into_u64(),
            }))
        );
        assert!(
            select_quote(&mut oversized, None, None, MaxScope::Vault, quote)
                .err()
                .unwrap()
                .code
                .is_none()
        );

        // The network can quote the full payment, but the device cannot sign it.
        let mut preview = source();
        preview.truncate(limit + 1);
        let full = quote(&preview.selected, PaymentAmount::Max).unwrap();
        let capped = select_quote(&mut preview, None, Some(device), MaxScope::Vault, quote)
            .err()
            .unwrap();
        assert_eq!(preview.selected.len(), limit + 1);
        assert_eq!(
            full.recipient_value.into_u64() + full.fee.into_u64(),
            12_490_000 + limit as u64 * 1_000_000
        );
        let failure = select_quote(
            &mut preview,
            Some(full.recipient_value),
            Some(device),
            MaxScope::Signable,
            quote,
        )
        .err()
        .unwrap();
        assert_eq!(capped.code, failure.code);
        assert!(matches!(
            failure.code,
            Some(FailureCode::QuantumSafeSignerLimit(limit))
                if limit.sendable_zatoshi == max.recipient_value.into_u64()
        ));
        let exact = select_quote(
            &mut source(),
            Some(max.recipient_value),
            Some(device),
            MaxScope::Signable,
            quote,
        )
        .unwrap();
        assert_eq!(max.fee, exact.fee);
    }
}

#[test]
fn automatic_pq_refresh_requires_provisioned_keys() {
    let f = Fixture::new();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let provisioned = keys::parse_account_uuid(&f.uuid).unwrap();
    let unknown = keys::parse_account_uuid(&Uuid::new_v4().to_string()).unwrap();
    assert!(has_pq_keys(&conn, provisioned).unwrap());
    assert!(!has_pq_keys(&conn, unknown).unwrap());
}

/// A Regtest TEX address paying the P2PKH hash `[5; 20]`.
pub(super) fn tex_address() -> String {
    use zcash_address::ToAddress;
    zcash_address::ZcashAddress::from_tex(zcash_protocol::consensus::NetworkType::Regtest, [5; 20])
        .to_string()
}

fn signed_tex_pair(conn: &rusqlite::Connection) -> (Transaction, Transaction) {
    let (a, b): (Vec<u8>, Vec<u8>) = conn
        .query_row(
            "SELECT p.signed_tx,m.payment_tx FROM pq_transparent_proposals p JOIN ext_vizor_bonsai_payments m ON m.proposal_id=p.id",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    let read =
        |raw: &[u8]| Transaction::read(raw, zcash_protocol::consensus::BranchId::Nu8).unwrap();
    (read(&a), read(&b))
}

/// A Vault payment to TEX funds an ephemeral address (leg A) that pays the TEX
/// (leg B). After A is accepted the ordinary wallet holds both legs and resubmits B,
/// and Activity shows the pair as one Vault payment.
#[tokio::test(flavor = "multi_thread")]
async fn software_vault_payment_to_tex_hops_through_an_ephemeral_address() {
    let f = Fixture::new();
    let to = tex_address();
    let b_fee = tex::fee(21.into()).unwrap().into_u64();
    assert_eq!(
        quote_pq(f.path(), &f.uuid, &to, Some(100_000)).unwrap(),
        (100_000, 10_000 + b_fee)
    );
    let (max, max_fee) = quote_pq(f.path(), &f.uuid, &to, None).unwrap();
    assert_eq!(max + max_fee, 1_000_000);
    assert!(
        propose(f.path(), &f.uuid, &to, 100_000, "send").is_err(),
        "only Vault funds may pay TEX"
    );

    let p = propose_pq(f.path(), &f.uuid, &to, 100_000, "send").unwrap();
    assert_eq!(p.fee_zatoshi, 10_000 + b_fee);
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
    assert_eq!((result.broadcasted_count, result.total_count), (2, 2));
    assert_eq!(server.count("/SendTransaction"), 2);

    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let (a, b) = signed_tex_pair(&conn);
    assert_eq!(result.txids, format!("{},{}", a.txid(), b.txid()));
    let funding = &a.transparent_bundle().unwrap().vout;
    assert_eq!(funding.len(), 1);
    assert_eq!(funding[0].value().into_u64(), 100_000 + b_fee);
    let payment = b.transparent_bundle().unwrap();
    assert_eq!(payment.vin.len(), 1);
    assert_eq!(
        payment.vin[0].prevout(),
        &OutPoint::new(*a.txid().as_ref(), 0)
    );
    assert_eq!(payment.vout.len(), 1);
    assert_eq!(payment.vout[0].value().into_u64(), 100_000);
    assert_eq!(
        payment.vout[0].recipient_address(),
        Some(transparent::address::TransparentAddress::PublicKeyHash(
            [5; 20]
        ))
    );
    assert_eq!(b.expiry_height(), a.expiry_height());

    // The ordinary wallet holds both legs, B spends the ephemeral output, and B is
    // resubmitted until it is mined or expires.
    let stored = |txid: zcash_protocol::TxId| -> u32 {
        conn.query_row(
            "SELECT COUNT(*) FROM transactions WHERE txid=?1",
            [txid.as_ref()],
            |r| r.get(0),
        )
        .unwrap()
    };
    assert_eq!((stored(a.txid()), stored(b.txid())), (1, 1));
    let spent: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM transparent_received_output_spends s
             JOIN transactions t ON t.id_tx=s.transaction_id WHERE t.txid=?1",
            [b.txid().as_ref()],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(spent, 1);
    assert!(
        crate::wallet::sync::transactions::get_resubmittable_txs(f.path(), 21)
            .unwrap()
            .iter()
            .any(|t| t.txid_bytes == b.txid().as_ref())
    );

    let rows = crate::wallet::sync::transactions::get_transaction_history(
        f.path(),
        WalletNetwork::Regtest,
        None,
        &f.uuid,
    )
    .unwrap();
    let b_hex = hex::encode(b.txid().as_ref());
    assert!(
        !rows.iter().any(|r| r.txid_hex == b_hex),
        "leg B has no row of its own"
    );
    let a_hex = hex::encode(a.txid().as_ref());
    let a_rows: Vec<_> = rows.iter().filter(|r| r.txid_hex == a_hex).collect();
    assert_eq!(a_rows.len(), 1);
    assert_eq!(
        (a_rows[0].tx_kind.as_str(), a_rows[0].display_amount),
        ("sent", 100_000)
    );

    // The payment stays pending once A mines, until B does.
    conn.execute(
        "INSERT INTO pq_transparent_transactions (txid,mined_height,raw) VALUES (?1,5,X'00')",
        [a.txid().as_ref()],
    )
    .unwrap();
    let height = || {
        let rows = super::history::rows(f.path(), &f.uuid).unwrap();
        rows.iter()
            .find(|r| r.txid_hex == a_hex)
            .unwrap()
            .mined_height
    };
    assert_eq!(height(), 0);
    conn.execute(
        "UPDATE transactions SET mined_height=min_observed_height WHERE txid=?1",
        [b.txid().as_ref()],
    )
    .unwrap();
    let b_height: u64 = conn
        .query_row(
            "SELECT mined_height FROM transactions WHERE txid=?1",
            [b.txid().as_ref()],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(height(), b_height);
}

/// Cancelled TEX reviews return their ephemeral address, so they cannot exhaust
/// the ephemeral gap limit.
#[test]
fn cancelled_tex_review_returns_its_ephemeral_address() {
    let f = Fixture::new();
    let to = tex_address();
    let conn = open_readonly_conn(f.path()).unwrap();
    for _ in 0..25 {
        let p = propose_pq(f.path(), &f.uuid, &to, 100_000, "flow").unwrap();
        super::super::pczt::discard_proposal(p.proposal_id, "flow").unwrap();
        let exposed: u32 = conn
            .query_row(
                "SELECT COUNT(*) FROM addresses WHERE key_scope=2 AND exposed_at_height IS NOT NULL",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(exposed, 0);
    }
}

/// A result names both signed transactions even if neither has reached the server.
async fn queued_tex_payment(
    server: &crate::wallet::sync_engine::test_lwd::CapturingLwd,
    inject: &str,
    accepted: u32,
) -> Fixture {
    let f = Fixture::new();
    let p = propose_pq(f.path(), &f.uuid, &tex_address(), 100_000, "tex").unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute_batch(inject).unwrap();
    let result = execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "tex",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    let (a, b) = signed_tex_pair(&conn);
    assert_eq!(result.txids, format!("{},{}", a.txid(), b.txid()));
    assert_eq!(
        (result.broadcasted_count, result.total_count),
        (accepted, 2)
    );
    let status = if accepted == 0 {
        "pending_broadcast"
    } else {
        "partial_broadcast"
    };
    assert_eq!(result.status, status, "{:?}", result.message);
    f
}

#[tokio::test(flavor = "multi_thread")]
async fn tex_receipt_survives_a_failed_broadcast_check() {
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    // Make the proposal expire between signing and the SDK's broadcast check.
    queued_tex_payment(
        &server,
        "CREATE TRIGGER expire_signed AFTER UPDATE OF txid ON ext_vizor_bonsai_payments
         BEGIN UPDATE pq_transparent_proposals SET expiry_height=1 WHERE id=NEW.proposal_id; END",
        0,
    )
    .await;
    assert_eq!(server.count("/SendTransaction"), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn tex_receipt_survives_rejection_of_either_leg() {
    use crate::wallet::sync_engine::test_lwd::CapturingLwd;
    let first = CapturingLwd::start_for_bonsai_rejecting_at_tip(20, [0; 32]).await;
    queued_tex_payment(&first, "", 0).await;
    assert_eq!(first.count("/SendTransaction"), 1);

    let second = CapturingLwd::start_for_bonsai_rejecting_payment(20).await;
    let f = queued_tex_payment(&second, "", 1).await;
    assert_eq!(second.count("/SendTransaction"), 2);
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let (_, b) = signed_tex_pair(&conn);
    assert!(
        crate::wallet::sync::transactions::get_resubmittable_txs(f.path(), 21)
            .unwrap()
            .iter()
            .any(|t| t.txid_bytes == b.txid().as_ref())
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn tex_handoff_resubmission_checks_relay_margin_on_the_sending_route() {
    use crate::wallet::sync_engine::test_lwd::CapturingLwd;
    let _route = crate::network_privacy::test_route_policy::lock_route_policy();
    let server = CapturingLwd::start_for_bonsai_rejecting_payment(20).await;
    let f = queued_tex_payment(&server, "", 1).await;
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let (a, b) = signed_tex_pair(&conn);
    let expiry = u32::from(b.expiry_height());
    // Funding is accounted for. Only the recipient transaction needs relay.
    let excluded = std::collections::HashSet::from([a.txid().as_ref().to_vec()]);
    for (wallet_tip, server_tip, sends) in [
        (expiry - 4, expiry - 3, 0),
        (expiry - 3, expiry - 4, 0),
        (expiry - 4, expiry - 4, 1),
    ] {
        let route = CapturingLwd::start_for_bonsai(server_tip.into()).await;
        let stats = crate::wallet::sync::resubmit_pending_transactions(
            WalletNetwork::Regtest,
            f.path(),
            &route.url,
            &mut route.client.clone(),
            wallet_tip,
            &excluded,
            || false,
        )
        .await;
        assert_eq!(stats.attempted, 1);
        assert_eq!(route.count("/SendTransaction"), sends);
        assert_eq!(stats.succeeded, sends);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn tex_receipt_survives_failed_hand_off_and_recovery() {
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let f = queued_tex_payment(
        &server,
        "CREATE TRIGGER reject_hand_off BEFORE INSERT ON transactions
         BEGIN SELECT RAISE(ABORT,'injected hand-off failure'); END",
        1,
    )
    .await;
    assert_eq!(server.count("/SendTransaction"), 2);
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let (a, b) = signed_tex_pair(&conn);
    conn.execute_batch("DROP TRIGGER reject_hand_off").unwrap();

    // The initial submission must have checked the channel again between legs.
    let requests = server.requests();
    let sends: Vec<_> = requests
        .iter()
        .enumerate()
        .filter_map(|(i, path)| path.ends_with("/SendTransaction").then_some(i))
        .collect();
    assert!(requests[sends[0] + 1..sends[1]]
        .iter()
        .any(|path| path.ends_with("/GetLatestBlock")));

    // The local wallet still has time, but this route is inside the relay
    // margin. Do not send B or hand it to ordinary recovery on a failed check.
    let late = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(u64::from(
        u32::from(b.expiry_height()) - 3,
    ))
    .await;
    rebroadcast_against(&f, &late.url).await;
    assert!(late.count("/GetLatestBlock") > 0);
    assert_eq!(late.count("/SendTransaction"), 0);
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    assert!(db.get_transaction(b.txid()).unwrap().is_none());
    drop(db);

    rebroadcast_against(&f, &server.url).await;
    assert_eq!(server.count("/SendTransaction"), 3);
    for tx in [a, b] {
        assert_eq!(leg_status(&f, tx.txid()).0, None);
    }
}

/// When leg A's first broadcast doesn't go through, its rebroadcast also submits
/// leg B and hands both to the ordinary wallet.
#[tokio::test(flavor = "multi_thread")]
async fn rebroadcast_hands_off_a_pending_tex_payment() {
    let (f, server, _) = unsent_tex_payment(false).await;
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let held = || -> u32 {
        conn.query_row(
            "SELECT COUNT(*) FROM transactions t JOIN ext_vizor_bonsai_payments m ON t.txid=unhex(m.payment_txid)",
            [],
            |r| r.get(0),
        )
        .unwrap()
    };
    assert_eq!(held(), 0);
    let sent = server.count("/SendTransaction");
    rebroadcast_against(&f, &server.url).await;
    assert_eq!(server.count("/SendTransaction"), sent + 2);
    assert_eq!(held(), 1);
}

/// A signed TEX payment whose send stopped before leg A's receipt was saved, so neither
/// leg reached the ordinary wallet. With `mined`, the Vault then saw A mined at height 5.
async fn unsent_tex_payment(
    mined: bool,
) -> (
    Fixture,
    crate::wallet::sync_engine::test_lwd::CapturingLwd,
    zcash_protocol::TxId,
) {
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let f = queued_tex_payment(
        &server,
        "CREATE TRIGGER reject_receipt BEFORE UPDATE OF txid ON ext_vizor_bonsai_payments
         BEGIN SELECT RAISE(ABORT,'injected receipt failure'); END",
        0,
    )
    .await;
    assert_eq!(server.count("/SendTransaction"), 0);
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute_batch("DROP TRIGGER reject_receipt").unwrap();
    let raw: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    let a = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8)
        .unwrap()
        .txid();
    if mined {
        conn.execute(
            "UPDATE ext_vizor_bonsai_payments SET txid=?1",
            [hex::encode(a.as_ref())],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO pq_transparent_transactions (txid,mined_height,raw) VALUES (?1,5,?2)",
            params![a.as_ref(), raw],
        )
        .unwrap();
    }
    (f, server, a)
}

/// A payment that expired before leg B reached the ordinary wallet still records both
/// legs, B unsent, as a crash after an earlier submission may have lost a B that mined.
/// A counts as mined only once B's status is known: recorded alone, its output, spent
/// by B, would look spendable.
#[tokio::test(flavor = "multi_thread")]
async fn an_expired_tex_payment_records_both_legs() {
    let (f, server, a) = unsent_tex_payment(true).await;
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute("UPDATE pq_transparent_proposals SET expiry_height=1", [])
        .unwrap();
    let b_raw: Vec<u8> = conn
        .query_row(
            "SELECT payment_tx FROM ext_vizor_bonsai_payments",
            [],
            |r| r.get(0),
        )
        .unwrap();
    let b = Transaction::read(b_raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8)
        .unwrap()
        .txid();
    let sent = server.count("/SendTransaction");
    rebroadcast_against(&f, &server.url).await;
    assert_eq!(server.count("/SendTransaction"), sent, "B is past expiry");
    assert_eq!(
        (leg_status(&f, a), leg_status(&f, b)),
        ((None, None), (None, None))
    );
    let a_hex = hex::encode(a.as_ref());
    let height = || {
        super::history::rows(f.path(), &f.uuid)
            .unwrap()
            .into_iter()
            .find(|r| r.txid_hex == a_hex)
            .unwrap()
            .mined_height
    };
    assert_eq!(height(), 0);

    // Once both legs are past expiry, the B that did mine is found.
    conn.execute("UPDATE transactions SET expiry_height=10", [])
        .unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_serving(
        20,
        vec![(*b.as_ref(), b_raw, 6)],
    )
    .await;
    rebroadcast_against(&f, &server.url).await;
    assert_eq!(
        (leg_status(&f, a).0, leg_status(&f, b).0),
        (Some(5), Some(6))
    );
    assert_eq!(height(), 6);
}

/// A leg A that mined before its payment was handed off goes into the ordinary
/// wallet unmined while leg B can still mine, so its spent output can't look
/// spendable if the wallet stops checking B.
#[tokio::test(flavor = "multi_thread")]
async fn a_funding_leg_mined_before_hand_off_is_stored_unmined() {
    let (f, server, a) = unsent_tex_payment(true).await;
    let sent = server.count("/SendTransaction");
    rebroadcast_against(&f, &server.url).await;
    assert_eq!(
        server.count("/SendTransaction"),
        sent + 2,
        "both legs submitted"
    );
    assert_eq!(leg_status(&f, a), (None, None));
}
/// A TEX payment sent and handed off, whose leg A the Vault then saw mined at height
/// 5 while the ordinary wallet, back after a long absence, holds both legs unmined
/// and past their expiry. Returns the fixture, A, and B with its raw bytes.
async fn tex_payment_back_after_expiry(
) -> (Fixture, zcash_protocol::TxId, zcash_protocol::TxId, Vec<u8>) {
    let f = Fixture::new();
    let p = propose_pq(f.path(), &f.uuid, &tex_address(), 100_000, "tex").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    execute(
        f.path(),
        &server.url,
        p.proposal_id,
        "tex",
        SecretVec::new(f.seed.expose_secret().to_vec()),
    )
    .await
    .unwrap();
    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let (a, b): (Vec<u8>, Vec<u8>) = conn
        .query_row(
            "SELECT p.signed_tx,m.payment_tx FROM pq_transparent_proposals p JOIN ext_vizor_bonsai_payments m ON m.proposal_id=p.id",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    let txid = |raw: &[u8]| {
        Transaction::read(raw, zcash_protocol::consensus::BranchId::Nu8)
            .unwrap()
            .txid()
    };
    let (a_id, b_id) = (txid(&a), txid(&b));
    conn.execute(
        "INSERT INTO pq_transparent_transactions (txid,mined_height,raw) VALUES (?1,5,?2)",
        params![a_id.as_ref(), a],
    )
    .unwrap();
    conn.execute("UPDATE transactions SET expiry_height=10", [])
        .unwrap();
    (f, a_id, b_id, b)
}

/// An Activity page stays valid across an unrelated write once a TEX payment's leg B
/// is in the ordinary wallet, which the page index leaves out.
#[tokio::test(flavor = "multi_thread")]
async fn activity_snapshot_survives_a_write_beside_a_tex_payment() {
    let (f, a, _, _) = tex_payment_back_after_expiry().await;
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let index =
        super::super::transactions::history_pages::index(f.path(), WalletNetwork::Regtest, id)
            .unwrap();
    open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT)
        .unwrap()
        .execute_batch("CREATE TABLE unrelated_write(x)")
        .unwrap();
    let page = super::super::transactions::history_pages::rows(
        f.path(),
        WalletNetwork::Regtest,
        id,
        &index.snapshot_id,
        &[hex::encode(a.as_ref())],
    )
    .unwrap();
    assert!(!page.stale);
}

/// Runs the Vault's pending-payment pass for `f`'s account against `url`.
async fn rebroadcast_against(f: &Fixture, url: &str) {
    let mut db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let mut client = zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient::new(
        tonic::transport::Endpoint::from_shared(url.to_string()).unwrap().connect_lazy(),
    );
    rebroadcast_pending(
        f.path(),
        &mut client,
        url,
        &mut db,
        keys::parse_account_uuid(&f.uuid).unwrap(),
    )
    .await
    .unwrap();
}

/// Each leg's mined height and the height the wallet saw it missing at.
fn leg_status(f: &Fixture, txid: zcash_protocol::TxId) -> (Option<u32>, Option<u32>) {
    open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT)
        .unwrap()
        .query_row(
            "SELECT mined_height, confirmed_unmined_at_height FROM transactions WHERE txid=?1",
            [txid.as_ref()],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap()
}

/// Back after a long absence, the wallet asks once about leg B and records both
/// legs mined, so A's ephemeral address counts as used.
#[tokio::test(flavor = "multi_thread")]
async fn a_mined_tex_payment_is_recorded_after_a_long_absence() {
    let (f, a, b, b_raw) = tex_payment_back_after_expiry().await;
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_serving(
        20,
        vec![(*b.as_ref(), b_raw, 6)],
    )
    .await;
    rebroadcast_against(&f, &server.url).await;
    assert_eq!(server.count("/GetTransaction"), 1);
    assert_eq!(
        (leg_status(&f, a).0, leg_status(&f, b).0),
        (Some(5), Some(6))
    );
    let a_hex = hex::encode(a.as_ref());
    let rows = super::history::rows(f.path(), &f.uuid).unwrap();
    assert_eq!(
        rows.iter()
            .find(|r| r.txid_hex == a_hex)
            .unwrap()
            .mined_height,
        6
    );

    rebroadcast_against(&f, &server.url).await;
    assert_eq!(
        server.count("/GetTransaction"),
        1,
        "a recorded payment isn't asked about again"
    );
}

/// When leg B never mined, the wallet records it missing past its expiry along with
/// A, so A's coins at the ephemeral address are spendable again.
#[tokio::test(flavor = "multi_thread")]
async fn a_tex_payment_whose_second_leg_expired_frees_its_funding() {
    let (f, a, b, _) = tex_payment_back_after_expiry().await;
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    rebroadcast_against(&f, &server.url).await;
    assert_eq!(leg_status(&f, a).0, Some(5));
    assert_eq!(leg_status(&f, b), (None, Some(20)));
}

/// If leg B's status can't be read, neither leg is recorded: A mined beside a B
/// that looks expired would count A's spent output as spendable.
#[tokio::test(flavor = "multi_thread")]
async fn a_tex_payment_stays_unrecorded_without_its_second_legs_status() {
    let (f, a, b, _) = tex_payment_back_after_expiry().await;
    rebroadcast_against(&f, "http://127.0.0.1:1").await;
    assert_eq!(
        (leg_status(&f, a), leg_status(&f, b)),
        ((None, None), (None, None))
    );
}
