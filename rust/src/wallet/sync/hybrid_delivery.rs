use orchard::{
    bundle::opaque_payloads::OpaquePayload,
    keys::{FullViewingKey, Scope},
    note::Rho,
};
use prost::Message;
use zcash_client_backend::proto::{compact_formats::CompactTx, ironwood::IronwoodProjection};
use zcash_keys::hybrid::{delivery::CompactCandidate, HybridViewingKey, PQHybridIronwood};
use zcash_protocol::consensus::NetworkType;

pub(crate) fn recipient(address: &str) -> bool {
    PQHybridIronwood::parse(NetworkType::Test, address).is_some()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Receipt {
    pub by_pir: bool,
}

// Ordinary and hybrid payments can share the same Ironwood receiver. Only
// show the label when the wallet can open this action using hybrid delivery.
pub(crate) fn received(
    db: &rusqlite::Connection,
    uuid: &[u8],
    txid: &[u8],
    index: i64,
) -> Option<Receipt> {
    // Explicit self-payments can also be marked as change. Check the external
    // receiver scope, then verify the exact action selected by Activity.
    let (recipient, key, bytes): ([u8; 43], [u8; 96], Vec<u8>) = db
        .query_row(
            "SELECT n.switched_recipient, k.fvk, h.compact
         FROM ironwood_received_notes n
         JOIN accounts a ON a.id=n.account_id
         JOIN switched_ironwood_keys k ON k.account_id=a.id
         JOIN transactions t ON t.id_tx=n.transaction_id
         JOIN hybrid_compact_transactions h ON h.txid=t.txid AND h.height=t.mined_height
         JOIN blocks b ON b.height=h.height AND b.hash=h.block_hash
         WHERE a.uuid=?1 AND t.txid=?2 AND n.action_index=?3 AND n.recipient_key_scope=0",
            rusqlite::params![uuid, txid, index],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .ok()?;
    let tx = CompactTx::decode(bytes.as_slice()).ok()?;
    if tx.txid != txid || tx.ironwood_bundle_variant != 1 {
        return None;
    }
    let i = usize::try_from(index).ok()?;
    let action = tx
        .validated_ironwood(IronwoodProjection::Supplemental)
        .ok()?
        .outputs()
        .nth(i)?;
    let payload = OpaquePayload::from_bytes(action.opaque_payload.to_vec()).ok()?;
    let candidate = CompactCandidate::new(
        action.cmx().ok()?,
        &action.ephemeral_key().ok()?,
        Rho::from_nf_old(action.nf().ok()?),
        &payload,
    );
    let fvk = FullViewingKey::from_bytes(&key)?;
    let receiver =
        Option::<orchard::Address>::from(orchard::Address::from_raw_address_bytes(&recipient))?;
    let scope = Scope::External;
    let at = fvk.to_ivk(scope).diversifier_index(&receiver)?;
    let viewing = HybridViewingKey::new(fvk);
    let (address, kem) = viewing.derive((scope, at));
    let prefix = action.ciphertext.try_into().ok()?;
    candidate
        .trial_decrypt(prefix, &viewing.prepare(scope), &kem, address.ironwood())
        .map(|_| Receipt {
            by_pir: discovered_by_pir(db, uuid, txid, index),
        })
}

#[test]
fn only_a_valid_devnet_hybrid_address_gets_the_label() {
    let spending = orchard::keys::SpendingKey::from_bytes([19; 32]).unwrap();
    let viewing = HybridViewingKey::new(FullViewingKey::from(&spending));
    let address = viewing.receiver_at(0u32, Scope::External);
    let encoded = address.encode(NetworkType::Test);
    assert!(recipient(&encoded));
    assert!(!recipient(&encoded[..encoded.len() - 1]));
    assert!(!recipient(&address.encode(NetworkType::Main)));
}

// Only attribute a verified incoming action when the current block has completed
// PIR coverage and no competing scan or local transaction source. Older wallets
// without discovery tables can still show the encryption label.
fn discovered_by_pir(db: &rusqlite::Connection, uuid: &[u8], txid: &[u8], index: i64) -> bool {
    db.query_row(
        "SELECT EXISTS (
            SELECT 1 FROM transactions t
            JOIN blocks b ON b.height=t.mined_height
            JOIN hybrid_discovered_blocks d ON d.height=b.height AND d.block_hash=b.hash
            JOIN ironwood_received_notes n ON n.transaction_id=t.id_tx
            JOIN accounts a ON a.id=n.account_id
            WHERE a.uuid=?1 AND t.txid=?2 AND n.action_index=?3 AND n.is_change=0
              AND d.awaits_height IS NULL AND t.raw IS NULL
              AND NOT EXISTS (SELECT 1 FROM hybrid_scanned_blocks f
                              WHERE f.height=b.height AND f.block_hash=b.hash)
              AND NOT EXISTS (SELECT 1 FROM sent_notes s WHERE s.transaction_id=t.id_tx)
        )",
        rusqlite::params![uuid, txid, index],
        |row| row.get(0),
    )
    .unwrap_or(false)
}

#[test]
fn pir_requires_unambiguous_coverage_for_the_received_action() {
    let db = rusqlite::Connection::open_in_memory().unwrap();
    let found = || discovered_by_pir(&db, &[1], &[2], 3);
    assert!(!found());
    db.execute_batch(
        "CREATE TABLE transactions AS SELECT 1 id_tx, x'02' txid, 10 mined_height, NULL raw;
         CREATE TABLE blocks AS SELECT 10 height, x'aa' hash;
         CREATE TABLE accounts AS SELECT 4 id, x'01' uuid;
         CREATE TABLE ironwood_received_notes AS SELECT 1 transaction_id, 4 account_id,
             3 action_index, 0 is_change;
         CREATE TABLE sent_notes(transaction_id);
         CREATE TABLE hybrid_scanned_blocks(height, block_hash);
         CREATE TABLE hybrid_discovered_blocks(height, block_hash, awaits_height);",
    )
    .unwrap();
    assert!(!found());
    db.execute_batch("INSERT INTO hybrid_discovered_blocks VALUES(10,x'aa',NULL)")
        .unwrap();
    assert!(found());
    assert!(!discovered_by_pir(&db, &[1], &[2], 4));
    assert!(!discovered_by_pir(&db, &[5], &[2], 3));
    for competing_evidence in [
        "UPDATE hybrid_discovered_blocks SET awaits_height=11",
        "UPDATE blocks SET hash=x'bb'",
        "UPDATE ironwood_received_notes SET is_change=1",
        "UPDATE transactions SET raw=x'ff'",
        "INSERT INTO sent_notes VALUES(1)",
        "INSERT INTO hybrid_scanned_blocks VALUES(10,x'aa')",
    ] {
        db.execute_batch("BEGIN").unwrap();
        db.execute_batch(competing_evidence).unwrap();
        assert!(!found(), "{competing_evidence}");
        db.execute_batch("ROLLBACK").unwrap();
    }
}
