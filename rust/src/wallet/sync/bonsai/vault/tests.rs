use super::*;
use vizor_vault_protocol::SeedFingerprint as ProtocolFingerprint;
use zcash_client_backend::data_api::WalletWrite;
use zcash_primitives::transaction::{
    v7::{PqParts, PqTxOut, V7Fields},
    Authorized, TransactionData,
};

use vizor_vault_protocol::{
    signing_round::{SigningRoundResponse, SigningRoundResponseItem},
    NetworkId,
};

thread_local! {
    /// How many requests `round::review` has checked on this thread.
    pub(super) static PQ_REQUEST_REVIEWS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
    /// An edit `plan` applies once to the next payment it builds for Vault.
    pub(super) static PARENT_EDIT: std::cell::Cell<Option<fn(Pczt, BlockHeight) -> Pczt>> =
        const { std::cell::Cell::new(None) };
}

const HASH: [u8; 32] = [0; 32];
const ACTIVATION: u32 = 4_708_038;
const TIP: u32 = 4_800_000;
struct Vault {
    file: tempfile::NamedTempFile,
    uuid: String,
    seed: SecretVec<u8>,
}

impl Vault {
    /// A connected Testnet Vault account whose account QR carried no keys.
    fn connected() -> Self {
        crate::wallet::network::configure_testnet_bonsai(ACTIVATION).unwrap();
        Self::without_bonsai()
    }

    /// The same account in a build that leaves Bonsai off.
    fn without_bonsai() -> Self {
        Self::imported(false)
    }

    /// A connected Testnet Vault account whose account QR carried its keys.
    fn with_qr_keys() -> Self {
        crate::wallet::network::configure_testnet_bonsai(ACTIVATION).unwrap();
        Self::imported(true)
    }

    /// The account's QR, with the Quantum-Safe keys it carries.
    fn qr(with_keys: bool) -> crate::wallet::vault::AdmittedAccountExport {
        let bytes = crate::wallet::vault::synthetic_account_qr(NetworkId::Testnet, with_keys);
        crate::wallet::vault::AccountExport::decode(&bytes)
            .unwrap()
            .admit(WalletNetwork::Test)
            .unwrap()
    }

    fn imported(with_keys: bool) -> Self {
        Self::imported_at_tip(with_keys, TIP)
    }

    fn imported_at_tip(with_keys: bool, tip: u32) -> Self {
        let network = WalletNetwork::Test;
        let seed = SecretVec::new(
            bip0039::Mnemonic::<bip0039::English>::from_entropy([0; 32])
                .unwrap()
                .to_seed("")
                .to_vec(),
        );
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let admitted = Self::qr(with_keys);
        // Stored before the wallet knows a chain tip, as on a fresh install.
        let (uuid, _) = keys::import_vault_account(
            path,
            network,
            "Public Vault",
            &admitted,
            u64::from(ACTIVATION + 100),
        )
        .unwrap();
        open_wallet_db_for_read(path, network)
            .unwrap()
            .update_chain_tip(tip.into())
            .unwrap();
        Self { file, uuid, seed }
    }

    fn path(&self) -> &str {
        self.file.path().to_str().unwrap()
    }

    fn id(&self) -> AccountUuid {
        keys::parse_account_uuid(&self.uuid).unwrap()
    }
}
use transparent::bundle::OutPoint;
use zcash_client_backend::wallet::WalletTransparentOutput;
const COIN_HEIGHT: u32 = TIP - 200;

impl Vault {
    /// A connected account with its key and one confirmed transparent coin per value.
    fn with_coins(values: &[u64]) -> Self {
        let vault = Self::funded(&[]);
        for (n, value) in values.iter().enumerate() {
            vault.add_coin(n as u8, *value, TransparentKeyScope::EXTERNAL);
        }
        vault
    }

    fn add_coin(&self, n: u8, value: u64, scope: TransparentKeyScope) {
        let mut db = open_wallet_db_for_read(self.path(), WalletNetwork::Test).unwrap();
        let receivers = db
            .get_transparent_receivers(self.id(), true, false)
            .unwrap();
        let address = *receivers
            .iter()
            .find(|(_, m)| m.scope() == Some(scope) && m.address_index().is_some())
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
                    OutPoint::new([100 + n; 32], 0),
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
                Some(COIN_HEIGHT.into()),
                None,
                None,
                None,
            )
            .unwrap(),
        )
        .unwrap();
        let mut raw = vec![];
        funding.write(&mut raw).unwrap();
        open_wallet_raw_conn_with_timeout(self.path(), READ_DB_BUSY_TIMEOUT)
            .unwrap()
            .execute(
                "UPDATE transactions SET raw=?2 WHERE txid=?1",
                params![funding.txid().as_ref(), raw],
            )
            .unwrap();
    }
}
fn public_keys(seed: &SecretVec<u8>) -> Vec<PqPublicKeyRecord> {
    SeedPqSigner::new(seed, &WalletNetwork::Test, (TIP + 1).into())
        .unwrap()
        .keygen_public(
            zip32::AccountId::ZERO,
            PqKeyPolicy::first_slice(),
            PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
        )
        .unwrap()
}

