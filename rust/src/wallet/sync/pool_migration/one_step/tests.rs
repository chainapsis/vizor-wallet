use std::convert::Infallible;

use incrementalmerkletree::frontier::Frontier;
use sapling_crypto::{
    note_encryption::{sapling_note_encryption, SaplingDomain},
    prover::mock::{MockOutputProver, MockSpendProver},
    value::NoteValue,
    Rseed,
};
use secrecy::SecretVec;
use transparent::address::TransparentAddress;
use zcash_client_backend::{
    data_api::{
        chain::{scan_cached_blocks, BlockSource, ChainState},
        wallet::{create_proposed_transactions_on_branch, SpendingKeys},
        AccountBirthday, AccountPurpose, WalletWrite, Zip32Derivation,
    },
    proto::{
        compact_formats::{ChainMetadata, CompactBlock, CompactSaplingOutput, CompactTx},
        service::TreeState,
    },
    wallet::OvkPolicy,
};
use zcash_client_sqlite::wallet::init::init_wallet_db;
use zcash_keys::{
    address::{Address, UnifiedAddress},
    keys::UnifiedSpendingKey,
};
use zcash_note_encryption::Domain;
use zcash_primitives::{
    block::BlockHash,
    transaction::{Transaction, TxId},
};
use zcash_protocol::consensus::BranchId;

use crate::wallet::{
    keys::KEY_SOURCE_KEYSTONE,
    network::RuntimeNetwork,
    sync::{
        discard_proposal, get_wallet_balance,
        send::{
            checked_internal_transfer_expiry, estimate_fee, estimate_fee_with_swap_refund,
            estimate_payment_link_batch_fee, estimate_send_max, estimate_send_max_for_purpose,
            propose_payment_link_batch, propose_send, SendPurpose,
        },
        transactions::{get_transaction_detail, get_transaction_history},
        PROPOSAL_STORE,
    },
    sync_engine::ResolvedSendNetwork,
};

use super::*;

const NET: WalletNetwork = WalletNetwork::Regtest;
const CROSSING: PoolCrossing = PoolCrossing::SaplingToIronwood;
const SEED: [u8; 32] = [0x5A; 32];
const TIP: u32 = 30;

struct Blocks(Vec<CompactBlock>);

impl BlockSource for Blocks {
    type Error = Infallible;

    fn with_blocks<F, W>(
        &self,
        from: Option<BlockHeight>,
        limit: Option<usize>,
        mut with_block: F,
    ) -> Result<(), zcash_client_backend::data_api::chain::error::Error<W, Self::Error>>
    where
        F: FnMut(
            &CompactBlock,
        )
            -> Result<(), zcash_client_backend::data_api::chain::error::Error<W, Self::Error>>,
    {
        let from = u64::from(from.map_or(0, u32::from));
        self.0
            .iter()
            .filter(|block| block.height >= from)
            .take(limit.unwrap_or(usize::MAX))
            .try_for_each(|block| with_block(block))
    }
}

struct Wallet {
    _dir: tempfile::TempDir,
    db_path: String,
    account: String,
    last_block: [u8; 32],
    sapling_tree: Frontier<sapling_crypto::Node, { sapling_crypto::NOTE_COMMITMENT_TREE_DEPTH }>,
}

fn usk() -> UnifiedSpendingKey {
    UnifiedSpendingKey::from_seed(&NET, &SEED, zip32::AccountId::ZERO).unwrap()
}

