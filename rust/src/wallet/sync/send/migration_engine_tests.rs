//! The scheduled migration engine over a real wallet database.
//!
//! The wallet holds notes of every shielded pool from one transaction, so
//! output 0 of each pool shares a txid and an index with the others.

use incrementalmerkletree::frontier::Frontier;
use rusqlite::Connection;
use sapling_crypto::{
    note_encryption::{sapling_note_encryption, SaplingDomain},
    Rseed,
};
use zcash_client_backend::{
    data_api::{
        chain::{scan_cached_blocks, BlockSource, ChainState},
        AccountBirthday, AccountPurpose, WalletWrite, Zip32Derivation,
    },
    proto::{
        compact_formats::{
            ChainMetadata, CompactBlock, CompactOrchardAction, CompactSaplingOutput, CompactTx,
        },
        service::TreeState,
    },
};
use zcash_client_sqlite::wallet::init::init_wallet_db;
use zcash_note_encryption::Domain;
use zcash_primitives::transaction::Transaction;
use zcash_protocol::consensus::BranchId;

use super::super::{
    pool_migration::one_step::{
        get_pool_migration_plan, propose_pool_migration_batch, PoolMigrationBatch,
        PoolMigrationBatchProposal,
    },
    PROPOSAL_STORE,
};
use super::*;
use crate::wallet::keys::HardwareSignerKind;

const NET: WalletNetwork = WalletNetwork::Regtest;
const SEED: [u8; 32] = [0x5A; 32];
const TIP: u32 = 15;
const PASSWORD: &[u8] = b"correct horse battery staple";
const SALT: &str = "AQIDBAUGBwgJCgsMDQ4PEA==";
/// Three actions at the pre-NU7 marginal fee.
const CHILD_FEE: u64 = 15_000;
const ZEC: u64 = 100_000_000;
/// The transaction every note of the test wallet comes from.
/// Reads differently in each byte order, so mixing them up loses the locks.
const FUNDING_TXID: [u8; 32] = {
    let mut txid = [0xC7; 32];
    txid[0] = 0x01;
    txid
};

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
    last_block: (u32, [u8; 32]),
    sapling_tree: Frontier<sapling_crypto::Node, { sapling_crypto::NOTE_COMMITMENT_TREE_DEPTH }>,
    orchard_tree: OrchardFrontier,
    ironwood_tree: OrchardFrontier,
}

type OrchardFrontier = Frontier<orchard::tree::MerkleHashOrchard, 32>;

#[derive(Default)]
struct Funds<'a> {
    sapling: &'a [u64],
    orchard: &'a [u64],
    ironwood: &'a [u64],
    signer: Option<HardwareSignerKind>,
}

fn usk() -> UnifiedSpendingKey {
    UnifiedSpendingKey::from_seed(&NET, &SEED, zip32::AccountId::ZERO).unwrap()
}

fn orchard_fvk() -> orchard::keys::FullViewingKey {
    orchard::keys::FullViewingKey::from(usk().orchard())
}

fn funding_txid_hex() -> String {
    TxId::from_bytes(FUNDING_TXID).to_string()
}

fn orchard_shaped_note(
    index: usize,
    value: u64,
    version: orchard::note::NoteVersion,
) -> orchard::Note {
    let mut rho = [0u8; 32];
    rho[..4].copy_from_slice(&(index as u32 + 1).to_le_bytes());
    rho[4] = match version {
        orchard::note::NoteVersion::V2 => 0x22,
        orchard::note::NoteVersion::V3 => 0x33,
    };
    let rho = orchard::note::Rho::from_bytes(&rho).unwrap();
    let rseed = (0u8..=255)
        .find_map(|b| orchard::note::RandomSeed::from_bytes([b; 32], &rho).into_option())
        .unwrap();
    orchard::Note::from_parts(
        orchard_fvk().address_at(0u32, orchard::keys::Scope::External),
        orchard::value::NoteValue::from_raw(value),
        rho,
        rseed,
        version,
    )
    .unwrap()
}

fn orchard_shaped_actions(
    values: &[u64],
    version: orchard::note::NoteVersion,
) -> Vec<CompactOrchardAction> {
    use orchard::note_encryption::{OrchardDomain, OrchardNoteEncryption};

    values
        .iter()
        .enumerate()
        .map(|(index, value)| {
            let note = orchard_shaped_note(index, *value, version);
            let encryption = OrchardNoteEncryption::new(None, note, [0u8; 512]);
            CompactOrchardAction {
                nullifier: note.rho().to_bytes().to_vec(),
                cmx: orchard::note::ExtractedNoteCommitment::from(note.commitment())
                    .to_bytes()
                    .to_vec(),
                ephemeral_key: OrchardDomain::epk_bytes(encryption.epk()).0.to_vec(),
                ciphertext: encryption.encrypt_note_plaintext()[..52].to_vec(),
            }
        })
        .collect()
}

fn sapling_outputs(values: &[u64]) -> Vec<CompactSaplingOutput> {
    let to = usk()
        .to_unified_full_viewing_key()
        .sapling()
        .unwrap()
        .default_address()
        .1;
    values
        .iter()
        .enumerate()
        .map(|(index, value)| {
            let mut rseed = [7u8; 32];
            rseed[..8].copy_from_slice(&(index as u64).to_le_bytes());
            let note = sapling_crypto::Note::from_parts(
                to,
                sapling_crypto::value::NoteValue::from_raw(*value),
                Rseed::AfterZip212(rseed),
            );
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
        })
        .collect()
}

