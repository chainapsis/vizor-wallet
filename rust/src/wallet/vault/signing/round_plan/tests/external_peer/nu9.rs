//! NU9 public Testnet scenarios through the simulator's mobile ABI.
use super::*;
use crate::{
    api::vault_send::{prepare_vault_payment, retained_test_request, VaultPayment},
    wallet::{
        addresses::receive_address_request,
        keys::parse_account_uuid,
        sync::{
            key_switch::{self, activate_testnet, Fixture, HEIGHT},
            open_wallet_db_for_read,
        },
        vault::hwks,
    },
};
use orchard::{
    keys::{FullViewingKey, Scope},
    note_encryption::IronwoodDomain,
};
use vizor_vault_protocol::{
    signing_round::ShieldedAuthorization, AccountCommitment, Message, MessageKind, NetworkId,
    RequestFormat,
};
use zcash_client_backend::{data_api::WalletRead, pq_shielded::OldPool};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_primitives::transaction::{Transaction, TxVersion};

const TEST: WalletNetwork = WalletNetwork::Test;
const FLOW: &str = "flow";
const PAY_AND_UPGRADE: &[u8] = include_bytes!("../../../../fixtures/pay-and-upgrade.hwks");

#[test]
#[ignore = "external mobile ABI: scripts/vault-e2e/run.sh -- nu9"]
fn account_export_and_legacy_rescan() {
    activate_testnet();
    for (network, name, wire) in [
        (TEST, "test", "testnet"),
        (WalletNetwork::Main, "main", "mainnet"),
    ] {
        let mut peer = Peer::on_network("base", false, wire);
        let qr = peer.scan_on(name);
        peer.close();
        let decoded = AccountExport::decode(&qr).unwrap();
        let keys = decoded.shielded_viewing_keys().unwrap().unwrap();
        let Message::AccountExport(mut legacy) =
            Message::decode_for_kind(MessageKind::Account, &qr).unwrap()
        else {
            panic!("missing account export")
        };
        assert!(legacy.shielded_pq_keys.take().is_some());
        for rescan in [false, true] {
            if rescan && network != TEST {
                continue;
            }
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("wallet.db").display().to_string();
            let bytes = if rescan {
                Message::AccountExport(legacy.clone())
                    .encode_zeroizing()
                    .unwrap()
                    .to_vec()
            } else {
                qr.clone()
            };
            let uuid = import_vault_account(
                path.clone(),
                name.into(),
                "Vault".into(),
                bytes,
                HEIGHT.into(),
            )
            .unwrap()
            .account_uuid;
            let missing =
                || vault_new_keys_missing(path.clone(), name.into(), uuid.clone()).unwrap();
            let status =
                || vault_account_quantum_safe_keys(path.clone(), name.into(), qr.clone()).unwrap();
            if rescan {
                assert!(missing());
                assert_eq!(status(), "add_shielded");
                assert_eq!(
                    add_vault_account_quantum_safe_keys(
                        uuid.clone(),
                        path.clone(),
                        name.into(),
                        qr.clone()
                    )
                    .unwrap(),
                    uuid
                );
            }
            assert!(!missing());
            let id = parse_account_uuid(&uuid).unwrap();
            let db = open_wallet_db_for_read(&path, network).unwrap();
            let switched = db.get_switched_ironwood_keys().unwrap();
            let profile = db.get_switched_viewing_keys(id).unwrap();
            if network == TEST {
                assert_eq!(status(), "same");
                assert!(profile.unwrap().to_bytes() == keys.to_bytes());
                assert!(switched.get(&id) == Some(keys.payment_viewing_key()));
            } else {
                assert_eq!(status(), "none");
                assert!(profile.is_none());
                assert!(!switched.contains_key(&id));
            }
        }
    }
}

fn feed(peer: &mut Peer, transport: &VaultRoundTransport) -> Reply {
    let count = transport.request_playback().unwrap().frame_count;
    for i in 0..count {
        let frame = transport.next_request_frame().unwrap();
        let reply = peer.send(json!({"op":"feed","frame":frame}));
        if i + 1 == count {
            return reply;
        }
        assert_eq!(reply.event, "progress");
    }
    panic!("empty request")
}

