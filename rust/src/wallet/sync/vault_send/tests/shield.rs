//! A Vault shield takes the hardware shielding round and policy: at most one
//! Vault round of transparent inputs per Shield action, as Ledger takes its
//! serializer's limit, and the shielding expiry that Keystone and Ledger get
//! from `create_shield_transparent_pczt`.

use super::*;
use transparent::keys::IncomingViewingKey as _;

/// Gives the Vault account `count` confirmed UTXOs at its first external
/// address.
fn put_utxos(path: &str, uuid: &str, count: u8) {
    use transparent::bundle::{OutPoint, TxOut};
    use zcash_client_backend::{data_api::WalletWrite, wallet::WalletTransparentOutput};
    let n = WalletNetwork::Test;
    let source = identity(path, n, uuid).unwrap();
    let key = zcash_keys::keys::UnifiedFullViewingKey::decode(
        &n,
        &source.effective_watch_ufvk().unwrap(),
    )
    .unwrap();
    let external = key
        .p2pkh()
        .unwrap()
        .derive_external_ivk()
        .unwrap()
        .default_address()
        .0;
    let mut db = open_wallet_db_for_read(path, n).unwrap();
    for i in 0..count {
        db.put_received_transparent_utxo(
            &WalletTransparentOutput::from_parts(
                OutPoint::new([i.wrapping_add(1); 32], 0),
                TxOut::new(
                    zcash_protocol::value::Zatoshis::const_from_u64(1_000_000),
                    external.script().into(),
                ),
                Some((TIP - 5).into()),
                None,
                None,
                None,
            )
            .unwrap(),
        )
        .unwrap();
    }
}

fn shield_shape(id: u64) -> (usize, usize) {
    let store = crate::wallet::sync::PROPOSAL_STORE.lock().unwrap();
    let step = &store.proposals.get(&id).unwrap().proposal.steps().head;
    (
        step.transparent_inputs().len(),
        step.balance().proposed_change().len(),
    )
}

#[test]
fn a_vault_shield_takes_one_round_and_leaves_the_rest_for_the_next() {
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let uuid = fund_account_with(path, false);
    let round = vizor_vault_protocol::MAX_ACTION_SIGNATURES;
    put_utxos(path, &uuid, u8::try_from(round + 1).unwrap());
    let first = crate::api::sync::propose_vault_shield(
        path.into(),
        "test".into(),
        uuid.clone(),
        "a".into(),
    )
    .map_err(|e| e.message)
    .unwrap();
    let (inputs, outputs) = shield_shape(first);
    assert_eq!(inputs, round);
    // Vault keeps the ordinary change split; only Ledger takes one output.
    assert!(outputs > 1, "{outputs} shielded outputs");
    // The first round holds its inputs; the next Shield takes what is left.
    let second = crate::api::sync::propose_vault_shield(
        path.into(),
        "test".into(),
        uuid.clone(),
        "b".into(),
    )
    .map_err(|e| e.message)
    .unwrap();
    assert_eq!(shield_shape(second).0, 1);
    crate::wallet::sync::pczt::discard_proposal(second, "b").unwrap();
    crate::wallet::sync::pczt::discard_proposal(first, "a").unwrap();
}

/// The wallet's scan trails the server's tip by more than a send's expiry
/// delta. An ordinary send proposal is expired against that tip; a shield is
/// rebuilt at the live target, as Keystone's and Ledger's are.
#[tokio::test(flavor = "multi_thread")]
async fn a_vault_shield_takes_the_shielding_expiry_against_the_live_tip() {
    let n = WalletNetwork::Test;
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let uuid = fund_account_with(path, false);
    put_utxos(path, &uuid, 1);
    // Past the expiry a send proposal at the wallet's target would get.
    let delta =
        zcash_primitives::transaction::builder::default_tx_expiry_delta(&n, (TIP + 1).into());
    let live_tip = TIP + delta + 2;
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
        n,
        u64::from(live_tip),
    )
    .await;
    let id = tokio::task::block_in_place(|| {
        crate::api::sync::propose_vault_shield(
            path.into(),
            "test".into(),
            uuid.clone(),
            FLOW.into(),
        )
    })
    .map_err(|e| e.message)
    .unwrap();
    let payment = Payment::prepare(
        path.into(),
        &server.url,
        "test",
        uuid,
        id,
        FLOW.into(),
        VaultRequestQrProfile::Mobile,
    )
    .await
    .unwrap_or_else(|e| panic!("{e}"));
    let prepared = payment.prepared_transactions().unwrap();
    assert_eq!(prepared.len(), 1);
    assert!(prepared[0].1 > live_tip + 1, "{prepared:?}");
    payment.cancel().unwrap();
}
