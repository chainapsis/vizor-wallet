use std::cell::{Cell, RefCell};

use orchard::bundle::opaque_payloads::OpaquePayload;
use secrecy::SecretVec;
use sha2::{Digest as _, Sha256};
use zcash_client_backend::{
    data_api::{chain::ChainState, scanning::ScanPriority, WalletWrite as _},
    proto::compact_formats::{
        ChainMetadata, CompactBlock, CompactIronwoodJoinSplit, CompactIronwoodOutput, CompactTx,
    },
};
use zcash_primitives::block::BlockHash;

use super::*;
use crate::wallet::{
    db::open_wallet_db_with_timeout, keys, network::configure_testnet_nu9_activation_height,
};

const NETWORK: WalletNetwork = WalletNetwork::Test;
const NU9: u32 = 4_795_153;
const TIP: u32 = NU9 + 9;

/// What the sync shares between wallets. Tests that change it take turns, and start afresh.
fn shared() -> std::sync::MutexGuard<'static, ()> {
    static TURN: SyncMutex<()> = SyncMutex::new(());
    let turn = TURN.lock().unwrap_or_else(PoisonError::into_inner);
    configure_testnet_nu9_activation_height(NU9).unwrap();
    set_mode(Mode::Scanning);
    report(State::Pending);
    REFUSED.store(false, Ordering::SeqCst);
    turn
}

struct Wallet {
    path: String,
    db: WalletDatabase,
    _dir: tempfile::TempDir,
}

/// A wallet with one account from the block `birthday` on, which knows the tip.
fn wallet(birthday: u32) -> Wallet {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").display().to_string();
    let seed = SecretVec::new(vec![7; 64]);
    keys::init_db_and_create_account(&path, NETWORK, &seed, Some(birthday.into()), "test").unwrap();
    let mut db = open_wallet_db_with_timeout(&path, NETWORK, WALLET_DB_BUSY_TIMEOUT).unwrap();
    db.update_chain_tip(TIP.into()).unwrap();
    Wallet {
        path,
        db,
        _dir: dir,
    }
}

fn hash(height: u32) -> BlockHash {
    BlockHash(Sha256::digest(height.to_le_bytes()).into())
}

fn blocks(heights: RangeInclusive<u32>) -> MemoryBlockSource {
    let block = |height: u32| CompactBlock {
        height: height.into(),
        hash: hash(height).0.to_vec(),
        prev_hash: hash(height - 1).0.to_vec(),
        chain_metadata: Some(ChainMetadata::default()),
        ..CompactBlock::default()
    };
    MemoryBlockSource::new(heights.map(block).collect())
}

fn scan(search: &mut Search, db: &mut WalletDatabase) {
    let from = ChainState::empty((NU9 - 1).into(), hash(NU9 - 1));
    let (source, count) = (blocks(NU9..=TIP), (TIP - NU9 + 1) as usize);
    search
        .scan(&NETWORK, &source, db, NU9.into(), &from, count)
        .unwrap();
}

/// The blocks that the wallet still has to read.
fn queued(db: &WalletDatabase) -> Vec<(u32, u32)> {
    db.suggest_scan_ranges()
        .unwrap()
        .into_iter()
        .filter(|range| range.priority() > ScanPriority::Scanned)
        .map(|range| {
            let range = range.block_range();
            (range.start.into(), range.end.into())
        })
        .collect()
}

/// A server that knows no payment up to its last block, or one that is out of reach.
struct Server {
    last: Option<u32>,
    requests: RefCell<Vec<String>>,
}

impl Server {
    fn client(last: Option<u32>) -> Client<Self> {
        let server = Self {
            last,
            requests: RefCell::default(),
        };
        let network = hybrid_ironwood::Network::TESTNET;
        Client::new("https://discovery.example", server, network).unwrap()
    }
}

impl Transport for Server {
    type Error = &'static str;

