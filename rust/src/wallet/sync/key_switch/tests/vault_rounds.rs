use super::*;
use crate::{
    api::{
        sync::ApiWalletErrorCode,
        vault_batch::{pending_round_transport, VaultRoundTransport},
        vault_send::{prepare_vault_payment, VaultPayment},
    },
    wallet::{
        network::configure_testnet_nu9_activation_height,
        sync::stored_proposal_lock,
        vault::{
            hwks,
            qr_transport::{tests::receive_reply, VaultRequestQrProfile},
            synthetic_account_qr, synthetic_signer, AccountExport,
        },
    },
};
use vizor_vault_core::shielded_pq::{KeySwitchMode, ReviewedRequest};
use vizor_vault_protocol::{
    signing_round::{
        SigningRoundRequest, SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
    },
    NetworkId, QrFrameEncoder,
};

const TEST: WalletNetwork = WalletNetwork::Test;
pub(in crate::wallet) const HEIGHT: u32 = 4_800_000;

pub(in crate::wallet) fn activate_testnet() {
    crate::wallet::network::TESTNET_IRONWOOD_START.set(Some((HEIGHT - 2).into()));
    configure_testnet_nu9_activation_height(HEIGHT).unwrap();
}

fn import_vault(path: &str) -> (String, crate::wallet::vault::AdmittedAccountExport) {
    let source = AccountExport::decode(&synthetic_account_qr(NetworkId::Testnet, false))
        .unwrap()
        .admit(TEST)
        .unwrap();
    let (account, _) =
        keys::import_vault_account(path, TEST, "Vault", &source, (HEIGHT - 1).into()).unwrap();
    (account, source)
}

async fn funded() -> Fixture {
    funded_from_qr(synthetic_account_qr(NetworkId::Testnet, false), false).await
}

pub(in crate::wallet) async fn funded_from_qr(qr: Vec<u8>, orchard: bool) -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").display().to_string();
    let old = AccountExport::decode(&qr)
        .unwrap()
        .shielded_viewing_keys()
        .unwrap()
        .unwrap()
        .legacy_viewing_key()
        .clone();
    let account = crate::api::vault::import_vault_account(
        path.clone(),
        "test".into(),
        "Vault".into(),
        qr,
        u64::from(HEIGHT - 3),
    )
    .unwrap()
    .account_uuid;
    let prior = ChainState::empty((HEIGHT - 4).into(), BlockHash([0; 32]));
    let mut chain = TestBuilder::new()
        .with_network(local_network(TEST))
        .with_data_store_factory(TestDbFactory::default())
        .with_block_cache(BlockCache::new())
        .with_initial_chain_state(|_, _| InitialChainState {
            chain_state: prior.clone(),
            prior_sapling_roots: vec![],
            prior_orchard_roots: vec![],
        })
        .with_account_having_current_birthday()
        .build();
    if orchard {
        chain.generate_next_block(
            &old,
            AddressType::DefaultExternal,
            Zatoshis::const_from_u64(500_000),
        );
    } else {
        chain.generate_empty_block();
    }
    chain.generate_empty_block();
    chain.generate_next_block(
        &IronwoodFvk(old),
        AddressType::DefaultExternal,
        Zatoshis::const_from_u64(1_000_000),
    );
    let mut f = Fixture {
        network: TEST,
        dir,
        account,
        signer: Signer::Vault,
        chain,
        scanned: prior,
        server: CapturingLwd::start_for_broadcast_on(TEST, 0).await,
    };
    // Ztreamer also requests the tree one rollback window behind the tip.
    f.mine(
        None,
        zcash_client_backend::recovery::ROLLBACK_DEPTH as usize,
    );
    f.scan();
    f
}