/// The keys a Testnet Vault puts in the account QR.
fn qr_keys(seed: &SecretVec<u8>) -> Vec<[u8; 40]> {
    public_keys(seed).iter().map(|k| k.public_key).collect()
}

#[test]
fn vault_receive_key_presence_tracks_import_and_provisioning_before_scan() {
    let v = Vault::connected();
    let network = WalletNetwork::Test;
    let has_key =
        || crate::api::wallet::has_hardware_receive_key(v.path().into(), v.uuid.clone()).unwrap();
    assert!(!has_key());
    let export = Vault::qr(true);
    keys::vault_account_quantum_safe_keys(v.path(), network, &export, Some(&v.uuid)).unwrap();
    let conn = open_wallet_raw_conn_with_timeout(v.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM pq_transparent_keys", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        0
    );
    assert!(has_key(), "the QR key is waiting for provisioning");
    assert!(
        keys::receive_bonsai_address(v.path(), network, &v.uuid, None)
            .unwrap()
            .is_none()
    );
    conn.execute("DELETE FROM ext_vizor_bonsai_vault_keys", [])
        .unwrap();
    assert!(has_key(), "the SDK has a key pending discovery");
}

#[test]
fn vault_receives_from_shared_keys_without_a_seed() {
    let v = Vault::with_qr_keys();
    let network = WalletNetwork::Test;
    let receive = || keys::receive_bonsai_address(v.path(), network, &v.uuid, None);
    let writer = open_wallet_raw_conn_with_timeout(v.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    assert!(has_pq_keys(&writer, v.id()).unwrap());
    assert!(receive().unwrap().is_none());
    assert_eq!(
        writer
            .execute(
                "UPDATE pq_transparent_accounts SET initial_scan_required=0",
                []
            )
            .unwrap(),
        1
    );
    let first = receive().unwrap().unwrap();
    assert_eq!(receive().unwrap().unwrap(), first);
    let conn = open_readonly_conn(v.path()).unwrap();
    assert!(has_pq_keys(&conn, v.id()).unwrap());
    for table in ["ext_vizor_bonsai_vault_keys", "pq_transparent_keys"] {
        let count: i64 = conn
            .query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))
            .unwrap();
        assert_eq!(count, 1, "{table}");
    }
    let key: [u8; 40] = conn
        .query_row(
            "SELECT public_key FROM pq_transparent_keys WHERE key_index=0",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(key, qr_keys(&v.seed)[0]);
    assert_eq!(
        first,
        BonsaiReceiver::from_provisioned_key(&network, &v.public_key(), (TIP + 1).into())
            .unwrap()
            .address()
    );
}

#[test]
fn vault_requires_a_matching_qr_before_discovery() {
    let v = Vault::connected();
    let network = WalletNetwork::Test;
    assert!(
        keys::receive_bonsai_address(v.path(), network, &v.uuid, None)
            .unwrap()
            .is_none()
    );
    assert!(keys::receive_bonsai_address(v.path(), network, &v.uuid, Some(&[])).is_err());
    let export = Vault::qr(true);
    keys::vault_account_quantum_safe_keys(v.path(), network, &export, Some(&v.uuid)).unwrap();
    let conn = open_readonly_conn(v.path()).unwrap();
    assert!(has_pq_keys(&conn, v.id()).unwrap());
    keys::receive_bonsai_address(v.path(), network, &v.uuid, None).unwrap();
    assert_eq!(
        conn.query_row(
            "SELECT public_key FROM pq_transparent_keys WHERE key_index=0",
            [],
            |r| r.get::<_, [u8; 40]>(0)
        )
        .unwrap(),
        qr_keys(&v.seed)[0]
    );
}

impl Vault {
    fn fingerprint(&self) -> ProtocolFingerprint {
        ProtocolFingerprint::new(
            SeedFingerprint::from_seed(self.seed.expose_secret())
                .unwrap()
                .to_bytes(),
        )
    }

