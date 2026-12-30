use std::{collections::HashSet, future::Future, time::Duration};

use zcash_client_backend::{
    data_api::{
        chain::{scan_cached_blocks, BlockSource as _, ChainState},
        read_history_transaction,
        testing::{AddressType, InitialChainState, IronwoodFvk, TestBuilder, TestState},
        WalletWrite as _,
    },
    proto::compact_formats::CompactBlock,
};
use zcash_client_sqlite::testing::{
    db::{TestDb, TestDbFactory},
    BlockCache,
};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_primitives::{block::BlockHash, transaction::Transaction};
use zcash_protocol::local_consensus::LocalNetwork;

use super::*;
use crate::wallet::{
    addresses::receive_address_request,
    keys,
    network::{
        configure_regtest_nu6_3_activation_height, configure_regtest_nu7_activation_height,
        REGTEST_NU9_ACTIVATION_HEIGHT,
    },
    sync::{
        get_wallet_balance,
        send::{execute_proposal_with_seed_loader, resubmit_pending_transactions},
        vault_send::tests::local_network,
        ExecuteProposalResult,
    },
    sync_engine::test_lwd::CapturingLwd,
};

const NETWORK: WalletNetwork = WalletNetwork::Regtest;
const FLOW: &str = "flow";

/// Regtest's upgrades, which each thread of a test has for itself.
fn activate() {
    configure_regtest_nu6_3_activation_height(4).unwrap();
    configure_regtest_nu7_activation_height(5).unwrap();
    REGTEST_NU9_ACTIVATION_HEIGHT.set(Some(8));
}

/// Runs `test` after [`activate`] on each of its threads.
fn run(test: impl Future<Output = ()>) {
    activate();
    let mut runtime = tokio::runtime::Builder::new_multi_thread();
    let runtime = runtime.enable_all().on_thread_start(activate).build();
    runtime.unwrap().block_on(test)
}

/// The keys of the wallet with this `seed`.
fn usk(seed: u8) -> UnifiedSpendingKey {
    UnifiedSpendingKey::from_seed(&NETWORK, &[seed; 64], zip32::AccountId::ZERO).unwrap()
}

/// The keys behind [`usk`], with the new ones.
fn spending_keys(seed: u8) -> SpendingKeys {
    SpendingKeys::from_seed(&NETWORK, &[seed; 64], zip32::AccountId::ZERO).unwrap()
}

/// An account and the chain that its server has.
struct Fixture {
    dir: tempfile::TempDir,
    account: String,
    hardware: bool,
    chain: TestState<BlockCache, TestDb, LocalNetwork>,
    /// The chain after the last block that the wallet scanned.
    scanned: ChainState,
    server: CapturingLwd,
}

impl Fixture {
    /// An account with an Orchard note of 500,000 zatoshi and `ironwood` Ironwood notes of
    /// 1,000,000 each at old addresses, whose keys are on a Keystone if `hardware`.
    async fn new(hardware: bool, ironwood: usize) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").display().to_string();
        let ufvk = usk(7).to_unified_full_viewing_key();
        let birthday = Some(1);
        let (account, _) = if hardware {
            keys::import_hardware_account(
                &path,
                NETWORK,
                "Keystone",
                &ufvk.encode(&NETWORK).unwrap(),
                &[1; 32],
                0,
                birthday,
                HardwareSignerKind::Keystone,
            )
        } else {
            let seed = SecretVec::new(vec![7; 64]);
            keys::init_db_and_create_account(&path, NETWORK, &seed, birthday, "Software")
        }
        .unwrap();
        if hardware {
            assert_eq!(get_plan(&path, NETWORK, &account).unwrap(), []);
            let reply = spending_keys(7).keystone_keys_reply();
            store_keys(&path, NETWORK, &account, &reply).unwrap();
        }

