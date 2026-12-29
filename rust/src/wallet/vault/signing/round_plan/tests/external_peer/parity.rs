//! Every Wallet ↔ Vault parity feature through the external Vault peer.
//!
//! Each test starts at the Wallet entry function the app calls for the
//! feature, imports the peer's account from its scanned QR, and opens the
//! payment through `prepare_vault_payment` (or the migration and voting
//! equivalents). Every request leaves as QR frames from the payment's own
//! transport; the separate peer process reassembles, reviews, signs and
//! answers with Vault's response frames, which go back through the same
//! transport into `VaultPayment::accept`. The payment then broadcasts to a
//! mock lightwalletd, and [`verify::all_sent`] checks what it received.
//!
//! Before approving a simulator review, compare the operation, account,
//! network and each request digest to Wallet's retained original. Only the
//! explicit legacy lane uses a v1 peer with a case allowlist.
use super::{verify, *};
use crate::api::{
    sync as api,
    vault_send::{
        prepare_vault_immediate_migration, prepare_vault_payment, retained_test_request,
        VaultPayment,
    },
};
use crate::wallet::sync::bonsai::vault::public_funding;
use crate::wallet::sync_engine::test_lwd::CapturingLwd;
use zcash_address::ToAddress;
use zcash_protocol::consensus::Parameters as _;

const FLOW: &str = "vault-parity";
const AMOUNT: u64 = 100_000;
const CARD: u64 = 1_000;
const CARDS: u32 = 50;
/// Vizor's public mainnet donation address (`kVizorDonationAddress`).
const DONATION: &str = "u15kdlm6j5tp4tptue4fdra4qa50d6zfl76anf7dagzu9y0yz875qhtvxgd6dju7l7epjwwxvuzh7z67gnxfw9msqxtnjg96x77x4y3vmzfehm0p9l6q2yhuskztxl8dlrswp6nf3u2j35krarnntc85h92h64g29f73ze5tewugq8tg3y";

/// A chain the tests run on, with its synthetic heights.
#[derive(Clone, Copy)]
struct Chain {
    n: WalletNetwork,
    name: &'static str,
    /// Ordinary funding starts above this height: after NU7, before NU8.
    ordinary: u32,
    /// The Quantum-Safe tip: after NU8 and Bonsai.
    pq_tip: u32,
    /// A Quantum-Safe account's birthday, after Bonsai activates.
    pq_birthday: u32,
}

const TEST: Chain = Chain {
    n: WalletNetwork::Test,
    name: "test",
    ordinary: 4_590_000,
    pq_tip: 4_800_000,
    pq_birthday: 4_708_138,
};
// Mainnet imports round a restored birthday down to one past a grid point
// (`tree_states::restore_birthday`). Funding that starts at a scanned
// birthday must start on that grid.
const MAIN: Chain = Chain {
    n: WalletNetwork::Main,
    name: "main",
    ordinary: 3_600_000,
    pq_tip: 3_780_013,
    pq_birthday: 3_685_100,
};

impl Chain {
    fn enter(&self) -> network::PqNetworkScope {
        // The peer's own testnet vectors activate Bonsai at this height;
        // mainnet keeps its compiled schedule.
        if self.n == WalletNetwork::Test {
            setup();
        }
        network::enter_pq_network(self.n)
    }
    fn p2pkh(&self, hash: [u8; 20]) -> String {
        zcash_address::ZcashAddress::from_transparent_p2pkh(self.n.network_type(), hash).encode()
    }
    fn tex(&self, hash: [u8; 20]) -> String {
        zcash_address::ZcashAddress::from_tex(self.n.network_type(), hash).encode()
    }
    fn orchard_ua(&self, address: orchard::Address) -> String {
        zcash_keys::address::UnifiedAddress::from_receivers(Some(address), None, None, None, None)
            .unwrap()
            .to_zcash_address(self.n.network_type())
            .to_string()
    }
    /// Another wallet's Ironwood receiver.
    fn external_ua(&self) -> String {
        let key = orchard::keys::SpendingKey::from_zip32_seed(&[9; 32], 1, zip32::AccountId::ZERO)
            .unwrap();
        self.orchard_ua(
            orchard::keys::FullViewingKey::from(&key)
                .address_at(0u32, orchard::keys::Scope::External),
        )
    }
    /// The `index`th Gift Card of a public test key.
    fn card(&self, index: u32) -> String {
        let key = orchard::keys::SpendingKey::from_bytes([42; 32]).unwrap();
        self.orchard_ua(
            orchard::keys::FullViewingKey::from(&key)
                .address_at(index, orchard::keys::Scope::External),
        )
    }
    /// Another wallet's Quantum-Safe address.
    fn external_quantum_safe(&self) -> String {
        zcash_client_backend::pq_transparent::PqTransparentReceiver::from_commitment(
            self.n.network_type(),
            zcash_address::unified::PqScheme::Bonsai,
            [0x74; 32],
        )
        .address()
    }
}

/// A fresh Wallet database holding the peer's account, imported from the QR
/// Wallet scanned and found again by that QR.
struct Wallet {
    _dir: tempfile::TempDir,
    path: String,
    uuid: String,
    chain: Chain,
    qr: Vec<u8>,
}

impl Wallet {
    fn connect(peer: &mut Peer, chain: Chain, birthday: u32) -> Self {
        let qr = peer.scan_on(chain.name);
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        let uuid = import_vault_account(
            path.clone(),
            chain.name.into(),
            "Vault".into(),
            qr.clone(),
            u64::from(birthday),
        )
        .unwrap()
        .account_uuid;
        assert_eq!(
            find_existing_vault_account(path.clone(), chain.name.into(), qr.clone())
                .unwrap()
                .map(|m| m.account_uuid),
            Some(uuid.clone())
        );
        Self {
            _dir: dir,
            path,
            uuid,
            chain,
            qr,
        }
    }

    fn quantum_safe_key(&self) -> [u8; 40] {
        AccountExport::decode(&self.qr).unwrap().pq_keys().unwrap()[0]
    }

    fn propose_send(&self, to: &str, amount: u64, pool: &str) -> u64 {
        api::propose_send(
            self.path.clone(),
            self.chain.name.into(),
            self.uuid.clone(),
            FLOW.into(),
            to.into(),
            amount,
            None,
            Some(pool.into()),
        )
        .unwrap_or_else(|e| panic!("propose_send: {}", e.message))
        .proposal_id
    }

