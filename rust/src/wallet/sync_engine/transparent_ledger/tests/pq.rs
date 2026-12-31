//! Private post-quantum discovery against wallet-pir's shard server in
//! process, through the entry points Receive uses.

use std::sync::atomic::AtomicUsize;

use secrecy::ExposeSecret;
use vizor_vault_protocol::NetworkId;
use zakura_pir_client::transparent::testing::events::{ReceiveEvent, SpendEvent, TransparentEvent};
use zakura_pir_client::transparent::testing::filter::{LookupKey, PQ_LOOKUP_KEY_FORMAT_V0};
use zakura_pir_client::transparent::RecoveryError;
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, PqSigner as _, SeedPqSigner};
use zcash_client_backend::pq_transparent::PqTransparentReceiver;

use super::super::pir::test_transport;
use super::super::pq::{classify, discover, required, stops_at, Found, Stop};
use super::super::pq_store;
use super::pir::assert_private;
use super::shard_service::{noise, tagged, ShardService, ShardSpec};
use super::*;
use crate::network_privacy::test_route_policy::lock_route_policy;
use crate::wallet::network::in_pq_network;
use crate::wallet::pir_config::health;
use crate::wallet::sync::bonsai::{self, refresh_at};
use crate::wallet::sync::PendingSpendableRead;
use crate::wallet::sync_engine::enhancement::RequestObserver;
use crate::wallet::sync_engine::test_lwd::CapturingLwd;

const MAIN: WalletNetwork = WalletNetwork::Main;
const NU8: u32 = 3_685_000;
const BIRTHDAY: u32 = NU8 + 10;
const TOP: u32 = NU8 + 60;
const VALUE: u64 = 75_000;

/// A mainnet software wallet with private queries on, scanned through [`TOP`].
struct PqWallet {
    _dir: tempfile::TempDir,
    _mode: test_mode::ModeOverride,
    path: String,
    uuid: String,
    account: AccountUuid,
    seed: SecretVec<u8>,
    /// The commitment of the key at index 0: what no request may carry.
    commitment: [u8; 32],
}

impl PqWallet {
    fn new() -> Self {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        let mode = test_mode::set(&path, TransparentLedgerMode::PrivateRequired);
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        let (uuid, _) =
            keys::init_db_and_create_account(&path, MAIN, &seed, Some(BIRTHDAY.into()), "pq")
                .unwrap();
        scan(&path, BIRTHDAY, BIRTHDAY, TOP, 0);
        Self::over(dir, mode, path, uuid, seed)
    }

    /// A Vizor Vault account, whose account QR carried its keys. The wallet has
    /// no seed for it.
    fn vault() -> Self {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        let mode = test_mode::set(&path, TransparentLedgerMode::PrivateRequired);
        let qr = crate::wallet::vault::synthetic_account_qr(NetworkId::Mainnet, true);
        let account = crate::wallet::vault::AccountExport::decode(&qr).unwrap();
        let account = account.admit(MAIN).unwrap();
        let (uuid, _) =
            keys::import_vault_account(&path, MAIN, "vault", &account, BIRTHDAY.into()).unwrap();
        let floor = crate::wallet::tree_states::restore_birthday(MAIN, BIRTHDAY.into());
        let floor = u32::try_from(floor).unwrap();
        scan(&path, floor, floor, TOP, 0);
        // The seed behind the synthetic QR.
        let seed = bip0039::Mnemonic::<bip0039::English>::from_entropy([0; 32]).unwrap();
        let seed = SecretVec::new(seed.to_seed("").to_vec());
        Self::over(dir, mode, path, uuid, seed)
    }

    fn over(
        dir: tempfile::TempDir,
        mode: test_mode::ModeOverride,
        path: String,
        uuid: String,
        seed: SecretVec<u8>,
    ) -> Self {
        let mut signer = SeedPqSigner::new(&seed, &MAIN, NU8.into()).unwrap();
        let key = signer
            .keygen_public(
                zip32::AccountId::ZERO,
                PqKeyPolicy::first_slice(),
                PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
            )
            .unwrap()
            .remove(0);
        let receiver = PqTransparentReceiver::from_provisioned_key(&MAIN, &key, NU8.into());
        Self {
            _dir: dir,
            _mode: mode,
            account: keys::parse_account_uuid(&uuid).unwrap(),
            commitment: *receiver.unwrap().commitment(),
            path,
            uuid,
            seed,
        }
    }