fn scan(transport: &VaultRoundTransport) -> SigningRoundRequest {
    let mut decoder = SigningRoundRequestReassembler::new();
    for i in 0..transport.request_playback().unwrap().frame_count {
        let frame = transport.next_request_frame().unwrap();
        if let SigningRoundRequestReceiveStatus::Complete(request) = decoder
            .receive(&frame, Duration::from_millis(i.into()))
            .unwrap()
        {
            return *request;
        }
    }
    panic!("Vault could not scan the Wallet request")
}

fn sign(
    transport: &VaultRoundTransport,
    mode: Option<KeySwitchMode>,
) -> (SigningRoundRequest, Vec<u8>, [u8; 32]) {
    let request = scan(transport);
    let signer = synthetic_signer();
    let identity = signer.process_viewing_identity().unwrap();
    let review = identity.prepare_hwks_request(request.clone()).unwrap();
    let sighash = match review.review() {
        ReviewedRequest::KeySwitch(r) => {
            assert_eq!(Some(r.summary().mode()), mode);
            r.summary().sighash
        }
        ReviewedRequest::PqShielded(r) => {
            assert!(mode.is_none());
            let child = request.children()[0].request();
            assert_eq!(
                child.format(),
                vizor_vault_protocol::RequestFormat::HwksPqShielded
            );
            assert_eq!(&child.body()[..6], b"HWKS\x10\x03");
            if r.summary().hybrid_encrypted {
                assert_eq!(r.summary().recipient, hybrid_recipient().1);
                let source =
                    |network| AccountExport::decode(&synthetic_account_qr(network, false)).unwrap();
                assert!(hwks::request(&source(NetworkId::Mainnet), child.body().to_vec()).is_err());
                // Rewrap a modified body with a fresh valid envelope. The device
                // must reject changes to the bound sighash and the output.
                for offset in [23, child.body().len() - 1] {
                    let mut bad = child.body().to_vec();
                    bad[offset] ^= 1;
                    let forged = hwks::request(&source(NetworkId::Testnet), bad).unwrap();
                    assert!(identity.prepare_hwks_request(forged).is_err());
                }
            }
            assert_eq!(r.summary().amount, 200_000);
            assert_eq!(r.summary().memo.as_deref(), Some("Lunch"));
            r.summary().sighash
        }
    };
    let binding = review.binding();
    let operation = review.approve(binding).unwrap();
    let lease = *operation.lease_bytes();
    let result = signer
        .finish_hwks_authorized(operation, &lease, None, &identity, || ())
        .unwrap();
    let encoder = QrFrameEncoder::for_signing_round_response(
        result.response(),
        if mode.is_some() { 882 } else { 420 },
    )
    .unwrap();
    let response = receive_reply(transport, encoder);
    (request, response.to_vec(), sighash)
}

async fn signed_payment(
    f: &Fixture,
    id: u64,
    mode: Option<KeySwitchMode>,
    profile: VaultRequestQrProfile,
) -> VaultPayment {
    let owner = prepare_vault_payment(
        f.path(),
        f.server.url.clone(),
        "test".into(),
        f.account.clone(),
        id,
        FLOW.into(),
        profile,
        None,
    )
    .await
    .unwrap();
    let plan = owner.request().unwrap();
    assert_eq!(
        (plan.round_number, plan.round_count, plan.original_count),
        (1, 1, 1)
    );
    assert_eq!(
        owner.prepared_transactions().err().unwrap(),
        "Missing Vault approval"
    );
    let (request, response, sighash) = sign(&plan.transport, mode);
    let keys = AccountExport::decode(&synthetic_account_qr(NetworkId::Testnet, false))
        .unwrap()
        .shielded_viewing_keys()
        .unwrap()
        .unwrap();
    let reply = hwks::reply(&request, &keys, &response).unwrap();
    assert_eq!(&reply[6..42], &keys.to_bytes()[128..]);
    if mode.is_some() {
        assert_eq!(&reply[..6], b"HWKS\x10\x02");
        assert_eq!(&reply[42..74], &keys.to_bytes()[96..128]);
        assert_eq!(&reply[74..106], &sighash);
        assert_eq!(
            u32::from_le_bytes(reply[106..110].try_into().unwrap()) as usize,
            reply.len() - 110
        );
        assert!(reply.len() > 50_000);
    } else {
        assert_eq!(&reply[..6], b"HWKS\x10\x04");
        assert_eq!(&reply[42..46], &8954u32.to_le_bytes());
        assert_eq!(reply.len(), 6 + 36 + 4 + 8954);
    }
    for field in [
        request.operation_id().as_bytes(),
        request.round_digest().as_bytes(),
        request.account_commitment().as_bytes(),
    ] {
        let mut bad = response.clone();
        let pos = bad.windows(32).position(|w| w == field).unwrap();
        bad[pos] ^= 1;
        assert!(owner.accept(&plan.transport, Some(bad)).is_err());
    }
    let mut bad = response.clone();
    *bad.last_mut().unwrap() ^= 1;
    assert!(owner.accept(&plan.transport, Some(bad)).is_err());
    assert!(owner
        .accept(&plan.transport, Some(response.clone()))
        .unwrap());
    assert!(owner.accept(&plan.transport, Some(response)).is_err());
    owner
}