    async fn open(&self, url: &str, id: u64) -> VaultPayment {
        prepare_vault_payment(
            self.path.clone(),
            url.into(),
            self.chain.name.into(),
            self.uuid.clone(),
            id,
            FLOW.into(),
            VaultRequestQrProfile::Mobile,
            None,
        )
        .await
        .unwrap_or_else(|e| panic!("prepare_vault_payment: {e}"))
    }
}

#[derive(Clone, Copy)]
enum Pool {
    Sapling,
    Orchard,
    Ironwood,
}

/// One note per value for the account in `pool`, one per block, then 12
/// empty blocks, scanned into the wallet. Returns the tip.
fn fund_notes(w: &Wallet, pool: Pool, values: &[u64], below: u32) -> u32 {
    use zcash_client_backend::data_api::{
        chain::{scan_cached_blocks, ChainState},
        testing::{AddressType, InitialChainState, IronwoodFvk, TestBuilder},
        WalletWrite,
    };
    use zcash_client_sqlite::testing::{db::TestDbFactory, BlockCache};
    use zcash_primitives::block::BlockHash;
    use zcash_protocol::{
        consensus::NetworkUpgrade::*, local_consensus::LocalNetwork, value::Zatoshis,
    };
    let n = w.chain.n;
    let height = |u| n.activation_height(u);
    let local = LocalNetwork {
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
    let initial = ChainState::empty(below.into(), BlockHash([0; 32]));
    let mut chain = TestBuilder::new()
        .with_network(local)
        .with_data_store_factory(TestDbFactory::default())
        .with_block_cache(BlockCache::new())
        .with_initial_chain_state(|_, _| InitialChainState {
            chain_state: initial.clone(),
            prior_sapling_roots: vec![],
            prior_orchard_roots: vec![],
        })
        .with_account_having_current_birthday()
        .build();
    let source = AccountExport::decode(&w.qr).unwrap().admit(n).unwrap();
    let ufvk = zcash_keys::keys::UnifiedFullViewingKey::decode(
        &n,
        &source.account().effective_watch_ufvk().unwrap(),
    )
    .unwrap();
    let mut first = None;
    for value in values {
        let value = Zatoshis::from_u64(*value).unwrap();
        let height = match pool {
            Pool::Sapling => {
                chain
                    .generate_next_block(
                        ufvk.sapling().unwrap(),
                        AddressType::DefaultExternal,
                        value,
                    )
                    .0
            }
            Pool::Orchard => {
                chain
                    .generate_next_block(
                        &ufvk.orchard().unwrap().clone(),
                        AddressType::DefaultExternal,
                        value,
                    )
                    .0
            }
            Pool::Ironwood => {
                chain
                    .generate_next_block(
                        &IronwoodFvk(ufvk.orchard().unwrap().clone()),
                        AddressType::DefaultExternal,
                        value,
                    )
                    .0
            }
        };
        first.get_or_insert(height);
    }
    for _ in 0..12 {
        chain.generate_empty_block();
    }
    let first = first.unwrap();
    let blocks = values.len() as u32 + 12;
    let tip = u32::from(first) + blocks - 1;
    let mut db = crate::wallet::sync::open_wallet_db_for_read(&w.path, n).unwrap();
    db.update_chain_tip(tip.into()).unwrap();
    scan_cached_blocks(&n, chain.cache(), &mut db, first, &initial, blocks as usize).unwrap();
    tip
}

/// Feeds request frames to the peer until it has reviewed the request, and
/// returns the response family to scan.
fn present(peer: &mut Peer, t: &VaultRoundTransport) -> vizor_vault_protocol::MessageKind {
    for _ in 0..256 {
        let frame = t.next_request_frame().unwrap();
        assert!(frame.starts_with(&[8, 1, 16, 4]));
        let family = vizor_vault_protocol::MessageKind::RoundResponse;
        let r = peer.send(json!({"op":"feed","frame":frame}));
        if r.event == "reviewed" {
            return family;
        }
        assert!(
            r.event == "progress",
            "Vault refused the request: {:?}/{:?}",
            r.stage,
            r.code
        );
    }
    panic!("request frame cap")
}

/// Approves the reviewed request on the peer and scans its response frames.
/// Returns what the transport hands the page: the response, or `None` for a
/// native Sapling receipt.
fn respond(
    peer: &mut Peer,
    t: &VaultRoundTransport,
    family: vizor_vault_protocol::MessageKind,
    original: &[u8],
    purpose: &str,
) -> Option<Vec<u8>> {
    if peer.version == 2 {
        let review = peer.bound_review(original, purpose);
        peer.approve(&review.binding);
    } else {
        peer.expect(
            json!({"op":"approve","review_seq":peer.seq}),
            "response_ready",
        );
    }
    receive(peer, t, family)
}

pub(super) fn receive(
    peer: &mut Peer,
    t: &VaultRoundTransport,
    family: vizor_vault_protocol::MessageKind,
) -> Option<Vec<u8>> {
    for _ in 0..vizor_vault_protocol::MAX_SIGNING_RESPONSE_SOURCE_PARTS {
        let r = t.receive_response_frame(peer.frame(family)).unwrap();
        if r.native_receipt {
            assert!(r.response.is_none());
            peer.expect(json!({"op":"done"}), "ready");
            return None;
        }
        if let Some(bytes) = r.response {
            peer.expect(json!({"op":"done"}), "ready");
            return Some(bytes);
        }
    }
    panic!("response frame cap")
}

/// Runs every QR round of `payment` through the peer, as `signWithVault`
/// does, and checks a response applies once and only completes the last
/// round. Returns the round count.
fn sign(peer: &mut Peer, payment: &VaultPayment) -> u32 {
    loop {
        let plan = payment.request().unwrap();
        let t = &plan.transport;
        let family = present(peer, t);
        let response = respond(peer, t, family, &retained_test_request(payment), "payment");
        let done = payment
            .accept(t, response.clone())
            .unwrap_or_else(|e| panic!("Wallet refused Vault's response: {e}"));
        assert_eq!(done, plan.round_number == plan.round_count);
        assert!(payment.accept(t, response).is_err());
        if done {
            return plan.round_count;
        }
    }
}

/// Broadcasts the signed payment and checks what the server received.
async fn broadcast(
    payment: &VaultPayment,
    server: &CapturingLwd,
    sapling: Option<(String, String)>,
    prepared: Option<Vec<String>>,
) -> Vec<String> {
    let params = |p: &Option<(String, String)>| {
        (
            p.as_ref().map(|p| p.0.clone()),
            p.as_ref().map(|p| p.1.clone()),
        )
    };
    let (spend, output) = params(&sapling);
    let result = payment
        .broadcast(server.url.clone(), spend, output)
        .await
        .unwrap_or_else(|e| panic!("broadcast: {}", e.message));
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
    let txids: Vec<String> = result.txids.split(',').map(str::to_owned).collect();
    if let Some(prepared) = prepared {
        assert_eq!(
            txids, prepared,
            "the prepared transactions reached the network"
        );
    }
    verify::all_sent(&server.sent_transactions(), &txids, sapling.as_ref());
    assert_eq!(server.count("/SendTransaction"), txids.len());
    let (spend, output) = params(&sapling);
    assert!(payment
        .broadcast(server.url.clone(), spend, output)
        .await
        .is_err());
    txids
}

/// A payment funded from shielded notes, from proposal to broadcast.
async fn ordinary(
    kind: &str,
    chain: Chain,
    pool: Pool,
    values: &[u64],
    sapling: bool,
    propose: impl FnOnce(&Wallet) -> u64,
) -> Vec<String> {
    let _scope = chain.enter();
    let mut peer = Peer::new(&format!("{kind}@{}", chain.name));
    let w = Wallet::connect(&mut peer, chain, ordinary_birthday(chain));
    let tip = fund_notes(&w, pool, values, chain.ordinary);
    let server = CapturingLwd::start_for_broadcast_on(chain.n, u64::from(tip)).await;
    let id = propose(&w);
    let payment = w.open(&server.url, id).await;
    let prepared = payment
        .prepared_transactions()
        .unwrap()
        .into_iter()
        .map(|p| p.txid)
        .collect();
    sign(&mut peer, &payment);
    peer.close();
    let params =
        sapling.then(|| verify::sapling_params().expect("Sapling params: SAPLING_PARAMS_DIR"));
    broadcast(&payment, &server, params, Some(prepared)).await
}

/// The birthday of an ordinary account, the first block its scan covers.
fn ordinary_birthday(chain: Chain) -> u32 {
    let birthday = chain.ordinary + 1;
    assert_eq!(
        crate::wallet::tree_states::restore_birthday(chain.n, u64::from(birthday)),
        u64::from(birthday),
        "the scan starts at the imported birthday"
    );
    birthday
}

/// The Bonsai tip hash the account's Quantum-Safe index anchored at.
fn target_hash(w: &Wallet) -> [u8; 32] {
    rusqlite::Connection::open(&w.path)
        .unwrap()
        .query_row("SELECT target_hash FROM pq_transparent_accounts", [], |r| {
            r.get(0)
        })
        .unwrap()
}

/// A Quantum-Safe round, from proposal to broadcast. `fund` gives the account
/// its coins and returns the funding transactions the server's UTXO index
/// must hold.
async fn quantum_safe(
    kind: &str,
    chain: Chain,
    fund: impl FnOnce(&Wallet) -> Vec<zcash_primitives::transaction::Transaction>,
    propose: impl FnOnce(&Wallet) -> u64,
) -> Vec<String> {
    quantum_safe_from(kind, chain, chain.pq_birthday, fund, propose).await
}

/// [`quantum_safe`] for an account imported at `birthday`.
async fn quantum_safe_from(
    kind: &str,
    chain: Chain,
    birthday: u32,
    fund: impl FnOnce(&Wallet) -> Vec<zcash_primitives::transaction::Transaction>,
    propose: impl FnOnce(&Wallet) -> u64,
) -> Vec<String> {
    let _scope = chain.enter();
    let mut peer = Peer::new(&format!("{kind}@{}", chain.name));
    let w = Wallet::connect(&mut peer, chain, birthday);
    let utxos = fund(&w);
    let id = propose(&w);
    let server =
        CapturingLwd::start_for_bonsai_on(chain.n, u64::from(chain.pq_tip), target_hash(&w)).await;
    // Before the first submission the SDK rechecks transparent coins against
    // the live index. The QR carries no funding transaction for them.
    server.set_utxos(
        utxos
            .iter()
            .map(|tx| {
                let coin = &tx.transparent_bundle().unwrap().vout[0];
                zcash_client_backend::proto::service::GetAddressUtxosReply {
                    address: String::new(),
                    txid: tx.txid().as_ref().to_vec(),
                    index: 0,
                    script: coin.script_pubkey().0 .0.clone(),
                    value_zat: coin.value().into_u64() as i64,
                    height: u64::from(chain.pq_tip - 200),
                    pq: None,
                }
            })
            .collect(),
    );
    let payment = w.open(&server.url, id).await;
    sign(&mut peer, &payment);
    peer.close();
    let txids = broadcast(&payment, &server, None, None).await;
    if kind == "qs-tex" {
        use zcash_primitives::transaction::{Transaction, TxVersion};
        let sent = server.sent_transactions();
        let child = Transaction::read(sent[1].as_slice(), zcash_protocol::consensus::BranchId::Nu8)
            .unwrap();
        assert_eq!(child.version(), TxVersion::V5);
    }
    txids
}

fn qs_coin(w: &Wallet) -> Vec<zcash_primitives::transaction::Transaction> {
    public_funding::fund_on(
        w.chain.n,
        w.chain.pq_tip,
        &w.path,
        &w.uuid,
        w.quantum_safe_key(),
        &[1_000_000],
    );
    vec![]
}

fn transparent_coin(w: &Wallet) -> Vec<zcash_primitives::transaction::Transaction> {
    public_funding::fund_on(
        w.chain.n,
        w.chain.pq_tip,
        &w.path,
        &w.uuid,
        w.quantum_safe_key(),
        &[],
    );
    vec![public_funding::transparent_coin(
        w.chain.n,
        &w.path,
        &w.uuid,
        1_000_000,
        w.chain.pq_tip - 200,
    )]
}

/// The birthday of an account [`ironwood_and_key`] funds: the first block its
/// scan covers.
fn ironwood_birthday(chain: Chain) -> u32 {
    let birthday = chain.pq_tip - 12;
    assert_eq!(
        crate::wallet::tree_states::restore_birthday(chain.n, u64::from(birthday)),
        u64::from(birthday),
        "the scan starts at the imported birthday"
    );
    birthday
}

/// Ironwood notes scanned to the Quantum-Safe tip, with the first
/// Quantum-Safe key provisioned.
fn ironwood_and_key(w: &Wallet) -> Vec<zcash_primitives::transaction::Transaction> {
    let tip = fund_notes(w, Pool::Ironwood, &[1_000_000], w.chain.pq_tip - 13);
    assert_eq!(tip, w.chain.pq_tip);
    public_funding::provision_scanned(w.chain.n, tip, &w.path, &w.uuid);
    vec![]
}

fn own_quantum_safe(w: &Wallet) -> String {
    crate::api::wallet::get_bonsai_receive_address(
        w.path.clone(),
        w.chain.name.into(),
        w.uuid.clone(),
        None,
    )
    .unwrap()
    .expect("the account's Quantum-Safe address")
}

fn own_transparent(w: &Wallet) -> String {
    use transparent::keys::IncomingViewingKey as _;
    let ufvk = zcash_keys::keys::UnifiedFullViewingKey::decode(
        &w.chain.n,
        &AccountExport::decode(&w.qr)
            .unwrap()
            .effective_watch_ufvk()
            .unwrap(),
    )
    .unwrap();
    zcash_keys::address::Address::Transparent(
        ufvk.p2pkh()
            .unwrap()
            .derive_external_ivk()
            .unwrap()
            .derive_address(transparent::keys::NonHardenedChildIndex::ZERO)
            .unwrap(),
    )
    .to_zcash_address(&w.chain.n)
    .to_string()
}

macro_rules! both {
    ($name:ident, $body:path) => {
        mod $name {
            use super::*;
            #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
            #[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
            async fn testnet() {
                $body(TEST).await;
            }
            #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
            #[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
            async fn mainnet() {
                $body(MAIN).await;
            }
        }
    };
}

// Ordinary Orchard-protocol sends, funded from Ironwood notes.

async fn send_ua(chain: Chain) {
    ordinary("send-ua", chain, Pool::Ironwood, &[1_000_000], false, |w| {
        w.propose_send(&chain.external_ua(), AMOUNT, "shielded_only")
    })
    .await;
}
both!(send_to_unified_address, send_ua);

async fn send_transparent(chain: Chain) {
    ordinary(
        "send-transparent",
        chain,
        Pool::Ironwood,
        &[1_000_000],
        false,
        |w| w.propose_send(&chain.p2pkh([7; 20]), AMOUNT, "shielded_only"),
    )
    .await;
}
both!(send_to_transparent, send_transparent);

async fn send_tex(chain: Chain) {
    let sent = ordinary(
        "send-tex",
        chain,
        Pool::Ironwood,
        &[1_000_000],
        false,
        |w| w.propose_send(&chain.tex([7; 20]), AMOUNT, "shielded_only"),
    )
    .await;
    assert_eq!(sent.len(), 2, "the linked pair is two transactions");
}
both!(send_to_tex, send_tex);

/// The wallet reserves Sapling for a move to its own Ironwood receiver.
async fn migrate_sapling(chain: Chain) {
    use crate::api::pool_migration::{get_pool_migration_plan, propose_pool_migration_batch};
    ordinary(
        // The v1 peer pins the owned Ironwood destination for either source pool.
        "migration",
        chain,
        Pool::Sapling,
        &[1_000_000],
        true,
        |w| {
            let crossing = "sapling_to_ironwood";
            let plan = get_pool_migration_plan(
                w.path.clone(),
                chain.name.into(),
                w.uuid.clone(),
                crossing.into(),
            )
            .unwrap();
            assert_eq!(plan.len(), 1);
            propose_pool_migration_batch(
                w.path.clone(),
                chain.name.into(),
                w.uuid.clone(),
                crossing.into(),
                FLOW.into(),
                plan[0].input_zatoshi,
                plan[0].fee_zatoshi,
            )
            .unwrap()
            .proposal_id
        },
    )
    .await;
}
both!(sapling_immediate_migration, migrate_sapling);

/// Donation is offered on mainnet only (`donationFeatureEnabledForNetwork`).
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
async fn donation_mainnet() {
    ordinary("donation", MAIN, Pool::Ironwood, &[1_000_000], false, |w| {
        // The Send flow's donation proposal: `proposeSendTransfer` with the
        // donation address, which `proposeSend` turns into this call.
        w.propose_send(DONATION, AMOUNT, "shielded_only")
    })
    .await;
}

/// A ZEC swap deposit as `RustSwapVaultDepositService.propose` makes it.
async fn swap_deposit(chain: Chain) {
    ordinary(
        "swap-deposit",
        chain,
        Pool::Ironwood,
        &[1_000_000],
        false,
        |w| w.propose_send(&chain.p2pkh([0x5a; 20]), AMOUNT, "shielded_only"),
    )
    .await;
}
both!(swap_deposit_send, swap_deposit);

async fn gift_single(chain: Chain) {
    ordinary(
        "gift-single",
        chain,
        Pool::Ironwood,
        &[1_000_000],
        false,
        |w| w.propose_send(&chain.card(0), CARD, "shielded_only"),
    )
    .await;
}
both!(gift_card_single, gift_single);

/// Fifty cards and change from one note: 51 actions, the Vault group bound.
async fn gift_group(chain: Chain) {
    ordinary(
        "gift-group",
        chain,
        Pool::Ironwood,
        &[1_000_000],
        false,
        |w| {
            api::propose_payment_link_batch(
                w.path.clone(),
                chain.name.into(),
                w.uuid.clone(),
                FLOW.into(),
                (0..CARDS).map(|i| chain.card(i)).collect(),
                CARD,
            )
            .unwrap_or_else(|e| panic!("propose_payment_link_batch: {}", e.message))
            .proposal_id
        },
    )
    .await;
}
both!(gift_card_group, gift_group);

/// Transparent shielding of an external coin into Ironwood.
async fn shield(chain: Chain) {
    ordinary("shield", chain, Pool::Ironwood, &[1_000_000], false, |w| {
        let tip = chain.ordinary + 13;
        public_funding::transparent_coin(chain.n, &w.path, &w.uuid, 1_000_000, tip - 5);
        tokio::task::block_in_place(|| {
            api::propose_vault_shield(
                w.path.clone(),
                chain.name.into(),
                w.uuid.clone(),
                FLOW.into(),
            )
        })
        .unwrap_or_else(|e| panic!("propose_vault_shield: {}", e.message))
    })
    .await;
}
both!(transparent_shielding, shield);

/// Immediate Ironwood migration of Orchard-pool notes.
async fn migration(chain: Chain) {
    let _scope = chain.enter();
    let mut peer = Peer::new(&format!("migration@{}", chain.name));
    let w = Wallet::connect(&mut peer, chain, ordinary_birthday(chain));
    let tip = fund_notes(&w, Pool::Orchard, &[1_000_000], chain.ordinary);
    let server = CapturingLwd::start_for_broadcast_on(chain.n, u64::from(tip)).await;
    let plan = api::get_orchard_migration_immediate_plan(
        w.path.clone(),
        chain.name.into(),
        w.uuid.clone(),
    )
    .unwrap()
    .expect("an Immediate plan");
    let payment = prepare_vault_immediate_migration(
        w.path.clone(),
        chain.name.into(),
        w.uuid.clone(),
        plan.total_input_zatoshi,
        plan.fee_zatoshi,
        plan.migrated_zatoshi,
        plan.input_note_count,
        VaultRequestQrProfile::Mobile,
    )
    .unwrap();
    sign(&mut peer, &payment);
    peer.close();
    // The app waits for proofs outside the account's operation queue.
    crate::wallet::sync::vault_send::proofs_ready(&payment.migration_request_id().unwrap()).await;
    let result = payment
        .complete_migration(server.url.clone())
        .await
        .unwrap();
    // The Immediate path reports a sent migration as broadcasting until mined.
    assert_eq!(result.status, "broadcasting", "{:?}", result.message);
    assert_eq!(result.migrated_zatoshi, plan.migrated_zatoshi);
    let txids: Vec<String> = result.txids.split(',').map(str::to_owned).collect();
    verify::all_sent(&server.sent_transactions(), &txids, None);
    assert_eq!(server.count("/SendTransaction"), 1);
    assert!(payment
        .complete_migration(server.url.clone())
        .await
        .is_err());
}
both!(immediate_migration, migration);

/// Feature 7: Ironwood to the account's own Quantum-Safe key.
async fn ironwood_own_qs(chain: Chain) {
    quantum_safe_from(
        "ironwood-own-qs",
        chain,
        ironwood_birthday(chain),
        ironwood_and_key,
        |w| w.propose_send(&own_quantum_safe(w), AMOUNT, "ironwood"),
    )
    .await;
}
both!(ironwood_to_own_quantum_safe, ironwood_own_qs);

/// Feature 7: Ironwood to another wallet's Quantum-Safe address.
async fn ironwood_external_qs(chain: Chain) {
    quantum_safe_from(
        "ironwood-external-qs",
        chain,
        ironwood_birthday(chain),
        ironwood_and_key,
        |w| w.propose_send(&chain.external_quantum_safe(), AMOUNT, "ironwood"),
    )
    .await;
}
both!(ironwood_to_external_quantum_safe, ironwood_external_qs);

/// Voting delegation of the public governance fixture, which exists on
/// mainnet only. Its terminal step is the stored signatures the round
/// session submits; it has no lightwalletd broadcast.
#[test]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
fn voting_delegation_mainnet() {
    let mut peer = Peer::new("voting@main");
    let qr = peer.scan_on("main");
    // The governance vector's notes belong to the account this QR names.
    let source = AccountExport::decode(&qr).unwrap();
    let stored = crate::wallet::vault::voting::tests::sign_externally(source, |bytes| {
        let t = vault_round_transport(bytes.clone(), VaultRequestQrProfile::Mobile).unwrap();
        let family = present(&mut peer, &t);
        respond(&mut peer, &t, family, &bytes, "voting_delegation")
            .expect("a voting response has no Sapling receipt")
    });
    assert!(stored > 0);
    peer.close();
}

// Quantum-Safe payments.

async fn qs_transparent(chain: Chain) {
    quantum_safe("qs-transparent", chain, qs_coin, |w| {
        w.propose_send(&chain.p2pkh([0x74; 20]), AMOUNT, "quantum_safe_only")
    })
    .await;
}
both!(quantum_safe_to_transparent, qs_transparent);

/// Deposit: a transparent coin moved into the account's Quantum-Safe key.
async fn qs_deposit(chain: Chain) {
    quantum_safe("qs-deposit", chain, transparent_coin, |w| {
        api::propose_quantum_safe_conversion(
            w.path.clone(),
            chain.name.into(),
            w.uuid.clone(),
            FLOW.into(),
            "transparent".into(),
        )
        .unwrap()
        .proposal_id
    })
    .await;
}
both!(quantum_safe_deposit, qs_deposit);

/// Withdraw: the Quantum-Safe coin shielded to the account's Ironwood.
async fn qs_withdraw(chain: Chain) {
    quantum_safe("qs-withdraw", chain, qs_coin, |w| {
        api::propose_quantum_safe_shield(
            w.path.clone(),
            chain.name.into(),
            w.uuid.clone(),
            FLOW.into(),
        )
        .unwrap()
        .proposal_id
    })
    .await;
}
both!(quantum_safe_withdraw, qs_withdraw);

async fn qs_own_qs(chain: Chain) {
    quantum_safe("qs-own-qs", chain, qs_coin, |w| {
        w.propose_send(&own_quantum_safe(w), AMOUNT, "quantum_safe_only")
    })
    .await;
}
both!(quantum_safe_to_own_quantum_safe, qs_own_qs);

/// Move-out: the whole coin to the account's own transparent address.
async fn qs_own_transparent(chain: Chain) {
    quantum_safe("qs-own-transparent", chain, qs_coin, |w| {
        let to = own_transparent(w);
        let max = api::estimate_vault_max(
            w.path.clone(),
            chain.name.into(),
            w.uuid.clone(),
            to.clone(),
            "quantum_safe_only".into(),
        )
        .unwrap_or_else(|e| panic!("estimate_vault_max: {}", e.message));
        w.propose_send(&to, max.amount_zatoshi, "quantum_safe_only")
    })
    .await;
}
both!(quantum_safe_to_own_transparent, qs_own_transparent);

async fn transparent_external_qs(chain: Chain) {
    quantum_safe("transparent-external-qs", chain, transparent_coin, |w| {
        w.propose_send(&chain.external_quantum_safe(), AMOUNT, "transparent")
    })
    .await;
}
both!(
    transparent_to_external_quantum_safe,
    transparent_external_qs
);

async fn qs_external_qs(chain: Chain) {
    quantum_safe("qs-external-qs", chain, qs_coin, |w| {
        w.propose_send(&chain.external_quantum_safe(), AMOUNT, "quantum_safe_only")
    })
    .await;
}
both!(quantum_safe_to_external_quantum_safe, qs_external_qs);

async fn qs_external_ua(chain: Chain) {
    quantum_safe("qs-external-ua", chain, qs_coin, |w| {
        w.propose_send(&chain.external_ua(), AMOUNT, "quantum_safe_only")
    })
    .await;
}
both!(quantum_safe_to_external_ironwood, qs_external_ua);

/// One receiver can have several valid encodings. Check the address in
/// the mobile review itself before signing the exact Wallet request.
#[tokio::test(flavor = "multi_thread")]
#[ignore = "real mobile ABI: scripts/vault-e2e/run.sh"]
async fn mobile_quantum_safe_keeps_entered_unified_addresses() {
    use zcash_address::unified::{Address, Encoding, Receiver, Revision, Uitem};
    let chain = MAIN;
    let _scope = chain.enter();
    let key =
        orchard::keys::SpendingKey::from_zip32_seed(&[9; 32], 1, zip32::AccountId::ZERO).unwrap();
    let receiver = orchard::keys::FullViewingKey::from(&key)
        .address_at(0u32, orchard::keys::Scope::External)
        .to_raw_address_bytes();
    for (revision, transparent) in [
        (Revision::R0, true),
        (Revision::R2, false),
        (Revision::R2, true),
    ] {
        let mut items = vec![Uitem::Data(Receiver::Orchard(receiver))];
        if transparent {
            items.push(Uitem::Data(Receiver::P2pkh([7; 20])));
        }
        let entered = Address::try_from_items(revision, items)
            .unwrap()
            .encode(&chain.n.network_type());
        let mut peer = Peer::new("qs-external-ua@main");
        let w = Wallet::connect(&mut peer, chain, chain.pq_birthday);
        qs_coin(&w);
        let id = w.propose_send(&entered, AMOUNT, "quantum_safe_only");
        let server =
            CapturingLwd::start_for_bonsai_on(chain.n, u64::from(chain.pq_tip), target_hash(&w))
                .await;
        let payment = w.open(&server.url, id).await;
        let t = payment.request().unwrap().transport;
        let family = present(&mut peer, &t);
        let review = peer.review(&retained_test_request(&payment));
        review.external_payment(&entered, AMOUNT);
        peer.approve(&review.binding);
        let response = receive(&mut peer, &t, family);
        assert!(payment.accept(&t, response).unwrap());
        peer.close();
        broadcast(&payment, &server, None, None).await;
    }
}

/// The linked A+B pair, approved once.
async fn qs_tex(chain: Chain) {
    let sent = quantum_safe("qs-tex", chain, qs_coin, |w| {
        w.propose_send(&chain.tex([0x74; 20]), AMOUNT, "quantum_safe_only")
    })
    .await;
    assert_eq!(sent.len(), 2, "both TEX transactions are sent");
}
both!(quantum_safe_to_tex, qs_tex);

// Refusals.

/// Vault's response frames for `response`, as its screen would show them.
fn frames(response: &[u8]) -> Vec<Vec<u8>> {
    let mut encoder = vizor_vault_protocol::QrFrameEncoder::for_signing_round_response(
        &SigningRoundResponse::decode(response).unwrap(),
        vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
    )
    .unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_frame().unwrap().to_vec())
        .collect()
}

