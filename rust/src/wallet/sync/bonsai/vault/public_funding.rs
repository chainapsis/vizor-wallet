//! Synthetic funding for the external Vault peer tests, from the public test
//! account's QR keys only. The coins exist only in the local test database.
use super::*;
use transparent::bundle::OutPoint;
use zcash_client_backend::{data_api::WalletWrite, wallet::WalletTransparentOutput};
use zcash_primitives::transaction::v7::{PqParts, PqTxOut, V7Fields};
const HASH: [u8; 32] = [0; 32];

/// Provisions the account's first Quantum-Safe key from its QR and marks the
/// Quantum-Safe index scanned to `tip`.
fn provision(network: WalletNetwork, tip: u32, path: &str, uuid: &str, scanned: bool) {
    let id = keys::parse_account_uuid(uuid).unwrap();
    let mut db = open_wallet_db_for_read(path, network).unwrap();
    db.update_chain_tip(tip.into()).unwrap();
    let first = PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap();
    assert!(provision_shared(path, network, &mut db, id, first).unwrap());
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
    if !scanned {
        // No compact blocks: the index anchors at a synthetic tip block.
        conn.execute(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(?1,?2,1000,X'000000')",
            params![tip, HASH],
        )
        .unwrap();
    }
    conn.execute(
        "UPDATE pq_transparent_accounts SET initial_scan_required=0,target_height=?1,
         target_hash=(SELECT hash FROM blocks WHERE height=?1)",
        params![tip],
    )
    .unwrap();
    let activation = u32::from(
        zcash_protocol::consensus::Parameters::activation_height(
            &network,
            zcash_protocol::consensus::NetworkUpgrade::Nu8,
        )
        .unwrap(),
    );
    conn.execute(
        "UPDATE pq_transparent_keys SET scanned_start=max((SELECT birthday_height FROM accounts WHERE accounts.id=account_id),?2),
         scanned_height=?1,scanned_hash=(SELECT hash FROM blocks WHERE height=?1)",
        params![tip, activation],
    )
    .unwrap();
}

/// Provisions the first key and gives it one confirmed Quantum-Safe coin per
/// value, as a scan of `tip` would record them.
pub(crate) fn fund_on(
    network: WalletNetwork,
    tip: u32,
    path: &str,
    uuid: &str,
    public: [u8; 40],
    values: &[u64],
) {
    let id = keys::parse_account_uuid(uuid).unwrap();
    provision(network, tip, path, uuid, false);
    let key = key_record(network, 0, public).unwrap();
    let receiver = BonsaiReceiver::from_provisioned_key(&network, &key, (tip + 1).into()).unwrap();
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
    for (n, value) in values.iter().enumerate() {
        let funding = funding(n as u8, *value, *receiver.commitment());
        let mut raw = vec![];
        funding.write(&mut raw).unwrap();
        conn.execute(
            "INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES(?1,?2,?3)",
            params![funding.txid().as_ref(), tip - 20, raw],
        )
        .unwrap();
        conn.execute("INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat) SELECT ?2,0,id,0,0,?3 FROM accounts WHERE uuid=?1",params![id.expose_uuid(),funding.txid().as_ref(),value]).unwrap();
    }
}

/// Provisions the first key of an account whose Ironwood notes a scan of
/// `tip` already recorded.
pub(crate) fn provision_scanned(network: WalletNetwork, tip: u32, path: &str, uuid: &str) {
    provision(network, tip, path, uuid, true);
}

/// One confirmed transparent coin of `value` at the account's first external
/// address, with its funding transaction, which is returned.
pub(crate) fn transparent_coin(
    network: WalletNetwork,
    path: &str,
    uuid: &str,
    value: u64,
    height: u32,
) -> Transaction {
    let id = keys::parse_account_uuid(uuid).unwrap();
    let mut db = open_wallet_db_for_read(path, network).unwrap();
    let receivers = db.get_transparent_receivers(id, true, false).unwrap();
    let address = *receivers
        .iter()
        .find(|(_, m)| {
            m.scope() == Some(TransparentKeyScope::EXTERNAL) && m.address_index().is_some()
        })
        .unwrap()
        .0;
    let coin = transparent::bundle::TxOut::new(
        Zatoshis::from_u64(value).unwrap(),
        address.script().into(),
    );
    let funding = TransactionData::<Authorized>::from_parts(
        zcash_primitives::transaction::TxVersion::V5,
        BranchId::Nu8,
        0,
        0.into(),
        Some(transparent::bundle::Bundle {
            vin: vec![transparent::bundle::TxIn::from_parts(
                OutPoint::new([100; 32], 0),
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
    db.put_received_transparent_utxo(
        &WalletTransparentOutput::from_parts(
            OutPoint::new(*funding.txid().as_ref(), 0),
            coin,
            Some(height.into()),
            None,
            None,
            None,
        )
        .unwrap(),
    )
    .unwrap();
    let mut raw = vec![];
    funding.write(&mut raw).unwrap();
    open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)
        .unwrap()
        .execute(
            "UPDATE transactions SET raw=?2 WHERE txid=?1",
            params![funding.txid().as_ref(), raw],
        )
        .unwrap();
    funding
}

fn funding(n: u8, value: u64, commitment: [u8; 32]) -> Transaction {
    TransactionData::<Authorized>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        0.into(),
        Some(transparent::bundle::Bundle {
            vin: vec![transparent::bundle::TxIn::from_parts(
                OutPoint::new([7 + n; 32], 0),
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
                Zatoshis::from_u64(value).unwrap(),
                transparent::pq::ParameterSet::Bonsai,
                commitment,
            )],
        )),
    )
    .unwrap()
    .freeze()
    .unwrap()
}