async fn approve(
    f: &Fixture,
    id: u64,
    mode: Option<KeySwitchMode>,
    profile: VaultRequestQrProfile,
) {
    let owner = signed_payment(f, id, mode, profile).await;
    let expected = owner.prepared_transactions().unwrap().remove(0);
    let sent = owner
        .broadcast(f.server.url.clone(), None, None)
        .await
        .unwrap();
    assert_eq!(sent.status, "broadcasted");
    assert_eq!(f.sent().txid().to_string(), expected.txid);
    assert!(owner.request().is_err());
}

#[test]
fn vault_hwks_requires_one_shielded_recipient() {
    use zcash_client_backend::pq_shielded::hybrid_ironwood::ViewingKey;

    run_upgrade(async {
        let f = funded().await;
        let path = f.path();
        let account = parse_account_uuid(&f.account).unwrap();
        let transparent = Address::Transparent(
            transparent::address::TransparentAddress::PublicKeyHash([9; 20]),
        )
        .encode(&TEST);
        let switched = SpendingKeys::from_seed(&TEST, &[9; 64], zip32::AccountId::ZERO)
            .unwrap()
            .payment_viewing_key()
            .unwrap();
        let hybrid = ViewingKey::new(switched)
            .receiver_at(0u32, zip32::Scope::External)
            .encode(TEST.network_type());
        for to in [transparent, hybrid] {
            assert!(estimate_largest_payment(&path, TEST, account, &to).is_err());
            assert!(propose_payment(
                &path,
                TEST,
                account,
                FLOW,
                NotePayment::to(&to, 200_000).unwrap()
            )
            .is_err());
        }
        let mut batch = NotePayment::to(&address_of_testnet(9), 200_000).unwrap();
        batch.payments.extend(
            NotePayment::to(&address_of_testnet(10), 200_000)
                .unwrap()
                .payments,
        );
        let refusal = propose_payment(&path, TEST, account, FLOW, batch)
            .err()
            .unwrap();
        assert_eq!(
            refusal.code,
            Some(FailureCode::PaymentLinkBatchNotOneTransaction)
        );
    });
}

fn address_of_testnet(seed: u8) -> String {
    usk(seed)
        .to_unified_full_viewing_key()
        .default_address(receive_address_request())
        .unwrap()
        .0
        .encode(&TEST)
}