    async fn get(&self, url: &str, _: usize) -> Result<Vec<u8>, Self::Error> {
        self.requests.borrow_mut().push(url.into());
        let last = self.last.ok_or("out of reach")?;
        let zeros = hex::encode([0; 32]);
        let protocol = zakura_pir_protocol::discovery::PROTOCOL;
        let genesis = hex::encode(hybrid_ironwood::Network::TESTNET.genesis());
        // As text, since the digest covers the order of the fields.
        let spans = format!(
            r#"[{{"epoch_id":0,"start_height":{NU9},"end_height":{last},"entries_count":0,"pir_entries_count":0,"spill_entries_count":0,"spill_sha256":"{zeros}","state":"open","n_buckets":1,"scope_seed":0,"tables":[]}}]"#
        );
        let chunk = format!(
            r#"{{"protocol":"{protocol}","genesis_hash":"{genesis}","chunk_id":0,"chunk_size":256,"epochs":{spans}}}"#
        );
        let map = serde_json::json!({
            "protocol": protocol,
            "profile": zakura_pir_protocol::discovery::PROFILE,
            "genesis_hash": genesis,
            "activation_height": NU9, "anchor_height": last,
            "anchor_hash": hex::encode(hash(last).0),
            "total_entries_count": 0, "chunk_size": 256, "chunks_count": 1, "tail_chunk_id": 0,
            "chunk_sha256s": [hex::encode(Sha256::digest(chunk))],
            "epochs": serde_json::from_str::<serde_json::Value>(&spans).unwrap(),
        });
        Ok(map.to_string().into_bytes())
    }

    async fn post(&self, _: &str, _: Vec<u8>, _: usize) -> Result<Vec<u8>, Self::Error> {
        unreachable!("spans without payments need no query")
    }
}

async fn ask(client: &mut Client<Server>, db: &mut WalletDatabase) -> Search {
    let answer = Search::ask(client, db, &|| false).await.unwrap();
    Search { answer }
}

#[test]
fn wallets_scan_until_the_user_chooses_otherwise_and_only_devnet_can() {
    let _turn = shared();
    assert_eq!(Mode::current(NETWORK), Mode::Scanning);
    assert_eq!(Mode::default(), Mode::Scanning);
    for (mode, scans) in [
        (Mode::Pir, false),
        (Mode::Both, true),
        (Mode::Scanning, true),
    ] {
        set_mode(mode);
        assert_eq!(Mode::current(NETWORK), mode);
        assert_eq!(mode.scans(), scans);
        assert_eq!(Mode::current(WalletNetwork::Main), Mode::Scanning);
        assert_eq!(Mode::current(WalletNetwork::Regtest), Mode::Scanning);
    }
}

#[tokio::test]
async fn searched_blocks_are_not_searched_again_and_a_full_scan_reads_them_once_more() {
    let _turn = shared();
    let mut wallet = wallet(NU9);
    let mut client = Server::client(Some(TIP));
    let mut search = ask(&mut client, &mut wallet.db).await;
    assert!(search.has_answer());
    scan(&mut search, &mut wallet.db);
    assert!(search.has_answer());
    assert_eq!(state(), State::SearchedTo(TIP.into()));
    assert_eq!(
        wallet.db.first_undiscovered_block().unwrap(),
        Some((TIP + 1).into())
    );
    assert_eq!(queued(&wallet.db), []);

    // The next sync finds nothing newer.
    assert!(!ask(&mut client, &mut wallet.db).await.has_answer());
    assert_eq!(state(), State::SearchedTo(TIP.into()));
    assert_eq!(queued(&wallet.db), []);

    // A search is no full scan, so going back to scanning reads the blocks with their payloads.
    wallet.db.queue_blocks_without_payloads().unwrap();
    assert_eq!(queued(&wallet.db), [(NU9, TIP + 1)]);
}