/// A wallet synced to [`TIP`] whose notes were mined at height 10, with NU6.3
/// active and NU7 unscheduled.
fn wallet(funds: Funds<'_>) -> Wallet {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();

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
    let account = match funds.signer {
        None => {
            init_wallet_db(&mut db, Some(SecretVec::new(SEED.to_vec()))).unwrap();
            db.create_account("Software", &SecretVec::new(SEED.to_vec()), &birthday, None)
                .unwrap()
                .0
        }
        Some(signer) => {
            init_wallet_db(&mut db, None).unwrap();
            let account = db.import_account_ufvk(
                "Hardware",
                &usk().to_unified_full_viewing_key(),
                &birthday,
                AccountPurpose::Spending {
                    derivation: Some(Zip32Derivation::new(
                        zip32::fingerprint::SeedFingerprint::from_seed(&SEED).unwrap(),
                        zip32::AccountId::ZERO,
                    )),
                },
                Some(match signer {
                    HardwareSignerKind::Keystone => crate::wallet::keys::KEY_SOURCE_KEYSTONE,
                    HardwareSignerKind::Ledger => crate::wallet::keys::KEY_SOURCE_LEDGER,
                    HardwareSignerKind::Vault => crate::wallet::keys::KEY_SOURCE_VAULT,
                    HardwareSignerKind::Unavailable => panic!("unsupported test account"),
                }),
            );
            zcash_client_backend::data_api::Account::id(&account.unwrap())
        }
    };

    let funding = CompactTx {
        txid: FUNDING_TXID.to_vec(),
        outputs: sapling_outputs(funds.sapling),
        actions: orchard_shaped_actions(funds.orchard, orchard::note::NoteVersion::V2),
        ironwood_actions: orchard_shaped_actions(funds.ironwood, orchard::note::NoteVersion::V3),
        ..Default::default()
    };
    drop(db);
    let mut wallet = Wallet {
        _dir: dir,
        db_path,
        account: account.expose_uuid().to_string(),
        last_block: (9, [9; 32]),
        sapling_tree: Frontier::empty(),
        orchard_tree: Frontier::empty(),
        ironwood_tree: Frontier::empty(),
    };
    wallet.scan(TIP - 9, &[funding]);
    wallet
}

impl Wallet {
    fn conn(&self) -> Connection {
        Connection::open(&self.db_path).unwrap()
    }

    /// Scans the next `count` blocks, with `txs` in the first of them.
    fn scan(&mut self, count: u32, txs: &[CompactTx]) {
        let (last_height, last_hash) = self.last_block;
        let from = last_height + 1;
        let tip = last_height + count;
        let prior = ChainState::new(
            last_height.into(),
            BlockHash(last_hash),
            self.sapling_tree.clone(),
            self.orchard_tree.clone(),
            self.ironwood_tree.clone(),
        );
        for tx in txs {
            for output in &tx.outputs {
                self.sapling_tree
                    .append(sapling_crypto::Node::from_cmu(&output.cmu().unwrap()));
            }
            for (tree, actions) in [
                (&mut self.orchard_tree, &tx.actions),
                (&mut self.ironwood_tree, &tx.ironwood_actions),
            ] {
                for action in actions {
                    tree.append(orchard::tree::MerkleHashOrchard::from_cmx(
                        &action.cmx().unwrap(),
                    ));
                }
            }
        }
        let blocks = (from..=tip)
            .map(|height| {
                let mut hash = [0u8; 32];
                hash[..4].copy_from_slice(&height.to_le_bytes());
                let block = CompactBlock {
                    height: height.into(),
                    hash: hash.to_vec(),
                    prev_hash: self.last_block.1.to_vec(),
                    time: 1_700_000_000 + height * 75,
                    vtx: if height == from { txs.to_vec() } else { vec![] },
                    chain_metadata: Some(ChainMetadata {
                        sapling_commitment_tree_size: self.sapling_tree.tree_size() as u32,
                        orchard_commitment_tree_size: self.orchard_tree.tree_size() as u32,
                        ironwood_commitment_tree_size: self.ironwood_tree.tree_size() as u32,
                    }),
                    ..Default::default()
                };
                self.last_block = (height, hash);
                block
            })
            .collect();
        let mut db = open_wallet_db(&self.db_path, NET).unwrap();
        db.update_chain_tip(tip.into()).unwrap();
        scan_cached_blocks(
            &NET,
            &Blocks(blocks),
            &mut db,
            from.into(),
            &prior,
            count as usize,
        )
        .unwrap();
    }

    /// Mines `raw_txs` in the next block, buries them to trusted depth and
    /// runs the migration's part of finishing a sync.
    fn mine(&mut self, raw_txs: &[Vec<u8>]) {
        let txs = raw_txs
            .iter()
            .enumerate()
            .map(|(index, raw_tx)| CompactTx {
                index: index as u64,
                ..compact(raw_tx)
            })
            .collect::<Vec<_>>();
        self.scan(scheduled::denomination_confirmations_required(), &txs);
        scheduled::reconcile_wallet_locks_after_sync(&self.db_path, NET).unwrap();
        let mut db = open_wallet_db(&self.db_path, NET).unwrap();
        retain_prepared_note_anchor_checkpoints_after_scan(&self.db_path, NET, &mut db).unwrap();
    }

    fn status(&self) -> scheduled::MigrationStatus {
        let balance = super::super::get_wallet_balance(&self.db_path, NET, &self.account).unwrap();
        scheduled::migration_status(
            &self.db_path,
            NET,
            &self.account,
            balance.orchard,
            balance.orchard_pending,
            balance.ironwood,
            balance.ironwood_pending,
        )
        .unwrap()
    }

    fn finalize(&self, run_id: &str) -> usize {
        finalize_presigned_migration_children(
            &self.db_path,
            NET,
            &self.account,
            run_id,
            PASSWORD,
            SALT,
            MigrationBroadcastPolicy::FOREGROUND,
        )
        .unwrap()
    }