#[test]
fn vault_rejects_r2_orchard_with_pq_or_unknown_receivers_before_review() {
    use zcash_address::unified::{Address as Ua, Encoding, PqReceiver, Receiver, Revision, Uitem};

    activate_testnet();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").display().to_string();
    let (uuid, _) = import_vault(&path);
    let account = parse_account_uuid(&uuid).unwrap();
    let recipient = usk(9).to_unified_full_viewing_key();
    let (to, _) = recipient
        .default_address(receive_address_request())
        .unwrap();
    let orchard = Receiver::Orchard(to.orchard().unwrap().to_raw_address_bytes());
    for extra in [
        Receiver::PqTransparent(PqReceiver::from_bytes([1; 33])),
        // R2 decodes a 33-byte item at 0x04 as PQ even for an unknown scheme.
        Receiver::Unknown {
            typecode: 0x04,
            data: vec![0xff; 33],
        },
        Receiver::Unknown {
            typecode: 0x05,
            data: vec![2; 32],
        },
    ] {
        let address = Ua::try_from_items(
            Revision::R2,
            vec![Uitem::Data(orchard.clone()), Uitem::Data(extra)],
        )
        .unwrap()
        .encode(&TEST.network_type());
        let expected =
            WalletFailure::from("Vault cannot review the additional receivers in this address");
        assert_eq!(
            estimate_payment_fee(
                &path,
                TEST,
                account,
                NotePayment::to(&address, 200_000).unwrap()
            ),
            Err(expected.clone())
        );
        assert_eq!(
            estimate_largest_payment(&path, TEST, account, &address).err(),
            Some(expected.clone())
        );
        assert_eq!(
            propose_payment(
                &path,
                TEST,
                account,
                FLOW,
                NotePayment::to(&address, 200_000).unwrap()
            )
            .err(),
            Some(expected)
        );
    }
}

fn reserve_upgrade(f: &Fixture) -> u64 {
    let path = f.path();
    let batch = get_plan(&path, TEST, &f.account, OldPool::Ironwood)
        .unwrap()
        .remove(0);
    propose(
        &path,
        TEST,
        &f.account,
        OldPool::Ironwood,
        FLOW,
        batch.input_zatoshi,
        batch.fee_zatoshi,
    )
    .unwrap()
    .proposal_id
}

fn run_upgrade(test: impl Future<Output = ()>) {
    activate_testnet();
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .max_blocking_threads(1)
        .enable_all()
        .on_thread_start(activate_testnet)
        .build()
        .unwrap()
        .block_on(test);
}

async fn signed_upgrade(f: &Fixture, id: u64) -> VaultPayment {
    signed_payment(
        f,
        id,
        Some(KeySwitchMode::SelfUpgrade),
        VaultRequestQrProfile::Mobile,
    )
    .await
}

#[test]
fn vault_key_switch_excludes_recovered_one_time_notes() {
    run_upgrade(async {
        let mut f = funded().await;
        let path = f.path();
        let account = parse_account_uuid(&f.account).unwrap();
        let pool = OldPool::Ironwood;
        let before = get_plan(&path, TEST, &f.account, pool).unwrap();
        assert_eq!(before.len(), 1);
        assert_eq!(before[0].input_zatoshi, 1_000_000);
        // This recovered bundle ranks ahead of the ordinary note in the library.
        f.receive_one_time(&[(0, 800_000), (0, 700_000)]);
        let db = open_wallet_db_for_read(&path, TEST).unwrap();
        let unfiltered =
            plan_key_switches(&db, &TEST, account, pool, confirmations_policy()).unwrap();
        assert_eq!(unfiltered.len(), 2);
        assert_eq!(unfiltered[0].value(), 1_500_000);
        assert_eq!(get_plan(&path, TEST, &f.account, pool).unwrap(), before);
        let to = address_of_testnet(9);
        let max = estimate_largest_payment(&path, TEST, account, &to).unwrap();
        assert_eq!(max.amount_zatoshi + max.fee_zatoshi, 1_000_000);
        let payment =
            plan_payment(&db, TEST, account, NotePayment::to(&to, 200_000).unwrap()).unwrap();
        assert_eq!(payment.terms().inputs(), unfiltered[1].inputs());
        let stale = propose(
            &path,
            TEST,
            &f.account,
            pool,
            FLOW,
            1_500_000,
            unfiltered[0].fee(),
        );
        assert_eq!(stale.err().as_deref(), Some(PLAN_CHANGED));
        let reserved = propose(
            &path,
            TEST,
            &f.account,
            pool,
            FLOW,
            before[0].input_zatoshi,
            before[0].fee_zatoshi,
        )
        .unwrap();
        assert_eq!(reserved.remaining_batches, 0);
        assert_eq!(reserved.batch, before[0]);
        assert!(get_plan(&path, TEST, &f.account, pool).unwrap().is_empty());
        crate::wallet::sync::discard_proposal(reserved.proposal_id, FLOW).unwrap();
    });
}