/// NU6.3 at 2, NU7 at 3 and, in builds that know it, NU8 at 4: a synced wallet
/// whose Sapling notes were mined at height 10, the first `external.len()` of
/// them paid to its external address and the rest to its change address.
fn wallet(external: &[u64], internal: &[u64], keystone: bool) -> Wallet {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    crate::wallet::network::configure_regtest_nu7_activation_height(3).unwrap();
    #[cfg(feature = "bonsai-regtest")]
    crate::wallet::network::configure_bonsai(4, 4).unwrap();

    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("wallet.db").to_str().unwrap().to_string();
    let mut db = open_wallet_db(&db_path, NET).unwrap();
    let birthday = AccountBirthday::from_treestate(
        TreeState {
            network: "regtest".into(),
            height: 9,
            hash: hex::encode([9u8; 32]),
            time: 1_700_000_000,
            ..Default::default()
        },
        None,
    )
    .unwrap();
    let ufvk = usk().to_unified_full_viewing_key();
    let account = if keystone {
        init_wallet_db(&mut db, None).unwrap();
        db.import_account_ufvk(
            "Keystone",
            &ufvk,
            &birthday,
            AccountPurpose::Spending {
                derivation: Some(Zip32Derivation::new(
                    zip32::fingerprint::SeedFingerprint::from_seed(&SEED).unwrap(),
                    zip32::AccountId::ZERO,
                )),
            },
            Some(KEY_SOURCE_KEYSTONE),
        )
        .map(|account| zcash_client_backend::data_api::Account::id(&account))
        .unwrap()
    } else {
        let seed = SecretVec::new(SEED.to_vec());
        init_wallet_db(&mut db, Some(SecretVec::new(SEED.to_vec()))).unwrap();
        db.create_account("Software", &seed, &birthday, None)
            .unwrap()
            .0
    };

    let dfvk = ufvk.sapling().unwrap();
    let outputs: Vec<_> = external
        .iter()
        .map(|value| (dfvk.default_address().1, *value))
        .chain(
            internal
                .iter()
                .map(|value| (dfvk.change_address().1, *value)),
        )
        .enumerate()
        .map(|(index, (to, value))| sapling_output(index, to, value))
        .collect();
    let mut wallet = Wallet {
        _dir: dir,
        db_path,
        account: account.expose_uuid().to_string(),
        last_block: [9; 32],
        sapling_tree: Frontier::empty(),
    };
    let received = CompactTx {
        txid: vec![0xC3; 32],
        outputs,
        ..Default::default()
    };
    wallet.scan(10, TIP, &[received]);
    wallet
}

fn sapling_output(
    index: usize,
    to: sapling_crypto::PaymentAddress,
    value: u64,
) -> CompactSaplingOutput {
    let mut rseed = [7u8; 32];
    rseed[..8].copy_from_slice(&(index as u64).to_le_bytes());
    let note =
        sapling_crypto::Note::from_parts(to, NoteValue::from_raw(value), Rseed::AfterZip212(rseed));
    let cmu = note.cmu().to_bytes().to_vec();
    let encryption = sapling_note_encryption(
        None,
        note,
        [0; 512],
        &mut voting_crypto_deps::rand::rngs::OsRng,
    );
    CompactSaplingOutput {
        cmu,
        ephemeral_key: SaplingDomain::epk_bytes(encryption.epk()).0.to_vec(),
        ciphertext: encryption.encrypt_note_plaintext()[..52].to_vec(),
    }
}

impl Wallet {
    /// Scans blocks `from..=to`, with `txs` in the first of them.
    fn scan(&mut self, from: u32, to: u32, txs: &[CompactTx]) {
        let prior = ChainState::new(
            (from - 1).into(),
            BlockHash(self.last_block),
            self.sapling_tree.clone(),
            Frontier::empty(),
            Frontier::empty(),
        );
        for output in txs.iter().flat_map(|tx| &tx.outputs) {
            self.sapling_tree
                .append(sapling_crypto::Node::from_cmu(&output.cmu().unwrap()));
        }
        let sapling = self.sapling_tree.tree_size() as u32;
        let ironwood = txs
            .iter()
            .map(|tx| tx.ironwood_actions.len() as u32)
            .sum::<u32>();
        let blocks = (from..=to)
            .map(|height| {
                let mut hash = [0u8; 32];
                hash[..4].copy_from_slice(&height.to_le_bytes());
                let block = CompactBlock {
                    height: height.into(),
                    hash: hash.to_vec(),
                    prev_hash: self.last_block.to_vec(),
                    time: 1_700_000_000 + height * 25,
                    vtx: if height == from { txs.to_vec() } else { vec![] },
                    chain_metadata: Some(ChainMetadata {
                        sapling_commitment_tree_size: sapling,
                        orchard_commitment_tree_size: 0,
                        ironwood_commitment_tree_size: ironwood,
                    }),
                    ..Default::default()
                };
                self.last_block = hash;
                block
            })
            .collect();
        let mut db = open_wallet_db(&self.db_path, NET).unwrap();
        db.update_chain_tip(to.into()).unwrap();
        scan_cached_blocks(
            &NET,
            &Blocks(blocks),
            &mut db,
            from.into(),
            &prior,
            (to - from + 1) as usize,
        )
        .unwrap();
    }