    /// Carries a run from its split to its last confirmation, answering for
    /// the network. Returns the raw transactions of its parts.
    fn finish_run(&mut self, run_id: &str) -> Vec<Vec<u8>> {
        assert_eq!(
            self.status().phase,
            scheduled::PHASE_WAITING_DENOM_CONFIRMATIONS
        );
        let split = {
            let conn = self.conn();
            let [stage] = scheduled::pending_raw_denomination_stages(&conn, run_id, PASSWORD, SALT)
                .unwrap()
                .try_into()
                .unwrap();
            decrypt_and_store_migration_tx(&self.db_path, NET, &stage.raw_tx).unwrap();
            scheduled::mark_denomination_stage_broadcasted(&conn, run_id, &stage.expected_txid_hex)
                .unwrap();
            assert_eq!(
                scheduled::observable_denomination_transaction_ids(
                    &self.db_path,
                    &self.account,
                    NET,
                    run_id
                )
                .unwrap(),
                [stage.expected_txid_hex]
            );
            stage.raw_tx
        };
        self.mine(&[split]);

        let status = self.status();
        assert_eq!(status.phase, scheduled::PHASE_READY_TO_MIGRATE);
        assert_eq!(status.active_run_id.as_deref(), Some(run_id));
        let part_count = status.total_count as usize;
        assert_eq!(
            orchard_migration_proof_readiness(&self.db_path, NET, &self.account, &status),
            Ok(Some(true))
        );
        assert_eq!(
            orchard_migration_proof_readiness_read_only(&self.db_path, NET, &self.account, run_id),
            Ok(true)
        );
        assert_eq!(self.finalize(run_id), part_count);
        let parts = self.scheduled(run_id);
        assert_eq!(parts.len(), part_count);
        for raw_tx in &parts {
            decrypt_and_store_migration_tx(&self.db_path, NET, raw_tx).unwrap();
            let txid = Transaction::read(&raw_tx[..], BranchId::Nu6_3)
                .unwrap()
                .txid()
                .to_string();
            scheduled::mark_pending_broadcasted(&self.db_path, run_id, &txid).unwrap();
        }
        assert_eq!(
            self.status().phase,
            scheduled::PHASE_WAITING_MIGRATION_CONFIRMATIONS
        );
        self.mine(&parts);
        assert_eq!(
            scheduled::run_phase(&self.db_path, run_id).unwrap(),
            scheduled::PHASE_COMPLETE
        );
        parts
    }

    /// Plans, builds and signs a software run the way starting one does.
    fn prepare_run(
        &self,
    ) -> (
        Vec<scheduled::MigrationScheduleEntry>,
        PreparedSoftwareMigrationRun,
    ) {
        let plan = get_orchard_migration_private_plan(
            &self.db_path,
            NET,
            &self.account,
            scheduled::PreparationTimingPolicy::Immediate,
        )
        .unwrap()
        .unwrap();
        let prepared = with_wallet_db_write_lock("test.prepare_run", || {
            prepare_software_migration_run(
                &self.db_path,
                NET,
                &self.account,
                SecretVec::new(SEED.to_vec()),
                &plan.scheduled_transfers,
                Some(&plan.target_values_zatoshi),
                scheduled::PreparationTimingPolicy::Immediate,
                scheduled::configured_timing_policy(NET),
            )
        })
        .unwrap()
        .unwrap();
        (plan.scheduled_transfers, prepared)
    }

    fn start_run(&self) -> String {
        let (schedule, prepared) = self.prepare_run();
        scheduled::create_run_with_staged_denominations_and_signed_children(
            &self.db_path,
            &self.account,
            NET,
            &prepared.plan,
            &prepared.prepared_refs,
            prepared.signed_children,
            prepared.denomination_stages,
            Some(&schedule),
            scheduled::PreparationTimingPolicy::Immediate,
            PASSWORD,
            SALT,
        )
        .unwrap()
    }

    /// A run over `crossing` that moves output 0 of the funding transaction,
    /// worth `value`, as it is.
    fn start_unprepared_run(&self, crossing: PoolCrossing, value: u64) -> String {
        scheduled::create_run(
            crossing,
            &self.db_path,
            &self.account,
            NET,
            &scheduled::DenominationPlan {
                migration_outputs: vec![100_000],
                orchard_change: None,
                split_fee_zatoshi: 0,
                migration_fee_zatoshi: CHILD_FEE,
                total_input_zatoshi: value,
                total_migratable_zatoshi: 100_000,
            },
            &[scheduled::PreparedOrchardNoteRef {
                txid_hex: funding_txid_hex(),
                output_index: 0,
                value_zatoshi: value,
                note_version: 2,
                nullifier_hex: None,
            }],
            Vec::new(),
            Vec::new(),
            None,
            scheduled::PreparationTimingPolicy::Immediate,
            PASSWORD,
            SALT,
        )
        .unwrap()
    }

    /// The run's proved transactions that wait for their height, as the iOS
    /// outbox receives them.
    fn scheduled(&self, run_id: &str) -> Vec<Vec<u8>> {
        let batch = scheduled::export_scheduled_migration_outbox(
            &self.db_path,
            &self.account,
            NET,
            PASSWORD,
            SALT,
        )
        .unwrap()
        .unwrap();
        assert_eq!(batch.run_id, run_id);
        batch.items.into_iter().map(|item| item.raw_tx).collect()
    }

    /// `(output index, owner, expiry)` of the locked notes of a pool.
    fn locks(&self, pool: ShieldedPool) -> Vec<(u32, String, u32)> {
        let (table, index) = match pool {
            ShieldedPool::Sapling => ("sapling_received_notes", "output_index"),
            ShieldedPool::Orchard => ("orchard_received_notes", "action_index"),
            ShieldedPool::Ironwood => ("ironwood_received_notes", "action_index"),
        };
        self.conn()
            .prepare(&format!(
                "SELECT {index}, lower(hex(lock_owner)), lock_expiry_height FROM {table}
                 WHERE lock_owner IS NOT NULL ORDER BY {index}"
            ))
            .unwrap()
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap()
    }
}

/// A transaction as a block carries it.
fn compact(raw_tx: &[u8]) -> CompactTx {
    let tx = Transaction::read(raw_tx, BranchId::Nu6_3).unwrap();
    let actions = |bundle: Option<&orchard::Bundle<_, _>>| {
        let actions = bundle.map(|bundle| {
            let _: &zcash_protocol::value::ZatBalance = bundle.value_balance();
            let _: &orchard::bundle::Authorized = bundle.authorization();
            bundle.actions().iter().map(Into::into).collect()
        });
        actions.unwrap_or_default()
    };
    CompactTx {
        txid: tx.txid().as_ref().to_vec(),
        actions: actions(tx.orchard_bundle()),
        ironwood_actions: actions(tx.ironwood_bundle()),
        ..Default::default()
    }
}