#[test]
fn vault_mobile_self_upgrade_round_trip() {
    run_upgrade(async {
        let f = funded().await;
        approve(
            &f,
            reserve_upgrade(&f),
            Some(KeySwitchMode::SelfUpgrade),
            VaultRequestQrProfile::Mobile,
        )
        .await;
        assert_eq!(f.server.sent_transactions().len(), 1);
    });
}

#[test]
fn vault_retries_the_proven_upgrade_after_sync() {
    run_upgrade(async {
        let mut f = funded().await;
        let id = reserve_upgrade(&f);
        let lock = stored_proposal_lock(id, FLOW).unwrap();
        let owner = signed_upgrade(&f, id).await;
        let expected = owner.prepared_transactions().unwrap().remove(0);
        f.mine(None, 1);
        let late = owner
            .broadcast(f.server.url.clone(), None, None)
            .await
            .err()
            .unwrap();
        assert!(matches!(late.code, ApiWalletErrorCode::RetryAfterRecovery));
        assert_eq!(late.message, MUST_SYNC);
        assert!(f.server.sent_transactions().is_empty());
        assert_eq!(stored_proposal_lock(id, FLOW).unwrap().owner, lock.owner);
        assert_eq!(
            owner.prepared_transactions().unwrap()[0].txid,
            expected.txid
        );

        f.scan();
        let sent = owner
            .broadcast(f.server.url.clone(), None, None)
            .await
            .unwrap();
        assert_eq!(sent.status, "broadcasted");
        assert_eq!(f.server.sent_transactions().len(), 1);
        assert_eq!(f.sent().txid().to_string(), expected.txid);
        assert!(stored_proposal_lock(id, FLOW).is_err());
    });
}

#[test]
fn vault_cannot_cancel_a_dropped_store_that_commits() {
    use futures::FutureExt;

    run_upgrade(async {
        let f = funded().await;
        let id = reserve_upgrade(&f);
        let owner = signed_upgrade(&f, id).await;
        let expected = owner.prepared_transactions().unwrap().remove(0);
        let mut send = Box::pin(owner.broadcast(f.server.url.clone(), None, None));
        // The single blocking worker runs these barriers after prove and store respectively.
        assert!(futures::poll!(&mut send).is_pending());
        tokio::task::spawn_blocking(|| ()).await.unwrap();
        with_wallet_db_write_lock("test.drop_vault_store", || {
            // Poll through proof completion, then drop the future with the writer still queued.
            assert!(send.now_or_never().is_none());
        });
        tokio::task::spawn_blocking(|| ()).await.unwrap();
        assert!(f.server.sent_transactions().is_empty());
        assert!(owner.cancel().is_err());
        assert!(owner
            .broadcast(f.server.url.clone(), None, None)
            .await
            .is_err());
        assert!(owner.cancel().is_err());
        assert!(stored_proposal_lock(id, FLOW).is_ok());

        let mut client = f.server.client.clone();
        let sent = resubmit_pending_transactions(
            TEST,
            &f.path(),
            &f.server.url,
            &mut client,
            f.tip(),
            &HashSet::new(),
            || false,
        )
        .await;
        assert_eq!((sent.attempted, sent.succeeded), (1, 1));
        assert_eq!(f.sent().txid().to_string(), expected.txid);
        crate::wallet::sync::finish_stored_proposal(id, FLOW, false).unwrap();
    });
}