    fn key(&self) -> LookupKey {
        LookupKey::pq(PQ_LOOKUP_KEY_FORMAT_V0, 0x01, self.commitment)
    }

    fn receive(&self, height: u32, tag: u64) -> (LookupKey, TransparentEvent) {
        let event = TransparentEvent::Receive(ReceiveEvent {
            metadata: None,
            pq: true,
            height,
            txid: tagged(tag),
            transaction_index: 1,
            output_index: 0,
            value: VALUE,
            coinbase: false,
        });
        (self.key(), event)
    }

    fn spend(&self, height: u32, tag: u64, spent: u64) -> (LookupKey, TransparentEvent) {
        let event = TransparentEvent::Spend(SpendEvent {
            metadata: None,
            pq: true,
            height,
            spending_txid: tagged(tag),
            transaction_index: 1,
            input_index: 0,
            spent_txid: tagged(spent),
            spent_output_index: 0,
        });
        (self.key(), event)
    }

    /// Discovery as Receive runs it, with the seed once it is asked for.
    async fn refresh(&self, lwd: &CapturingLwd) -> Result<(), String> {
        in_pq_network(MAIN, async {
            if !refresh_at(&self.path, &lwd.url, &self.uuid, None).await? {
                let seed = SecretVec::new(self.seed.expose_secret().clone());
                assert!(refresh_at(&self.path, &lwd.url, &self.uuid, Some(seed)).await?);
            }
            Ok(())
        })
        .await
    }

    fn open(&self) -> WalletDatabase {
        open_wallet_db_with_timeout(&self.path, MAIN, SYNC_DB_BUSY_TIMEOUT).unwrap()
    }

    /// Provisions key 0, so that [`Self::discover`] needs no signer.
    fn provision(&self) {
        let mut signer = SeedPqSigner::new(&self.seed, &MAIN, NU8.into()).unwrap();
        self.open()
            .provision_pq_transparent_keys(
                self.account,
                &mut signer,
                PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
            )
            .unwrap();
    }

    async fn discover(&self, limit: Duration) -> Result<Found, Stop> {
        let stop = stops_at(Instant::now() + limit);
        discover(&mut self.open(), &self.path, MAIN, self.account, stop).await
    }

    fn address(&self) -> Option<String> {
        keys::cached_bonsai_receive_address(&self.path, MAIN, &self.uuid).unwrap()
    }

    /// Total and spendable, once a complete read stands at the wallet's tip.
    fn balance(&self) -> Option<(u64, u64)> {
        let _network = crate::wallet::network::enter_pq_network(MAIN);
        bonsai::balance_with_pending(&self.path, &self.uuid, &mut Default::default()).unwrap()
    }
}

/// One shard from NU8 through `end`, with other wallets' events in it.
fn service(end: u32, mut events: Vec<(LookupKey, TransparentEvent)>) -> ShardService {
    events.extend(noise(NU8.into(), end.into(), 7));
    ShardService::publish(&[ShardSpec::first(NU8.into(), end.into(), false, events)])
}

fn queries(requests: &[crate::wallet::sync_engine::enhancement::ObservedRequest]) -> usize {
    requests
        .iter()
        .filter(|r| r.method == http::Method::POST)
        .count()
}

