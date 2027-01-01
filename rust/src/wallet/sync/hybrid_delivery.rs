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

// Ordinary and hybrid payments can share the same Ironwood receiver. Only
// show the label when the wallet can open this action using hybrid delivery.
pub(crate) fn received(
    db: &rusqlite::Connection,
    uuid: &[u8],
    txid: &[u8],
    index: i64,
) -> Option<bool> {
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
        .map(|_| true)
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