#[tokio::test]
async fn blocks_wait_for_a_server_that_cannot_be_reached() {
    let _turn = shared();
    let mut wallet = wallet(NU9);
    let mut down = Server::client(None);
    let mut search = ask(&mut down, &mut wallet.db).await;
    assert!(!search.has_answer());
    assert_eq!(state(), State::Failed);

    // Other funds do not depend on the server, so the blocks are scanned.
    scan(&mut search, &mut wallet.db);
    assert_eq!(queued(&wallet.db), []);
    assert_eq!(
        wallet.db.first_undiscovered_block().unwrap(),
        Some(NU9.into())
    );

    // Once it answers, the wallet reads them again.
    let mut search = ask(&mut Server::client(Some(TIP)), &mut wallet.db).await;
    assert_eq!(queued(&wallet.db), [(NU9, TIP + 1)]);
    scan(&mut search, &mut wallet.db);
    assert_eq!(
        wallet.db.first_undiscovered_block().unwrap(),
        Some((TIP + 1).into())
    );
}

#[tokio::test]
async fn an_answer_that_the_blocks_contradict_is_dropped_and_the_blocks_are_still_scanned() {
    let _turn = shared();
    let mut wallet = wallet(NU9);
    let network = hybrid_ironwood::Network::TESTNET;
    let session = DiscoverySession::resume(&wallet.db, network)
        .unwrap()
        .unwrap();
    let made_up = TaggedOutput {
        height: (NU9 + 1).into(),
        tx_index: 3,
        output_index: 0,
        nullifier: [1; 32],
        cmx: [2; 32],
        ephemeral_key: [3; 32],
        prefix: [4; 52],
        payload: OpaquePayload::from_bytes(vec![5; 1_690]).unwrap(),
    };
    let answer = session.answered((TIP.into(), hash(TIP)), [made_up]);
    let mut search = Search {
        answer: Some(answer),
    };
    scan(&mut search, &mut wallet.db);
    assert!(!search.has_answer());
    assert_eq!(state(), State::Failed);
    assert!(REFUSED.load(Ordering::SeqCst));
    assert_eq!(queued(&wallet.db), []);
    assert_eq!(
        wallet.db.first_undiscovered_block().unwrap(),
        Some(NU9.into())
    );
}

#[tokio::test]
async fn a_comparison_changes_nothing_in_the_wallet() {
    let _turn = shared();
    let mut wallet = wallet(NU9);
    // This stands in for the full scan, which records the same blocks.
    scan(&mut Search { answer: None }, &mut wallet.db);
    let before = wallet.db.first_undiscovered_block().unwrap();
    let mut client = Server::client(Some(TIP - 2));
    let mut compared = None;
    let result = compare_with(
        &mut client,
        &wallet.db,
        NETWORK,
        &wallet.path,
        &mut compared,
    )
    .await;
    assert_eq!(result, Ok(State::SearchedTo((TIP - 2).into())));
    assert_eq!(wallet.db.first_undiscovered_block().unwrap(), before);
    assert_eq!(queued(&wallet.db), []);
    let mut down = Server::client(None);
    let before = compared.clone();
    let result = compare_with(&mut down, &wallet.db, NETWORK, &wallet.path, &mut compared).await;
    assert!(result.is_err());
    assert_eq!(compared, before);
    assert_eq!(queued(&wallet.db), []);
}

#[tokio::test]
async fn a_comparison_starts_over_for_other_accounts() {
    let _turn = shared();
    let mut wallet = wallet(NU9);
    scan(&mut Search { answer: None }, &mut wallet.db);
    // Another wallet at the same path was compared up to a block that this server does not have.
    let next = BlockHeight::from(TIP + 1_000);
    let mut compared = Some(Compared {
        accounts: BTreeSet::new(),
        next,
    });
    let mut client = Server::client(Some(TIP - 2));
    let result = compare_with(
        &mut client,
        &wallet.db,
        NETWORK,
        &wallet.path,
        &mut compared,
    )
    .await;
    assert_eq!(result, Ok(State::SearchedTo((TIP - 2).into())));
    let compared = compared.unwrap();
    assert_eq!(compared.accounts.len(), 1);
    assert_eq!(compared.next, (TIP - 1).into());
}