    fn plan(&self) -> Vec<PoolMigrationBatch> {
        get_pool_migration_plan(&self.db_path, NET, &self.account, CROSSING).unwrap()
    }

    fn propose(&self, input: u64, fee: u64) -> Result<PoolMigrationBatchProposal, String> {
        propose_pool_migration_batch(
            &self.db_path,
            NET,
            &self.account,
            CROSSING,
            "flow",
            input,
            fee,
        )
    }

    /// Builds the stored proposal the way `execute_proposal` does, with mock
    /// Sapling proofs.
    fn execute(&self, proposal_id: u64) -> TxId {
        let stored = PROPOSAL_STORE
            .lock()
            .unwrap()
            .proposals
            .remove(&proposal_id)
            .unwrap();
        let network = RuntimeNetwork::from_base(NET);
        let resolved = ResolvedSendNetwork {
            payment: BranchId::for_height(&NET, (TIP + 1).into()).into(),
            network,
            tip_height: TIP,
            skipped_pending: None,
        };
        let payment = resolved.payment;
        let expiry = checked_internal_transfer_expiry(
            resolved,
            BlockHeight::from(stored.proposal.min_target_height()),
        )
        .unwrap();
        let mut db = open_wallet_db(&self.db_path, NET).unwrap();
        *create_proposed_transactions_on_branch::<_, _, Infallible, _, Infallible, _>(
            &mut db,
            &network,
            payment,
            &MockSpendProver,
            &MockOutputProver,
            &SpendingKeys::from_unified_spending_key(usk()),
            OvkPolicy::Sender,
            &stored
                .proposal
                .with_proposed_version(stored.proposed_tx_version),
            Some(expiry),
        )
        .unwrap()
        .first()
    }

    fn transaction(&self, txid: TxId) -> Transaction {
        open_wallet_db_for_read(&self.db_path, NET)
            .unwrap()
            .get_transaction(txid)
            .unwrap()
            .unwrap()
    }
}

/// A move as another device scans it.
fn compact(tx: &Transaction) -> CompactTx {
    let sapling = tx.sapling_bundle().unwrap();
    CompactTx {
        txid: tx.txid().as_ref().to_vec(),
        spends: sapling.shielded_spends().iter().map(Into::into).collect(),
        outputs: sapling.shielded_outputs().iter().map(Into::into).collect(),
        ironwood_actions: tx
            .ironwood_bundle()
            .unwrap()
            .actions()
            .iter()
            .map(Into::into)
            .collect(),
        ..Default::default()
    }
}

/// A post-NU7 fee: 1,000 zatoshi per Sapling spend (two at least) plus two
/// Ironwood actions.
fn fee(note_count: u64) -> u64 {
    (note_count.max(2) + 2) * 1_000
}

fn batch(input_zatoshi: u64, note_count: u32) -> PoolMigrationBatch {
    PoolMigrationBatch {
        input_zatoshi,
        fee_zatoshi: fee(note_count.into()),
        note_count,
        public_zatoshi: input_zatoshi.saturating_sub(fee(note_count.into())),
        needs_note_recovery: false,
    }
}

#[test]
fn batches_take_the_largest_notes_and_leave_what_is_not_worth_its_fee() {
    let plan = |values: &[u64], per_batch| {
        plan_batches(CROSSING, values, per_batch, 1_000, |_, values| {
            Ok(Some(batch(values.iter().sum(), values.len() as u32)))
        })
        .unwrap()
    };

    assert_eq!(plan(&[], 8), []);
    assert_eq!(plan(&[1_000, 900], 8), []);
    // One note pays for four actions and must leave more than one more fee.
    assert_eq!(plan(&[5_000], 8), []);
    assert_eq!(plan(&[5_001], 8), [batch(5_001, 1)]);
    // 1,001 is worth more than its own fee, but not a transaction.
    assert_eq!(
        plan(&[9_000, 8_000, 7_000, 6_000, 1_001, 1_000, 10], 2),
        [batch(17_000, 2), batch(13_000, 2)]
    );

    let values = vec![20_000u64; 25];
    let counts = |per_batch| -> Vec<u32> {
        plan(&values, per_batch)
            .iter()
            .map(|batch| batch.note_count)
            .collect()
    };
    assert_eq!(counts(24), vec![24, 1]);
    assert_eq!(counts(8), vec![8, 8, 8, 1]);
}