/// Scans `frames` into a fresh transport of the payment's current round.
fn rescan(payment: &VaultPayment, frames: &[Vec<u8>]) -> (VaultRoundTransport, Vec<u8>) {
    let t = payment.request().unwrap().transport;
    for frame in frames {
        if let Some(bytes) = t.receive_response_frame(frame.clone()).unwrap().response {
            return (t, bytes);
        }
    }
    panic!("response incomplete")
}

/// A response altered after Vault signed it is refused; the same round then
/// completes with Vault's real response.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
async fn tampered_response_is_refused() {
    let chain = TEST;
    let _scope = chain.enter();
    let mut peer = Peer::new("send-transparent@test");
    let w = Wallet::connect(&mut peer, chain, ordinary_birthday(chain));
    let tip = fund_notes(&w, Pool::Ironwood, &[1_000_000], chain.ordinary);
    let server = CapturingLwd::start_for_broadcast_on(chain.n, u64::from(tip)).await;
    let payment = w
        .open(
            &server.url,
            w.propose_send(&chain.p2pkh([7; 20]), AMOUNT, "shielded_only"),
        )
        .await;
    let t = payment.request().unwrap().transport;
    let family = present(&mut peer, &t);
    let genuine = respond(
        &mut peer,
        &t,
        family,
        &retained_test_request(&payment),
        "payment",
    )
    .unwrap();
    peer.close();
    // Flip one byte that still decodes, so the refusal is Wallet's check of
    // the signatures, not the QR decoder.
    let tampered = (1..genuine.len())
        .map(|back| {
            let mut bytes = genuine.clone();
            let i = bytes.len() - back;
            bytes[i] ^= 1;
            bytes
        })
        .find(|bytes| SigningRoundResponse::decode(bytes).is_ok())
        .unwrap();
    let (t, received) = rescan(&payment, &frames(&tampered));
    assert!(received == tampered);
    assert!(payment.accept(&t, Some(received)).is_err());
    let (t, received) = rescan(&payment, &frames(&genuine));
    assert!(payment.accept(&t, Some(received)).unwrap());
    broadcast(&payment, &server, None, None).await;
}