#[test]
fn vault_rejects_signed_upgrade_at_expiry_height() {
    activate_testnet();
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .on_thread_start(activate_testnet)
        .build()
        .unwrap()
        .block_on(async {
            let mut f = funded().await;
            let owner = prepare_vault_payment(
                f.path(),
                f.server.url.clone(),
                "test".into(),
                f.account.clone(),
                reserve_upgrade(&f),
                FLOW.into(),
                VaultRequestQrProfile::Mobile,
                None,
            )
            .await
            .unwrap();
            let plan = owner.request().unwrap();
            let (request, response, _) = sign(&plan.transport, Some(KeySwitchMode::SelfUpgrade));
            let body = request.children()[0].request().body();
            let expiry = u32::from_le_bytes(body[10..14].try_into().unwrap());
            f.mine(None, (expiry - f.tip() - 1) as usize);
            assert!(owner.request().is_ok());
            f.mine(None, 1);
            assert_eq!(f.tip(), expiry);
            assert_eq!(
                owner.accept(&plan.transport, Some(response)).unwrap_err(),
                "vault_response_expired"
            );
            assert!(f.server.sent_transactions().is_empty());
            owner.cancel().unwrap();
        });
}

fn hybrid_recipient() -> (hybrid_ironwood::ViewingKey, String) {
    let key = SpendingKeys::from_seed(&TEST, &[9; 64], zip32::AccountId::ZERO)
        .unwrap()
        .payment_viewing_key()
        .unwrap();
    let viewing = hybrid_ironwood::ViewingKey::new(key);
    let address = viewing
        .receiver_at(0u32, Scope::External)
        .encode(TEST.network_type());
    (viewing, address)
}

#[test]
fn vault_hybrid_recipient_requires_testnet() {
    use crate::wallet::sync::{validate_address, AddressValidation};
    activate_testnet();
    let (key, address) = hybrid_recipient();
    assert!(address.starts_with("zutest1"));
    assert_eq!(address.len(), 2625);
    assert!(check_recipient(TEST, &address, true).unwrap().is_some());
    assert!(matches!(
        validate_address(&address, TEST),
        Ok(AddressValidation::Valid {
            // The separate transparent PQ funding pool cannot fund a hybrid payment.
            vault_unsupported: true,
            ..
        })
    ));
    let main = key
        .receiver_at(0u32, Scope::External)
        .encode(WalletNetwork::Main.network_type());
    assert!(main.starts_with("zu1"));
    assert_eq!(main.len(), 2621);
    assert!(validate_address(&main, WalletNetwork::Main).is_err());
    assert!(check_recipient(WalletNetwork::Main, &main, true).is_err());
    assert!(check_recipient(WalletNetwork::Main, &address, true).is_err());
}

async fn hybrid_funded() -> Fixture {
    let mut f = funded().await;
    approve(
        &f,
        reserve_upgrade(&f),
        Some(KeySwitchMode::SelfUpgrade),
        VaultRequestQrProfile::Mobile,
    )
    .await;
    f.mine(Some(&f.sent()), 12);
    f.scan_with_payloads(&ChainState::empty((HEIGHT - 4).into(), BlockHash([0; 32])));
    f
}

#[test]
fn vault_hybrid_missing_payloads_hold_the_approval_until_rescanned() {
    run_upgrade(async {
        let mut f = hybrid_funded().await;
        let payment = f.vault_pay(&hybrid_recipient().1).unwrap();
        let id = payment.proposal_id;
        let owner = signed_payment(&f, id, None, VaultRequestQrProfile::Desktop).await;
        let prior = f.scanned.clone();
        f.mine(None, 1);
        f.scan();
        let error = owner
            .broadcast(f.server.url.clone(), None, None)
            .await
            .err()
            .unwrap();
        assert_eq!(error.message, MUST_SYNC);
        assert!(matches!(error.code, ApiWalletErrorCode::RetryAfterRecovery));
        assert!(stored_proposal_lock(id, FLOW).is_ok());
        assert_eq!(f.server.sent_transactions().len(), 1);
        f.scan_with_payloads(&prior);
        let sent = owner
            .broadcast(f.server.url.clone(), None, None)
            .await
            .unwrap();
        assert_eq!(sent.status, "broadcasted");
        assert!(stored_proposal_lock(id, FLOW).is_err());
        assert_eq!(f.server.sent_transactions().len(), 2);
    });
}

