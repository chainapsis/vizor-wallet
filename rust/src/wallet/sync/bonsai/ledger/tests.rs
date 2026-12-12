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

/// The stand-in device of one test wallet, by its account's device key.
struct MockLedger {
    seed: Vec<u8>,
    refuse_review: bool,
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
            refuse_review: false,
            sent: vec![],
        },
    );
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
    _app_version: &str,
    pczt: &mut Pczt,
    funding: &[Transaction],
    keys: &[LedgerBonsaiKey],
    progress: &dyn Fn(PaymentProgress),
) -> Result<(), String> {
    let (seed, refuse_review) = {
        let ledgers = LEDGERS.lock().unwrap();
        let ledger = &ledgers[&account_key.public_key];
        (ledger.seed.clone(), ledger.refuse_review)
    };
    // The digests the device computes from the payment it reviews.
    let mut requests = vec![];
    Pczt::parse(&pczt.serialize(), &WalletNetwork::Regtest, 21.into())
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
    let mut device = SeedDevice {
        seed,
        account: zip32::AccountId::try_from(account_key.account_index).unwrap(),
        refuse_review,
        keys: keys.to_vec(),
        requests,
        sent: RefCell::default(),
        parts: RefCell::default(),
    };
    let result = device::sign(&mut device, pczt, funding, keys, progress);
    LEDGERS
        .lock()
        .unwrap()
        .get_mut(&account_key.public_key)
        .unwrap()
        .sent = device.sent.into_inner();
    result
}

struct SeedDevice {
    seed: Vec<u8>,
    account: zip32::AccountId,
    refuse_review: bool,
    keys: Vec<LedgerBonsaiKey>,
    /// Each PQ input's public key, digest and context.
    requests: Vec<(Vec<u8>, Vec<u8>, Vec<u8>)>,
    sent: RefCell<Vec<(u8, Vec<u8>)>>,
    parts: RefCell<VecDeque<Vec<u8>>>,
}

impl Device for SeedDevice {
    fn signature_received(&mut self) -> Result<(), String> {
        Ok(())
    }

    fn exchange(&self, ins: u8, _p1: u8, p2: u8, data: Vec<u8>) -> Result<Vec<u8>, String> {
        match ins {
            0x52..=0x5b => {
                self.sent.borrow_mut().push((ins, data));
                if ins == 0x5a && p2 == 0x01 && self.refuse_review {
                    return Err(map_status_word(0x6985));
                }
                Ok(vec![])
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

#[tokio::test(flavor = "multi_thread")]
async fn ledger_signs_a_payment_with_pq_change() {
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
        "test".into(),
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

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_review_leaves_the_payment_unsigned() {
    let f = Fixture::ledger();
    with_ledger(&f, |ledger| ledger.refuse_review = true);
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