/// Everything a chain observer or the fee rules can tell about a migration
/// transaction, except the bytes that are random in every build.
#[derive(Debug, PartialEq, Eq)]
struct Shape {
    version: TxVersion,
    branch: BranchId,
    expiry_height: u32,
    sapling: bool,
    transparent: bool,
    orchard_actions: usize,
    ironwood_actions: usize,
    /// Net value leaving each pool.
    orchard_balance: i64,
    ironwood_balance: i64,
    /// Values paid to the account's internal address, in action order.
    orchard_to_self: Vec<u64>,
    ironwood_to_self: Vec<u64>,
    /// Which of the wallet's Orchard notes it spends.
    spends: Vec<usize>,
}

fn shape(raw_tx: &[u8], notes: &[u64]) -> Shape {
    let tx = Transaction::read(raw_tx, BranchId::Nu6_3).unwrap();
    let internal = orchard_fvk().to_ivk(orchard::keys::Scope::Internal);
    let recipient = orchard_fvk().address_at(0u32, orchard::keys::Scope::Internal);
    let mut spends = Vec::new();
    let mut side = |bundle: Option<&orchard::Bundle<_, _>>| -> (usize, i64, Vec<u64>) {
        let Some(bundle) = bundle else {
            return (0, 0, Vec::new());
        };
        let _: &orchard::bundle::Authorized = bundle.authorization();
        let mut to_self = Vec::new();
        for (index, action) in bundle.actions().iter().enumerate() {
            spends.extend((0..notes.len()).filter(|note| {
                orchard_shaped_note(*note, notes[*note], orchard::note::NoteVersion::V2)
                    .nullifier(&orchard_fvk())
                    == *action.nullifier()
            }));
            if let Some((note, address, _)) = bundle.decrypt_output_with_key(index, &internal) {
                assert_eq!(address, recipient);
                if note.value().inner() > 0 {
                    to_self.push(note.value().inner());
                }
            }
        }
        to_self.sort_unstable();
        let balance: &zcash_protocol::value::ZatBalance = bundle.value_balance();
        (bundle.actions().len(), i64::from(*balance), to_self)
    };
    let (orchard_actions, orchard_balance, orchard_to_self) = side(tx.orchard_bundle());
    let (ironwood_actions, ironwood_balance, ironwood_to_self) = side(tx.ironwood_bundle());
    spends.sort_unstable();
    Shape {
        version: tx.version(),
        branch: tx.consensus_branch_id(),
        expiry_height: tx.expiry_height().into(),
        sapling: tx.sapling_bundle().is_some(),
        transparent: tx.transparent_bundle().is_some(),
        orchard_actions,
        ironwood_actions,
        orchard_balance,
        ironwood_balance,
        orchard_to_self,
        ironwood_to_self,
        spends,
    }
}

/// One Orchard note in, one Ironwood note out.
fn child_shape(note: usize, value: u64, expiry_height: u32) -> Shape {
    Shape {
        version: TxVersion::V6,
        branch: BranchId::Nu6_3,
        expiry_height,
        sapling: false,
        transparent: false,
        orchard_actions: 2,
        ironwood_actions: 1,
        orchard_balance: (value + CHILD_FEE) as i64,
        ironwood_balance: -(value as i64),
        orchard_to_self: vec![],
        ironwood_to_self: vec![value],
        spends: vec![note],
    }
}

/// Signs, proves and extracts a part the way rebuilding an expired one does.
fn finish(base_pczt: &[u8], spend_indices: &[usize]) -> Vec<u8> {
    let signed = sign_orchard_migration_pczt_with_usk(base_pczt, spend_indices, &usk()).unwrap();
    let sigs =
        super::super::pczt::extract_required_compact_sigs_from_signed_pczt(base_pczt, &signed)
            .unwrap();
    let proofed = super::super::pczt::add_proofs_to_pczt(base_pczt, None, None).unwrap();
    super::super::pczt::apply_sigs_and_extract(&proofed, &sigs, None, None)
        .unwrap()
        .raw_tx
}

/// The parts, fees and heights below were recorded from the engine before it
/// knew about crossings.
#[test]
fn an_orchard_run_with_preparation_keeps_its_transactions() {
    let notes = [ZEC + CHILD_FEE, 230_000_000];
    let wallet = wallet(Funds {
        sapling: &[70_000],
        orchard: &notes,
        ironwood: &[90_000],
        ..Default::default()
    });
    let (schedule, prepared) = wallet.prepare_run();

    let values = [
        200_000_000,
        100_000_000,
        20_000_000,
        5_000_000,
        2_000_000,
        2_000_000,
    ];
    assert_eq!(prepared.plan.migration_outputs, values);
    assert_eq!(prepared.plan.orchard_change, Some(845_000));
    assert_eq!(prepared.fee_zatoshi, 80_000);
    assert_eq!(prepared.total_migratable_zatoshi, 329_000_000);
    assert_eq!(
        prepared
            .prepared_refs
            .iter()
            .map(|note| (note.value_zatoshi, note.note_version))
            .collect::<Vec<_>>(),
        values.map(|value| (value + CHILD_FEE, 2)),
    );

    // The note that already fits a part skips the split.
    let [stage] = prepared.denomination_stages.as_slice() else {
        panic!("one split expected");
    };
    assert_eq!((stage.target_height, stage.scheduled_height), (16, 15));
    assert_eq!((stage.expiry_height, stage.fee_zatoshi), (69_120, 80_000));
    assert_eq!(
        stage
            .inputs
            .iter()
            .map(|input| (input.txid_hex.clone(), input.output_index))
            .collect::<Vec<_>>(),
        [(funding_txid_hex(), 1)],
    );
    assert_eq!(
        shape(stage.raw_tx.as_ref().unwrap(), &notes),
        Shape {
            version: TxVersion::V6,
            branch: BranchId::Nu6_3,
            expiry_height: 69_120,
            sapling: false,
            transparent: false,
            orchard_actions: 16,
            ironwood_actions: 0,
            orchard_balance: 80_000,
            ironwood_balance: 0,
            orchard_to_self: vec![
                845_000,
                2_015_000,
                2_015_000,
                5_015_000,
                20_015_000,
                200_015_000
            ],
            ironwood_to_self: vec![],
            spends: vec![1],
        }
    );

    assert_eq!(prepared.signed_children.len(), values.len());
    for (index, child) in prepared.signed_children.iter().enumerate() {
        let offset = scheduled::schedule_block_offset_for_part(
            &schedule,
            &values,
            index as u32,
            values[index],
        )
        .unwrap();
        assert_eq!(child.message_id, format!("migration-{}", index + 1));
        assert_eq!(child.child_index, index as u32);
        assert_eq!(
            (child.target_height, child.scheduled_height),
            (16, 15 + offset)
        );
        assert_eq!(child.expiry_height, 69_120);
        assert_eq!(
            (child.value_zatoshi, child.fee_zatoshi),
            (values[index], CHILD_FEE)
        );
        assert_eq!(child.anchor_boundary_height, None);
        assert_eq!(child.sigs.len(), 1);
        assert_eq!(child.selected_note.value_zatoshi, values[index] + CHILD_FEE);
    }
}