#[test]
fn vault_hybrid_payment_round_trip_and_offline_receive_verification() {
    use vizor_vault_core::address_check::{verify_hybrid_address, AddressVerdict};
    run_upgrade(async {
        let f = hybrid_funded().await;
        let account = parse_account_uuid(&f.account).unwrap();
        let path = f.path();
        let mine = hybrid_receive_address(&path, TEST, account, false)
            .unwrap()
            .unwrap();
        let (key, to) = hybrid_recipient();
        let signer = synthetic_signer();
        let identity = signer.process_viewing_identity().unwrap();
        let context = identity.signing_account().account_context();
        let check = verify_hybrid_address(context, &mine, |_| true).unwrap();
        assert_eq!(check.verdict(), AddressVerdict::OwnedReceive);
        assert_eq!(check.original_address(), mine);
        assert_eq!(
            verify_hybrid_address(context, &to, |_| true)
                .unwrap()
                .verdict(),
            AddressVerdict::Foreign
        );
        assert!(verify_hybrid_address(context, &mine[1..], |_| true).is_err());
        let fee =
            estimate_payment_fee(&path, TEST, account, with_memo(&to, 200_000, "Lunch")).unwrap();
        assert!(
            estimate_largest_payment(&path, TEST, account, &to)
                .unwrap()
                .amount_zatoshi
                >= 200_000
        );
        let payment = crate::api::sync::propose_send(
            path,
            "test".into(),
            f.account.clone(),
            FLOW.into(),
            to,
            200_000,
            Some("Lunch".into()),
            Some("shielded_only".into()),
        )
        .unwrap();
        assert_eq!(payment.fee_zatoshi, fee);
        let owner =
            signed_payment(&f, payment.proposal_id, None, VaultRequestQrProfile::Mobile).await;
        let sent = owner
            .broadcast(f.server.url.clone(), None, None)
            .await
            .unwrap();
        assert_eq!(sent.status, "broadcasted");
        assert!(stored_proposal_lock(payment.proposal_id, FLOW).is_err());
        let mut recipient =
            hybrid_ironwood::AccountTracker::new(hybrid_ironwood::Network::TESTNET, key);
        let found = recipient.read(&f.sent());
        assert_eq!(found.received.len(), 1);
        assert_eq!(found.received[0].note.value().inner(), 200_000);
        assert!(found.received[0].memo.starts_with(b"Lunch"));
        assert_eq!(f.server.sent_transactions().len(), 2);
    });
}