#[tokio::test(flavor = "multi_thread")]
async fn private_queries_load_the_address_and_balance_without_naming_the_address() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    let service = service(
        TOP,
        vec![
            wallet.receive(NU8 + 20, 1),
            wallet.receive(NU8 + 25, 2),
            wallet.spend(NU8 + 30, 3, 1),
        ],
    );
    let observer = service.observer();
    let _seam = test_transport::set(&wallet.path, observer.clone());
    let lwd = CapturingLwd::start_at_tip(TOP.into(), chain_hash(TOP, 0).0).await;
    assert_eq!(wallet.address(), None);

    // The preference is on, but nothing raised the wallet's policy yet.
    assert_eq!(
        applied(&wallet.path, MAIN).mode,
        TransparentLedgerMode::Public
    );
    wallet.refresh(&lwd).await.unwrap();
    assert_eq!(
        applied(&wallet.path, MAIN).mode,
        TransparentLedgerMode::PrivateRequired
    );

    assert!(wallet.address().unwrap().starts_with("tu1"));
    assert_eq!(wallet.balance(), Some((VALUE, VALUE)));
    let rows = {
        let _network = crate::wallet::network::enter_pq_network(MAIN);
        bonsai::history::rows(&wallet.path, &wallet.uuid).unwrap()
    };
    assert_eq!(rows.len(), 3);

    // The service saw only its own routes, and lightwalletd no request at all.
    let first = observer.requests();
    assert!(queries(&first) > 0);
    assert_private(&first, &[wallet.commitment.to_vec()]);
    assert_eq!(lwd.requests(), Vec::<String>::new());

    // At the same tip a second discovery sends no private query again. It
    // doesn't even connect to lightwalletd.
    let dead = "https://127.0.0.1:1";
    let again = refresh_at(&wallet.path, dead, &wallet.uuid, None);
    assert_eq!(in_pq_network(MAIN, again).await, Ok(true));
    assert_eq!(queries(&observer.requests()), queries(&first));

    // Deleting the account's private data removes its store.
    let store = pq_store::prepare(&wallet.path, &wallet.uuid, super::super::pir::TEST_ORIGIN);
    assert!(store.as_ref().unwrap().exists());
    super::super::pir::remove_companions(&wallet.path, &wallet.uuid).unwrap();
    assert!(!store.unwrap().exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_vault_account_is_read_privately_with_the_keys_from_its_qr() {
    let _route = lock_route_policy();
    let wallet = PqWallet::vault();
    let service = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
    let observer = service.observer();
    let _seam = test_transport::set(&wallet.path, observer.clone());
    let lwd = CapturingLwd::start_at_tip(TOP.into(), chain_hash(TOP, 0).0).await;
    let refresh = refresh_at(&wallet.path, &lwd.url, &wallet.uuid, None);
    assert_eq!(in_pq_network(MAIN, refresh).await, Ok(true));
    assert!(wallet.address().unwrap().starts_with("tu1"));
    assert_eq!(wallet.balance(), Some((VALUE, VALUE)));
    assert_private(&observer.requests(), &[wallet.commitment.to_vec()]);
    assert_eq!(lwd.requests(), Vec::<String>::new());
}

/// Private discovery stores no raw transaction, only whether it is a coinbase.
#[tokio::test(flavor = "multi_thread")]
async fn a_new_private_receipt_says_when_it_can_be_spent() {
    let _route = lock_route_policy();
    for coinbase in [false, true] {
        let wallet = PqWallet::new();
        wallet.provision();
        let (key, mut event) = wallet.receive(TOP, 1);
        if let TransparentEvent::Receive(receive) = &mut event {
            receive.coinbase = coinbase;
        }
        let service = service(TOP, vec![(key, event)]);
        let _seam = test_transport::set(&wallet.path, service.observer());
        let found = wallet.discover(Duration::from_secs(30)).await;
        assert_eq!(found, Ok(Found::Complete));
        let _network = crate::wallet::network::enter_pq_network(MAIN);
        let mut pending = PendingSpendableRead::default();
        pending.tip_height = TOP;
        let balance =
            bonsai::balance_with_pending(&wallet.path, &wallet.uuid, &mut pending).unwrap();
        assert_eq!(balance, Some((VALUE, 0)));
        // A coinbase waits on maturity, which the hint does not count.
        let waits: Vec<_> = pending
            .entries
            .iter()
            .map(|entry| {
                (
                    entry.value,
                    entry.confirmations,
                    entry.blocks_until_spendable,
                )
            })
            .collect();
        assert_eq!(
            waits,
            if coinbase {
                vec![]
            } else {
                vec![(VALUE, 1, 1)]
            }
        );
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_lagging_service_keeps_discovery_pending_and_is_resumed() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let behind = service(TOP - 5, vec![wallet.receive(NU8 + 20, 1)]);
    let behind_observer = behind.observer();
    let seam = test_transport::set(&wallet.path, behind_observer.clone());
    let long = Duration::from_secs(30);
    assert_eq!(wallet.discover(long).await, Err(Stop::Pending));
    assert_eq!(wallet.balance(), None);
    // It asked once and left the waiting to its caller.
    let requests = behind_observer.requests();
    let maps = requests.iter().filter(|r| r.path == super::pir::MAP);
    assert_eq!(maps.count(), 1);
    drop(seam);

    let caught_up = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
    let _seam = test_transport::set(&wallet.path, caught_up.observer());
    assert_eq!(wallet.discover(long).await, Ok(Found::Complete));
    assert_eq!(wallet.balance(), Some((VALUE, VALUE)));
}

#[tokio::test(flavor = "multi_thread")]
async fn an_unscanned_tip_is_reported_as_a_tip_race() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let _seam = test_transport::set(&wallet.path, RequestObserver::recording());
    rusqlite::Connection::open(&wallet.path)
        .unwrap()
        .execute("DELETE FROM blocks WHERE height=?1", [TOP])
        .unwrap();
    let stop = wallet.discover(Duration::from_secs(5)).await.unwrap_err();
    assert_eq!(stop, Stop::Unscanned);
    // The text Dart's `isQuantumSafeTipRace` retries on.
    assert!(stop
        .to_string()
        .contains("wallet scan changed during discovery"));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_failing_service_is_named_and_the_index_is_never_asked() {
    let _route = lock_route_policy();
    let status = |status: u16| {
        RequestObserver::answering(move |_| {
            http::Response::builder()
                .status(status)
                .body(http_body_util::Full::new(bytes::Bytes::new()))
                .unwrap()
        })
    };
    let v12 = ShardService::publish_v12(&[ShardSpec::first(
        NU8.into(),
        TOP.into(),
        false,
        noise(NU8.into(), TOP.into(), 7),
    )]);
    for (observer, stop) in [
        (v12.observer(), Stop::Incompatible),
        (status(503), Stop::Unavailable),
        (status(404), Stop::Failed),
    ] {
        let wallet = PqWallet::new();
        wallet.provision();
        let _seam = test_transport::set(&wallet.path, observer.clone());
        assert_eq!(wallet.discover(Duration::from_secs(30)).await, Err(stop));
        assert_private(&observer.requests(), &[wallet.commitment.to_vec()]);
        assert_eq!((wallet.address(), wallet.balance()), (None, None));
    }

    // It says so after one try. Public discovery stays refused.
    let wallet = PqWallet::new();
    wallet.provision();
    let observer = status(503);
    let _seam = test_transport::set(&wallet.path, observer.clone());
    let lwd = CapturingLwd::start_at_tip(TOP.into(), chain_hash(TOP, 0).0).await;
    let error = wallet.refresh(&lwd).await.unwrap_err();
    assert_eq!(error, Stop::Unavailable.to_string());
    assert_eq!(observer.requests().len(), 1);
    assert_eq!(lwd.requests(), Vec::<String>::new());

    let unserved = PqWallet::new();
    unserved.provision();
    let _seam = test_transport::set_unserved(&unserved.path, RequestObserver::recording());
    let limit = Duration::from_secs(30);
    assert_eq!(unserved.discover(limit).await, Err(Stop::Unavailable));
}

/// Transparent recovery asks the same service, so both count towards
/// replacing a server that stays busy.
#[test]
fn a_busy_service_counts_against_the_selected_server() {
    if crate::wallet::db::isolated_test(
        module_path!(),
        "a_busy_service_counts_against_the_selected_server",
    ) {
        return;
    }
    let origin = super::super::pir::TEST_ORIGIN;
    let selection = crate::wallet::pir_config::process_selection();
    let switch = selection.begin_switch(Some(origin)).unwrap().unwrap();
    selection.finish_switch(switch);
    let runtime = tokio::runtime::Runtime::new().unwrap();
    runtime.block_on(async {
        let wallet = PqWallet::new();
        wallet.provision();
        let service = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
        let busy = service.observer_with(|request, parts, body| {
            if request.method == http::Method::POST {
                parts.status = http::StatusCode::SERVICE_UNAVAILABLE;
                let now = http::HeaderValue::from_static("0");
                parts.headers.insert(http::header::RETRY_AFTER, now);
                body.clear();
            }
        });
        let seam = test_transport::set(&wallet.path, busy);
        let limit = Duration::from_secs(50);
        assert_eq!(wallet.discover(limit).await, Err(Stop::Pending));
        let transparent = 8;
        let refused = health::peek(origin);
        assert_eq!((refused.refused, refused.succeeded), (transparent, 0));
        health::acknowledge(origin, refused.receipt);
        drop(seam);

        let _seam = test_transport::set(&wallet.path, service.observer());
        assert_eq!(wallet.discover(limit).await, Ok(Found::Complete));
        let answered = health::peek(origin);
        assert_eq!((answered.refused, answered.succeeded), (0, transparent));
    });
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pass_past_its_deadline_changes_nothing_and_later_resumes() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let service = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
    // Every private reply comes after the deadline.
    let slow = service.observer_with(|request, _, _| {
        if request.method == http::Method::POST {
            std::thread::sleep(Duration::from_millis(2_500));
        }
    });
    let seam = test_transport::set(&wallet.path, slow);
    let stopped = wallet.discover(Duration::from_secs(2)).await;
    assert_eq!(stopped, Err(Stop::Pending));
    assert_eq!(wallet.balance(), None);
    drop(seam);

    let _seam = test_transport::set(&wallet.path, service.observer());
    let found = wallet.discover(Duration::from_secs(30)).await;
    assert_eq!(found, Ok(Found::Complete));
    assert_eq!(wallet.balance(), Some((VALUE, VALUE)));
}

/// The switch account deletion, a reset and turning Private queries off use. It
/// is process-wide, so its tests hold [`lock_route_policy`], as every discovery
/// here does.
struct Pause;

impl Pause {
    fn begin() -> Self {
        crate::api::sync::pause_private_post_quantum_discovery(true);
        Self
    }
}

impl Drop for Pause {
    fn drop(&mut self) {
        crate::api::sync::pause_private_post_quantum_discovery(false);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_paused_discovery_stops_mid_pass_and_later_resumes() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let service = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
    // The pause lands while a private query is out.
    let pause = Arc::new(Mutex::new(None));
    let set = pause.clone();
    let paused = service.observer_with(move |request, _, _| {
        if request.method == http::Method::POST {
            set.lock().unwrap().get_or_insert_with(Pause::begin);
        }
    });
    let seam = test_transport::set(&wallet.path, paused.clone());
    let long = Duration::from_secs(30);
    assert_eq!(wallet.discover(long).await, Err(Stop::Pending));
    assert_eq!(queries(&paused.requests()), 1);
    assert_eq!(wallet.balance(), None);
    // One that starts while paused asks the service nothing.
    let asked = paused.requests().len();
    assert_eq!(wallet.discover(long).await, Err(Stop::Pending));
    assert_eq!(paused.requests().len(), asked);
    drop(seam);

    let _seam = test_transport::set(&wallet.path, service.observer());
    pause.lock().unwrap().take();
    assert_eq!(wallet.discover(long).await, Ok(Found::Complete));
    assert_eq!(wallet.balance(), Some((VALUE, VALUE)));
}

/// Another writer that takes the wallet database at the first private query,
/// as a sync's follow-up can, and keeps it until [`Self::release`].
struct Writer(Arc<Mutex<Option<rusqlite::Connection>>>);

impl Writer {
    fn observer(&self, wallet: &PqWallet, service: &ShardService) -> RequestObserver {
        let (held, path) = (self.0.clone(), wallet.path.clone());
        service.observer_with(move |request, _, _| {
            if request.method == http::Method::POST {
                held.lock().unwrap().get_or_insert_with(|| {
                    let conn = rusqlite::Connection::open(&path).unwrap();
                    conn.execute_batch("BEGIN IMMEDIATE").unwrap();
                    conn
                });
            }
        })
    }

    /// Returns once every request is answered, so that only the commit is left.
    async fn retrieved(&self, observer: &RequestObserver) {
        let mut seen = 0;
        loop {
            tokio::time::sleep(Duration::from_millis(700)).await;
            let now = observer.requests().len();
            if now == seen && self.0.lock().unwrap().is_some() {
                return;
            }
            seen = now;
        }
    }

    fn release(&self) {
        self.0.lock().unwrap().take();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_commit_waits_for_another_writer_instead_of_blaming_the_server() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let service = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
    let writer = Writer(Default::default());
    let observer = writer.observer(&wallet, &service);
    let _seam = test_transport::set(&wallet.path, observer.clone());
    let release = async {
        writer.retrieved(&observer).await;
        writer.release();
    };
    let (found, ()) = tokio::join!(wallet.discover(Duration::from_secs(30)), release);
    assert_eq!(found, Ok(Found::Complete));
    assert_eq!(wallet.balance(), Some((VALUE, VALUE)));
}

#[test]
fn a_database_that_stays_locked_is_asked_again_later() {
    let dir = tempfile::tempdir().unwrap();
    let open = || rusqlite::Connection::open(dir.path().join("db")).unwrap();
    let (writer, other) = (open(), open());
    other.busy_timeout(Duration::ZERO).unwrap();
    writer.execute_batch("BEGIN IMMEDIATE").unwrap();
    let locked = other.execute_batch("BEGIN IMMEDIATE").unwrap_err();
    let error = |text: String| RecoveryError::Failure(text);
    assert_eq!(classify(error(locked.to_string()), false).0, Stop::Pending);
    assert_eq!(classify(error("other".into()), false).0, Stop::Failed);
}

/// Account deletion pauses discovery and may stop waiting for it. A pass that
/// already has every reply must not write the account back.
#[tokio::test(flavor = "multi_thread")]
async fn a_pause_after_the_last_reply_still_stops_the_commit() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let service = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
    let writer = Writer(Default::default());
    let observer = writer.observer(&wallet, &service);
    let seam = test_transport::set(&wallet.path, observer.clone());
    let delete = async {
        writer.retrieved(&observer).await;
        let pause = Pause::begin();
        tokio::time::sleep(Duration::from_millis(200)).await;
        writer.release();
        pause
    };
    let (stopped, pause) = tokio::join!(wallet.discover(Duration::from_secs(30)), delete);
    assert_eq!(stopped, Err(Stop::Pending));
    assert_eq!(wallet.balance(), None);
    drop((seam, pause));

    let _seam = test_transport::set(&wallet.path, service.observer());
    let found = wallet.discover(Duration::from_secs(30)).await;
    assert_eq!(found, Ok(Found::Complete));
    assert_eq!(wallet.balance(), Some((VALUE, VALUE)));
}

#[tokio::test(flavor = "multi_thread")]
async fn an_unreadable_store_is_replaced() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let origin = super::super::pir::TEST_ORIGIN;
    let store = pq_store::prepare(&wallet.path, &wallet.uuid, origin).unwrap();
    // Not a database, then one from a build with another store version.
    let older = |path: &std::path::Path| {
        std::fs::remove_file(path).unwrap();
        rusqlite::Connection::open(path)
            .unwrap()
            .execute_batch(
                "CREATE TABLE wallet_meta (key TEXT PRIMARY KEY, value TEXT);
                 INSERT INTO wallet_meta VALUES ('schema_version', '1');",
            )
            .unwrap();
    };
    let service = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
    let _seam = test_transport::set(&wallet.path, service.observer());
    let long = Duration::from_secs(30);
    std::fs::write(&store, vec![b'x'; 8192]).unwrap();
    assert_eq!(wallet.discover(long).await, Ok(Found::Complete));
    older(&store);
    assert_eq!(wallet.discover(long).await, Ok(Found::Complete));
    assert_eq!(wallet.balance(), Some((VALUE, VALUE)));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_route_change_mid_pass_asks_again_instead_of_blaming_the_server() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let service = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
    let moved = Arc::new(AtomicBool::new(false));
    let once = moved.clone();
    let observer = service.observer_with(move |request, _, _| {
        if request.method == http::Method::POST && !once.swap(true, Ordering::SeqCst) {
            crate::network_privacy::disable_tor();
        }
    });
    let _seam = test_transport::set(&wallet.path, observer);
    let found = wallet.discover(Duration::from_secs(30)).await;
    assert!(moved.load(Ordering::SeqCst));
    assert_eq!(found, Ok(Found::Complete));
}

/// Selecting another server and changing the route move the same epoch.
#[tokio::test(flavor = "multi_thread")]
async fn a_server_change_after_the_last_reply_asks_the_new_server() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let receipt = wallet.receive(NU8 + 20, 1);
    let old = service(TOP, vec![receipt.clone(), wallet.receive(NU8 + 25, 2)]);
    let new = service(TOP, vec![receipt]);
    let writer = Writer(Default::default());
    let observer = writer.observer(&wallet, &old);
    let _old = test_transport::set(&wallet.path, observer.clone());
    let change = async {
        writer.retrieved(&observer).await;
        let before = health::Epoch::current();
        let origin = Some("https://two.example".to_owned());
        let seam = test_transport::set_origin(&wallet.path, origin, new.observer());
        crate::network_privacy::disable_tor();
        assert_ne!(health::Epoch::current(), before);
        writer.release();
        seam
    };
    let (found, new) = tokio::join!(wallet.discover(Duration::from_secs(30)), change);
    assert_eq!(found, Ok(Found::Complete));
    assert_eq!(new.seam.transports(), 1);
    // Only the new server's answer counts.
    assert_eq!(wallet.balance(), Some((VALUE, VALUE)));
}

fn stores(wallet: &PqWallet) -> usize {
    let dir = format!(
        "{}{}/pq",
        wallet.path,
        super::super::pir::COMPANION_DIR_SUFFIX
    );
    std::fs::read_dir(dir).map_or(0, |entries| entries.count())
}

/// Deletion may be over by the time an abandoned pass gets to its store.
#[tokio::test(flavor = "multi_thread")]
async fn a_stopped_pass_creates_no_store() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let _seam = test_transport::set(&wallet.path, RequestObserver::recording());
    // Only the pass itself sees the stop, once it runs.
    let stop = || std::thread::current().name() == Some("pq-transparent-pir");
    let stopped = discover(&mut wallet.open(), &wallet.path, MAIN, wallet.account, stop).await;
    assert_eq!(stopped, Err(Stop::Pending));
    assert_eq!(stores(&wallet), 0);
}