        let genesis = ChainState::empty(0.into(), BlockHash([0; 32]));
        let mut chain = TestBuilder::new()
            .with_network(local_network(NETWORK))
            .with_data_store_factory(TestDbFactory::default())
            .with_block_cache(BlockCache::new())
            .with_initial_chain_state(|_, _| InitialChainState {
                chain_state: genesis.clone(),
                prior_sapling_roots: vec![],
                prior_orchard_roots: vec![],
            })
            .with_account_having_current_birthday()
            .build();
        let old = ufvk.orchard().unwrap().clone();
        let external = AddressType::DefaultExternal;
        chain.generate_next_block(&old, external, Zatoshis::const_from_u64(500_000));
        while chain.latest_cached_block().unwrap().height() < 5.into() {
            chain.generate_empty_block();
        }
        let old = IronwoodFvk(old);
        for _ in 0..ironwood {
            chain.generate_next_block(&old, external, Zatoshis::const_from_u64(1_000_000));
        }
        let mut fixture = Self {
            dir,
            account,
            hardware,
            chain,
            scanned: genesis,
            server: CapturingLwd::start_for_key_switch().await,
        };
        fixture.mine(None, 10);
        fixture.scan();
        fixture
    }

    fn path(&self) -> String {
        self.dir.path().join("wallet.db").display().to_string()
    }

    fn tip(&self) -> u32 {
        self.chain.latest_cached_block().unwrap().height().into()
    }

    fn spendable(&self) -> u64 {
        let balance = get_wallet_balance(&self.path(), NETWORK, &self.account);
        balance.unwrap().spendable
    }

    /// Mines `tx` and then `empty` blocks, which the wallet doesn't scan yet.
    fn mine(&mut self, tx: Option<&Transaction>, empty: usize) {
        if let Some(tx) = tx {
            self.chain.generate_next_block_from_tx(1, tx);
        }
        for _ in 0..empty {
            self.chain.generate_empty_block();
        }
        let mut blocks = Vec::<CompactBlock>::new();
        let cache = self.chain.cache();
        cache
            .with_blocks::<_, ()>(None, None, |block| {
                blocks.push(block.clone());
                Ok(())
            })
            .unwrap();
        self.server.set_blocks(blocks);
        let mut db = open_wallet_db(&self.path(), NETWORK).unwrap();
        db.update_chain_tip(self.tip().into()).unwrap();
    }

    /// Scans the new blocks.
    fn scan(&mut self) {
        let mut db = open_wallet_db(&self.path(), NETWORK).unwrap();
        let (cache, from) = (self.chain.cache(), self.scanned.block_height() + 1);
        scan_cached_blocks(&NETWORK, cache, &mut db, from, &self.scanned, 100).unwrap();
        let tip = self.chain.latest_cached_block().unwrap();
        self.scanned = tip.chain_state().clone();
    }

    /// Reserves a payment to `to`.
    fn pay(&self, to: &str) -> Result<ProposalResult, WalletFailure> {
        let account = parse_account_uuid(&self.account).unwrap();
        propose_payment(
            &self.path(),
            NETWORK,
            account,
            FLOW,
            to,
            200_000,
            Some("Lunch"),
        )
    }

    /// Approves the reserved transaction `id` with the account's keys, and sends it. Also
    /// returns what a Keystone was asked to approve.
    fn approve(
        &self,
        id: u64,
    ) -> impl Future<Output = Result<(ExecuteProposalResult, Vec<u8>), WalletFailure>> {
        let (path, url, hardware) = (self.path(), self.server.url.clone(), self.hardware);
        async move {
            if !hardware {
                let seed = |_, _| Ok(SecretVec::new(vec![7; 64]));
                let sent =
                    execute_proposal_with_seed_loader(&path, &url, id, FLOW, seed, None, None);
                return Ok((sent.await?, vec![]));
            }
            let request = sign_request(&path, &url, id, FLOW).await?.unwrap();
            let unsigned = transfer::peek(id, FLOW)?.unwrap().unsigned.unwrap();
            let reply = spending_keys(7).keystone_approval_reply(&unsigned);
            drop(unsigned);
            let reply = reply.map_err(message)?;
            let sent = finish(&path, &url, id, FLOW, &reply).await?.unwrap();
            Ok((sent, request))
        }
    }

    /// The last transaction that the server got.
    fn sent(&self) -> Transaction {
        let sent = self.server.sent_transactions();
        read_history_transaction(sent.last().unwrap(), BranchId::Nu9).unwrap()
    }
}