/// Vault's response to one payment's request is refused by the next
/// payment, and nothing is sent.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
async fn response_for_another_request_is_refused() {
    let chain = TEST;
    let _scope = chain.enter();
    let mut peer = Peer::new("send-transparent@test");
    let w = Wallet::connect(&mut peer, chain, ordinary_birthday(chain));
    let tip = fund_notes(&w, Pool::Ironwood, &[1_000_000], chain.ordinary);
    let server = CapturingLwd::start_for_broadcast_on(chain.n, u64::from(tip)).await;
    let to = chain.p2pkh([7; 20]);
    let first = w
        .open(&server.url, w.propose_send(&to, AMOUNT, "shielded_only"))
        .await;
    let t = first.request().unwrap().transport;
    let family = present(&mut peer, &t);
    let response = respond(
        &mut peer,
        &t,
        family,
        &retained_test_request(&first),
        "payment",
    )
    .unwrap();
    peer.close();
    first.cancel().unwrap();
    let second = w
        .open(&server.url, w.propose_send(&to, AMOUNT, "shielded_only"))
        .await;
    let request = second.request().unwrap();
    let (t, received) = rescan(&second, &frames(&response));
    assert!(second.accept(&t, Some(received)).is_err());
    // The second payment's request is unchanged and still unsigned.
    assert_eq!(second.request().unwrap().round_number, request.round_number);
    second.cancel().unwrap();
    assert_eq!(server.count("/SendTransaction"), 0);
}