/// Where a payment to the wallet is, and whether its sender gave it a tag.
#[derive(Clone, Copy)]
struct Payment {
    height: u32,
    tagged: bool,
}

const TAGGED: Payment = Payment {
    height: NU9 + 2,
    tagged: true,
};
/// To the same address by the same sender, who did not heed what the address asks for.
const UNTAGGED: Payment = Payment {
    height: NU9 + 4,
    tagged: false,
};
/// A first payment by someone else, so it has the same tag as the other one.
const TAGGED_LATER: Payment = Payment {
    height: NU9 + 6,
    tagged: true,
};

impl Payment {
    /// The transaction in a compact block, with a note and a payload that are really encrypted to
    /// the wallet's first address. Nothing checks proofs of a compact block.
    fn transaction(self, db: &WalletDatabase) -> CompactTx {
        use orchard::{
            note::{NoteVersion, RandomSeed, Rho},
            value::NoteValue,
            Note,
        };
        use voting_crypto_deps::rand::rngs::OsRng;
        use zcash_keys::hybrid::delivery;

        let key = db.get_switched_ironwood_keys().unwrap();
        let key = key.into_values().next().unwrap();
        let ovk = key.to_ovk(zip32::Scope::External);
        let address = hybrid_ironwood::ViewingKey::new(key)
            .receiver_at(0u32, zip32::Scope::External)
            .with_pir_discovery(self.tagged);
        let id = (self.height - NU9) as u8;
        // Each output takes the nullifier at its own position.
        let nullifiers = [[id; 32], [id + 100; 32]].map(|mut bytes| {
            bytes[31] = 0;
            bytes
        });
        let rho = Rho::from_bytes(&nullifiers[0]).unwrap();
        let seed = RandomSeed::from_bytes([id; 32], &rho).unwrap();
        let value = NoteValue::from_raw(50_000);
        let note =
            Note::from_parts(*address.ironwood(), value, rho, seed, NoteVersion::V3).unwrap();
        // Encryption replaces this with random bytes if the address does not ask for a tag.
        let tag = tags::first_tag(hybrid_ironwood::Network::TESTNET.genesis(), &address);
        let (output, payload, _) =
            delivery::encrypt(&note, &[0; 512], &address, &ovk, tag, &mut OsRng).unwrap();
        let ours = CompactIronwoodOutput {
            cmx: output.cmx().to_bytes().to_vec(),
            ephemeral_key: output.ephemeral_key().0.to_vec(),
            ciphertext: output.enc_ciphertext()[..52].to_vec(),
            opaque_payload: payload.as_bytes().to_vec(),
        };
        // The change of the sender, which the wallet can't open.
        let change = CompactIronwoodOutput {
            ciphertext: vec![id; 52],
            opaque_payload: vec![id; 1_690],
            ..ours.clone()
        };
        CompactTx {
            index: 3,
            txid: vec![id; 32],
            ironwood_bundle_variant: 1,
            ironwood_join_splits: vec![CompactIronwoodJoinSplit {
                nullifiers: nullifiers.map(|nf| nf.to_vec()).to_vec(),
                outputs: vec![ours, change],
            }],
            ..CompactTx::default()
        }
    }

    /// What a server that indexed it returns.
    fn indexed(self, db: &WalletDatabase) -> TaggedOutput {
        let tx = self.transaction(db);
        let split = &tx.ironwood_join_splits[0];
        let output = split.outputs[0].clone();
        TaggedOutput {
            height: self.height.into(),
            tx_index: tx.index,
            output_index: 0,
            nullifier: split.nullifiers[0].clone().try_into().unwrap(),
            cmx: output.cmx.try_into().unwrap(),
            ephemeral_key: output.ephemeral_key.try_into().unwrap(),
            prefix: output.ciphertext.try_into().unwrap(),
            payload: OpaquePayload::from_bytes(output.opaque_payload).unwrap(),
        }
    }
}

