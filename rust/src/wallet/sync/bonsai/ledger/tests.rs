//! A stand-in Ledger that derives and signs with the account's seed, as the
//! Zcash app does, so payments run through the real APDU serializer.
use std::{
    cell::RefCell,
    collections::{HashMap, VecDeque},
    sync::{LazyLock, Mutex},
};

use super::super::tests::Fixture;
use super::*;
use crate::wallet::ledger::{apdu::map_status_word, bonsai::Device};

#[derive(Clone, Copy)]
enum Failure {
    Refused,
    Disconnected,
    Unsupported,
}

/// The stand-in device of one test wallet, by its account's device key.
struct MockLedger {
    seed: Vec<u8>,
    failure: Option<Failure>,
    /// Each PCZT command the last payment sent, by instruction.
    sent: Vec<(u8, Vec<u8>)>,
}

static LEDGERS: LazyLock<Mutex<HashMap<[u8; 33], MockLedger>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Pairs a stand-in Ledger holding `seed` with the wallet's Ledger account.
pub(in crate::wallet::sync::bonsai) fn connect(path: &str, uuid: &str, seed: &SecretVec<u8>) {
    let key = device_account(path, keys::parse_account_uuid(uuid).unwrap()).unwrap();
    LEDGERS.lock().unwrap().insert(
        key.public_key,
        MockLedger {
            seed: seed.expose_secret().clone(),
            failure: None,
            sent: vec![],
        },
    );
}

pub(in crate::wallet::sync::bonsai) fn refuse_review(f: &Fixture) {
    with_ledger(f, |ledger| ledger.failure = Some(Failure::Refused));
}

pub(in crate::wallet::sync::bonsai) fn assert_internal_change(f: &Fixture, index: u32) {
    with_ledger(f, |ledger| {
        let paths: Vec<_> = ledger
            .sent
            .iter()
            .filter(|(ins, data)| *ins == 0x54 && data.len() == 1 + 33 + 32 + 1 + 5 * 4)
            .collect();
        assert_eq!(paths.len(), 1);
        let path = &paths[0].1[67..];
        let expected = [
            0x8000002c,
            bonsai_network().coin_type() | 0x80000000,
            0x80000000,
            1,
            index,
        ];
        assert_eq!(path, expected.map(u32::to_be_bytes).concat());
    });
}

fn with_ledger<T>(f: &Fixture, act: impl FnOnce(&mut MockLedger) -> T) -> T {
    let key = device_account(f.path(), keys::parse_account_uuid(&f.uuid).unwrap()).unwrap();
    act(LEDGERS.lock().unwrap().get_mut(&key.public_key).unwrap())
}

fn with_signer<T>(seed: &[u8], act: impl FnOnce(&mut SeedPqSigner) -> T) -> T {
    let seed = SecretVec::new(seed.to_vec());
    act(&mut SeedPqSigner::new(&seed, &WalletNetwork::Regtest, 21.into()).unwrap())
}

/// Stands in for [`device::set_up_keys`]: the keys come from the seed, with
/// placeholder trees, since nothing here checks a path.
pub(super) fn set_up_keys(
    account_key: &DeviceAccountKey,
    _app_version: &str,
    indices: &[u32],
) -> Result<Vec<LedgerBonsaiKey>, String> {
    let seed = LEDGERS.lock().unwrap()[&account_key.public_key]
        .seed
        .clone();
    let account = zip32::AccountId::try_from(account_key.account_index).unwrap();
    indices
        .iter()
        .map(|index| {
            let start = PqKeyIndex::new(*index).unwrap();
            let record = with_signer(&seed, |signer| {
                signer.keygen_public(
                    account,
                    PqKeyPolicy::first_slice(),
                    start..start.saturating_add(1),
                )
            })
            .unwrap()[0];
            LedgerBonsaiKey::stored(
                account_key.account_index,
                *index,
                record.public_key,
                [0; 32],
                vec![0; device::TREE],
            )
        })
        .collect()
}