#[tokio::test]
async fn preparation_opens_a_connection_only_for_the_pool_with_notes() {
    let wallet = wallet(&[1_000_000], &[], false);
    let invalid_url = "invalid endpoint";
    let check = |crossing| {
        key_switch::prepare_note_recovery(&wallet.db_path, NET, invalid_url, crossing, |_| {
            panic!("an invalid endpoint cannot deliver blocks")
        })
    };
    check(key_switch::MIGRATION).await.unwrap();
    assert!(check("sapling_to_ironwood").await.is_err());
    // An unavailable recovery server has no effect on the pre-NU9 plan.
    assert!(!wallet.plan()[0].needs_note_recovery);
}

#[test]
fn orchard_prices_each_batch_from_its_own_padded_actions() {
    let plan = |values: &[u64]| {
        plan_batches(
            PoolCrossing::OrchardToIronwood,
            values,
            3,
            1_000,
            |_, values| Ok(Some(batch(values.iter().sum(), values.len() as u32))),
        )
        .unwrap()
    };
    for extra in [0, 1, 999, 1_000, 1_001, 5_000, 5_001] {
        let second = [10_000, extra];
        assert_eq!(
            plan(&second),
            [batch(10_000 + extra, if extra > 0 { 2 } else { 1 })]
        );
        let third = [10_000, 10_000, extra];
        let expected = if extra > 1_000 {
            batch(20_000 + extra, 3)
        } else {
            batch(20_000, 2)
        };
        assert_eq!(plan(&third), [expected]);
        let mut split = vec![20_000; 3];
        split.extend(second);
        assert_eq!(
            plan(&split),
            [vec![batch(60_000, 3)], plan(&second)].concat()
        );
    }
    // Net output must still be strictly greater than the current marginal fee.
    assert!(plan(&[4_000, 1_000]).is_empty());
    assert_eq!(plan(&[4_001, 1_000]), [batch(5_001, 2)]);
    assert_eq!(
        plan(&[20_000, 20_000, 20_000, 2_500, 2_500]),
        [batch(60_000, 3)]
    );
}

#[test]
fn a_move_spends_external_and_change_notes_into_ironwood() {
    let wallet = wallet(&[300_000_000, 5_000_000, 700_000, 900], &[1_000_000], false);
    assert_eq!(wallet.plan(), [batch(306_700_000, 4)]);

    let proposed = wallet.propose(306_700_000, 6_000).unwrap();
    assert_eq!(
        (proposed.batch.note_count, proposed.remaining_batches),
        (4, 0)
    );
    // The notes are taken while the proposal is out.
    assert_eq!(wallet.plan(), []);

    let txid = wallet.execute(proposed.proposal_id);
    let tx = wallet.transaction(txid);
    let sapling = tx.sapling_bundle().unwrap();
    assert_eq!(sapling.shielded_spends().len(), 4);
    assert_eq!(i64::from(*sapling.value_balance()), 306_700_000);
    assert_eq!(tx.ironwood_bundle().unwrap().actions().len(), 2);
    assert!(tx.orchard_bundle().is_none() && tx.transparent_bundle().is_none());
    // An ordinary payment's expiry, not the migration engine's long one.
    assert_eq!(u32::from(tx.expiry_height()), TIP + 1 + 120);

    let balance = get_wallet_balance(&wallet.db_path, NET, &wallet.account).unwrap();
    assert_eq!((balance.sapling, balance.sapling_pending), (0, 0));
    assert_eq!(balance.ironwood_pending, 306_694_000);
    assert_eq!(wallet.plan(), []);
}

#[test]
fn a_batch_is_refused_once_it_differs_from_the_approved_one() {
    let wallet = wallet(&[40_000, 50_000], &[], false);
    for (input, fee) in [(90_000, 5_000), (89_999, 4_000)] {
        assert_eq!(wallet.propose(input, fee).err().unwrap(), PLAN_CHANGED);
    }
    let proposed = wallet.propose(90_000, 4_000).unwrap();
    // Its notes are locked, so nothing is left to approve.
    assert_eq!(wallet.propose(90_000, 4_000).err().unwrap(), PLAN_CHANGED);

    crate::wallet::sync::pczt::discard_proposal(proposed.proposal_id, "flow").unwrap();
    assert_eq!(wallet.plan(), [batch(90_000, 2)]);
}