/// Turning Private queries off lowers the policy while discovery is stopped and
/// before the live setting changes. An operation accepted earlier, such as one
/// a Ledger was approving, can reach discovery then or afterwards.
#[tokio::test(flavor = "multi_thread")]
async fn discovery_leaves_a_policy_being_turned_off_alone() {
    let _route = lock_route_policy();
    let wallet = PqWallet::new();
    wallet.provision();
    let observer = RequestObserver::recording();
    let _seam = test_transport::set(&wallet.path, observer.clone());
    wallet
        .open()
        .apply_transparent_policy(TransparentLedgerMode::Public)
        .unwrap();
    let untouched = || {
        let applied = wallet.open().applied_transparent_policy().unwrap();
        assert_eq!(applied.mode, TransparentLedgerMode::Public);
        assert_eq!(observer.requests().len(), 0);
        assert_eq!(stores(&wallet), 0);
    };
    let long = Duration::from_secs(30);

    let pause = Pause::begin();
    assert_eq!(wallet.discover(long).await, Err(Stop::Pending));
    untouched();
    drop(pause);

    // The stop lands once discovery has decided to raise the policy.
    static ASKED: AtomicUsize = AtomicUsize::new(0);
    let stop = || ASKED.fetch_add(1, Ordering::SeqCst) > 0;
    let stopped = discover(&mut wallet.open(), &wallet.path, MAIN, wallet.account, stop).await;
    assert_eq!(stopped, Err(Stop::Pending));
    untouched();

    let _off = test_mode::set(&wallet.path, TransparentLedgerMode::Public);
    assert_eq!(wallet.discover(long).await, Err(Stop::Failed));
    untouched();
}