/// Stands in for [`device::sign_payment`], running the real exchange against
/// a device that signs what Common asks it to.
pub(super) fn sign_payment(
    account_key: &DeviceAccountKey,
    app_version: &str,
    pczt: &mut Pczt,
    funding: &[Transaction],
    source: &Funding,
    payment: Option<&device::SecondLeg>,
    progress: &dyn Fn(PaymentProgress),
) -> Result<Option<Vec<u8>>, String> {
    let (seed, failure) = {
        let ledgers = LEDGERS.lock().unwrap();
        let ledger = &ledgers[&account_key.public_key];
        (ledger.seed.clone(), ledger.failure)
    };
    // The digests the device computes from the payment it reviews.
    let mut requests = vec![];
    Pczt::parse_on_branch(
        &pczt.serialize(),
        &WalletNetwork::Regtest,
        21.into(),
        pczt.transaction_branch(),
    )
    .unwrap()
    .sign_bonsai(|r| {
        requests.push((
            r.public_key().to_vec(),
            r.digest().to_vec(),
            r.signing_context().to_vec(),
        ));
        Ok::<_, String>(None)
    })
    .unwrap();
    let mut signatures = HashMap::new();
    if !matches!(source, Funding::Pq(..)) {
        let mut signed = Pczt::parse_on_branch(
            &pczt.serialize(),
            &WalletNetwork::Regtest,
            21.into(),
            pczt.transaction_branch(),
        )
        .unwrap();
        let usk = UnifiedSpendingKey::from_seed(
            &WalletNetwork::Regtest,
            &seed,
            zip32::AccountId::try_from(account_key.account_index).unwrap(),
        )
        .unwrap();
        match source {
            Funding::Legacy { keys, .. } => {
                for (i, &(branch, index, _)) in keys.iter().enumerate() {
                    let scope = if branch == 0 {
                        TransparentKeyScope::EXTERNAL
                    } else {
                        TransparentKeyScope::INTERNAL
                    };
                    let sk = usk
                        .transparent()
                        .derive_secret_key(scope, NonHardenedChildIndex::from_index(index).unwrap())
                        .unwrap();
                    signed.sign_legacy(i, &sk).unwrap();
                    signatures.insert(
                        (0x55, i as u8),
                        signed.transparent().inputs()[i]
                            .partial_signatures()
                            .values()
                            .next()
                            .unwrap()
                            .to_vec(),
                    );
                }
            }
            Funding::Ironwood(_) => {
                signed
                    .sign_ironwood(&orchard::keys::SpendAuthorizingKey::from(usk.orchard()))
                    .unwrap();
                for (i, a) in signed
                    .ironwood_bundle()
                    .unwrap()
                    .unwrap()
                    .actions()
                    .iter()
                    .enumerate()
                {
                    if a.spend().value().unwrap().inner() > 0 {
                        let signature: [u8; 64] =
                            a.spend().spend_auth_sig().as_ref().unwrap().into();
                        signatures.insert((0x59, i as u8), signature.to_vec());
                    }
                }
            }
            _ => unreachable!(),
        }
    }
    let account = zip32::AccountId::try_from(account_key.account_index).unwrap();
    // The device signs a second leg once it has seen it.
    let leg = std::sync::Arc::new(Mutex::new(None));
    let signs_leg = payment.map(|payment| {
        let (leg, seed) = (leg.clone(), seed.clone());
        move |a: &Pczt| {
            let built = payment(a)?;
            *leg.lock().unwrap() = Some(ephemeral_signature(&seed, account, &built));
            Ok(built)
        }
    });
    let signs_leg = signs_leg.as_ref().map(|p| p as &device::SecondLeg);
    let mut device = SeedDevice {
        signatures,
        leg,
        seed,
        account,
        failure,
        keys: match source {
            Funding::Pq(keys, _) => keys.clone(),
            _ => vec![],
        },
        requests,
        sent: RefCell::default(),
        parts: RefCell::default(),
    };
    let result = if app_version == "ble-test" {
        // Feed the same signing device through the status-bearing mobile transport.
        let shared = std::sync::Arc::new(Mutex::new(device));
        let remote = shared.clone();
        let identity = secp256k1::PublicKey::from_slice(&account_key.public_key)
            .unwrap()
            .serialize_uncompressed();
        // Like the app, refuse a new review while its signed status still shows.
        let signed_at = Mutex::new(None::<std::time::Instant>);
        let result = device::mobile::with_exchange(
            Box::new(move |cmd| {
                let shown = signed_at
                    .lock()
                    .unwrap()
                    .is_some_and(|t| t.elapsed().as_secs() < 3);
                if shown && (0x52..=0x5b).contains(&cmd.ins) {
                    return Box::pin(async { vec![0x69, 0x01] });
                }
                if cmd.ins == 0x5c {
                    *signed_at.lock().unwrap() = Some(std::time::Instant::now());
                }
                let mut raw = if cmd.ins == 0x40 {
                    [vec![65], identity.to_vec(), vec![0; 33]].concat()
                } else {
                    remote
                        .lock()
                        .unwrap()
                        .exchange(cmd.ins, cmd.p1, cmd.p2, cmd.data)
                        .unwrap()
                };
                raw.extend([0x90, 0]);
                Box::pin(async move { raw })
            }),
            || {
                #[cfg(not(target_os = "macos"))]
                use device::mobile::sign_payment as sign_ble;
                #[cfg(target_os = "macos")]
                use device::sign_payment as sign_ble;
                sign_ble(
                    account_key,
                    app_version,
                    pczt,
                    funding,
                    source,
                    signs_leg,
                    progress,
                )
            },
        );
        device = std::sync::Arc::into_inner(shared)
            .unwrap()
            .into_inner()
            .unwrap();
        result
    } else {
        device::sign(&mut device, pczt, funding, source, progress).and_then(|()| {
            signs_leg
                .map(|p| device::sign_second_leg(&device, pczt, p, progress))
                .transpose()
        })
    };
    LEDGERS
        .lock()
        .unwrap()
        .get_mut(&account_key.public_key)
        .unwrap()
        .sent = device.sent.into_inner();
    result
}