/// Verify a bounded multi-recipient Quantum-Safe round locally and, when
/// paired with the v2 mobile simulator, sign and verify its QR response frames.
fn verify_multi_recipient_round(
    mut peer: Peer,
    w: &Wallet,
    request: &vizor_vault_protocol::signing_round::SigningRoundRequest,
    has_bonsai: bool,
) {
    if peer.version != 2 {
        peer.close();
        return;
    }
    let bytes = request.encode().unwrap();
    let t = crate::api::vault_batch::pending_round_transport(
        &bytes,
        VaultRequestQrProfile::Mobile,
        has_bonsai,
    )
    .unwrap();
    let family = present(&mut peer, &t);
    let response = respond(&mut peer, &t, family, &bytes, "payment")
        .expect("a Quantum-Safe response has no Sapling receipt");
    peer.close();
    crate::wallet::sync::bonsai::vault::verify_signed_round(
        &w.path, w.chain.n, &w.uuid, request, &response,
    );
}

/// Wallet and Vault review and sign a Quantum-Safe request with two external
/// recipients plus spent-key change within the bounded output cap.
fn review_two_quantum_safe_recipients(to: impl FnOnce(Chain) -> String) {
    let chain = TEST;
    let _scope = chain.enter();
    let mut peer = Peer::new("qs-external-qs@test");
    let w = Wallet::connect(&mut peer, chain, chain.pq_birthday);
    qs_coin(&w);
    let request = crate::wallet::sync::bonsai::vault::review_two_external_pq_recipients(
        &w.path,
        chain.n,
        &w.uuid,
        &to(chain),
    );
    verify_multi_recipient_round(peer, &w, &request, true);
}