fn sign(
    peer: &mut Peer,
    transport: &VaultRoundTransport,
    original: &[u8],
    purpose: &str,
    check: impl FnOnce(&serde_json::Value),
) -> Vec<u8> {
    let reply = feed(peer, transport);
    assert_eq!(
        reply.event, "reviewed",
        "{:?}/{:?}",
        reply.stage, reply.code
    );
    let review = peer.bound_review(original, purpose);
    assert_eq!(review.content["account"], 0);
    check(&review.content);
    let count = peer.approve(&review.binding);
    let mut response = None;
    for slot in 1..=count {
        let frame = peer.frame(MessageKind::RoundResponse);
        let progress = transport.receive_response_frame(frame).unwrap();
        assert!(!progress.native_receipt);
        if slot == count {
            response = progress.response;
        } else {
            assert!(progress.response.is_none());
            assert!(
                progress.unique_fragments > 0
                    && progress.unique_fragments < progress.expected_fragments
            );
        }
    }
    peer.expect(json!({"op":"done"}), "ready");
    let bytes = response.expect("missing authorization");
    assert_eq!(bytes.len().div_ceil(882), count as usize);
    let request = SigningRoundRequest::decode(original).unwrap();
    let response = SigningRoundResponse::decode_for_request(&bytes, &request, false).unwrap();
    assert!(hex::encode(response.aggregate_review_hash().as_bytes()) == review.binding);
    match response.children()[0].authorization().unwrap() {
        ShieldedAuthorization::KeySwitch(proof) => {
            assert_eq!(purpose, "key_switch");
            assert!((50_000..65_000).contains(&proof.len()));
        }
        ShieldedAuthorization::PqShielded(sig) => {
            assert_eq!(purpose, "pq_shielded");
            assert_eq!(sig.len(), 8954);
        }
    }
    bytes
}

async fn prepare(f: &Fixture, id: u64) -> VaultPayment {
    prepare_vault_payment(
        f.path(),
        f.server.url.clone(),
        "test".into(),
        f.account.clone(),
        id,
        FLOW.into(),
        VaultRequestQrProfile::Mobile,
        None,
    )
    .await
    .unwrap()
}

// Decrypt the captured transaction independently of the Wallet balance scan.
fn received(tx: &Transaction, key: &FullViewingKey, scope: Scope) -> u64 {
    let ivk = key.to_ivk(scope).prepare();
    tx.ironwood_joinsplits()
        .unwrap()
        .outputs()
        .filter_map(|out| {
            zcash_note_encryption::try_note_decryption(
                &IronwoodDomain::for_rho(out.rho),
                &ivk,
                out.output,
            )
            .map(|(note, _, _)| note.value().inner())
        })
        .sum()
}

async fn settle(
    peer: &mut Peer,
    f: &mut Fixture,
    owner: VaultPayment,
    purpose: &str,
    check: impl FnOnce(&serde_json::Value),
) {
    let plan = owner.request().unwrap();
    let bytes = sign(
        peer,
        &plan.transport,
        &retained_test_request(&owner),
        purpose,
        check,
    );
    assert!(owner.accept(&plan.transport, Some(bytes)).unwrap());
    let expected = owner.prepared_transactions().unwrap().remove(0);
    let sent = owner
        .broadcast(f.server.url.clone(), None, None)
        .await
        .unwrap();
    assert_eq!(sent.status, "broadcasted");
    let tx = f.sent();
    assert_eq!(tx.version(), TxVersion::V7);
    assert_eq!(tx.txid().to_string(), expected.txid);
    f.mine(Some(&tx), 12);
    f.scan();
}