#[test]
fn an_orchard_note_that_fits_a_part_is_locked_and_moved_directly() {
    use sha2::{Digest, Sha256};

    let notes = [ZEC + CHILD_FEE];
    let wallet = wallet(Funds {
        sapling: &[70_000],
        orchard: &notes,
        ironwood: &[90_000],
        ..Default::default()
    });
    let run_id = wallet.start_run();
    assert_eq!(
        scheduled::run_phase(&wallet.db_path, &run_id).unwrap(),
        scheduled::PHASE_READY_TO_MIGRATE
    );
    // The owner an earlier build locked with must keep releasing its locks.
    let mut owner = Sha256::new();
    owner.update(b"vizor-ironwood-migration-lock-v1");
    owner.update(run_id.as_bytes());
    assert_eq!(
        wallet.locks(ShieldedPool::Orchard),
        [(0, hex::encode(owner.finalize()), u32::MAX)]
    );
    assert_eq!(wallet.locks(ShieldedPool::Sapling), []);
    assert_eq!(wallet.locks(ShieldedPool::Ironwood), []);

    let finalized = finalize_presigned_migration_children(
        &wallet.db_path,
        NET,
        &wallet.account,
        &run_id,
        PASSWORD,
        SALT,
        MigrationBroadcastPolicy::FOREGROUND,
    )
    .unwrap();
    assert_eq!(finalized, 1);
    let [raw_tx] = wallet.scheduled(&run_id).try_into().unwrap();
    assert_eq!(shape(&raw_tx, &notes), child_shape(0, ZEC, 69_120));
}

#[test]
fn a_rebuilt_orchard_part_keeps_its_transaction() {
    let notes = [ZEC + CHILD_FEE];
    let wallet = wallet(Funds {
        orchard: &notes,
        ..Default::default()
    });
    let run_id = wallet.start_run();
    let [note] = scheduled::prepared_notes_for_run(&wallet.db_path, &run_id)
        .unwrap()
        .try_into()
        .unwrap();
    for allow_replacing_local_spend in [true, false] {
        let created = create_orchard_to_ironwood_pczt_from_note(
            &wallet.db_path,
            NET,
            &wallet.account,
            &run_id,
            &note,
            1,
            7,
            Some(69_120),
            scheduled::configured_timing_policy(NET),
            allow_replacing_local_spend,
        )
        .unwrap()
        .unwrap();
        assert_eq!((created.part_index, created.target_height), (0, 16));
        assert_eq!(created.scheduled_height, 69_127);
        assert_eq!(
            (created.migrated_zatoshi, created.fee_zatoshi),
            (ZEC, CHILD_FEE)
        );
        assert!(created.anchor_boundary_height.is_some());
        let raw_tx = finish(&created.base_pczt, &created.orchard_spend_action_indices);
        // The expiry follows the redrawn height into the next bucket.
        assert_eq!(created.expiry_height, 138_240);
        assert_eq!(shape(&raw_tx, &notes), child_shape(0, ZEC, 138_240));
    }
}

const ONE_STEP: PoolCrossing = PoolCrossing::OrchardToIronwood;

impl Wallet {
    fn one_step_plan(&self) -> Vec<PoolMigrationBatch> {
        get_pool_migration_plan(&self.db_path, NET, &self.account, ONE_STEP).unwrap()
    }

    fn propose_one_step(
        &self,
        batch: &PoolMigrationBatch,
    ) -> Result<PoolMigrationBatchProposal, String> {
        propose_pool_migration_batch(
            &self.db_path,
            NET,
            &self.account,
            ONE_STEP,
            "flow",
            batch.input_zatoshi,
            batch.fee_zatoshi,
        )
    }

    /// The signing request a hardware account gets for a stored proposal.
    fn pczt(&self, proposal_id: u64) -> Vec<u8> {
        let stored = PROPOSAL_STORE
            .lock()
            .unwrap()
            .proposals
            .remove(&proposal_id)
            .unwrap();
        let mut db = open_wallet_db(&self.db_path, NET).unwrap();
        wallet::create_pczt_from_proposal::<_, _, Infallible, _, Infallible, _>(
            &mut db,
            &NET,
            stored.account_id,
            OvkPolicy::Sender,
            &stored
                .proposal
                .with_proposed_version(stored.proposed_tx_version),
            Some(BlockHeight::from_u32(TIP + 41)),
            BundlePadding::DEFAULT,
        )
        .unwrap()
        .serialize()
        .unwrap()
    }
}

