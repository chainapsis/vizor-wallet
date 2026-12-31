//! Send from an old Ironwood note through Wallet's retained HWKS draft.
use super::*;

#[test]
#[ignore = "external mobile ABI: scripts/vault-e2e/run.sh -- nu9"]
fn pays_recipient_and_scans_switched_change() {
    activate_testnet();
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .on_thread_start(activate_testnet)
        .build()
        .unwrap()
        .block_on(run());
}

async fn run() {
    let mut peer = Peer::spawn_sim("base", false);
    let qr = peer.scan();
    let source = AccountExport::decode(&qr).unwrap();
    let keys = source.shielded_viewing_keys().unwrap().unwrap();
    let mut f = key_switch::funded_from_qr(qr, false).await;
    let switched = keys.payment_viewing_key();
    let recipient = UnifiedSpendingKey::from_seed(&TEST, &[9; 64], zip32::AccountId::ZERO)
        .unwrap()
        .to_unified_full_viewing_key();
    let to = recipient
        .default_address(receive_address_request())
        .unwrap()
        .0;
    let address = to.encode(&TEST);
    let amount = 200_000;
    let payment = f.vault_pay(&address).unwrap();
    let change = 1_000_000 - amount - payment.fee_zatoshi;
    let owner = prepare(&f, payment.proposal_id).await;
    let request = SigningRoundRequest::decode(&retained_test_request(&owner)).unwrap();
    let (_, digest) = hwks::header(request.children()[0].request().body()).unwrap();
    settle(&mut peer, &mut f, owner, "key_switch", |c| {
        assert_eq!(c["self_upgrade_only"], false);
        assert_eq!(c["external_outputs"].as_array().unwrap().len(), 1);
        assert_eq!(c["external_outputs"][0]["amount_zat"], amount);
        assert!(c["external_outputs"][0]["address"] == address);
        assert_eq!(c["moved_to_new_keys_zat"], change);
        assert_eq!(c["fee_zat"], payment.fee_zatoshi);
        assert!(c["sighash"] == hex::encode(digest));
    })
    .await;
    peer.close();
    let sent = f.sent();
    let output = sent
        .ironwood_joinsplits()
        .unwrap()
        .outputs()
        .next()
        .unwrap();
    let ivk = recipient
        .orchard()
        .unwrap()
        .to_ivk(Scope::External)
        .prepare();
    let (paid, receiver, _) = zcash_note_encryption::try_note_decryption(
        &IronwoodDomain::for_rho(output.rho),
        &ivk,
        output.output,
    )
    .unwrap();
    assert!(receiver == *to.orchard().unwrap());
    assert_eq!(paid.value().inner(), amount);
    assert_eq!(received(&sent, switched, Scope::Internal), change);
    assert_eq!(f.spendable(), change);
}