#[test]
fn vault_self_upgrade_then_pq_shielded_payment() {
    activate_testnet();
    tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .on_thread_start(activate_testnet)
        .build()
        .unwrap()
        .block_on(async {
            let mut f = funded().await;
            let path = f.path();
            let batch = get_plan(&path, TEST, &f.account, OldPool::Ironwood)
                .unwrap()
                .remove(0);
            let reserve = || {
                propose(
                    &path,
                    TEST,
                    &f.account,
                    OldPool::Ironwood,
                    FLOW,
                    batch.input_zatoshi,
                    batch.fee_zatoshi,
                )
                .unwrap()
                .proposal_id
            };
            let cancel = prepare_vault_payment(
                path.clone(),
                f.server.url.clone(),
                "test".into(),
                f.account.clone(),
                reserve(),
                FLOW.into(),
                VaultRequestQrProfile::Mobile,
                None,
            )
            .await
            .unwrap();
            cancel.cancel().unwrap();
            assert!(cancel.request().is_err());
            approve(
                &f,
                reserve(),
                Some(KeySwitchMode::SelfUpgrade),
                VaultRequestQrProfile::Desktop,
            )
            .await;
            f.mine(Some(&f.sent()), 12);
            f.scan();
            let balance = batch.input_zatoshi - batch.fee_zatoshi;
            assert_eq!(f.spendable(), balance);
            let someone = usk(9).to_unified_full_viewing_key();
            let (to, _) = someone.default_address(receive_address_request()).unwrap();
            let payment = f.vault_pay(&to.encode(&TEST)).unwrap();
            approve(&f, payment.proposal_id, None, VaultRequestQrProfile::Mobile).await;
            f.mine(Some(&f.sent()), 12);
            f.scan();
            assert_eq!(f.spendable(), balance - 200_000 - payment.fee_zatoshi);
            assert_eq!(f.server.sent_transactions().len(), 2);
        });
}

#[test]
fn vault_pay_and_upgrade_authorization_for_external_recipient_fixture() {
    use orchard::{
        circuit::{KeySwitchAuthKey, KeySwitchAuthProof},
        hardware_wallet::{KeyCommitment, KeyCommitmentExtra, TrapdoorSecret},
        note::{RandomSeed, Rho},
        value::NoteValue,
        Address, Note, NoteVersion,
    };
    // Vault's v16 tests/hwks/pay.hwks. The fixed first input determines the commitment.
    let body = include_bytes!("../../../vault/fixtures/pay-and-upgrade.hwks");
    let source = |network| AccountExport::decode(&synthetic_account_qr(network, false)).unwrap();
    assert!(hwks::request(&source(NetworkId::Mainnet), body.to_vec()).is_err());
    let source = source(NetworkId::Testnet);
    let keys = source.shielded_viewing_keys().unwrap().unwrap();
    let mut invalid = *body;
    invalid[4] = 0x0f;
    assert!(hwks::request(&source, invalid.to_vec()).is_err());
    let mut invalid = *body;
    invalid[22] = 0;
    assert!(hwks::header(&invalid).is_err());
    assert!(hwks::header(&body[..54]).is_err());
    let request = hwks::request(&source, body.to_vec()).unwrap();
    let transport = pending_round_transport(
        &request.encode().unwrap(),
        VaultRequestQrProfile::Mobile,
        false,
    )
    .unwrap();
    let (scanned, response, sighash) = sign(&transport, Some(KeySwitchMode::PayAndUpgrade));
    assert_eq!(scanned, request);
    let reply = hwks::reply(&request, &keys, &response).unwrap();
    assert_eq!(&reply[74..106], &sighash);
    let proof = KeySwitchAuthProof::from_bytes(reply[110..].to_vec());
    assert_eq!(&body[55..58], &[1, 10, 2]);
    let input = &body[58..];
    let to = Address::from_raw_address_bytes(input[..43].try_into().unwrap()).unwrap();
    let value = NoteValue::from_raw(u64::from_le_bytes(input[43..51].try_into().unwrap()));
    let rho = Rho::from_bytes(input[51..83].try_into().unwrap()).unwrap();
    let seed = RandomSeed::from_bytes(input[83..115].try_into().unwrap(), &rho).unwrap();
    let note = Note::from_parts(to, value, rho, seed, NoteVersion::V3).unwrap();
    let legacy = keys.legacy_viewing_key();
    let extra = KeyCommitmentExtra::for_key_switch(&note.nullifier(legacy));
    let secret = TrapdoorSecret::from_bytes(reply[42..74].try_into().unwrap());
    let commitment = KeyCommitment::derive(legacy, &extra, &secret.trapdoor(&extra));
    assert!(KeySwitchAuthKey::new()
        .unwrap()
        .verify(&commitment, &sighash, &proof));
}