/// A wallet that scanned everyone's payloads, on a chain with these payments to it.
fn paid(payments: &[Payment]) -> Wallet {
    let mut wallet = wallet(NU9);
    let mut size = 0;
    let blocks = (NU9..=TIP).map(|height| {
        let paid = payments.iter().filter(|paid| paid.height == height);
        let vtx: Vec<_> = paid.map(|paid| paid.transaction(&wallet.db)).collect();
        size += 2 * vtx.len() as u32;
        CompactBlock {
            height: height.into(),
            hash: hash(height).0.to_vec(),
            prev_hash: hash(height - 1).0.to_vec(),
            chain_metadata: Some(ChainMetadata {
                ironwood_commitment_tree_size: size,
                ..ChainMetadata::default()
            }),
            ironwood_opaque_payloads_included: true,
            vtx,
            ..CompactBlock::default()
        }
    });
    let source = MemoryBlockSource::new(blocks.collect());
    let from = ChainState::empty((NU9 - 1).into(), hash(NU9 - 1));
    let count = (TIP - NU9 + 1) as usize;
    scan_cached_blocks(&NETWORK, &source, &mut wallet.db, NU9.into(), &from, count).unwrap();
    let conn = open_conn(&wallet.path).unwrap();
    let sql = "SELECT COUNT(*) FROM ironwood_received_notes";
    let notes: usize = conn.query_row(sql, [], |row| row.get(0)).unwrap();
    assert_eq!(notes, payments.len());
    wallet
}

/// Compares the wallet with a server that has these payments, as a comparison does after its
/// lookups.
fn compared_with(wallet: &Wallet, server: &[Payment], blocks: RangeInclusive<u32>) -> Differences {
    let blocks = BlockHeight::from(*blocks.start())..=BlockHeight::from(*blocks.end());
    let network = hybrid_ironwood::Network::TESTNET;
    let session = DiscoverySession::from_block(&wallet.db, network, *blocks.start());
    let mut tags = session.unwrap().tags;
    let mut found: Vec<_> = server.iter().map(|paid| paid.indexed(&wallet.db)).collect();
    found.retain(|output| {
        let lookup = tags::lookup(&tags::tag(&output.payload));
        assert!(tags.lookups().contains(&lookup));
        tags.read(output)
    });
    differences(&wallet.db, &wallet.path, &tags.lookups(), blocks, &found).unwrap()
}

#[test]
fn a_server_with_the_tagged_payments_of_the_wallet_does_not_differ() {
    let _turn = shared();
    let wallet = paid(&[TAGGED, TAGGED_LATER]);
    assert_eq!(
        compared_with(&wallet, &[TAGGED, TAGGED_LATER], NU9..=TIP),
        Differences::default()
    );
}

#[test]
fn payments_that_the_server_lacks_are_counted() {
    let _turn = shared();
    let wallet = paid(&[TAGGED, TAGGED_LATER]);
    let missing = |missing| Differences {
        missing,
        unknown: 0,
    };
    assert_eq!(compared_with(&wallet, &[TAGGED], NU9..=TIP), missing(1));
    assert_eq!(compared_with(&wallet, &[], NU9..=TIP), missing(2));
    // Only the blocks of this comparison count, with the first and the last one.
    let between = TAGGED.height + 1..=TAGGED_LATER.height - 1;
    assert_eq!(compared_with(&wallet, &[], between), missing(0));
    let all = TAGGED.height..=TAGGED_LATER.height;
    assert_eq!(compared_with(&wallet, &[], all), missing(2));
}