/// What changed when this move became an ordinary proposal: the Ironwood
/// output is padded to two actions, which adds a marginal fee, and the
/// transaction expires as a payment does.
#[test]
fn a_one_step_orchard_move_spends_every_note_in_one_transaction() {
    let notes = [ZEC, 40_000, 30_000];
    let wallet = wallet(Funds {
        sapling: &[70_000],
        orchard: &notes,
        ironwood: &[90_000],
        ..Default::default()
    });
    let plan = wallet.one_step_plan();
    assert_eq!(
        plan,
        [PoolMigrationBatch {
            input_zatoshi: 100_070_000,
            fee_zatoshi: 25_000,
            note_count: 3,
            public_zatoshi: 100_070_000,
            needs_note_recovery: false,
        }]
    );
    let proposed = wallet.propose_one_step(&plan[0]).unwrap();
    assert!(!proposed.needs_sapling_params);
    assert_eq!(proposed.remaining_batches, 0);
    let locked = |pool| -> Vec<u32> {
        let locks = wallet.locks(pool);
        locks.into_iter().map(|lock| lock.0).collect()
    };
    assert_eq!(locked(ShieldedPool::Orchard), [0, 1, 2]);
    assert!(locked(ShieldedPool::Ironwood).is_empty());
    assert!(locked(ShieldedPool::Sapling).is_empty());

    let pczt = wallet.pczt(proposed.proposal_id);
    let spends = pczt::Pczt::parse(&pczt)
        .unwrap()
        .orchard()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| index)
        .collect::<Vec<_>>();
    assert_eq!(
        shape(&finish(&pczt, &spends), &notes),
        Shape {
            orchard_actions: 3,
            ironwood_actions: 2,
            orchard_balance: 100_070_000,
            ironwood_balance: -100_045_000,
            ironwood_to_self: vec![100_045_000],
            spends: vec![0, 1, 2],
            ..child_shape(0, 0, TIP + 41)
        }
    );
}

fn small_note_wallet(notes: &[u64], signer: Option<HardwareSignerKind>) -> Wallet {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    crate::wallet::network::configure_regtest_nu7_activation_height(3).unwrap();
    #[cfg(feature = "bonsai-regtest")]
    crate::wallet::network::configure_bonsai(4, 4).unwrap();
    wallet(Funds {
        orchard: notes,
        signer,
        ..Default::default()
    })
}

#[test]
fn one_step_orchard_recovers_small_inputs_without_changing_the_balance() {
    let wallet = small_note_wallet(&[4_000, 10_000, 5_000, 5_001, 1_001], None);
    let balance = super::super::get_wallet_balance(&wallet.db_path, NET, &wallet.account).unwrap();
    assert_eq!(balance.orchard, 15_001);
    let plan = wallet.one_step_plan();
    assert_eq!(
        plan,
        [PoolMigrationBatch {
            input_zatoshi: 25_002,
            fee_zatoshi: 7_000,
            note_count: 5,
            public_zatoshi: 25_002,
            needs_note_recovery: false,
        }]
    );
    let proposal = wallet.propose_one_step(&plan[0]).unwrap();
    assert_eq!(wallet.locks(ShieldedPool::Orchard).len(), 5);
    assert!(wallet.one_step_plan().is_empty());
    super::super::discard_proposal(proposal.proposal_id, "flow").unwrap();
    assert_eq!(wallet.one_step_plan(), plan);

    let small_only = small_note_wallet(&[4_000, 4_000], None);
    assert_eq!(small_only.status().phase, "no_orchard_funds");
}

#[test]
fn one_step_orchard_rechecks_small_notes_at_the_current_tip() {
    let mut wallet = small_note_wallet(&[10_000], None);
    let original = wallet.one_step_plan();
    // The small receipt shares the 10 ZEC transfer's four-confirmation tier.
    // Skip action zero to give the new notes distinct nullifiers from funding.
    let version = orchard::note::NoteVersion::V2;
    let receipt = CompactTx {
        txid: vec![71; 32],
        actions: orchard_shaped_actions(&[0, 10 * ZEC, 4_000], version).split_off(1),
        ..Default::default()
    };
    wallet.scan(1, &[receipt]);
    assert_eq!(wallet.one_step_plan(), original);
    wallet.scan(2, &[]);
    assert_eq!(wallet.one_step_plan(), original);
    wallet.scan(1, &[]);
    let review = wallet.one_step_plan();
    assert_eq!(review[0].input_zatoshi, 10 * ZEC + 14_000);

    // A spend mined above the anchor is still present in the historical
    // snapshot. The live check must reject the stale approval.
    let small = orchard_shaped_note(2, 4_000, version);
    let mut spend = orchard_shaped_actions(&[0], version).pop().unwrap();
    spend.nullifier = small.nullifier(&orchard_fvk()).to_bytes().to_vec();
    wallet.scan(
        1,
        &[CompactTx {
            txid: vec![72; 32],
            actions: vec![spend],
            ..Default::default()
        }],
    );
    assert_eq!(wallet.one_step_plan()[0].input_zatoshi, 10 * ZEC + 10_000);
    assert_eq!(
        wallet.propose_one_step(&review[0]).err().unwrap(),
        super::super::pool_migration::one_step::PLAN_CHANGED
    );
    assert!(wallet.locks(ShieldedPool::Orchard).is_empty());
}

#[test]
fn one_step_orchard_skips_a_small_note_without_a_witness_at_the_anchor() {
    let wallet = small_note_wallet(&[10_000, 4_000], None);
    let plan = wallet.one_step_plan();
    assert_eq!(plan[0].note_count, 2);
    // Simulate a position beyond the last leaf of the retained checkpoint.
    wallet
        .conn()
        .execute(
            "UPDATE orchard_received_notes SET commitment_tree_position = 2 WHERE action_index = 1",
            [],
        )
        .unwrap();
    let available = wallet.one_step_plan();
    assert_eq!(available[0].input_zatoshi, 10_000);
    assert_eq!(
        wallet.propose_one_step(&plan[0]).err().unwrap(),
        super::super::pool_migration::one_step::PLAN_CHANGED
    );
}

