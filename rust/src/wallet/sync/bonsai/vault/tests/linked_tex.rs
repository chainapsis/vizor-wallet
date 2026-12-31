use super::*;
use crate::wallet::{sync::vault_send::Payment, vault::qr_transport::VaultRequestQrProfile};

const NETWORK: WalletNetwork = WalletNetwork::Test;
fn to() -> String {
    zcash_keys::address::Address::Tex([0x74; 20])
        .to_zcash_address(&NETWORK)
        .to_string()
}

#[tokio::test]
async fn vault_tex_checks_the_live_target_before_releasing_the_request() {
    let _network = crate::wallet::network::enter_pq_network(NETWORK);
    let vault = Vault::funded(&[1_000_000]);
    let id = propose(vault.path(), &vault.uuid, &to(), 100_000, "send")
        .unwrap()
        .proposal_id;
    let prepare = |url| {
        Payment::prepare(
            vault.path().into(),
            url,
            "test",
            vault.uuid.clone(),
            id,
            "send".into(),
            VaultRequestQrProfile::Mobile,
        )
    };
    assert_eq!(
        prepare("").await.err().unwrap(),
        "vault_request_network_unavailable"
    );
    assert!(REQUESTS.lock().unwrap()[&id].state == RequestState::Ready);
    let expiry = Pczt::parse(
        &REQUESTS.lock().unwrap()[&id].envelope,
        &NETWORK,
        (TIP + 1).into(),
    )
    .unwrap()
    .expiry_height();
    // The wallet is still at TIP, but the server's next block leaves only
    // two blocks for relay.
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_on(
        NETWORK,
        u64::from(u32::from(expiry) - 3),
        HASH,
    )
    .await;
    assert_eq!(
        prepare(&server.url).await.err().unwrap(),
        "vault_response_expired"
    );
    assert_eq!(server.count("/SendTransaction"), 0);
    assert!(!REQUESTS.lock().unwrap().contains_key(&id));
}