#[test]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
fn two_external_recipients_reviewed_quantum_safe_to_ironwood() {
    review_two_quantum_safe_recipients(|chain| chain.external_ua());
}

#[test]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
fn two_external_recipients_reviewed_quantum_safe_to_quantum_safe() {
    review_two_quantum_safe_recipients(|chain| chain.external_quantum_safe());
}

/// Wallet and Vault review and sign an Ironwood payment split across two
/// external Quantum-Safe outputs within the bounded output cap.
#[test]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
fn two_external_recipients_reviewed_ironwood_to_quantum_safe() {
    let chain = TEST;
    let _scope = chain.enter();
    let mut peer = Peer::new("ironwood-external-qs@test");
    let w = Wallet::connect(&mut peer, chain, ironwood_birthday(chain));
    ironwood_and_key(&w);
    let request = crate::wallet::sync::bonsai::vault::review_two_external_ironwood_recipients(
        &w.path, chain.n, &w.uuid,
    );
    verify_multi_recipient_round(peer, &w, &request, false);
}

/// Refuse a different selected account on mobile or a different allowed
/// recipient in the historical peer. Neither may reach broadcast.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
async fn peer_refuses_a_request_its_case_does_not_pin() {
    let chain = TEST;
    let _scope = chain.enter();
    let mut peer = Peer::new("send-ua@test");
    let w = Wallet::connect(&mut peer, chain, ordinary_birthday(chain));
    let tip = fund_notes(&w, Pool::Ironwood, &[1_000_000], chain.ordinary);
    let server = CapturingLwd::start_for_broadcast_on(chain.n, u64::from(tip)).await;
    let payment = w
        .open(
            &server.url,
            w.propose_send(&chain.p2pkh([7; 20]), AMOUNT, "shielded_only"),
        )
        .await;
    // The mobile signer enforces account binding, while v1 used a case allowlist.
    if peer.version == 2 {
        peer.close();
        peer = Peer::spawn_sim("pass-b", false);
    }
    let t = payment.request().unwrap().transport;
    let refused = loop {
        let r = peer.send(json!({"op":"feed","frame":t.next_request_frame().unwrap()}));
        if r.event != "progress" {
            break r;
        }
    };
    if peer.version == 2 {
        assert!(
            matches!(refused.sim,Some(simulator::Event::Refused(status)) if status=="BindingMismatch")
        );
        peer.finish(10);
    } else {
        assert_eq!(refused.event, "error");
        assert_eq!(
            (refused.stage.as_deref(), refused.code.as_deref()),
            (Some("fixture"), Some("not_allowed"))
        );
        peer.finish(20);
    }
    assert!(payment.request().is_ok());
    payment.cancel().unwrap();
    assert_eq!(server.count("/SendTransaction"), 0);
}