#[test]
fn one_step_orchard_builds_device_requests_for_a_padded_remainder_after_a_full_batch() {
    for (signer, cap) in [
        (HardwareSignerKind::Keystone, 28),
        (HardwareSignerKind::Ledger, 30),
    ] {
        let mut notes = vec![100_000; cap];
        notes.extend([10_000, 500]);
        let wallet = small_note_wallet(&notes, Some(signer));
        let plan = wallet.one_step_plan();
        assert_eq!(plan.len(), 2);
        assert_eq!(plan[0].note_count, cap as u32);
        assert_eq!(
            plan[1],
            PoolMigrationBatch {
                input_zatoshi: 10_500,
                fee_zatoshi: 4_000,
                note_count: 2,
                public_zatoshi: 10_500,
                needs_note_recovery: false,
            }
        );
        let first = wallet.propose_one_step(&plan[0]).unwrap();
        assert_eq!(wallet.one_step_plan(), plan[1..]);
        let last = wallet.propose_one_step(&plan[1]).unwrap();
        assert_eq!(last.remaining_batches, 0);
        let pczt = wallet.pczt(last.proposal_id);
        if signer == HardwareSignerKind::Keystone {
            let request = super::super::pczt::prepare_pczt_for_keystone_batch(&pczt).unwrap();
            assert_eq!(request.expected_signature_count, 2);
        } else {
            let request = super::super::pczt::redact_pczt_for_signer(&pczt).unwrap();
            crate::wallet::ledger::build_pczt_signing_plan(
                &request,
                crate::wallet::ledger::LedgerAppSupport::NEWEST,
            )
            .unwrap();
        }
        super::super::discard_proposal(first.proposal_id, "flow").unwrap();
    }
}

/// As many notes go in one transaction as a send could spend, for each signer.
#[test]
fn a_one_step_orchard_move_is_split_only_by_the_limits_of_a_send() {
    let notes = [100_000; 70];
    let counts = |signer| {
        let wallet = wallet(Funds {
            orchard: &notes,
            signer,
            ..Default::default()
        });
        let plan = wallet.one_step_plan();
        let batch = wallet.propose_one_step(&plan[0]).unwrap();
        (
            plan.iter()
                .map(|batch| batch.note_count)
                .collect::<Vec<_>>(),
            wallet.pczt(batch.proposal_id),
        )
    };
    assert_eq!(counts(None).0, [62, 8]);

    let (keystone, pczt) = counts(Some(HardwareSignerKind::Keystone));
    assert_eq!(keystone, [28, 28, 14]);
    let request = super::super::pczt::prepare_pczt_for_keystone_batch(&pczt).unwrap();
    assert_eq!(request.expected_signature_count, 28);
    assert!(
        request.redacted_pczt.len()
            < crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_COMPACT_CBOR_BYTES
    );

    let (ledger, pczt) = counts(Some(HardwareSignerKind::Ledger));
    assert_eq!(ledger, [30, 30, 10]);
    let request = super::super::pczt::redact_pczt_for_signer(&pczt).unwrap();
    crate::wallet::ledger::build_pczt_signing_plan(
        &request,
        crate::wallet::ledger::LedgerAppSupport::NEWEST,
    )
    .unwrap();
}

#[test]
fn a_scheduled_run_keeps_its_pool_from_a_one_step_move() {
    let notes = [ZEC + CHILD_FEE, 230_000_000];
    let wallet = wallet(Funds {
        orchard: &notes,
        ..Default::default()
    });
    let [batch] = &wallet.one_step_plan()[..] else {
        panic!("one batch expected");
    };
    let batch = batch.clone();
    let run_id = wallet.start_run();

    assert_eq!(wallet.one_step_plan(), []);
    let refused = wallet.propose_one_step(&batch).err().unwrap();
    assert!(refused.contains("already in progress"), "{refused}");

    // Stopping the run gives its notes back, to be moved at once.
    scheduled::abandon_run(
        &wallet.db_path,
        &wallet.account,
        NET,
        &run_id,
        &Default::default(),
    )
    .unwrap();
    assert_eq!(wallet.one_step_plan(), [batch.clone()]);
    wallet.propose_one_step(&batch).unwrap();
}

/// Six parts, one of them a note that needed no split.
const RUN_NOTES: [u64; 2] = [ZEC + CHILD_FEE, 230_000_000];
const RUN_PARTS: [u64; 6] = [
    2_000_000,
    2_000_000,
    5_000_000,
    20_000_000,
    100_000_000,
    200_000_000,
];

fn assert_run_moved_scheduled_parts(wallet: &Wallet, parts: &[Vec<u8>]) {
    let mut moved = parts
        .iter()
        .map(|raw_tx| {
            let shape = shape(raw_tx, &RUN_NOTES);
            let [value] = shape.ironwood_to_self[..] else {
                panic!("one Ironwood note expected: {shape:?}");
            };
            assert_eq!(
                Shape {
                    spends: vec![],
                    ..child_shape(0, value, 69_120)
                },
                Shape {
                    spends: vec![],
                    ..shape
                }
            );
            value
        })
        .collect::<Vec<_>>();
    moved.sort_unstable();
    assert_eq!(moved, RUN_PARTS);
    assert_eq!(wallet.locks(ShieldedPool::Orchard), []);
    let balance = super::super::get_wallet_balance(&wallet.db_path, NET, &wallet.account).unwrap();
    assert_eq!(balance.orchard, 845_000);
    assert_eq!(balance.ironwood, 329_000_000);
    // Keep the completed receipt while Settings offers the remaining change.
    let status = wallet.status();
    assert_eq!(status.phase, scheduled::PHASE_COMPLETE);
    assert!(!status.target_values_zatoshi.is_empty());
    assert_eq!(status.active_run_id, None);
    assert_eq!(wallet.one_step_plan()[0].input_zatoshi, balance.orchard);
}

#[test]
fn an_orchard_run_goes_from_its_split_to_completion() {
    let mut wallet = wallet(Funds {
        orchard: &RUN_NOTES,
        ..Default::default()
    });
    let run_id = wallet.start_run();
    // The split's input and the note that skips it.
    let locked = |wallet: &Wallet| wallet.locks(ShieldedPool::Orchard).len();
    assert_eq!(locked(&wallet), 2);
    let parts = wallet.finish_run(&run_id);
    assert_run_moved_scheduled_parts(&wallet, &parts);
}