#[test]
fn payments_that_the_wallet_lacks_are_counted() {
    let _turn = shared();
    let wallet = paid(&[TAGGED]);
    let unknown = Differences {
        missing: 0,
        unknown: 1,
    };
    assert_eq!(
        compared_with(&wallet, &[TAGGED, TAGGED_LATER], NU9..=TIP),
        unknown
    );
    // One that only the server has does not make up for one that only the wallet has.
    assert_eq!(
        compared_with(&wallet, &[TAGGED_LATER], NU9..=TIP),
        Differences {
            missing: 1,
            unknown: 1
        }
    );
}

#[test]
fn a_payment_without_a_tag_is_no_difference() {
    let _turn = shared();
    // The wallet has it, as `paid` checks, and the server can't.
    let wallet = paid(&[TAGGED, UNTAGGED]);
    assert_eq!(
        compared_with(&wallet, &[TAGGED], NU9..=TIP),
        Differences::default()
    );
}

fn restored_at(path: &str) -> Option<u32> {
    let conn = open_conn(path).unwrap();
    let sql = "SELECT recover_until_height FROM accounts";
    conn.query_row(sql, [], |row| row.get(0)).unwrap()
}

#[test]
fn a_restored_account_remembers_where_its_history_ended() {
    let _turn = shared();
    let restored = wallet(NU9 - 1_000);
    note_restore(NETWORK, &restored.path, TIP.into()).unwrap();
    assert_eq!(restored_at(&restored.path), Some(TIP + 1));
    // Later blocks are not part of what it restored.
    note_restore(NETWORK, &restored.path, (TIP + 50).into()).unwrap();
    assert_eq!(restored_at(&restored.path), Some(TIP + 1));
}

#[test]
fn a_new_account_never_counts_as_restored_later() {
    let _turn = shared();
    let mut new = wallet(TIP - 5);
    note_restore(NETWORK, &new.path, TIP.into()).unwrap();
    assert_eq!(restored_at(&new.path), None);
    // The lookup server stays away for a long time, so no block counts as searched. The import of an
    // older account can also make the wallet forget which blocks were.
    scan(&mut Search { answer: None }, &mut new.db);
    note_restore(NETWORK, &new.path, (TIP + 5_000).into()).unwrap();
    assert_eq!(restored_at(&new.path), None);
}

#[tokio::test]
async fn without_accounts_that_can_have_such_payments_no_difference_stays() {
    let _turn = shared();
    let wallet = wallet(NU9);
    let conn = open_conn(&wallet.path).unwrap();
    conn.execute("DELETE FROM switched_ironwood_keys", [])
        .unwrap();
    report_comparison(State::Differs(2));
    let mut client = Server::client(Some(TIP));
    let result = compare_with(&mut client, &wallet.db, NETWORK, &wallet.path, &mut None).await;
    report_comparison(result.unwrap());
    assert_eq!(state(), State::Pending);
}

#[test]
fn the_restore_check_of_a_deleted_account_is_forgotten() {
    let _turn = shared();
    let wallet = wallet(NU9);
    note_restore(NETWORK, &wallet.path, TIP.into()).unwrap();
    let conn = open_conn(&wallet.path).unwrap();
    let sql = "INSERT INTO ext_vizor_restore_checks VALUES (x'01')";
    conn.execute(sql, []).unwrap();
    note_restore(NETWORK, &wallet.path, TIP.into()).unwrap();
    let sql = "SELECT COUNT(*) FROM ext_vizor_restore_checks";
    let left: u32 = conn.query_row(sql, [], |row| row.get(0)).unwrap();
    assert_eq!(left, 1);
}

#[test]
fn a_new_wallet_has_a_balance_after_its_first_sync() {
    use zcash_client_backend::data_api::wallet::ConfirmationsPolicy;
    let _turn = shared();
    let mut new = wallet(TIP);
    note_restore(NETWORK, &new.path, TIP.into()).unwrap();
    let from = ChainState::empty((TIP - 1).into(), hash(TIP - 1));
    let mut search = Search { answer: None };
    search
        .scan(
            &NETWORK,
            &blocks(TIP..=TIP),
            &mut new.db,
            TIP.into(),
            &from,
            1,
        )
        .unwrap();
    let summary = new.db.get_wallet_summary(ConfirmationsPolicy::MIN).unwrap();
    assert!(summary.is_some());
}