#[test]
#[ignore = "real mobile ABI: scripts/vault-e2e/run.sh"]
fn mobile_receive_addresses() {
    use crate::api::wallet::{get_bonsai_receive_address, get_receive_address_aliases};
    use zcash_keys::keys::UnifiedFullViewingKey;
    let chain = TEST;
    let _scope = chain.enter();
    let mut peer = Peer::new("addresses@test");
    let w = Wallet::connect(&mut peer, chain, chain.pq_birthday);
    assert!(peer.scan_at_density(chain.name, 1) == w.qr);
    let account = AccountExport::decode(&w.qr).unwrap();
    let keys = UnifiedFullViewingKey::decode(&chain.n, account.ufvk()).unwrap();
    let (transparent::address::TransparentAddress::PublicKeyHash(hash), _) =
        keys.default_transparent_address().unwrap()
    else {
        panic!("expected p2pkh")
    };
    let sapling = keys.sapling().unwrap().default_address().1;
    // Vault provisioned key zero is issued only after discovery reaches the tip.
    public_funding::fund_on(
        chain.n,
        chain.pq_tip,
        &w.path,
        &w.uuid,
        w.quantum_safe_key(),
        &[],
    );
    let pq = get_bonsai_receive_address(w.path.clone(), "test".into(), w.uuid.clone(), None)
        .unwrap()
        .unwrap();
    let mut verify = |payload: String, kind, verdict, mask| {
        let reply = peer.send(json!({"op":"verify_address","payload":payload}));
        let Some(simulator::Event::Address(result)) = reply.sim else {
            panic!("missing address result")
        };
        assert!(result.address == payload);
        assert_eq!((result.active_network, result.detected_network), (2, 2));
        assert_eq!((result.address_kind, result.verdict), (kind, verdict));
        assert!(result.receiver_mask & mask != 0);
    };
    for ua in get_receive_address_aliases(w.path.clone(), "test".into(), w.uuid.clone()).unwrap() {
        verify(ua, 1, 1, 1);
    }
    verify(
        chain.orchard_ua(
            keys.orchard()
                .unwrap()
                .address_at(0u32, orchard::keys::Scope::External),
        ),
        1,
        1,
        1,
    );
    verify(
        zcash_address::ZcashAddress::from_sapling(chain.n.network_type(), sapling.to_bytes())
            .encode(),
        5,
        1,
        4,
    );
    verify(chain.p2pkh(hash), 2, 1, 2);
    verify(chain.tex(hash), 4, 1, 2);
    verify(pq, 1, 1, 32);
    verify(chain.external_ua(), 1, 4, 1);
    verify(chain.tex([7; 20]), 4, 5, 2);
    verify(chain.external_quantum_safe(), 1, 8, 16);
    peer.close();
}