#[test]
fn a_large_move_goes_out_in_batches_with_nothing_left_behind() {
    let wallet = wallet(&[1_000_000; 26], &[], false);
    let plan = wallet.plan();
    assert_eq!(plan, [batch(24_000_000, 24), batch(2_000_000, 2)]);

    for (index, expected) in plan.iter().enumerate() {
        let proposed = wallet
            .propose(expected.input_zatoshi, expected.fee_zatoshi)
            .unwrap();
        assert_eq!(proposed.remaining_batches as usize, 1 - index);
        wallet.execute(proposed.proposal_id);
    }
    assert_eq!(wallet.plan(), []);
    let balance = get_wallet_balance(&wallet.db_path, NET, &wallet.account).unwrap();
    assert_eq!(balance.sapling, 0);
    assert_eq!(balance.ironwood_pending, 26_000_000 - fee(24) - fee(2));
}

#[test]
fn hardware_accounts_cannot_move_sapling() {
    let wallet = wallet(&[1_000_000], &[], true);
    assert_eq!(wallet.plan(), []);
    assert!(wallet.propose(1_000_000, 4_000).is_err());
}

#[test]
fn view_only_account_cannot_plan_or_propose_a_move() {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    crate::wallet::network::configure_regtest_nu7_activation_height(3).unwrap();
    #[cfg(feature = "bonsai-regtest")]
    crate::wallet::network::configure_bonsai(4, 4).unwrap();

    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("wallet.db").to_str().unwrap().to_string();
    let mut db = open_wallet_db(&db_path, NET).unwrap();
    init_wallet_db(&mut db, None).unwrap();
    let birthday = AccountBirthday::from_treestate(
        TreeState {
            network: "regtest".into(),
            height: 9,
            hash: hex::encode([9u8; 32]),
            time: 1_700_000_000,
            ..Default::default()
        },
        None,
    )
    .unwrap();
    let ufvk = usk().to_unified_full_viewing_key();
    let account = db
        .import_account_ufvk(
            "WatchOnly",
            &ufvk,
            &birthday,
            AccountPurpose::ViewOnly,
            None,
        )
        .map(|account| zcash_client_backend::data_api::Account::id(&account))
        .unwrap();
    let dfvk = ufvk.sapling().unwrap();
    let output = sapling_output(0, dfvk.default_address().1, 1_000_000);
    let mut wallet = Wallet {
        _dir: dir,
        db_path,
        account: account.expose_uuid().to_string(),
        last_block: [9; 32],
        sapling_tree: Frontier::empty(),
    };
    let received = CompactTx {
        txid: vec![0xC3; 32],
        outputs: vec![output],
        ..Default::default()
    };
    wallet.scan(10, TIP, &[received]);

    for crossing in PoolCrossing::ALL {
        assert_eq!(
            get_pool_migration_plan(&wallet.db_path, NET, &wallet.account, crossing).unwrap(),
            []
        );
        let err = propose_pool_migration_batch(
            &wallet.db_path,
            NET,
            &wallet.account,
            crossing,
            "view-only-flow",
            1_000_000,
            4_000,
        )
        .err()
        .expect("view-only account must not propose a migration");
        assert!(err.contains("View-only"), "{err}");
    }
}

#[test]
fn unavailable_signer_returns_empty_plan_for_orchard_migration() {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    crate::wallet::network::configure_regtest_nu7_activation_height(3).unwrap();
    #[cfg(feature = "bonsai-regtest")]
    crate::wallet::network::configure_bonsai(4, 4).unwrap();

    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("wallet.db").to_str().unwrap().to_string();
    let mut db = open_wallet_db(&db_path, NET).unwrap();
    init_wallet_db(&mut db, None).unwrap();
    let birthday = AccountBirthday::from_treestate(
        TreeState {
            network: "regtest".into(),
            height: 9,
            hash: hex::encode([9u8; 32]),
            time: 1_700_000_000,
            ..Default::default()
        },
        None,
    )
    .unwrap();
    let ufvk = usk().to_unified_full_viewing_key();
    let account = db
        .import_account_ufvk(
            "FutureSigner",
            &ufvk,
            &birthday,
            AccountPurpose::Spending { derivation: None },
            Some("future-hardware-signer"),
        )
        .map(|account| zcash_client_backend::data_api::Account::id(&account))
        .unwrap();
    let account_uuid = account.expose_uuid().to_string();

    assert_eq!(
        get_pool_migration_plan(
            &db_path,
            NET,
            &account_uuid,
            PoolCrossing::OrchardToIronwood,
        )
        .unwrap(),
        []
    );
    let err = propose_pool_migration_batch(
        &db_path,
        NET,
        &account_uuid,
        PoolCrossing::OrchardToIronwood,
        "unavailable-flow",
        1_000_000,
        4_000,
    )
    .err()
    .expect("unavailable signer must not propose a migration");
    assert_eq!(err, crate::wallet::signer_capability::SIGNER_UNAVAILABLE);
}