/// Switches the funds of an account and pays from its new keys. The reply to the first
/// transaction gets lost, so the next sync sends it again. A block arrives while the account
/// approves the second one.
async fn switch_and_pay(hardware: bool) {
    let mut f = Fixture::new(hardware, 1).await;
    let path = f.path();
    let plan = get_plan(&path, NETWORK, &f.account).unwrap();
    let [batch] = &plan[..] else {
        panic!("{plan:?}");
    };
    assert_eq!((batch.input_zatoshi, batch.note_count), (1_500_000, 2));
    assert_eq!(
        (batch.public_zatoshi, batch.needs_note_recovery),
        (500_000, true)
    );
    let (value, fee) = (batch.input_zatoshi, batch.fee_zatoshi);
    let changed = propose(&path, NETWORK, &f.account, FLOW, value, fee - 1);
    assert_eq!(changed.err().as_deref(), Some(PLAN_CHANGED));
    let proposal = propose(&path, NETWORK, &f.account, FLOW, value, fee).unwrap();
    assert_eq!((&proposal.batch, proposal.remaining_batches), (batch, 0));

    let (result, _) = f.approve(proposal.proposal_id).await.unwrap();
    assert_eq!(result.status, "pending_broadcast");
    assert_eq!(result.broadcast_failure_kind.as_deref(), Some("unknown"));
    let first = f.server.sent_transactions();
    let (url, mut client) = (f.server.url.clone(), f.server.client.clone());
    let none = HashSet::new();
    let sent =
        resubmit_pending_transactions(NETWORK, &path, &url, &mut client, f.tip(), &none, || false)
            .await;
    assert_eq!((sent.attempted, sent.succeeded), (1, 1));
    let again = f.server.sent_transactions();
    assert_eq!(again.len(), first.len() + 1);
    assert_eq!(again.last(), first.last());

    f.mine(Some(&f.sent()), 3);
    f.scan();
    assert_eq!(f.spendable(), value - fee);
    assert_eq!(get_plan(&path, NETWORK, &f.account).unwrap(), []);

    let someone = usk(9).to_unified_full_viewing_key();
    let (someone, _) = someone.default_address(receive_address_request()).unwrap();
    let to = someone.encode(&NETWORK);
    let payment = f.pay(&to).unwrap();
    f.mine(None, 1);
    let approved = f.approve(payment.proposal_id);
    let scanned = async {
        assert_eq!(f.pay(&to).err().unwrap().message, MUST_SYNC);
        tokio::time::sleep(Duration::from_secs(2)).await;
        f.scan();
    };
    let (approved, ()) = tokio::join!(approved, scanned);
    let (result, request) = approved.unwrap();
    assert_eq!(result.status, "broadcasted");
    if hardware {
        let has = |text: &str| {
            request
                .windows(text.len())
                .any(|part| part == text.as_bytes())
        };
        assert!(has(&to) && has("Lunch"));
    }
    f.mine(Some(&f.sent()), 3);
    f.scan();
    assert_eq!(f.spendable(), value - fee - 200_000 - payment.fee_zatoshi);
}

#[test]
fn a_software_account_switches_and_pays() {
    run(switch_and_pay(false));
}

#[test]
fn a_keystone_switches_and_pays() {
    run(switch_and_pay(true));
}

/// A wallet with more old notes than one key switch takes sends another one, before the first is
/// mined, and then has nothing left to move.
#[test]
fn many_notes_take_two_key_switches() {
    run(async {
        let mut f = Fixture::new(false, 25).await;
        let path = f.path();
        let plan = get_plan(&path, NETWORK, &f.account).unwrap();
        assert_eq!(plan.len(), 2, "{plan:?}");
        assert_eq!(plan.iter().map(|batch| batch.note_count).sum::<u32>(), 26);
        for (index, batch) in plan.iter().enumerate() {
            let left = get_plan(&path, NETWORK, &f.account).unwrap();
            assert_eq!(left, plan[index..]);
            let (value, fee) = (batch.input_zatoshi, batch.fee_zatoshi);
            let proposal = propose(&path, NETWORK, &f.account, FLOW, value, fee).unwrap();
            assert_eq!(proposal.remaining_batches as usize, plan.len() - index - 1);
            f.approve(proposal.proposal_id).await.unwrap();
        }
        assert_eq!(get_plan(&path, NETWORK, &f.account).unwrap(), []);
        for raw in f.server.sent_transactions() {
            let tx = read_history_transaction(&raw[..], BranchId::Nu9).unwrap();
            f.mine(Some(&tx), 0);
        }
        f.mine(None, 3);
        f.scan();
        let moved: u64 = plan.iter().map(|b| b.input_zatoshi - b.fee_zatoshi).sum();
        assert_eq!(f.spendable(), moved);
        assert_eq!(get_plan(&path, NETWORK, &f.account).unwrap(), []);
    });
}

/// Only that account's own seed fills the gap.
#[test]
fn an_account_from_an_older_version_gets_its_new_keys_from_the_seed() {
    let network = WalletNetwork::Test;
    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("wallet.db").display().to_string();
    let seed = SecretVec::new(vec![7; 32]);
    let birthday = Some(4_000_000);
    // The network has no NU9 yet, so this stores no new keys.
    keys::ensure_db_initialized(&db_path, network).unwrap();
    let (account, _) = keys::add_account(&db_path, network, "Old", &seed, birthday).unwrap();
    assert!(!needs_seed(&db_path, network, &account).unwrap());

    crate::wallet::network::configure_testnet_nu9_activation_height(4_795_153).unwrap();
    assert!(needs_seed(&db_path, network, &account).unwrap());
    let other = SecretVec::new(vec![9; 32]);
    assert!(store_seed_keys(&db_path, network, &account, &other).is_err());
    assert!(needs_seed(&db_path, network, &account).unwrap());
    store_seed_keys(&db_path, network, &account, &seed).unwrap();
    assert!(!needs_seed(&db_path, network, &account).unwrap());
}