#[tokio::test(flavor = "multi_thread")]
async fn deleting_stores_waits_for_an_abandoned_pass() {
    let _route = lock_route_policy();
    let delete_account: fn(&str, &str) = |path, uuid| {
        super::super::pir::remove_companions(path, uuid).unwrap();
    };
    let turn_off: fn(&str, &str) = |path, _| {
        forget_private_ledger(path, MAIN).unwrap().unwrap();
    };
    for delete in [delete_account, turn_off] {
        let wallet = PqWallet::new();
        wallet.provision();
        let service = service(TOP, vec![wallet.receive(NU8 + 20, 1)]);
        // The pass ignores the pause inside its first private query.
        let (release, released) = std::sync::mpsc::channel::<()>();
        let stuck = Mutex::new((released, None));
        let observer = service.observer_with(move |request, _, _| {
            if request.method == http::Method::POST {
                let mut stuck = stuck.lock().unwrap();
                stuck.1.get_or_insert_with(Pause::begin);
                let _ = stuck.0.recv_timeout(Duration::from_secs(20));
            }
        });
        let seam = test_transport::set(&wallet.path, observer);
        let stopped = wallet.discover(Duration::from_secs(30)).await;
        assert_eq!(stopped, Err(Stop::Pending));
        assert!(stores(&wallet) > 0);
        // As turning Private queries off does first.
        wallet
            .open()
            .apply_transparent_policy(TransparentLedgerMode::Public)
            .unwrap();

        let (path, uuid) = (wallet.path.clone(), wallet.uuid.clone());
        let deleted = tokio::task::spawn_blocking(move || delete(&path, &uuid));
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert!(!deleted.is_finished(), "deleted under a running pass");
        drop(release);
        deleted.await.unwrap();
        assert_eq!(stores(&wallet), 0);
        drop(seam);
    }
}