#[test]
fn a_failed_comparison_does_not_hide_a_known_difference() {
    let _turn = shared();
    let difference = State::Differs(2);
    report_comparison(difference);
    for inconclusive in [State::Failed, State::Pending] {
        report_comparison(inconclusive);
        assert_eq!(state(), difference);
    }
    report_comparison(State::SearchedTo(TIP.into()));
    assert_eq!(state(), State::SearchedTo(TIP.into()));
    report_comparison(State::Failed);
    assert_eq!(state(), State::Failed);
}

const PAYMENT: [u8; 32] = [1; 32];

fn context(mined: bool, compact: bool) -> EnhancementContext {
    EnhancementContext {
        mined: mined.then(|| (TIP.into(), hash(TIP))),
        compact: compact.then(Default::default),
    }
}

fn withheld(mode: Mode, wallet: &Wallet, mined: bool, compact: bool) -> bool {
    let txid = TxId::from_bytes(PAYMENT);
    withholds_lookup(mode, &wallet.path, txid, &context(mined, compact)).unwrap()
}

/// A wallet that received a payment, with only the columns that matter here.
fn wallet_with_payment() -> (Wallet, rusqlite::Connection) {
    let wallet = wallet(NU9);
    let conn = open_conn(&wallet.path).unwrap();
    conn.execute(
        "INSERT INTO transactions (id_tx, txid, min_observed_height) VALUES (1, ?1, ?2)",
        rusqlite::params![PAYMENT, TIP],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO ironwood_received_notes
             (id, transaction_id, action_index, account_id, diversifier, value, rho, rseed,
              is_change, note_version)
         SELECT 1, 1, 0, id, x'', 5, x'', x'', 0, 3 FROM accounts",
        [],
    )
    .unwrap();
    (wallet, conn)
}

#[test]
fn a_payment_that_a_search_found_is_not_looked_up_by_id_also_after_a_reorg() {
    let _turn = shared();
    let (wallet, _) = wallet_with_payment();
    assert!(withheld(Mode::Pir, &wallet, true, true));
    // A reorg removes the block data together with the height.
    assert!(withheld(Mode::Pir, &wallet, false, false));
    // Without a post-quantum payload it was not found by a search.
    assert!(!withheld(Mode::Pir, &wallet, true, false));
    for mode in [Mode::Scanning, Mode::Both] {
        assert!(!withheld(mode, &wallet, true, true));
        assert!(!withheld(mode, &wallet, false, false));
    }
}

#[test]
fn what_the_wallet_sent_can_be_looked_up_by_id() {
    let _turn = shared();
    let (wallet, conn) = wallet_with_payment();
    let sql = "INSERT INTO ironwood_received_note_spends VALUES (1, 1)";
    conn.execute(sql, []).unwrap();
    assert!(!withheld(Mode::Pir, &wallet, true, true));
    assert!(!withheld(Mode::Pir, &wallet, false, false));
}

#[test]
fn the_source_of_a_transparent_input_can_be_looked_up_by_id() {
    let _turn = shared();
    // The wallet knows nothing of this transaction yet.
    assert!(!withheld(Mode::Pir, &wallet(NU9), false, false));
}

#[tokio::test(start_paused = true)]
async fn only_a_busy_server_is_asked_again() {
    let tries = &Cell::new(0);
    let answer = |refusals: usize, status: u16| {
        tries.set(0);
        while_busy(move || {
            let attempt = tries.replace(tries.get() + 1);
            async move {
                if attempt < refusals {
                    Err(RoutedHttpError::HttpStatus(status))
                } else {
                    Ok(())
                }
            }
        })
    };
    assert!(answer(3, 429).await.is_ok());
    assert_eq!(tries.get(), 4);
    assert!(answer(usize::MAX, 429).await.is_err());
    assert_eq!(tries.get(), BUSY.len() + 1);
    assert!(answer(1, 503).await.is_err());
    assert_eq!(tries.get(), 1);
}