#[tokio::test(flavor = "multi_thread")]
async fn vault_reviews_and_signs_both_tex_transactions_in_one_round() {
    let _network = crate::wallet::network::enter_pq_network(NETWORK);
    let vault = Vault::funded(&[1_000_000]);
    let proposal = crate::api::sync::propose_send(
        vault.path().into(),
        "test".into(),
        vault.uuid.clone(),
        "send".into(),
        to(),
        100_000,
        None,
        Some("quantum_safe_only".into()),
    )
    .unwrap();
    let server = signing_server().await;
    let mut payment = Payment::prepare(
        vault.path().into(),
        &server.url,
        "test",
        vault.uuid.clone(),
        proposal.proposal_id,
        "send".into(),
        VaultRequestQrProfile::Mobile,
    )
    .await
    .unwrap();
    let body = payment.request().unwrap();
    let reviewed = vault.review(&body);
    assert_eq!(payment.progress(), (1, 1, 2));
    assert_eq!(reviewed.review().verified_intermediates().len(), 1);
    assert_eq!(reviewed.review().fee_zat(), proposal.fee_zatoshi);
    assert!(reviewed
        .member_reviews()
        .nth(1)
        .unwrap()
        .1
        .payment()
        .unwrap()
        .outputs
        .iter()
        .any(|o| o.address == to() && o.amount_zat == 100_000));
    let response = sign_frames(&vault, &body);
    let signed = SigningRoundResponse::decode_for_pending(&response, true).unwrap();
    assert_eq!(signed.children().len(), 2);
    for (child, pool) in signed
        .children()
        .iter()
        .zip([PoolId::QuantumSafe, PoolId::Transparent])
    {
        assert_eq!(child.signatures().len(), 1);
        assert_eq!(child.signatures()[0].pool, pool);
    }
    let mut corrupt = response.to_vec();
    *corrupt.last_mut().unwrap() ^= 1;
    assert!(payment.accept(&corrupt).is_err());
    assert!(payment.accept(&response).unwrap());
    let result = payment.broadcast(&server.url, None, None).await.unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    assert_eq!((result.broadcasted_count, result.total_count), (2, 2));
    assert_eq!(server.count("/SendTransaction"), 2);
    let conn = open_readonly_conn(vault.path()).unwrap();
    let (a, b): (Vec<u8>, Vec<u8>) = conn
        .query_row(
            "SELECT signed_tx, payment_tx FROM pq_transparent_proposals p
         JOIN ext_vizor_bonsai_payments t ON p.id=t.proposal_id",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    let a = Transaction::read(a.as_slice(), BranchId::Nu8).unwrap();
    let b = Transaction::read(b.as_slice(), BranchId::Nu8).unwrap();
    assert_eq!(a.version(), zcash_primitives::transaction::TxVersion::V7);
    assert_eq!(b.version(), zcash_primitives::transaction::TxVersion::V5);
    let parent_sig = a.pq_parts().unwrap().inputs()[0].script_sig();
    let child_sig = b.transparent_bundle().unwrap().vin[0].script_sig();
    assert!(!parent_sig.0 .0.is_empty());
    assert!(!child_sig.0 .0.is_empty());
    assert_eq!(result.txids, format!("{},{}", a.txid(), b.txid()));
    let rows = history::rows(vault.path(), &vault.uuid).unwrap();
    // The shared history row tracks the funding txid and confirms with B.
    let parent = hex::encode(a.txid().as_ref());
    let child = hex::encode(b.txid().as_ref());
    let recorded: String = conn
        .query_row(
            "SELECT payment_txid FROM ext_vizor_bonsai_payments WHERE txid=?1",
            [&parent],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(recorded, child);
    assert!(!rows.iter().any(|r| r.txid_hex == child));
    let row = rows.iter().find(|r| r.txid_hex == parent).unwrap();
    assert_eq!(
        (row.display_amount, row.fee),
        (100_000, reviewed.review().fee_zat())
    );
}

#[test]
fn tex_child_spends_exactly_the_signed_bonsai_intermediate() {
    let _network = crate::wallet::network::enter_pq_network(NETWORK);
    let vault = Vault::funded(&[1_000_000]);
    let (max, fee) =
        quote_vault_max(vault.path(), &vault.uuid, &to(), "quantum_safe_only").unwrap();
    assert_eq!(max + fee, 1_000_000);
    let proposal = propose_pq(vault.path(), &vault.uuid, &to(), max, "send").unwrap();
    let round = V7Round::prepare(
        vault.path(),
        proposal.proposal_id,
        "send",
        "test",
        &vault.uuid,
    )
    .unwrap()
    .unwrap();
    let body = round.request().unwrap();
    let request = SigningRoundRequest::decode(&body).unwrap();
    let height = (TIP + 1).into();
    let parent = Pczt::parse(request.children()[0].request().pczt(), &NETWORK, height).unwrap();
    let (signed, _) = signed_envelope(
        parent,
        &round.request,
        &vault.sign(&body).encode().unwrap(),
        height,
    )
    .unwrap();
    let a = Pczt::parse(&signed, &NETWORK, height)
        .unwrap()
        .finalize()
        .unwrap()
        .extract()
        .unwrap();
    let b = ::pczt::Pczt::parse(request.children()[1].request().pczt()).unwrap();
    assert_eq!(*b.global().tx_version(), 5);
    let [bridge] = a.transparent_bundle().unwrap().vout.as_slice() else {
        panic!("single intermediate")
    };
    let [input] = b.transparent().inputs().as_slice() else {
        panic!("single input")
    };
    assert_eq!(input.prevout_txid(), a.txid().as_ref());
    assert_eq!(*input.prevout_index(), 0);
    assert_eq!(*input.value(), bridge.value().into_u64());
    assert_eq!(input.script_pubkey(), &bridge.script_pubkey().0 .0);
    assert_eq!(*b.global().expiry_height(), u32::from(a.expiry_height()));
    let [out] = b.transparent().outputs().as_slice() else {
        panic!("single recipient")
    };
    assert_eq!(*out.value(), max);
    assert_eq!(out.user_address().as_deref(), Some(to().as_str()));
    round.cancel().unwrap();
    assert!(proposal_locks::reserved_ephemeral_addresses(vault.path())
        .unwrap()
        .is_empty());
}