#[test]
fn history_shows_the_move_as_a_migration_out_of_sapling() {
    let wallet = wallet(&[1_000_000, 2_000_000], &[], false);
    let proposed = wallet.propose(3_000_000, 4_000).unwrap();
    let txid = wallet.execute(proposed.proposal_id);
    let id = hex::encode(txid.as_ref());

    for limit in [None, Some(20)] {
        let rows = get_transaction_history(&wallet.db_path, NET, limit, &wallet.account).unwrap();
        let moves: Vec<_> = rows.iter().filter(|row| row.txid_hex == id).collect();
        assert_eq!(moves.len(), 1, "{rows:?}");
        assert_eq!(moves[0].tx_kind, "migration");
        assert_eq!(moves[0].migration_source_pool.as_deref(), Some("sapling"));
        assert_eq!((moves[0].display_amount, moves[0].fee), (2_996_000, 4_000));
    }
    let detail =
        get_transaction_detail(&wallet.db_path, NET, &wallet.account, &id, "migration").unwrap();
    assert_eq!(detail.outputs.len(), 1);
    assert_eq!(detail.outputs[0].amount_zatoshi, 2_996_000);
}

#[test]
fn a_restored_wallet_recognises_a_move_it_only_scanned() {
    let sender = wallet(&[1_000_000, 2_000_000], &[], false);
    let proposed = sender.propose(3_000_000, 4_000).unwrap();
    let txid = sender.execute(proposed.proposal_id);
    let tx = sender.transaction(txid);

    // The same seed on another device: it never built the transaction.
    let mut restored = wallet(&[1_000_000, 2_000_000], &[], false);
    restored.scan(TIP + 1, TIP + 5, &[compact(&tx)]);

    let id = hex::encode(txid.as_ref());
    let rows = get_transaction_history(&restored.db_path, NET, None, &restored.account).unwrap();
    let row = rows.iter().find(|row| row.txid_hex == id).unwrap();
    assert_eq!(row.tx_kind, "migration", "{row:?}");
    assert_eq!(row.migration_source_pool.as_deref(), Some("sapling"));
    assert_eq!(row.display_amount, 2_996_000);
    assert_eq!(restored.plan(), []);
}

/// What a [`partly_moved`] wallet holds in Ironwood.
const MOVED: u64 = 2_996_000;

/// A wallet with [`MOVED`] zatoshi in Ironwood, from its first two Sapling
/// notes, and a third note of 5,000,000 still in Sapling.
fn partly_moved(keystone: bool) -> Wallet {
    let sender = wallet(&[1_000_000, 2_000_000], &[], false);
    let proposed = sender.propose(3_000_000, 4_000).unwrap();
    let moved = sender.transaction(sender.execute(proposed.proposal_id));

    let mut wallet = wallet(&[1_000_000, 2_000_000, 5_000_000], &[], keystone);
    wallet.scan(TIP + 1, TIP + 5, &[compact(&moved)]);
    wallet
}

fn transparent_address() -> String {
    Address::Transparent(TransparentAddress::PublicKeyHash([9; 20])).encode(&NET)
}

fn shielded_address(seed: u8) -> String {
    let ufvk = UnifiedSpendingKey::from_seed(&NET, &[seed; 32], zip32::AccountId::ZERO)
        .unwrap()
        .to_unified_full_viewing_key();
    let orchard = ufvk
        .orchard()
        .unwrap()
        .address_at(0u32, orchard::keys::Scope::External);
    UnifiedAddress::from_receivers(Some(orchard), None, None, None, None)
        .unwrap()
        .encode(&NET)
}

#[test]
fn ordinary_sends_and_shown_balances_leave_sapling_out() {
    let wallet = partly_moved(false);
    assert_eq!(wallet.plan(), [batch(5_000_000, 1)]);

    let shown = crate::api::sync::get_balance(
        wallet.db_path.clone(),
        "regtest".into(),
        wallet.account.clone(),
    )
    .unwrap();
    assert_eq!((shown.sapling, shown.ironwood), (5_000_000, MOVED));
    assert_eq!((shown.spendable, shown.total), (MOVED, MOVED));
}