#[test]
fn a_payment_from_before_the_birthday_is_no_difference() {
    let _turn = shared();
    // The wallet can't store it, since the user gave a birthday that is too late.
    let wallet = paid(&[]);
    let conn = open_conn(&wallet.path).unwrap();
    let sql = "UPDATE accounts SET birthday_height = ?1";
    conn.execute(sql, [TAGGED.height + 1]).unwrap();
    assert_eq!(
        compared_with(&wallet, &[TAGGED], NU9..=TIP),
        Differences::default()
    );
}

#[tokio::test]
async fn pir_repairs_only_the_missing_restore_blocks_once() {
    let _turn = shared();
    let mut wallet = wallet(NU9);
    let restored = NU9 + 1;
    let start = restored + 8;
    let end = restored + RESTORE_SCAN_MARGIN;
    let tip = end + 2;
    wallet.db.update_chain_tip(tip.into()).unwrap();
    let from = |h: u32| ChainState::empty((h - 1).into(), hash(h - 1));
    let source = blocks(NU9..=tip);
    let full_scan = |db: &mut WalletDatabase, first: u32, limit: u32| {
        let full = MemoryBlockSource::new(
            (first..limit)
                .map(|h| {
                    let mut block = source.block_at(h.into()).unwrap();
                    block.ironwood_opaque_payloads_included = true;
                    block
                })
                .collect(),
        );
        scan_cached_blocks(
            &NETWORK,
            &full,
            db,
            first.into(),
            &from(first),
            (limit - first) as usize,
        )
        .unwrap();
    };
    let prepare = |wallet: &mut Wallet| {
        RestoreWindows::prepare(NETWORK, &wallet.path, &mut wallet.db).unwrap()
    };
    assert!(prepare(&mut wallet).0.is_empty());

    // The user switched to PIR eight blocks into the restore margin.
    open_conn(&wallet.path)
        .unwrap()
        .execute("UPDATE accounts SET recover_until_height = ?1", [restored])
        .unwrap();
    full_scan(&mut wallet.db, NU9, start);
    let mut client = Server::client(Some(tip));
    let mut search = ask(&mut client, &mut wallet.db).await;
    assert!(search.has_answer());
    search
        .scan(
            &NETWORK,
            &blocks(start..=tip),
            &mut wallet.db,
            start.into(),
            &from(start),
            (tip + 1 - start) as usize,
        )
        .unwrap();
    assert!(queued(&wallet.db).is_empty());

    let account = wallet.db.get_account_ids().unwrap()[0];
    let ready = |db: &WalletDatabase| {
        hybrid_ironwood::WalletHistory::restore_for_discovery(
            db,
            NETWORK.hybrid_domain().unwrap(),
            NU9.into(),
        )
        .unwrap()
        .sender_ready(account)
    };
    assert!(!ready(&wallet.db));
    let windows = prepare(&mut wallet);
    assert_eq!(queued(&wallet.db), [(start, end)]);
    assert_eq!(
        windows.batch((NU9 - 1).into(), tip.into()),
        (false, NU9.into())
    );
    assert_eq!(windows.batch(start.into(), tip.into()), (true, end.into()));
    assert_eq!(windows.batch(end.into(), tip.into()), (false, tip.into()));

    full_scan(&mut wallet.db, start, end);
    assert!(ready(&wallet.db));
    prepare(&mut wallet);
    assert!(queued(&wallet.db).is_empty());
    wallet.db.queue_blocks_without_payloads().unwrap();
    assert_eq!(queued(&wallet.db), [(end, tip + 1)]);
}