#[test]
fn vault_rescan_upgrades_in_place_and_finds_a_previously_scanned_switched_note() {
    use crate::api::vault;
    use crate::wallet::{
        network::configure_testnet_nu9_activation_height, vault::synthetic_signer,
    };
    use vizor_vault_core::address_check::{verify_address, AddressVerdict};
    let network = WalletNetwork::Test;
    let height = 4_800_000u32;
    configure_testnet_nu9_activation_height(height).unwrap();
    let export = synthetic_signer().account_export().unwrap();
    let context = vizor_vault_core::AccountContext::from_account_export(&export).unwrap();
    let encode = |qr| {
        vizor_vault_protocol::Message::AccountExport(qr)
            .encode_zeroizing()
            .unwrap()
    };
    let mut old = export.clone();
    old.shielded_pq_keys = None;
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let account = vault::import_vault_account(
        path.into(),
        "test".into(),
        "Vault".into(),
        encode(old).to_vec(),
        height.into(),
    )
    .unwrap();
    let uuid = account.account_uuid;
    let id = parse_account_uuid(&uuid).unwrap();
    let seed = bip0039::Mnemonic::<bip0039::English>::from_entropy([0; 32])
        .unwrap()
        .to_seed("");
    let new = SpendingKeys::from_seed(&network, &seed, zip32::AccountId::ZERO)
        .unwrap()
        .payment_viewing_key()
        .unwrap();
    let prior = ChainState::empty((height - 1).into(), BlockHash([0; 32]));
    let mut chain = TestBuilder::new()
        .with_network(local_network(network))
        .with_data_store_factory(TestDbFactory::default())
        .with_block_cache(BlockCache::new())
        .with_initial_chain_state(|_, _| InitialChainState {
            chain_state: prior.clone(),
            prior_sapling_roots: vec![],
            prior_orchard_roots: vec![],
        })
        .with_account_having_current_birthday()
        .build();
    chain.generate_next_block(
        &IronwoodFvk(new.clone()),
        AddressType::DefaultExternal,
        Zatoshis::const_from_u64(500_000),
    );
    let mut db = open_wallet_db(path, network).unwrap();
    db.update_chain_tip(height.into()).unwrap();
    let scan = |db: &mut WalletDatabase| {
        scan_cached_blocks(&network, chain.cache(), db, height.into(), &prior, 1).unwrap()
    };
    scan(&mut db);
    assert!(!has_switched(path, network, id).unwrap());
    let queued = |db: &WalletDatabase| {
        db.suggest_scan_ranges()
            .unwrap()
            .iter()
            .any(|range| range.block_range().contains(&height.into()))
    };
    assert!(!queued(&db));
    let qr = encode(export);
    let status =
        || vault::vault_account_quantum_safe_keys(path.into(), "test".into(), qr.to_vec()).unwrap();
    let add = |target| {
        vault::add_vault_account_quantum_safe_keys(target, path.into(), "test".into(), qr.to_vec())
    };
    assert_eq!(status(), "add_shielded");
    assert!(add(uuid::Uuid::new_v4().to_string()).is_err());
    assert_eq!(
        keys::get_address_from_db(path, network, Some(&uuid)).unwrap(),
        account.unified_address
    );
    assert_eq!(add(uuid.clone()).unwrap(), uuid);
    assert_eq!(status(), "same");
    assert_eq!(add(uuid.clone()).unwrap(), uuid);
    assert_eq!(
        keys::list_account_uuids_from_db(path).unwrap(),
        vec![uuid.clone()]
    );
    assert!(keystone::viewing_keys(path, id).unwrap().is_none());
    assert_eq!(
        db.get_switched_ironwood_keys().unwrap().get(&id),
        Some(&new)
    );
    let receive = keys::get_address_from_db(path, network, Some(&uuid)).unwrap();
    assert_ne!(receive, account.unified_address);
    assert_eq!(
        verify_address(&context, &receive, |_| true)
            .unwrap()
            .verdict(),
        AddressVerdict::OwnedReceive
    );
    assert!(queued(&db));
    scan(&mut db);
    assert!(has_switched(path, network, id).unwrap());
}