/// The DER signature and sighash type a Ledger returns for the one input of
/// `leg`, which spends the fixture account's first ephemeral address.
fn ephemeral_signature(seed: &[u8], account: zip32::AccountId, leg: &[u8]) -> Vec<u8> {
    let sk = UnifiedSpendingKey::from_seed(&WalletNetwork::Regtest, seed, account)
        .unwrap()
        .transparent()
        .derive_secret_key(TransparentKeyScope::EPHEMERAL, NonHardenedChildIndex::ZERO)
        .unwrap();
    let mut signer =
        ::pczt::roles::signer::Signer::new(crate::wallet::sync::parse_payment_pczt(leg).unwrap())
            .unwrap();
    signer.sign_transparent(0, &sk).unwrap();
    let mut signature = vec![];
    ::pczt::roles::verifier::Verifier::new(signer.finish())
        .with_transparent::<String, _>(|bundle| {
            signature = bundle.inputs()[0]
                .partial_signatures()
                .values()
                .next()
                .unwrap()
                .clone();
            Ok(())
        })
        .unwrap();
    signature
}

struct SeedDevice {
    seed: Vec<u8>,
    account: zip32::AccountId,
    failure: Option<Failure>,
    keys: Vec<LedgerBonsaiKey>,
    /// Each PQ input's public key, digest and context.
    signatures: HashMap<(u8, u8), Vec<u8>>,
    /// The second leg's transparent signature.
    leg: std::sync::Arc<Mutex<Option<Vec<u8>>>>,
    requests: Vec<(Vec<u8>, Vec<u8>, Vec<u8>)>,
    sent: RefCell<Vec<(u8, Vec<u8>)>>,
    parts: RefCell<VecDeque<Vec<u8>>>,
}

impl Device for SeedDevice {
    fn signature_received(&mut self) -> Result<(), String> {
        Ok(())
    }