/// Send, a donation (to a shielded address) and a swap deposit (to a
/// transparent one) all go through these calls, on software and hardware
/// accounts alike.
#[test]
fn payments_and_swap_deposits_leave_sapling_out() {
    for keystone in [false, true] {
        let wallet = partly_moved(keystone);
        let (db_path, account) = (&wallet.db_path, &wallet.account);
        for to in [transparent_address(), shielded_address(1)] {
            let max = estimate_send_max(db_path, NET, account, &to, None).unwrap();
            assert_eq!(max.amount_zatoshi + max.fee_zatoshi, MOVED);
            assert!(!max.needs_sapling_params);

            let fee = |amount| estimate_fee(db_path, NET, account, &to, amount, None);
            assert_eq!(fee(max.amount_zatoshi).unwrap(), max.fee_zatoshi);
            let short = fee(max.amount_zatoshi + 1).unwrap_err().to_string();
            assert!(short.contains("Insufficient"), "{short}");

            let send = |amount| propose_send(db_path, NET, account, "send", &to, amount, None);
            let short = send(max.amount_zatoshi + 1).err().unwrap().to_string();
            assert!(short.contains("Insufficient"), "{short}");
            let sent = send(max.amount_zatoshi).unwrap();
            assert!(!sent.needs_sapling_params);
            discard_proposal(sent.proposal_id, "send").unwrap();
        }

        // A deposit that carries a refund address asks for Ironwood funds.
        let deposit = |amount| {
            estimate_fee_with_swap_refund(db_path, NET, account, &transparent_address(), amount)
        };
        if keystone {
            assert_eq!(
                deposit(MOVED / 2).unwrap_err(),
                "This account cannot use private swap addresses"
            );
            continue;
        }
        deposit(MOVED / 2).unwrap();
        let short = deposit(MOVED).unwrap_err();
        assert!(short.contains("needs Ironwood funds"), "{short}");
    }
}

#[test]
fn gift_cards_leave_sapling_out() {
    for keystone in [false, true] {
        let wallet = partly_moved(keystone);
        let (db_path, account) = (&wallet.db_path, &wallet.account);
        let cards = |amount| [(shielded_address(1), amount), (shielded_address(2), amount)];

        let short = estimate_payment_link_batch_fee(db_path, NET, account, &cards(MOVED / 2))
            .unwrap_err()
            .to_string();
        assert!(short.contains("Insufficient"), "{short}");

        let fits = cards(MOVED / 2 - 10_000);
        let fee = estimate_payment_link_batch_fee(db_path, NET, account, &fits).unwrap();
        let funded = propose_payment_link_batch(db_path, NET, account, "cards", &fits).unwrap();
        assert_eq!(funded.fee_zatoshi, fee);
        assert!(!funded.needs_sapling_params);
    }

    // A card without a funding record is claimed like an ordinary send.
    let card = partly_moved(false);
    let max = estimate_send_max_for_purpose(
        &card.db_path,
        NET,
        &card.account,
        &shielded_address(1),
        None,
        SendPurpose::PaymentLinkClaim,
    )
    .unwrap();
    assert_eq!(max.amount_zatoshi + max.fee_zatoshi, MOVED);
}

/// A payment to a transparent address comes from the vault once no other
/// spendable shielded funds are left, whatever Sapling still holds.
#[cfg(feature = "bonsai-regtest")]
#[test]
fn sapling_funds_do_not_keep_a_payment_out_of_the_vault() {
    let wallet = wallet(&[5_000_000], &[], false);
    let to = transparent_address();
    let routed = || {
        crate::wallet::sync::bonsai::should_route(&wallet.db_path, NET, &wallet.account, &to)
            .unwrap()
    };
    assert!(!routed());

    let conn = rusqlite::Connection::open(&wallet.db_path).unwrap();
    conn.execute_batch(
        "PRAGMA foreign_keys = OFF;
         INSERT INTO pq_transparent_transactions(txid,mined_height,raw)
             VALUES (zeroblob(32),20,x'00');
         INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat)
             SELECT zeroblob(32),0,id,0,0,1000 FROM accounts;",
    )
    .unwrap();
    assert!(routed());
}