#[test]
#[ignore = "real mobile ABI: scripts/vault-e2e/run.sh"]
fn mobile_refusals() {
    let _scope = TEST.enter();
    for (network, account, expected) in [
        ("mainnet", "base", "NetworkMismatch"),
        ("testnet", "pass-b", "BindingMismatch"),
    ] {
        let mut peer = Peer::on_network(account, false, network);
        let transport = vault_round_transport(PAY.to_vec(), VaultRequestQrProfile::Mobile).unwrap();
        let reply = (0..256)
            .map(|_| {
                peer.send(json!({"op":"feed","frame":transport.next_request_frame().unwrap()}))
            })
            .find(|r| r.event != "progress")
            .unwrap();
        assert!(matches!(reply.sim,Some(simulator::Event::Refused(status)) if status==expected));
        peer.finish(10);
        transport.cancel().unwrap();
    }
    for (frame, expected) in [
        (vec![8, 1, 16, 127], "UnsupportedVersion"),
        (vec![0xff], "InvalidInput"),
        (
            vec![0; vizor_vault_protocol::MAX_QR_FRAME_BYTES + 1],
            "ResourceLimit",
        ),
    ] {
        let mut peer = Peer::spawn_sim("base", false);
        // These control-level invalid inputs cannot be encoded as product QRs.
        peer.optical = None;
        let r = peer.send(json!({"op":"feed","frame":frame}));
        assert!(matches!(r.sim,Some(simulator::Event::Refused(status)) if status==expected));
        peer.finish(10);
    }
}

#[test]
#[ignore = "real mobile ABI: scripts/vault-e2e/run.sh"]
fn mobile_parity_repair() {
    let _scope = TEST.enter();
    let profile = VaultRequestQrProfile::Mobile;
    let request = SigningRoundRequest::decode(PAY).unwrap();
    let primary = profile.round_encoder(&request).unwrap().fragment_count();
    let frames = profile.round_cycle(&request).unwrap();
    let mut peer = Peer::spawn_sim("base", false);
    let t = vault_round_transport(PAY.to_vec(), profile).unwrap();
    let mut repaired = false;
    for i in 0..frames.len() {
        let frame = t.next_request_frame().unwrap();
        if i == 0 {
            continue;
        }
        let reply = peer.send(json!({"op":"feed","frame":frame}));
        if reply.event == "reviewed" {
            assert!(i >= primary);
            repaired = true;
            break;
        }
        assert!(reply.event == "progress");
    }
    assert!(repaired);
    let review = peer.review(PAY);
    review.fixed();
    peer.approve(&review.binding);
    let first = peer.frame(vizor_vault_protocol::MessageKind::RoundResponse);
    peer.expect(json!({"op":"redisplay"}), "response_ready");
    assert!(peer.frame(vizor_vault_protocol::MessageKind::RoundResponse) == first);
    peer.expect(json!({"op":"redisplay"}), "response_ready");
    let bytes = receive(
        &mut peer,
        &t,
        vizor_vault_protocol::MessageKind::RoundResponse,
    )
    .unwrap();
    SigningRoundResponse::decode(&bytes)
        .unwrap()
        .verify_binding(
            &request,
            SigningRoundResponse::decode(include_bytes!(
                "../../../../fixtures/independent/response.pb"
            ))
            .unwrap()
            .aggregate_review_hash(),
        )
        .unwrap();
    peer.close();
}

async fn capacity(chain: Chain, expired: bool) {
    use zcash_client_backend::data_api::WalletWrite;
    let _scope = chain.enter();
    let mut peer = Peer::new(&format!("capacity@{}", chain.name));
    let w = Wallet::connect(&mut peer, chain, chain.pq_birthday);
    public_funding::fund_on(
        chain.n,
        chain.pq_tip,
        &w.path,
        &w.uuid,
        w.quantum_safe_key(),
        &[1_000_000; 16],
    );
    let id = w.propose_send(
        &chain.external_quantum_safe(),
        15_100_000,
        "quantum_safe_only",
    );
    let server =
        CapturingLwd::start_for_bonsai_on(chain.n, u64::from(chain.pq_tip), target_hash(&w)).await;
    let payment = w.open(&server.url, id).await;
    let original = retained_test_request(&payment);
    let request = SigningRoundRequest::decode(&original).unwrap();
    let pczt = pczt::v3::Pczt::parse(
        request.children()[0].request().pczt(),
        &chain.n,
        (chain.pq_tip + 1).into(),
    )
    .unwrap();
    assert_eq!(pczt.pq_transparent().inputs().len(), 16);
    let t = payment.request().unwrap().transport;
    let family = present(&mut peer, &t);
    let reply = respond(&mut peer, &t, family, &original, "payment");
    peer.close();
    if expired {
        crate::wallet::sync::open_wallet_db_for_read(&w.path, chain.n)
            .unwrap()
            .update_chain_tip(pczt.expiry_height())
            .unwrap();
        assert_eq!(
            payment.accept(&t, reply).unwrap_err(),
            "vault_response_expired"
        );
        payment.cancel().unwrap();
        assert_eq!(server.count("/SendTransaction"), 0);
    } else {
        assert!(payment.accept(&t, reply).unwrap());
        assert_eq!(broadcast(&payment, &server, None, None).await.len(), 1);
    }
}
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "real mobile ABI: scripts/vault-e2e/run.sh"]
async fn mobile_v7_capacity_and_expiry() {
    capacity(TEST, false).await;
    capacity(MAIN, false).await;
    capacity(TEST, true).await;
}