#[test]
#[ignore = "external mobile ABI: scripts/vault-e2e/run.sh -- nu9"]
fn cancel_retry_self_upgrade_then_pq_shielded_and_hybrid_payments() {
    activate_testnet();
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .on_thread_start(activate_testnet)
        .build()
        .unwrap()
        .block_on(async {
            let mut peer = Peer::spawn_sim("base", false);
            let qr = peer.scan();
            let keys = AccountExport::decode(&qr)
                .unwrap()
                .shielded_viewing_keys()
                .unwrap()
                .unwrap();
            let mut f = key_switch::funded_from_qr(qr, true).await;
            let path = f.path();
            let mut moved = 0;
            for (pool, amount, orchard_spends) in [
                (OldPool::Orchard, 500_000, 1),
                (OldPool::Ironwood, 1_000_000, 0),
            ] {
                let batch = key_switch::get_plan(&path, TEST, &f.account, pool)
                    .unwrap()
                    .remove(0);
                assert_eq!(batch.input_zatoshi, amount);
                let reserve = || {
                    key_switch::propose(
                        &path,
                        TEST,
                        &f.account,
                        pool,
                        FLOW,
                        batch.input_zatoshi,
                        batch.fee_zatoshi,
                    )
                };
                let cancel = prepare(&f, reserve().unwrap().proposal_id).await;
                assert!(reserve().is_err());
                cancel.cancel().unwrap();
                assert!(cancel.request().is_err());
                let owner = prepare(&f, reserve().unwrap().proposal_id).await;
                let value = amount - batch.fee_zatoshi;
                settle(&mut peer, &mut f, owner, "key_switch", |c| {
                    assert_eq!(c["self_upgrade_only"], true);
                    assert_eq!(c["external_outputs"], json!([]));
                    assert_eq!(c["orchard_spends"], orchard_spends);
                    assert_eq!(c["moved_to_new_keys_zat"], value);
                    assert_eq!(c["fee_zat"], batch.fee_zatoshi);
                })
                .await;
                moved += value;
                assert_eq!(
                    received(&f.sent(), keys.payment_viewing_key(), Scope::Internal),
                    value
                );
                assert!(key_switch::get_plan(&path, TEST, &f.account, pool)
                    .unwrap()
                    .is_empty());
            }
            assert_eq!(f.spendable(), moved);
            let recipient = UnifiedSpendingKey::from_seed(&TEST, &[9; 64], zip32::AccountId::ZERO)
                .unwrap()
                .to_unified_full_viewing_key();
            let address = recipient
                .default_address(receive_address_request())
                .unwrap()
                .0
                .encode(&TEST);
            let payment = f.vault_pay(&address).unwrap();
            let owner = prepare(&f, payment.proposal_id).await;
            let remaining = moved - 200_000 - payment.fee_zatoshi;
            let change = std::cell::Cell::new(0);
            settle(&mut peer, &mut f, owner, "pq_shielded", |c| {
                assert_eq!(c["funded_notes"], 1);
                assert_eq!(c["rule_min_fee_zat"], payment.fee_zatoshi);
                assert_eq!(c["fee_zat"], payment.fee_zatoshi);
                assert!(c["payment"]["address"] == address);
                assert_eq!(c["payment"]["amount_zat"], 200_000);
                assert_eq!(c["payment"]["memo"], "Lunch");
                change.set(c["change_zat"].as_u64().unwrap());
            })
            .await;
            let tx = f.sent();
            assert_eq!(
                received(&tx, recipient.orchard().unwrap(), Scope::External),
                200_000
            );
            assert_eq!(
                received(&tx, keys.payment_viewing_key(), Scope::Internal),
                change.get()
            );
            assert_eq!(f.spendable(), remaining);
            assert_eq!(f.server.sent_transactions().len(), 3);

            // Replay NU9 with the opaque payload coverage advertised by the server.
            use zcash_client_backend::{data_api::chain::ChainState, pq_shielded::hybrid_ironwood};
            use zcash_protocol::consensus::Parameters;
            let prior = ChainState::empty(
                (HEIGHT - 4).into(),
                zcash_primitives::block::BlockHash([0; 32]),
            );
            f.scan_with_payloads(&prior);
            let mine = key_switch::hybrid_receive_address(
                &path,
                TEST,
                parse_account_uuid(&f.account).unwrap(),
                false,
            )
            .unwrap()
            .unwrap();
            let reply = peer.send(json!({"op":"verify_address","payload":mine}));
            let Some(simulator::Event::Address(result)) = reply.sim else {
                panic!("missing hybrid address result")
            };
            assert!(result.address == mine);
            assert_eq!(result.verdict, 1);
            assert_eq!(
                result.orchard_keys,
                vizor_vault_core::address_check::OrchardKeys::Switched as u32
            );
            assert_eq!(
                result.receiver_mask,
                vizor_vault_core::address_check::PQ_HYBRID_IRONWOOD
            );

            let viewing = hybrid_ironwood::ViewingKey::new(recipient.orchard().unwrap().clone());
            let address = viewing
                .receiver_at(0u32, Scope::External)
                .encode(TEST.network_type());
            let payment = f.vault_pay(&address).unwrap();
            let owner = prepare(&f, payment.proposal_id).await;
            settle(&mut peer, &mut f, owner, "pq_shielded", |c| {
                assert_eq!(c["hybrid_encrypted"], true);
                assert!(c["payment"]["address"] == address);
                assert_eq!(c["payment"]["amount_zat"], 200_000);
                assert_eq!(c["payment"]["memo"], "Lunch");
                assert_eq!(c["fee_zat"], payment.fee_zatoshi);
            })
            .await;
            let mut tracker =
                hybrid_ironwood::AccountTracker::new(hybrid_ironwood::Network::TESTNET, viewing);
            let found = tracker.read(&f.sent());
            assert_eq!(found.received.len(), 1);
            assert_eq!(found.received[0].note.value().inner(), 200_000);
            assert!(found.received[0].memo.starts_with(b"Lunch"));
            assert_eq!(f.server.sent_transactions().len(), 4);
            peer.close();
        });
}