/// Sharing keys ends once the Keystone has nothing left to provide, whatever
/// keeps the service from answering.
#[cfg(feature = "bonsai-hardware")]
#[tokio::test(flavor = "multi_thread")]
async fn a_service_without_an_answer_does_not_fail_keystone_key_sharing() {
    let _route = lock_route_policy();
    let _ = rustls::crypto::ring::default_provider().install_default();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
    let _mode = test_mode::set(&path, TransparentLedgerMode::PrivateRequired);
    let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
    let ufvk = zcash_keys::keys::UnifiedSpendingKey::from_seed(
        &MAIN,
        seed.expose_secret(),
        zip32::AccountId::ZERO,
    )
    .unwrap()
    .to_unified_full_viewing_key()
    .encode(&MAIN)
    .unwrap();
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
        .unwrap()
        .to_bytes();
    let kind = keys::HardwareSignerKind::Keystone;
    let birthday = Some(BIRTHDAY.into());
    let (uuid, _) =
        keys::import_hardware_account(&path, MAIN, "k", &ufvk, &fingerprint, 0, birthday, kind)
            .unwrap();
    scan(&path, BIRTHDAY, BIRTHDAY, TOP, 0);
    let behind = service(TOP - 5, vec![]);
    let observer = behind.observer();
    let _seam = test_transport::set(&path, observer.clone());
    let request = || in_pq_network(MAIN, bonsai::keystone::key_request(&path, "", &uuid));

    // Missing keys are asked of the device before any service.
    assert!(request().await.unwrap().is_some());
    assert_eq!(observer.requests().len(), 0);

    let account = keys::parse_account_uuid(&uuid).unwrap();
    let mut signer = SeedPqSigner::new(&seed, &MAIN, NU8.into()).unwrap();
    let mut db = open_wallet_db_with_timeout(&path, MAIN, SYNC_DB_BUSY_TIMEOUT).unwrap();
    while let Some(range) = db.pq_transparent_refill_range(account).unwrap() {
        db.provision_pq_transparent_keys(account, &mut signer, range)
            .unwrap();
    }
    assert_eq!(request().await, Ok(None));
    assert!(!observer.requests().is_empty());

    // Nor does a server that fails or is too old. Receive explains that one.
    let floor = [ShardSpec::first(
        NU8.into(),
        TOP.into(),
        false,
        noise(NU8.into(), TOP.into(), 7),
    )];
    let failing = |status: u16| {
        RequestObserver::answering(move |_| {
            http::Response::builder()
                .status(status)
                .body(http_body_util::Full::new(bytes::Bytes::new()))
                .unwrap()
        })
    };
    let v12 = ShardService::publish_v12(&floor);
    for observer in [v12.observer(), failing(503), failing(404)] {
        let _seam = test_transport::set(&path, observer.clone());
        assert_eq!(request().await, Ok(None));
        assert!(!observer.requests().is_empty());
    }
}

#[test]
fn either_policy_keeps_discovery_private() {
    let wallet = PqWallet::new();
    // Selected but not yet applied.
    assert!(required(&wallet.open(), &wallet.path, MAIN).unwrap());
    wallet
        .open()
        .apply_transparent_policy(TransparentLedgerMode::PrivateRequired)
        .unwrap();
    // Applied, while turning Private queries off has not finished.
    let _public = test_mode::set(&wallet.path, TransparentLedgerMode::Public);
    assert!(required(&wallet.open(), &wallet.path, MAIN).unwrap());
    wallet
        .open()
        .apply_transparent_policy(TransparentLedgerMode::Public)
        .unwrap();
    assert!(!required(&wallet.open(), &wallet.path, MAIN).unwrap());
}