#[test]
fn a_run_an_older_build_started_goes_to_completion() {
    let mut wallet = wallet(Funds {
        orchard: &RUN_NOTES,
        ..Default::default()
    });
    let run_id = wallet.start_run();
    let locks = wallet.locks(ShieldedPool::Orchard);
    scheduled::crossing_tests::remove_crossings(&wallet.conn());

    // What the iOS task and a send ask before anything upgrades the wallet.
    assert_eq!(
        orchard_migration_proof_readiness_read_only(&wallet.db_path, NET, &wallet.account, &run_id),
        Ok(false)
    );
    assert_eq!(
        scheduled::migration_reserves_orchard_inputs(&wallet.db_path, &wallet.account, NET),
        Ok(true)
    );
    assert_eq!(wallet.locks(ShieldedPool::Orchard), locks);

    let parts = wallet.finish_run(&run_id);
    assert_run_moved_scheduled_parts(&wallet, &parts);
    assert_eq!(
        scheduled::run_crossing(&wallet.db_path, &run_id),
        Ok(PoolCrossing::OrchardToIronwood)
    );
}

/// Output 0 of each pool of the funding transaction is a different note, and a
/// run holds only the one in the pool it empties.
#[test]
fn a_run_holds_only_notes_of_its_source_pool() {
    const POOLS: [ShieldedPool; 3] = [
        ShieldedPool::Sapling,
        ShieldedPool::Orchard,
        ShieldedPool::Ironwood,
    ];
    let value = 100_000 + CHILD_FEE;
    for crossing in PoolCrossing::ALL {
        let wallet = wallet(Funds {
            sapling: &[value],
            orchard: &[value],
            ironwood: &[value],
            ..Default::default()
        });
        let run_id = wallet.start_unprepared_run(crossing, value);

        let held = |pool: ShieldedPool| pool == crossing.source();
        for pool in POOLS {
            assert_eq!(
                wallet.locks(pool).len(),
                usize::from(held(pool)),
                "{pool:?}"
            );
        }
        let locks = scheduled::locked_migration_note_refs(&wallet.db_path, &wallet.account);
        let locks = locks.unwrap();
        assert_eq!(
            locks,
            BTreeSet::from([OutputRef::new(
                TxId::from_bytes(FUNDING_TXID),
                PoolType::Shielded(crossing.source()),
                0
            )])
        );

        // Ignoring the wallet's own locks leaves the migration's to be checked.
        let db = open_wallet_db_for_read(&wallet.db_path, NET).unwrap();
        let account = parse_account_uuid(&wallet.account).unwrap();
        let target = wallet_target_height(&db).unwrap().unwrap();
        let source = ReservedInputSource {
            inner: &db,
            reserved: &BTreeSet::new(),
            migration_locks: &locks,
            transparent_allowlist: None,
        };
        let spendable = source
            .select_spendable_notes(
                account,
                TargetValue::AllFunds(MaxSpendMode::MaxSpendable),
                &POOLS,
                target,
                ConfirmationsPolicy::MIN,
                &[],
                LockFilter::Unfiltered,
            )
            .unwrap();
        let unspent = source
            .select_unspent_notes(account, &POOLS, target, &[], LockFilter::Unfiltered)
            .unwrap();
        for notes in [spendable, unspent] {
            for (pool, count) in [
                (ShieldedPool::Sapling, notes.sapling().len()),
                (ShieldedPool::Orchard, notes.orchard().len()),
                (ShieldedPool::Ironwood, notes.ironwood().len()),
            ] {
                assert_eq!(count, usize::from(!held(pool)), "{pool:?}");
            }
        }
        for pool in POOLS {
            let note = source
                .get_spendable_note(
                    &TxId::from_bytes(FUNDING_TXID),
                    pool,
                    0,
                    target,
                    LockFilter::Unfiltered,
                )
                .unwrap();
            assert_eq!(note.is_none(), held(pool), "{pool:?}");
        }

        scheduled::mark_run_phase(&wallet.db_path, &run_id, scheduled::PHASE_ABANDONED, None)
            .unwrap();
        scheduled::reconcile_wallet_locks_for_run(&wallet.db_path, NET, &run_id).unwrap();
        for pool in POOLS {
            assert_eq!(wallet.locks(pool), [], "{pool:?}");
        }
        assert!(
            scheduled::locked_migration_note_refs(&wallet.db_path, &wallet.account)
                .unwrap()
                .is_empty()
        );
    }
}

/// A crossing without a preparation stage goes straight to its parts, and a
/// sync leaves its run alone even in a build that cannot prove them yet.
#[tokio::test]
async fn a_run_without_a_preparation_stage_skips_the_split() {
    let value = 100_000 + CHILD_FEE;
    let mut wallet = wallet(Funds {
        sapling: &[value],
        orchard: &[value],
        ..Default::default()
    });
    let run_id = wallet.start_unprepared_run(PoolCrossing::SaplingToIronwood, value);
    let run = scheduled::active_migration_run(&wallet.db_path, &wallet.account, NET)
        .unwrap()
        .unwrap();
    assert_eq!(run.run_id, run_id);
    let advance = advance_staged_denomination_run(
        &wallet.db_path,
        "http://127.0.0.1:1",
        NET,
        &wallet.account,
        &run,
        PASSWORD,
        SALT,
        MigrationBroadcastPolicy::FOREGROUND,
    )
    .await
    .unwrap();
    assert!(matches!(advance, StagedDenominationAdvance::Ready));

    let locks = wallet.locks(ShieldedPool::Sapling);
    assert_eq!(locks.len(), 1);
    wallet.mine(&[]);
    assert_eq!(wallet.locks(ShieldedPool::Sapling), locks);
    assert_eq!(
        scheduled::run_phase(&wallet.db_path, &run_id).unwrap(),
        scheduled::PHASE_READY_TO_MIGRATE
    );
    assert_eq!(
        migration_anchor_retention_required(&wallet.db_path, NET),
        Ok(false)
    );

    // Orchard funds stay free to spend and to plan with.
    assert_eq!(
        scheduled::migration_reserves_orchard_inputs(&wallet.db_path, &wallet.account, NET),
        Ok(false)
    );
    assert_eq!(wallet.status().active_run_id, None);
}