mod pay_and_upgrade;

#[test]
#[ignore = "external mobile ABI: scripts/vault-e2e/run.sh -- nu9"]
fn wallet_blocks_mainnet_and_peer_refuses_wrong_network_and_hybrid_key_switch() {
    let fixtures = std::path::PathBuf::from(std::env::var_os("VIZOR_VAULT_HWKS_FIXTURES").unwrap());
    for (network, name, body, status) in [
        (
            "mainnet",
            "main",
            PAY_AND_UPGRADE.to_vec(),
            "NetworkMismatch",
        ),
        (
            "testnet",
            "test",
            std::fs::read(fixtures.join("hybrid.hwks")).unwrap(),
            "HybridNotSupported",
        ),
    ] {
        let mut peer = Peer::on_network("base", false, network);
        let source = AccountExport::decode(&peer.scan_on(name)).unwrap();
        let id = source.protocol_network();
        let account = AccountCommitment::new(*source.commitment());
        if id == NetworkId::Mainnet {
            // Wallet is Testnet-only even though the peer now supports Mainnet.
            let mainnet = std::fs::read(fixtures.join("mainnet-pay.hwks")).unwrap();
            assert!(hwks::request(&source, mainnet).is_err());
            assert!(hwks::request(&source, body.clone()).is_err());
        }
        // Construct a protocol-valid envelope even when Wallet blocks the proposal locally.
        let child = SigningRequest::with_format(
            RequestId::new([1; 32]),
            id,
            account,
            RequestFormat::HwksKeySwitch,
            body,
        )
        .unwrap();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([2; 32]),
            id,
            account,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap();
        let transport =
            round_transport(&request.encode().unwrap(), VaultRequestQrProfile::Mobile).unwrap();
        let r = feed(&mut peer, &transport);
        assert_eq!(r.event, "refused");
        assert_eq!(r.code.as_deref(), Some("policy"));
        assert!(matches!(r.sim,Some(simulator::Event::Refused(s)) if s==status));
        peer.finish(10);
    }
}
