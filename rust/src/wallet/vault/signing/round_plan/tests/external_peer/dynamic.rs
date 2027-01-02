use super::*;
use crate::api::vault_send::{prepare_vault_payment, retained_test_request};
use crate::wallet::sync::{open_wallet_db_for_read, stored_proposal_lock};
pub(super) enum Action {
    Cancel,
    Deny,
    Disconnect,
    Approve,
    RejectThenRetry,
}
pub(super) async fn ordinary(tex: bool, action: Action) {
    let mut peer = match action {
        Action::Approve | Action::RejectThenRetry => Peer::spawn_sim("base", false),
        _ => Peer::new(if tex { "tex-review" } else { "ordinary-review" }),
    };
    let qr = peer.scan();
    use zcash_address::ToAddress;
    use zcash_client_backend::data_api::{
        chain::{scan_cached_blocks, ChainState},
        testing::{AddressType, InitialChainState, IronwoodFvk, TestBuilder},
        WalletWrite,
    };
    use zcash_client_sqlite::testing::{db::TestDbFactory, BlockCache};
    use zcash_primitives::block::BlockHash;
    use zcash_protocol::{
        consensus::{NetworkUpgrade::*, Parameters},
        local_consensus::LocalNetwork,
        value::Zatoshis,
    };
    let n = WalletNetwork::Test;
    let height = |u| n.activation_height(u);
    let network = LocalNetwork {
        overwinter: height(Overwinter),
        sapling: height(Sapling),
        blossom: height(Blossom),
        heartwood: height(Heartwood),
        canopy: height(Canopy),
        nu5: height(Nu5),
        nu6: height(Nu6),
        nu6_1: height(Nu6_1),
        nu6_2: height(Nu6_2),
        nu6_3: height(Nu6_3),
        nu7: height(Nu7),
        nu8: height(Nu8),
        nu9: height(Nu9),
    };
    let below = 4_590_000u32;
    let initial = ChainState::empty(below.into(), BlockHash([0; 32]));
    let mut chain = TestBuilder::new()
        .with_network(network)
        .with_data_store_factory(TestDbFactory::default())
        .with_block_cache(BlockCache::new())
        .with_initial_chain_state(|_, _| InitialChainState {
            chain_state: initial.clone(),
            prior_sapling_roots: vec![],
            prior_orchard_roots: vec![],
        })
        .with_account_having_current_birthday()
        .build();
    let source = AccountExport::decode(&qr).unwrap().admit(n).unwrap();
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let uuid = import_vault_account(
        path.into(),
        "test".into(),
        "Synthetic".into(),
        qr.clone(),
        u64::from(below + 1),
    )
    .unwrap()
    .account_uuid;
    assert!(
        find_existing_vault_account(path.into(), "test".into(), qr)
            .unwrap()
            .map(|m| m.account_uuid)
            .as_ref()
            == Some(&uuid)
    );
    let ufvk = zcash_keys::keys::UnifiedFullViewingKey::decode(
        &n,
        &source.account().effective_watch_ufvk().unwrap(),
    )
    .unwrap();
    let fvk = IronwoodFvk(ufvk.orchard().unwrap().clone());
    let (first, _, _) = chain.generate_next_block(
        &fvk,
        AddressType::DefaultExternal,
        Zatoshis::const_from_u64(1_000_000),
    );
    for _ in 0..12 {
        chain.generate_empty_block();
    }
    let tip = first + 12;
    let mut db = open_wallet_db_for_read(path, n).unwrap();
    db.update_chain_tip(tip).unwrap();
    scan_cached_blocks(&n, chain.cache(), &mut db, first, &initial, 13).unwrap();
    drop(db);
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
        n,
        u64::from(u32::from(tip)),
    )
    .await;
    let to = zcash_keys::address::Address::Transparent(
        transparent::address::TransparentAddress::PublicKeyHash([7; 20]),
    )
    .to_zcash_address(&n)
    .to_string();
    let to = if tex {
        zcash_address::ZcashAddress::from_tex(n.network_type(), [7; 20]).to_string()
    } else {
        to
    };
    let flow = "host-payment";
    let proposal = crate::api::sync::propose_send(
        path.into(),
        "test".into(),
        uuid.clone(),
        flow.into(),
        to.clone(),
        100_000,
        None,
        Some("shielded_only".into()),
    )
    .unwrap();
    let id = proposal.proposal_id;
    let prepare = || {
        prepare_vault_payment(
            path.into(),
            server.url.clone(),
            "test".into(),
            uuid.clone(),
            id,
            flow.into(),
            VaultRequestQrProfile::Mobile,
            None,
        )
    };
    let payment = prepare().await.unwrap();
    assert!(prepare().await.is_err());
    assert!(!stored_proposal_lock(id, flow).unwrap().inputs.is_empty());
    check_rows(path, 1);
    let plan = payment.request().unwrap();
    assert_eq!(plan.original_count, if tex { 2 } else { 1 });
    let t = &plan.transport;
    if matches!(action, Action::Disconnect) {
        let frame = t.next_request_frame().unwrap();
        peer.expect(json!({"op":"feed","frame":frame}), "progress");
        // Close stdin during reassembly. No cancel event or approval may follow.
        peer.finish(20);
    } else {
        review(&mut peer, t);
        if peer.version == 2 && matches!(action, Action::Deny) {
            peer.reject();
            peer.close();
        } else if peer.version == 2 && !matches!(action, Action::Cancel) {
            let original = retained_test_request(&payment);
            let mut observed = peer.review(&original);
            observed.ordinary(tex, &to, proposal.fee_zatoshi, &original);
            if matches!(action, Action::RejectThenRetry) {
                peer.reject();
                // The response is still absent. Cycle the original transport
                // through a fresh review without preparing another payment.
                assert!(payment.accept(t, None).is_err());
                check_rows(path, 1);
                review(&mut peer, t);
                let retry = peer.review(&original);
                retry.ordinary(tex, &to, proposal.fee_zatoshi, &original);
                assert!(observed.binding == retry.binding);
                observed = retry;
            }
            peer.approve(&observed.binding);
            let response = super::parity::receive(
                &mut peer,
                t,
                vizor_vault_protocol::MessageKind::RoundResponse,
            );
            assert!(response.is_some());
            assert!(payment.accept(t, response.clone()).unwrap());
            assert!(payment.accept(t, response).is_err() && payment.request().is_err());
            peer.close();
        } else if matches!(action, Action::Deny) {
            let r = peer.send(json!({"op":"approve","review_seq":peer.seq}));
            assert!(
                r.event == "error"
                    && r.stage.as_deref() == Some("fixture")
                    && r.code.as_deref() == Some("not_allowed")
            );
            peer.finish(20)
        } else {
            peer.expect(json!({"op":"cancel"}), "cancelled");
            peer.finish(0)
        }
    }
    if !matches!(action, Action::Approve | Action::RejectThenRetry) {
        assert!(payment
            .accept(
                t,
                Some(include_bytes!("../../../../fixtures/independent/response.pb").to_vec())
            )
            .is_err());
    }
    check_rows(path, 1);
    payment.cancel().unwrap();
    payment.cancel().unwrap();
    t.cancel().unwrap();
    assert!(
        t.next_request_frame().is_err()
            && payment.request().is_err()
            && payment.accept(t, None).is_err()
    );
    assert!(stored_proposal_lock(id, flow).is_err() && prepare().await.is_err());
    check_rows(path, 0);
    assert_eq!(server.count("/SendTransaction"), 0);
    file.close().unwrap();
}
fn review(peer: &mut Peer, t: &VaultRoundTransport) {
    for _ in 0..256 {
        let f = t.next_request_frame().unwrap();
        let r = peer.send(json!({"op":"feed","frame":f}));
        if r.event == "reviewed" {
            return;
        }
        assert!(
            r.event == "progress",
            "unexpected peer event at {}: {:?}/{:?}",
            peer.seq,
            r.stage,
            r.code
        );
    }
    panic!("request cap")
}
fn check_rows(path: &str, count: u32) {
    let conn =
        rusqlite::Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
            .unwrap();
    let queries: &[&str] = &[
        "SELECT count(*) FROM vizor_send_proposal_locks",
        "SELECT count(*) FROM ironwood_received_notes WHERE lock_owner IS NOT NULL",
    ];
    for q in queries {
        assert_eq!(
            conn.query_row(q, [], |r| r.get::<_, u32>(0)).unwrap(),
            count
        )
    }
    if count == 0 {
        assert_eq!(
            conn.query_row(
                "SELECT count(*) FROM vizor_send_ephemeral_reservations",
                [],
                |r| r.get::<_, u32>(0)
            )
            .unwrap(),
            0
        )
    }
}
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
async fn external_ordinary_cancel() {
    ordinary(false, Action::Cancel).await
}
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
async fn external_tex_deny() {
    ordinary(true, Action::Deny).await
}
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
async fn external_peer_eof() {
    ordinary(false, Action::Disconnect).await
}