    fn exchange(&self, ins: u8, p1: u8, p2: u8, data: Vec<u8>) -> Result<Vec<u8>, String> {
        match ins {
            0x55 | 0x59 => self
                .signatures
                .get(&(ins, p2))
                .cloned()
                .or_else(|| self.leg.lock().unwrap().clone().filter(|_| ins == 0x55))
                .ok_or("Unexpected signature request".into()),
            0x52..=0x5b => {
                // The final transparent output packet may only claim BIP44
                // change with an internal path, just like the Stax parser.
                if ins == 0x54 && p1 == 1 && data != [0] {
                    let path = 1 + 33 + 32;
                    if data.len() != path + 1 + 5 * 4
                        || data[0] != 1
                        || data[path] != 5
                        || data[path + 13..path + 17] != 1u32.to_be_bytes()
                    {
                        return Err(map_status_word(0x6a80));
                    }
                }
                if ins == 0x5b {
                    assert_ne!(data, [0], "V7 omits the empty PQ input command");
                }
                self.sent.borrow_mut().push((ins, data));
                if ins == 0x56 && matches!(self.failure, Some(Failure::Unsupported)) {
                    return Err(map_status_word(0x6a80));
                }
                if ins == 0x5a && p2 == 0x01 && matches!(self.failure, Some(Failure::Refused)) {
                    return Err(map_status_word(0x6985));
                }
                Ok(vec![])
            }
            0x5c if matches!(self.failure, Some(Failure::Disconnected)) => {
                Err("Ledger disconnected".into())
            }
            0x5c => {
                let (public_key, digest, ctx) = &self.requests[usize::from(p2)];
                let index = self
                    .keys
                    .iter()
                    .find(|k| k.public_key[..] == public_key[..])
                    .unwrap()
                    .index;
                let request = PqSignRequest {
                    origin: zakura_pq_keys::PqKeyOrigin {
                        network: zcash_protocol::consensus::NetworkType::Regtest,
                        account: self.account,
                        policy: PqKeyPolicy::first_slice(),
                        scope: zakura_pq_keys::PqKeyScope::External,
                        index: PqKeyIndex::new(index).unwrap(),
                    },
                    message: digest.clone(),
                    ctx: ctx.clone(),
                };
                let signature = with_signer(&self.seed, |signer| signer.sign(&[request]))
                    .unwrap()
                    .remove(0)
                    .0;
                *self.parts.borrow_mut() = signature.chunks(255).map(<[u8]>::to_vec).collect();
                Ok(vec![0, 0])
            }
            0x5d => Ok(vec![]),
            0x5e => Ok(self.parts.borrow_mut().pop_front().unwrap_or_default()),
            _ => Err(map_status_word(0x6d00)),
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn imported_receive_key_survives_disconnect_and_account_write_failure() {
    use zcash_client_backend::data_api::WalletWrite;
    let f = Fixture::ledger();
    let network = WalletNetwork::Regtest;
    let ufvk = keys::get_account_export_metadata(f.path(), network, &f.uuid)
        .unwrap()
        .hardware_ufvk
        .unwrap();
    let device = device_account(f.path(), keys::parse_account_uuid(&f.uuid).unwrap()).unwrap();
    // The signing mock stores placeholder trees. Import needs a tree
    // whose root matches the exported public key even after a cold start.
    let key = device::synthetic_key(0);
    let expected = receiver(network, &key).unwrap();
    let prepared = keys::HardwareReceiveKey {
        ufvk: ufvk.clone(),
        material: keys::PreparedReceiveKey::Ledger(key),
    };
    LEDGERS.lock().unwrap().remove(&device.public_key);

    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let handle = keys::stage_receive_key(prepared).unwrap();
    assert!(keys::with_receive_key(Some("unknown"), |_| Ok(())).is_err());
    let import = |index, kind| {
        keys::with_receive_key(Some(&handle), |key| {
            keys::import_hardware_account_with_key(
                path,
                network,
                "Ledger",
                &ufvk,
                &[7; 32],
                index,
                Some(2),
                kind,
                key,
            )
        })
    };
    let ledger = keys::HardwareSignerKind::Ledger;
    assert!(import(1, ledger).is_err());
    assert!(import(0, keys::HardwareSignerKind::Keystone).is_err());
    ensure_import_table(path).unwrap();
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute_batch(
        "CREATE TRIGGER reject_key BEFORE INSERT ON ext_vizor_ledger_bonsai_keys
        BEGIN SELECT RAISE(ABORT,'key write failed'); END",
    )
    .unwrap();
    assert!(import(0, ledger).unwrap_err().contains("key write failed"));
    assert!(keys::list_accounts(path, network).unwrap().is_empty());
    conn.execute_batch(
        "DROP TRIGGER reject_key;
         CREATE TRIGGER reject_address BEFORE INSERT ON ext_vizor_bonsai_receive
         BEGIN SELECT RAISE(ABORT,'address write failed'); END",
    )
    .unwrap();
    assert!(import(0, ledger)
        .unwrap_err()
        .contains("address write failed"));
    assert!(keys::list_accounts(path, network).unwrap().is_empty());
    assert_eq!(
        conn.query_row(
            "SELECT count(*) FROM ext_vizor_ledger_bonsai_keys",
            [],
            |row| row.get::<_, u32>(0)
        )
        .unwrap(),
        0
    );
    conn.execute_batch("DROP TRIGGER reject_address").unwrap();
    let (uuid, _) = import(0, ledger).unwrap();
    assert!(keys::with_receive_key(Some(&handle), |_| Ok(())).is_err());
    let id = keys::parse_account_uuid(&uuid).unwrap();
    assert!(has_receive_key(path, id).unwrap());
    assert!(!has_receive_key(path, keys::parse_account_uuid(&f.uuid).unwrap()).unwrap());
    let stored = stored_keys(path, id).unwrap();
    assert_eq!(stored.len(), 1);
    assert_eq!(stored[0].index, 0);
    // No chain tip, network, or device. A new reader must see the import immediately.
    let cached = || {
        keys::cached_bonsai_receive_address(path, network, &uuid)
            .unwrap()
            .unwrap()
    };
    assert_eq!(cached(), expected.address());
    assert_eq!(
        conn.query_row("SELECT address FROM ext_vizor_bonsai_receive", [], |row| {
            row.get::<_, String>(0)
        })
        .unwrap(),
        expected.address()
    );
    assert_eq!(super::super::balance(path, &uuid).unwrap(), None);
    // Earlier imports have the key but no address cache.
    conn.execute_batch("DROP TABLE ext_vizor_bonsai_receive")
        .unwrap();
    assert_eq!(cached(), expected.address());
    conn.execute_batch("UPDATE ext_vizor_ledger_bonsai_keys SET tree=zeroblob(length(tree))")
        .unwrap();
    assert!(keys::cached_bonsai_receive_address(path, network, &uuid).is_err());
    conn.execute(
        "UPDATE ext_vizor_ledger_bonsai_keys SET tree=?1",
        [stored[0].tree()],
    )
    .unwrap();
    let mut db = open_wallet_db_for_read(path, network).unwrap();
    db.update_chain_tip(20.into()).unwrap();
    assert!(has_pq_keys(&conn, id).unwrap());
    drop(db);
    drop(conn);

    // Reopen without a signer and discover a new payment to the imported receiver.
    let mut raw = Vec::new();
    Fixture::funding(&expected, 1).write(&mut raw).unwrap();
    let server =
        crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai_receipt(raw, 20).await;
    assert!(refresh_at(path, &server.url, &uuid, None).await.unwrap());
    assert_eq!(
        super::super::balance(path, &uuid).unwrap().unwrap().0,
        1_000_000
    );
    let mut db = open_wallet_db_for_read(path, network).unwrap();
    let address = keys::cached_bonsai_receive_address(path, network, &uuid)
        .unwrap()
        .unwrap();
    assert_eq!(address, expected.address());
    let next = PqKeyIndex::new(1).unwrap();
    assert!(!provision(path, &mut db, id, next..next.saturating_add(1), None).unwrap());
}

#[test]
fn ledger_keys_provision_and_issue_receivers() {
    let f = Fixture::ledger();
    let conn = open_readonly_conn(f.path()).unwrap();
    let (stored, provisioned): (u32, u32) = conn
        .query_row(
            "SELECT (SELECT count(*) FROM ext_vizor_ledger_bonsai_keys),
                    (SELECT count(*) FROM pq_transparent_keys)",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert!(stored > 0);
    assert_eq!(stored, provisioned);
    assert!(is_receiver(&f.address, WalletNetwork::Regtest));
}

fn shielded_address(f: &Fixture) -> String {
    let id = keys::parse_account_uuid(&f.uuid).unwrap();
    let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
    let address = shielded::fvk(&db, id)
        .unwrap()
        .address_at(0u32, orchard::keys::Scope::External);
    zcash_keys::address::UnifiedAddress::from_receivers(Some(address), None, None, None, None)
        .unwrap()
        .to_zcash_address(bonsai_network().network_type())
        .to_string()
}

#[test]
fn ledger_refuses_changed_shielding_details_before_review() {
    let f = Fixture::ledger();
    let to = shielded_address(&f);
    let p = propose(f.path(), &f.uuid, &to, 100_000, "altered").unwrap();
    let original = REQUESTS.lock().unwrap()[&p.proposal_id].clone();
    for field in ["recipient", "value", "change", "fee", "index"] {
        let mut r = original.clone();
        let expected = r.shielding.as_mut().unwrap();
        match field {
            "recipient" => {
                let db = open_wallet_db_for_read(f.path(), WalletNetwork::Regtest).unwrap();
                expected.recipient = shielded::fvk(&db, r.account)
                    .unwrap()
                    .address_at(1u32, orchard::keys::Scope::External);
            }
            "value" => expected.value = Zatoshis::ZERO,
            "change" => expected.change = Zatoshis::ZERO,
            "fee" => expected.fee = Zatoshis::ZERO,
            _ => r.change_index = None,
        }
        let mut pczt = Pczt::parse(&r.envelope, &WalletNetwork::Regtest, 21.into()).unwrap();
        assert!(prepare_shielding(&r, &mut pczt).is_err(), "{field}");
    }
    assert!(with_ledger(&f, |ledger| ledger.sent.is_empty()));
}

#[test]
fn ledger_shielding_caps_max_and_rejects_the_33rd_coin() {
    let f = Fixture::with_coins(true, 33);
    let to = shielded_address(&f);
    let (amount, fee) = quote(f.path(), &f.uuid, &to, None).unwrap();
    assert_eq!(amount + fee, 32_000_000);
    let capped = quote_vault_max(f.path(), &f.uuid, &to, "quantum_safe_only").unwrap_err();
    let Err(failure) = quote_pq(f.path(), &f.uuid, &to, Some(amount + 1)) else {
        panic!("A 33-input payment should fail before review");
    };
    assert_eq!(capped.code, failure.code);
    assert!(matches!(
        failure.code,
        Some(FailureCode::QuantumSafeSignerLimit(SignerLimit {
            device: "Ledger",
            coins: 32,
            needed: 33,
            sendable_zatoshi,
        })) if sendable_zatoshi == amount
    ));
    assert!(with_ledger(&f, |ledger| ledger.sent.is_empty()));
}

/// For TEX, the signer limit offers what the TEX receives, net of leg B's fee.
#[test]
fn ledger_tex_limit_offers_the_tex_amount() {
    let f = Fixture::with_coins(true, 33);
    let to = super::super::tests::tex_address();
    let (amount, _) = quote_pq(f.path(), &f.uuid, &to, None).unwrap();
    let capped = quote_vault_max(f.path(), &f.uuid, &to, "quantum_safe_only").unwrap_err();
    let Err(failure) = quote_pq(f.path(), &f.uuid, &to, Some(amount + 1)) else {
        panic!("A 33-input payment should fail before review");
    };
    assert_eq!(capped.code, failure.code);
    assert!(matches!(
        failure.code,
        Some(FailureCode::QuantumSafeSignerLimit(SignerLimit { sendable_zatoshi, .. }))
            if sendable_zatoshi == amount
    ));
    assert!(quote_pq(f.path(), &f.uuid, &to, Some(amount)).is_ok());
}

#[tokio::test(flavor = "multi_thread")]
async fn ledger_shields_pq_coins() {
    for count in [1, 5, 32] {
        let f = Fixture::with_coins(true, count);
        let address = if count == 5 {
            shielded_address(&Fixture::ledger())
        } else {
            shielded_address(&f)
        };
        let max = quote(f.path(), &f.uuid, &address, None).unwrap().0;
        let amount = if count == 32 { max } else { max - 100_000 };
        let estimate = super::super::quote_pq_coins(f.path(), &f.uuid, &address, amount).unwrap();
        let p = propose(f.path(), &f.uuid, &address, amount, "shield").unwrap();
        assert_eq!(
            super::super::pq_coins(p.proposal_id, "shield"),
            Some(estimate as usize)
        );
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
        let result = execute_ledger(
            f.path(),
            &server.url,
            p.proposal_id,
            "shield",
            if count == 1 { "ble-test" } else { "test" }.into(),
            Box::new(|_| {}),
        )
        .await
        .unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        assert_eq!(server.peers_for("/SendTransaction").len(), 1);
        let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
        let raw: Vec<u8> = conn
            .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
                r.get(0)
            })
            .unwrap();
        let tx =
            Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8).unwrap();
        let vk = orchard::circuit::VerifyingKey::build(
            orchard::circuit::OrchardCircuitVersion::PostNu6_3,
        );
        tx.ironwood_bundle().unwrap().verify_proof(&vk).unwrap();
        assert_eq!(tx.pq_parts().unwrap().inputs().len(), count as usize);
        assert_eq!(
            tx.pq_parts().unwrap().outputs().len(),
            usize::from(count != 32)
        );
        let sent = with_ledger(&f, |ledger| ledger.sent.clone());
        let mut order: Vec<_> = sent.iter().map(|(ins, _)| *ins).collect();
        order.dedup();
        assert_eq!(order, [0x52, 0x53, 0x54, 0x56, 0x58, 0x5b, 0x5a]);
        assert_eq!(sent[3].1, [0]);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn ledger_signs_a_payment_with_pq_change() {
    check_pq_payment("test").await;
}
#[tokio::test(flavor = "multi_thread")]
async fn ledger_ble_signs_a_payment_with_pq_change() {
    check_pq_payment("ble-test").await;
}
#[tokio::test(flavor = "multi_thread")]
async fn ledger_vault_preserves_the_reviewed_id_and_rejects_a_changed_branch() {
    for change in [false, true] {
        let f = Fixture::ledger();
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
        let id = 0x12345678u32;
        *server.pq_branch.lock().unwrap() = id;
        let p = tokio::task::block_in_place(|| {
            propose_for_pool(
                f.path(),
                &f.uuid,
                &f.address,
                100_000,
                "ledger",
                "quantum_safe_only",
                Some(&server.url),
            )
        })
        .unwrap();
        if change {
            *server.pq_branch.lock().unwrap() = id + 1;
        }
        let result = execute_ledger(
            f.path(),
            &server.url,
            p.proposal_id,
            "ledger",
            "test".into(),
            Box::new(|_| {}),
        )
        .await;
        if change {
            assert!(result.is_err());
            assert!(server.peers_for("/SendTransaction").is_empty());
            with_ledger(&f, |ledger| assert!(ledger.sent.is_empty()));
            continue;
        }
        result.unwrap();
        assert_eq!(server.peers_for("/SendTransaction").len(), 1);
        let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
        let raw: Vec<u8> = conn
            .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(&raw[8..12], &id.to_le_bytes());
        with_ledger(&f, |ledger| {
            assert_eq!(&ledger.sent[0].1[16..20], &id.to_le_bytes())
        });
    }
}

async fn check_pq_payment(version: &str) {
    let f = Fixture::ledger();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "ledger").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let steps = std::sync::Arc::new(Mutex::new(vec![]));
    let seen = steps.clone();
    let result = execute_ledger(
        f.path(),
        &server.url,
        p.proposal_id,
        "ledger",
        version.into(),
        Box::new(move |step| seen.lock().unwrap().push(step)),
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    let tips = server.peers_for("/GetLatestBlock");
    assert!(tips.len() >= 2);
    assert_ne!(tips.first(), tips.last());
    assert_eq!(
        server.peers_for("/SendTransaction"),
        [*tips.last().unwrap()]
    );
    assert_eq!(
        *steps.lock().unwrap(),
        [
            PaymentProgress::Sending,
            PaymentProgress::AwaitingApproval,
            PaymentProgress::Signing { coin: 1, coins: 1 },
            PaymentProgress::Broadcasting,
        ]
    );

    let conn = open_wallet_raw_conn_with_timeout(f.path(), READ_DB_BUSY_TIMEOUT).unwrap();
    let raw: Vec<u8> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    let tx = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8).unwrap();
    assert_eq!(tx.pq_parts().unwrap().inputs().len(), 1);
    assert_eq!(tx.pq_parts().unwrap().outputs().len(), 2);

    let sent = with_ledger(&f, |ledger| ledger.sent.clone());
    let instructions = sent.iter().map(|(ins, _)| *ins).collect::<Vec<_>>();
    assert_eq!(instructions, [0x52, 0x53, 0x54, 0x5b, 0x5a]);
    // PCZT version 3 for a v7 transaction.
    assert_eq!(&sent[0].1[..8], b"PCZT\x03\x00\x00\x00");
    // The header ends with the network's coin type and the modifiable flags.
    let header = &sent[0].1;
    assert_eq!(
        header[header.len() - 5..header.len() - 1],
        bonsai_network().coin_type().to_le_bytes()
    );
    assert_eq!(sent[1].1, [0]);
    // One 162-byte PQ input after its count.
    assert_eq!(sent[3].1.len(), 163);
    // A payment output and a change output that names its Ledger key.
    let outputs = &sent[4].1;
    assert_eq!(outputs[0], 2);
    assert_eq!(outputs.len(), 1 + 43 + 123);
}

/// A Vault payment to TEX takes two device reviews in one session: the Bonsai
/// payment to the ephemeral address, then the ordinary transparent leg to the TEX.
#[tokio::test(flavor = "multi_thread")]
async fn ledger_pays_a_tex_address_in_two_reviews() {
    for version in ["test", "ble-test"] {
        let f = Fixture::ledger();
        let to = super::super::tests::tex_address();
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
        let p = if version == "ble-test" {
            *server.pq_branch.lock().unwrap() = 0x12345678;
            tokio::task::block_in_place(|| {
                propose_for_pool(
                    f.path(),
                    &f.uuid,
                    &to,
                    100_000,
                    "tex",
                    "quantum_safe_only",
                    Some(&server.url),
                )
            })
            .unwrap()
        } else {
            super::super::propose_pq(f.path(), &f.uuid, &to, 100_000, "tex").unwrap()
        };
        let steps = std::sync::Arc::new(Mutex::new(vec![]));
        let seen = steps.clone();
        let result = execute_ledger(
            f.path(),
            &server.url,
            p.proposal_id,
            "tex",
            version.into(),
            Box::new(move |step| seen.lock().unwrap().push(step)),
        )
        .await
        .unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        assert_eq!((result.broadcasted_count, result.total_count), (2, 2));
        assert_eq!(server.count("/SendTransaction"), 2);
        assert_eq!(
            *steps.lock().unwrap(),
            [
                PaymentProgress::Sending,
                PaymentProgress::AwaitingApproval,
                PaymentProgress::Signing { coin: 1, coins: 1 },
                PaymentProgress::AwaitingApproval,
                PaymentProgress::Broadcasting,
            ]
        );
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn incomplete_shielding_never_broadcasts() {
    for (failure, message) in [
        (Failure::Refused, "ledger_status_6985"),
        (Failure::Disconnected, "Ledger disconnected"),
        (Failure::Unsupported, "ledger_shielding_unsupported"),
    ] {
        let f = Fixture::ledger();
        with_ledger(&f, |ledger| ledger.failure = Some(failure));
        let p = propose(f.path(), &f.uuid, &shielded_address(&f), 100_000, "cancel").unwrap();
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
        let error = execute_ledger(
            f.path(),
            &server.url,
            p.proposal_id,
            "cancel",
            "test".into(),
            Box::new(|_| {}),
        )
        .await
        .err()
        .unwrap();
        assert!(error.contains(message), "{error}");
        assert!(server.peers_for("/SendTransaction").is_empty());
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_review_leaves_the_payment_unsigned() {
    let f = Fixture::ledger();
    refuse_review(&f);
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "refused").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let error = execute_ledger(
        f.path(),
        &server.url,
        p.proposal_id,
        "refused",
        "test".into(),
        Box::new(|_| {}),
    )
    .await
    .err()
    .expect("the payment must fail");
    assert!(error.starts_with("ledger_status_6985"), "{error}");
    assert!(error.contains("Transaction cannot be verified"), "{error}");
    let conn = open_readonly_conn(f.path()).unwrap();
    let signed: Option<Vec<u8>> = conn
        .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert!(signed.is_none());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_seed_cannot_sign_a_ledger_payment() {
    let f = Fixture::ledger();
    let p = propose(f.path(), &f.uuid, &f.address, 100_000, "seed").unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
    let seed = with_ledger(&f, |ledger| SecretVec::new(ledger.seed.clone()));
    let error = execute(f.path(), &server.url, p.proposal_id, "seed", seed)
        .await
        .err()
        .expect("the payment must fail");
    assert!(error.contains("hardware accounts"), "{error}");
}