    fn public_keys(&self) -> Vec<PqPublicKeyRecord> {
        public_keys(&self.seed)
    }

    fn public_key(&self) -> PqPublicKeyRecord {
        self.public_keys()[0]
    }

    /// A connected account with its key and one Quantum-Safe coin per value.
    fn funded(values: &[u64]) -> Self {
        Self::funded_with_tip(Self::with_qr_keys(), values, TIP)
    }

    fn funded_with_tip(vault: Self, values: &[u64], tip: u32) -> Self {
        let mut db = open_wallet_db_for_read(vault.path(), WalletNetwork::Test).unwrap();
        db.update_chain_tip(tip.into()).unwrap();
        let first = PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap();
        assert!(provision_shared(
            vault.path(),
            WalletNetwork::Test,
            &mut db,
            vault.id(),
            first
        )
        .unwrap());
        let receiver = BonsaiReceiver::from_provisioned_key(
            &WalletNetwork::Test,
            &vault.public_key(),
            (tip + 1).into(),
        )
        .unwrap();
        let conn = open_wallet_raw_conn_with_timeout(vault.path(), READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute("UPDATE pq_transparent_accounts SET initial_scan_required=0,target_height=?1,target_hash=?2",params![tip,HASH]).unwrap();
        conn.execute(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(?1,?2,1000,X'000000')",
            params![tip, HASH],
        )
        .unwrap();
        let activation = u32::from(
            zcash_protocol::consensus::Parameters::activation_height(
                &WalletNetwork::Test,
                zcash_protocol::consensus::NetworkUpgrade::Nu8,
            )
            .unwrap(),
        );
        conn.execute(
            "UPDATE pq_transparent_keys SET scanned_start=max((SELECT birthday_height FROM accounts WHERE accounts.id=account_id),?3),scanned_height=?1,scanned_hash=?2",
            params![tip, HASH, activation],
        )
        .unwrap();
        for (n, value) in values.iter().enumerate() {
            let funding = funding(n as u8, *value, *receiver.commitment());
            let mut raw = vec![];
            funding.write(&mut raw).unwrap();
            conn.execute(
                "INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES(?1,?2,?3)",
                params![funding.txid().as_ref(), tip - 20, raw],
            )
            .unwrap();
            conn.execute("INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat) SELECT ?2,0,id,0,0,?3 FROM accounts WHERE uuid=?1",params![vault.id().expose_uuid(),funding.txid().as_ref(),value]).unwrap();
        }
        vault
    }

    fn sign(&self, bytes: &[u8]) -> SigningRoundResponse {
        let response = crate::wallet::vault::sign_host_request(bytes);
        SigningRoundResponse::decode_for_pending(&response, self.review(bytes).requires_bonsai())
            .unwrap()
    }

    fn review(
        &self,
        bytes: &[u8],
    ) -> vizor_vault_core::signing_round_verification::PreparedCustodyFreeRound {
        let account = require_vault(self.path(), WalletNetwork::Test, self.id()).unwrap();
        round::review(&account, &SigningRoundRequest::decode(bytes).unwrap()).unwrap()
    }
}

/// A synthetic ancestor, as in the software tests. Its own input is the node's to check.
fn funding(n: u8, value: u64, commitment: [u8; 32]) -> Transaction {
    TransactionData::<Authorized>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        0.into(),
        Some(transparent::bundle::Bundle {
            vin: vec![transparent::bundle::TxIn::from_parts(
                transparent::bundle::OutPoint::new([7 + n; 32], 0),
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

#[test]
fn vault_shield_padding_is_signed_by_io_finalization() {
    let n = WalletNetwork::Test;
    let _network = crate::wallet::network::enter_pq_network(n);
    let vault = Vault::funded(&[1_000_000]);
    let db = open_wallet_db_for_read(vault.path(), n).unwrap();
    let id = vault.id();
    let height = target(&db).unwrap();
    let source = inputs_with_source(vault.path(), &db, id, height, true, false, false).unwrap();
    let recipient = Destination::Ironwood {
        network: n.network_type(),
        address: shielded::fvk(&db, id)
            .unwrap()
            .address_at(0u32, orchard::keys::Scope::External),
        ovk: None,
        user_address: None,
    };
    let mut pczt = payment::propose(
        &n,
        height,
        &source.selected,
        &recipient,
        PaymentAmount::Max,
        None,
        &shielded::rule(height).unwrap(),
    )
    .unwrap()
    .pczt;
    assert!(!pczt.spends_ironwood_notes().unwrap());
    assert!(pczt
        .ironwood_bundle()
        .unwrap()
        .unwrap()
        .actions()
        .iter()
        .all(|a| a.spend().spend_auth_sig().is_none()));
    pczt.finalize_io().unwrap();
    let bundle = pczt.ironwood_bundle().unwrap().unwrap();
    assert_eq!(bundle.actions().len(), 2);
    let account = require_vault(vault.path(), n, id).unwrap();
    for (index, action) in bundle.actions().iter().enumerate() {
        let spend = action.spend();
        spend
            .rk()
            .verify(
                &pczt.ironwood_sighash(index).unwrap(),
                spend.spend_auth_sig().as_ref().unwrap(),
            )
            .unwrap();

        // Dropping either witness alone must fail before the QR is built.
        let path = spend.witness().as_ref().unwrap();
        let mut field = vec![1];
        field.extend(postcard::to_allocvec(&path.position()).unwrap());
        for node in path.auth_path() {
            field.extend(node.to_bytes());
        }
        let mut mixed = pczt.serialize();
        let start = mixed.windows(field.len()).position(|b| b == field).unwrap();
        mixed.splice(start..start + field.len(), [0]);
        assert_eq!(
            round::payment_round(&account, &mixed, None).unwrap_err(),
            "Incomplete Vault shielding witnesses"
        );
    }
}

fn recipient() -> String {
    use zcash_address::ToAddress;
    zcash_address::ZcashAddress::from_transparent_p2pkh(
        WalletNetwork::Test.network_type(),
        [0x74; 20],
    )
    .encode()
}

/// Another wallet's Quantum-Safe address.
fn quantum_safe_recipient() -> String {
    BonsaiReceiver::from_commitment(
        WalletNetwork::Test.network_type(),
        zcash_address::unified::PqScheme::Bonsai,
        [0x74; 32],
    )
    .address()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_payment_the_vault_signs_is_stored_and_sent() {
    pay(&recipient(), 0, 1).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_payment_to_a_quantum_safe_address_is_stored_and_sent() {
    pay(&quantum_safe_recipient(), 1, 1).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn sixteen_inputs_round_trip_through_vault() {
    pay(&quantum_safe_recipient(), 1, 16).await;
}

fn sign_frames(vault: &Vault, body: &[u8]) -> zeroize::Zeroizing<Vec<u8>> {
    use crate::wallet::vault::qr_transport::{tests::receive_reply, VaultRequestQrProfile};
    use vizor_vault_protocol::{
        signing_limits::RESPONSE_FRAGMENT_BYTES,
        signing_round::{SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus},
        QrFrameEncoder, MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
    };
    let transport = crate::api::vault_batch::pending_round_transport(
        body,
        VaultRequestQrProfile::Mobile,
        vault.review(body).requires_bonsai(),
    )
    .unwrap();
    let mut receiver = SigningRoundRequestReassembler::new_untimed();
    for _ in 0..MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS {
        let frame = transport.next_request_frame().unwrap();
        if let SigningRoundRequestReceiveStatus::Complete(decoded) =
            receiver.receive(&frame, std::time::Duration::ZERO).unwrap()
        {
            let bytes = decoded.encode().unwrap();
            assert!(bytes.as_slice() == body);
            let projection = vault
                .review(&bytes)
                .response_projection(RESPONSE_FRAGMENT_BYTES)
                .unwrap();
            let signed = vault.sign(&bytes);
            let encoder =
                QrFrameEncoder::for_signing_round_response(&signed, RESPONSE_FRAGMENT_BYTES)
                    .unwrap();
            assert_eq!(projection.fragment_count(), encoder.fragment_count());
            assert_eq!(projection.canonical_bytes(), signed.encode().unwrap().len());
            let received = receive_reply(&transport, encoder);
            assert!(received.as_slice() == signed.encode().unwrap().as_slice());
            return received;
        }
    }
    panic!("round request incomplete");
}

async fn signing_server() -> crate::wallet::sync_engine::test_lwd::CapturingLwd {
    crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_on(
        WalletNetwork::Test,
        u64::from(TIP),
        HASH,
    )
    .await
}

/// Pays `to`, whose payment adds `payments` Quantum-Safe outputs to the change.
async fn pay(to: &str, payments: usize, coins: usize) {
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    let vault = Vault::funded(&vec![1_000_000; coins]);
    let db = open_wallet_db_for_read(vault.path(), WalletNetwork::Test).unwrap();
    assert!(supports(Some(keys::HardwareSignerKind::Vault)));
    assert!(account(&db, vault.id()).is_err());
    drop(db);
    let amount = (coins as u64 - 1) * 1_000_000 + 100_000;
    let p = propose(vault.path(), &vault.uuid, to, amount, "send").unwrap();
    use crate::wallet::{sync::vault_send::Payment, vault::qr_transport::VaultRequestQrProfile};
    let server = signing_server().await;
    let prepare = |flow: &str| {
        Payment::prepare(
            vault.path().into(),
            &server.url,
            "test",
            vault.uuid.clone(),
            p.proposal_id,
            flow.into(),
            VaultRequestQrProfile::Mobile,
        )
    };
    assert!(prepare("other").await.is_err());
    assert!(V7Round::prepare(vault.path(), p.proposal_id, "send", "main", &vault.uuid).is_err());
    assert!(V7Round::prepare(
        vault.path(),
        p.proposal_id,
        "send",
        "test",
        &Uuid::new_v4().to_string()
    )
    .is_err());
    let mut payment = prepare("send").await.unwrap();
    assert!(prepare("send").await.is_err());
    assert_eq!(payment.progress(), (1, 1, 1));
    let body = payment.request().unwrap();
    assert_eq!(payment.request().unwrap(), body);

    // Everything the Vault requires of a request.
    let request = SigningRoundRequest::decode(&body).unwrap();
    assert_eq!(request.network(), NetworkId::Testnet);
    assert!(request.children()[0]
        .request()
        .pczt()
        .starts_with(b"PCZT\x03\x00\x00\x00"));
    let pczt = Pczt::parse(
        request.children()[0].request().pczt(),
        &WalletNetwork::Test,
        (TIP + 1).into(),
    )
    .unwrap();
    assert_eq!(pczt.serialize(), request.children()[0].request().pczt());
    let expiry = u32::from(pczt.expiry_height());
    assert!((4_465_026..=499_999_999).contains(&expiry));
    let inputs = pczt.pq_transparent().inputs();
    assert_eq!(inputs.len(), coins);
    assert_eq!(request.children().len(), 1);
    assert!(payment.requires_bonsai().unwrap());
    // Only the change is the account's own, so only it says which key it pays.
    let (own, paid): (Vec<_>, Vec<_>) = pczt
        .pq_transparent()
        .outputs()
        .iter()
        .partition(|output| !output.key_origins().is_empty());
    let [change] = own[..] else {
        panic!("one change output");
    };
    assert_eq!(paid.len(), payments);
    for origins in inputs
        .iter()
        .map(|input| input.key_origins())
        .chain([change.key_origins()])
    {
        assert_eq!(origins.len(), 1);
        let (key, origin) = origins.first_key_value().expect("a key origin");
        assert_eq!(key.as_slice(), vault.public_key().public_key.as_slice());
        assert_eq!(origin.zip_number(), 333);
        assert_eq!(origin.path(), &[1, 0, 0, 0]);
        assert_eq!(
            origin.seed_fingerprint(),
            vault.fingerprint().as_bytes(),
            "the Vault's seed"
        );
        assert_eq!(external_pq_key(origin), Some((0, 0)));
        assert_eq!((origin.scheme(), origin.mode()), (1, 0));
    }

    let reply = sign_frames(&vault, &body);
    assert!(payment.accept(&[0]).is_err());
    // The request hash alone cannot establish input family, count or
    // signature ownership. Failed attempts must leave the original usable.
    let signed = SigningRoundResponse::decode_for_pending(&reply, true).unwrap();
    let reject_bound = |payment: &mut Payment, entries| {
        let hash = signed.aggregate_review_hash();
        let response = SigningRoundResponse::new_for_pending(
            &request,
            hash,
            vec![SigningRoundResponseItem::new(entries)],
            vec![],
            coins > 1,
        )
        .unwrap();
        response.verify_binding(&request, hash).unwrap();
        assert!(payment.accept(&response.encode().unwrap()).is_err());
        assert_eq!(payment.request().unwrap(), body);
    };
    if coins == 1 {
        reject_bound(
            &mut payment,
            vec![ActionSignature {
                pool: PoolId::Transparent,
                action_index: 0,
                signature: Box::new([1; 64]),
            }],
        );
    } else {
        let mut entries = signed.children()[0].signatures().to_vec();
        reject_bound(&mut payment, entries[..coins - 1].to_vec());
        entries[0].signature = entries[1].signature.clone();
        reject_bound(&mut payment, entries);
    }
    let mut corrupt = reply.to_vec();
    *corrupt.last_mut().unwrap() ^= 1;
    assert!(payment.accept(&corrupt).is_err());
    assert!(claim_execution(vault.path(), p.proposal_id, "send").is_err());
    assert_eq!(payment.request().unwrap(), body);
    assert_eq!(
        payment
            .broadcast(&server.url, None, None)
            .await
            .err()
            .unwrap()
            .code,
        None
    );
    assert_eq!(server.count("/SendTransaction"), 0);
    assert!(payment.accept(&reply).unwrap());
    assert!(payment.accept(&reply).is_err());
    assert!(payment.request().is_err());
    // A tip race keeps the approved response bound to this Vault round.
    for (height, hash) in [(TIP + 1, HASH), (TIP, [1; 32])] {
        let stale = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_on(
            WalletNetwork::Test,
            u64::from(height),
            hash,
        )
        .await;
        let failure = payment
            .broadcast(&stale.url, None, None)
            .await
            .err()
            .unwrap();
        assert!(
            matches!(failure.message.as_str(), SYNC_REQUIRED | TIP_MISMATCH),
            "{failure}"
        );
        assert!(matches!(
            crate::api::sync::ApiWalletError::from(failure).code,
            crate::api::sync::ApiWalletErrorCode::RetryAfterRecovery
        ));
        assert_eq!(stale.count("/SendTransaction"), 0);
        assert!(REQUESTS.lock().unwrap()[&p.proposal_id].state == RequestState::VaultSigning);
    }
    let result = payment.broadcast(&server.url, None, None).await.unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    let conn = open_wallet_raw_conn_with_timeout(vault.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let raw: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    let tx = Transaction::read(raw.as_slice(), BranchId::Nu8).unwrap();
    assert_eq!(tx.pq_parts().unwrap().inputs().len(), coins);
    assert_eq!(tx.txid().to_string(), result.txids);
    assert_eq!(
        payment
            .broadcast(&server.url, None, None)
            .await
            .err()
            .unwrap()
            .code,
        None
    );
    assert_eq!(server.count("/SendTransaction"), 1);
}

// Let the signer process exit. Only its synthetic SQLite database crosses the
// boundary; the new process must not rely on any retained request or response.
#[tokio::test(flavor = "multi_thread")]
async fn restart_preserves_only_persisted_transactions() {
    const CHILD: &str = "VIZOR_TEST_VAULT_RESTART_STAGE";
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    if let Ok(stage) = std::env::var(CHILD) {
        let vault = Vault::funded(&[1_000_000]);
        let id = propose(vault.path(), &vault.uuid, &recipient(), 100_000, "send")
            .unwrap()
            .proposal_id;
        let mut round = V7Round::prepare(vault.path(), id, "send", "test", &vault.uuid)
            .unwrap()
            .unwrap();
        let reply = sign_frames(&vault, &round.request().unwrap());
        round.accept(&reply).unwrap();
        if stage == "stored" {
            // As in signed_metadata_failure_stays_pending_and_retries_identical_bytes,
            // fail after signed_tx is stored but before any network submission.
            let conn = rusqlite::Connection::open(vault.path()).unwrap();
            conn.execute_batch("CREATE TRIGGER reject_receipt BEFORE UPDATE OF txid ON ext_vizor_bonsai_payments BEGIN SELECT RAISE(ABORT,'injected receipt failure'); END").unwrap();
            let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_on(
                WalletNetwork::Test,
                u64::from(TIP),
                HASH,
            )
            .await;
            let result: crate::api::sync::StoreAndBroadcastPcztsResult =
                round.broadcast(&server.url).await.unwrap().into();
            assert_eq!(result.status, "pending_broadcast");
            assert_eq!(result.broadcast_failure_kind.as_deref(), Some("unknown"));
            assert_eq!(server.count("/SendTransaction"), 0);
            conn.execute_batch("DROP TRIGGER reject_receipt").unwrap();
        }
        vault.file.persist_noclobber("payment.sqlite").unwrap();
        return;
    }

    crate::wallet::network::configure_testnet_bonsai(ACTIVATION).unwrap();
    for stage in ["approved", "stored"] {
        let dir = tempfile::tempdir().unwrap();
        let status = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "wallet::sync::bonsai::vault::tests::restart_preserves_only_persisted_transactions",
            ])
            .current_dir(dir.path())
            .env(CHILD, stage)
            .status()
            .unwrap();
        assert!(status.success());
        let file = dir.path().join("payment.sqlite");
        assert!(file.is_file());
        let path = file.to_str().unwrap();
        let conn = rusqlite::Connection::open(path).unwrap();
        let uuid: Uuid = conn
            .query_row("SELECT uuid FROM accounts", [], |row| row.get(0))
            .unwrap();
        let uuid = uuid.to_string();
        let account = keys::parse_account_uuid(&uuid).unwrap();
        let signed = || {
            conn.query_row(
                "SELECT signed_tx FROM pq_transparent_proposals",
                [],
                |row| row.get::<_, Option<Vec<u8>>>(0),
            )
            .unwrap()
        };
        let before = signed();
        assert_eq!(before.is_some(), stage == "stored");
        let mut db = open_wallet_db_for_read(path, WalletNetwork::Test).unwrap();
        recover_unsigned(path, &mut db, account).unwrap();
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_on(
            WalletNetwork::Test,
            u64::from(TIP),
            HASH,
        )
        .await;
        rebroadcast_pending(
            path,
            &mut server.client.clone(),
            &server.url,
            &mut db,
            account,
        )
        .await
        .unwrap();
        drop(db);
        let replacement = propose(path, &uuid, &recipient(), 100_000, "send");
        if stage == "stored" {
            assert!(signed() == before);
            assert_eq!(server.count("/SendTransaction"), 1);
            assert!(replacement.is_err());
        } else {
            assert_eq!(server.count("/SendTransaction"), 0);
            let id = replacement.unwrap().proposal_id;
            let next = V7Round::prepare(path, id, "send", "test", &uuid)
                .unwrap()
                .unwrap();
            assert!(next.request().is_ok());
            next.cancel().unwrap();
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn cancelled_approval_cannot_authorize_a_reissued_payment() {
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    let vault = Vault::funded(&[1_000_000]);
    let prepare = || {
        let id = propose(vault.path(), &vault.uuid, &recipient(), 100_000, "send")
            .unwrap()
            .proposal_id;
        V7Round::prepare(vault.path(), id, "send", "test", &vault.uuid)
            .unwrap()
            .unwrap()
    };
    let mut old = prepare();
    let reply = sign_frames(&vault, &old.request().unwrap());
    old.accept(&reply).unwrap();
    old.cancel().unwrap();
    let mut next = prepare();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_on(
        WalletNetwork::Test,
        u64::from(TIP),
        HASH,
    )
    .await;
    assert!(old.broadcast(&server.url).await.is_err());
    let replacement = next.request().unwrap();
    assert_ne!(
        SigningRoundResponse::decode_for_pending(&reply, true)
            .unwrap()
            .operation_id(),
        SigningRoundRequest::decode(&replacement)
            .unwrap()
            .operation_id()
    );
    assert!(next.accept(&reply).is_err());
    assert_eq!(next.request().unwrap(), replacement);
    assert_eq!(server.count("/SendTransaction"), 0);
    next.cancel().unwrap();
}

#[test]
fn an_expired_v7_response_is_never_retained() {
    let network = WalletNetwork::Test;
    let _network = crate::wallet::network::enter_pq_network(network);
    let vault = Vault::funded(&[1_000_000]);
    let id = propose(vault.path(), &vault.uuid, &recipient(), 100_000, "send")
        .unwrap()
        .proposal_id;
    let mut round = V7Round::prepare(vault.path(), id, "send", "test", &vault.uuid)
        .unwrap()
        .unwrap();
    let reply = sign_frames(&vault, &round.request().unwrap());
    let expiry = Pczt::parse(&round.request.envelope, &network, (TIP + 1).into())
        .unwrap()
        .expiry_height();
    open_wallet_db_for_read(vault.path(), network)
        .unwrap()
        .update_chain_tip(expiry)
        .unwrap();
    assert_eq!(
        round.accept(&reply).unwrap_err(),
        crate::wallet::sync::vault_send::EXPIRED_RESPONSE
    );
    assert!(round.response.is_none());
    round.cancel().unwrap();
}

#[test]
fn a_payment_spends_up_to_sixteen_coins() {
    let _network = crate::wallet::network::enter_pq_network(WalletNetwork::Test);
    let mut coins = vec![300_000, 1_000_000, 20_000, 600_000, 200_000];
    coins.extend([150_000; 13]);
    let vault = Vault::funded(&coins);
    let spent = |amount: Option<u64>| {
        let flow = format!("{amount:?}");
        let (_, handle, _) = plan(
            vault.path(),
            &vault.uuid,
            &recipient(),
            amount,
            Some(&flow),
            Funding::Pq,
            MaxScope::Signable,
        )?;
        let handle = handle.unwrap();
        let round = V7Round::prepare(vault.path(), handle, &flow, "test", &vault.uuid)?.unwrap();
        let body = round.request()?;
        round.cancel()?;
        assert!(round.request().is_err());
        let request = SigningRoundRequest::decode(&body).unwrap();
        let pczt = Pczt::parse(
            request.children()[0].request().pczt(),
            &WalletNetwork::Test,
            (TIP + 1).into(),
        )
        .unwrap();
        // Funding stays in Wallet and must match the exact v7 proposal.
        pczt.verify_spent_coins(&round.request.funding).unwrap();
        Ok::<_, WalletFailure>(
            pczt.pq_transparent()
                .inputs()
                .iter()
                .map(|input| input.coin().value().into_u64())
                .collect::<Vec<_>>(),
        )
    };
    assert_eq!(spent(Some(100_000)).unwrap(), [150_000]);
    assert_eq!(spent(Some(400_000)).unwrap(), [600_000]);
    assert_eq!(spent(Some(700_000)).unwrap(), [1_000_000]);
    assert_eq!(spent(Some(1_200_000)).unwrap(), [1_000_000, 600_000]);
    let three = [1_000_000, 600_000, 300_000];
    assert_eq!(spent(Some(1_600_000)).unwrap(), three);
    assert_eq!(spent(Some(1_900_000)).unwrap().len(), 4);
    let max = spent(None).unwrap();
    assert_eq!(max.len(), 16);
    assert_eq!(&max[..4], &[1_000_000, 600_000, 300_000, 200_000]);
    let (quote, _, _) = plan(
        vault.path(),
        &vault.uuid,
        &recipient(),
        None,
        None,
        Funding::Pq,
        MaxScope::Signable,
    )
    .unwrap();
    let over = quote.recipient_value.into_u64() + 1;
    assert_eq!(
        spent(Some(over)).unwrap_err().code,
        Some(FailureCode::QuantumSafeSignerLimit(SignerLimit {
            device: "Vizor Vault",
            coins: 16,
            needed: 17,
            sendable_zatoshi: quote.recipient_value.into_u64(),
        }))
    );
    assert_eq!(
        spent(Some(9_000_000)).unwrap_err(),
        WalletFailure::from(NOT_ENOUGH)
    );
}

#[test]
fn a_waiting_key_from_another_account_cannot_be_provisioned() {
    let v = Vault::with_qr_keys();
    let conn = open_wallet_raw_conn_with_timeout(v.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE ext_vizor_bonsai_vault_keys SET account_commitment=zeroblob(32)",
        [],
    )
    .unwrap();
    assert!(keys::receive_bonsai_address(v.path(), WalletNetwork::Test, &v.uuid, None).is_err());
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM pq_transparent_keys", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        0
    );
}

#[test]
fn provisioning_refuses_other_network_account_or_range() {
    let v = Vault::with_qr_keys();
    let mut signer = SharedKeys {
        network: WalletNetwork::Test,
        seed: SeedFingerprint::from_seed(v.seed.expose_secret()).unwrap(),
        keys: v.public_keys(),
    };
    let first = PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap();
    let policy = PqKeyPolicy::first_slice();
    let zero = zip32::AccountId::ZERO;
    assert!(signer.provision_keys(zero, policy, first.clone()).is_ok());
    assert!(signer
        .provision_keys(
            zip32::AccountId::try_from(1u32).unwrap(),
            policy,
            first.clone()
        )
        .is_err());
    assert!(signer
        .provision_keys(zero, policy, PqKeyIndex::ZERO..PqKeyIndex::new(2).unwrap())
        .is_err());
    signer.keys[0].origin.index = PqKeyIndex::new(1).unwrap();
    assert!(signer.provision_keys(zero, policy, first.clone()).is_err());
    assert!(signer
        .provision_keys(
            zero,
            policy,
            PqKeyIndex::new(1).unwrap()..PqKeyIndex::new(2).unwrap()
        )
        .is_err());
    signer.keys[0].origin.index = PqKeyIndex::ZERO;
    signer.network = WalletNetwork::Main;
    assert!(signer.provision_keys(zero, policy, first).is_err());
}

mod support_matrix;

mod linked_tex;
