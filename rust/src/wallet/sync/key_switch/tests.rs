use std::{collections::HashSet, future::Future, time::Duration};

use secrecy::ExposeSecret;
use zakura_one_time_ivk::{KeyId, Purpose};
use zakura_pir_publisher::receiver::witness::payloads;
use zcash_client_backend::{
    data_api::{
        chain::{scan_cached_blocks, BlockSource as _, ChainState},
        one_time_ivk::restore::{
            DirectoryPayment, DirectoryRecord, LookupPage, LookupRecord, PublicationEnd,
            RecoveryPublication, SegmentRef, StepShard,
        },
        read_history_transaction,
        testing::{
            AddressType, FakeCompactOutput, InitialChainState, IronwoodFvk, TestBuilder, TestState,
        },
        WalletWrite as _,
    },
    pq_shielded::SpendingKeys,
    proto::compact_formats::CompactBlock,
};
use zcash_client_sqlite::testing::{
    db::{TestDb, TestDbFactory},
    BlockCache,
};
use zcash_keys::keys::{UnifiedAddressRequest, UnifiedSpendingKey};
use zcash_primitives::{block::BlockHash, transaction::Transaction};
use zcash_protocol::local_consensus::LocalNetwork;

use super::*;
use crate::wallet::{
    addresses::receive_address_request,
    balance_cache, keys,
    keystone::KeystoneAccountInfo,
    network::{
        configure_regtest_nu6_3_activation_height, configure_regtest_nu7_activation_height,
        REGTEST_NU9_ACTIVATION_HEIGHT,
    },
    sync::{
        get_wallet_balance,
        pool_migration::{
            one_step::{get_pool_migration_plan, propose_pool_migration_batch},
            PoolCrossing,
        },
        send::{execute_proposal_with_seed_loader, resubmit_pending_transactions},
        vault_send::tests::local_network,
        ExecuteProposalResult, WalletBalance,
    },
    sync_engine::test_lwd::{assert_joinsplit_views, CapturingLwd},
};

mod gift_card;

#[test]
fn hybrid_receive_address_uses_the_active_accounts_switched_key_only_on_nu9() {
    use crate::wallet::network::configure_testnet_nu9_activation_height;
    use zcash_client_backend::{
        data_api::HybridAddressStore as _,
        pq_shielded::hybrid_ironwood::{Address, ViewingKey},
    };

    let network = WalletNetwork::Test;
    let height = 4_795_153u32;
    configure_testnet_nu9_activation_height(height).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").display().to_string();
    let seed = SecretVec::new(vec![7; 64]);
    let (uuid, _) = keys::init_db_and_create_account(&path, network, &seed, None, "test").unwrap();
    let id = parse_account_uuid(&uuid).unwrap();
    let set_tip = |tip: u32| {
        open_wallet_db(&path, network)
            .unwrap()
            .update_chain_tip(tip.into())
            .unwrap();
    };
    set_tip(height - 2);
    assert!(hybrid_receive_address(&path, network, id, false)
        .unwrap()
        .is_none());
    set_tip(height);
    let standard = keys::get_address_from_db(&path, network, Some(&uuid)).unwrap();
    let address = hybrid_receive_address(&path, network, id, false).unwrap().unwrap();
    let key = SpendingKeys::from_seed(&network, seed.expose_secret(), zip32::AccountId::ZERO)
        .unwrap()
        .payment_viewing_key()
        .unwrap();
    let key = ViewingKey::new(key);
    let receiver = |index: u32| key.receiver_at(index, zip32::Scope::External);
    assert_eq!(address, receiver(0).encode(network.network_type()));
    let scanning = Address::parse(network.network_type(), &address).unwrap();
    assert!(!scanning.pir_discovery());
    // The address that asks for a tag has other keys, so nobody can link the two. The wallet looks
    // for payments to both.
    let tagged = hybrid_receive_address(&path, network, id, true)
        .unwrap()
        .unwrap();
    assert_ne!(tagged, address);
    assert!(check_recipient(network, &tagged, false).unwrap().is_some());
    // Vault cannot review PIR discovery addresses on either network.
    assert!(check_recipient(network, &tagged, true).is_err());
    let mainnet_tagged = receiver(1)
        .with_pir_discovery(true)
        .encode(WalletNetwork::Main.network_type());
    assert!(check_recipient(WalletNetwork::Main, &mainnet_tagged, true).is_err());
    let tagged = Address::parse(network.network_type(), &tagged).unwrap();
    assert!(tagged.pir_discovery());
    assert_eq!(tagged, receiver(1).with_pir_discovery(true));
    assert_ne!(tagged.with_pir_discovery(false), scanning);
    let count = open_wallet_db(&path, network).unwrap().hybrid_address_count(id);
    assert_eq!(count.unwrap(), 2);
    assert_ne!(standard, address);
    assert!(check_recipient(network, &standard, false)
        .unwrap()
        .is_none());
    assert!(check_recipient(network, &address, false).unwrap().is_some());
    assert!(check_recipient(WalletNetwork::Main, &address, false).is_err());
    // The library never pays the transparent part of an address that has a Sapling one.
    let account =
        UnifiedSpendingKey::from_seed(&network, seed.expose_secret(), zip32::AccountId::ZERO);
    let account = account.unwrap().to_unified_full_viewing_key();
    let all = account.default_address(UnifiedAddressRequest::AllAvailableKeys);
    let all = all.unwrap().0;
    let partial = |sapling| {
        let to = all.transparent().copied();
        let ua = UnifiedAddress::from_receivers(None, sapling, to, None, None).unwrap();
        check_recipient(network, &ua.encode(&network), false)
    };
    assert!(partial(None).unwrap().is_none());
    let refused = partial(all.sapling().copied()).err().unwrap();
    assert_eq!(refused.code, Some(FailureCode::NewKeysCantPayAddress));
    assert!(matches!(
        crate::wallet::sync::validate_address(&address, network).unwrap(),
        crate::wallet::sync::AddressValidation::Valid { address_type, vault_unsupported: true, .. }
            if address_type == "unified"
    ));
    assert_eq!(
        keys::get_address_from_db(&path, network, Some(&uuid)).unwrap(),
        standard
    );
    assert!(hybrid_receive_address(&path, WalletNetwork::Main, id, false)
        .unwrap()
        .is_none());
}

const NETWORK: WalletNetwork = WalletNetwork::Regtest;
const FLOW: &str = "flow";

/// Regtest's upgrades, which each thread of a test has for itself.
fn activate() {
    configure_regtest_nu6_3_activation_height(4).unwrap();
    configure_regtest_nu7_activation_height(5).unwrap();
    #[cfg(feature = "bonsai-regtest")]
    crate::wallet::network::configure_bonsai(6, 6).unwrap();
    REGTEST_NU9_ACTIVATION_HEIGHT.set(Some(8));
}

/// Runs `test` after [`activate`] on each of its threads. No other test changes the network route
/// meanwhile, which would fail its requests.
fn run(test: impl Future<Output = ()>) {
    let _route = crate::network_privacy::test_route_policy::lock_route_policy();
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

/// The fingerprint of the seed behind [`usk`], as a Keystone shows it.
fn seed_fingerprint(seed: u8) -> [u8; 32] {
    let seed = zip32::fingerprint::SeedFingerprint::from_seed(&[seed; 64]);
    seed.unwrap().to_bytes()
}

/// Who holds the keys of an account.
#[derive(Clone, Copy, PartialEq)]
enum Signer {
    Software,
    /// Connected with the account's new keys.
    Keystone,
    /// Connected by a wallet or firmware that knew nothing of them.
    OldKeystone,
    Vault,
}

/// An account and the chain that its server has.
pub(in crate::wallet) struct Fixture {
    network: WalletNetwork,
    dir: tempfile::TempDir,
    pub(in crate::wallet) account: String,
    signer: Signer,
    chain: TestState<BlockCache, TestDb, LocalNetwork>,
    /// The chain after the last block that the wallet scanned.
    scanned: ChainState,
    pub(in crate::wallet) server: CapturingLwd,
}

impl Fixture {
    /// An account with a Sapling note of 700,000 zatoshi, an Orchard note of 500,000 and
    /// `ironwood` Ironwood notes of 1,000,000 each at old addresses.
    async fn new(signer: Signer, ironwood: usize) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").display().to_string();
        let ufvk = usk(7).to_unified_full_viewing_key();
        let birthday = Some(1);
        let (account, _) = if signer == Signer::Software {
            let seed = SecretVec::new(vec![7; 64]);
            keys::init_db_and_create_account(&path, NETWORK, &seed, birthday, "Software")
        } else {
            let shared = spending_keys(7).keystone_shares();
            keys::import_hardware_account_with_key(
                &path,
                NETWORK,
                "Keystone",
                &ufvk.encode(&NETWORK).unwrap(),
                &seed_fingerprint(7),
                0,
                birthday,
                HardwareSignerKind::Keystone,
                None,
                (signer == Signer::Keystone).then_some(&shared),
            )
        }
        .unwrap();
        if signer != Signer::Software {
            let missing = keys_missing(&path, NETWORK, &account).unwrap();
            assert_eq!(missing, signer == Signer::OldKeystone);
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
        let sapling = ufvk.sapling().unwrap();
        chain.generate_next_block(sapling, external, Zatoshis::const_from_u64(700_000));
        while chain.latest_cached_block().unwrap().height() < 5.into() {
            chain.generate_empty_block();
        }
        // Everyone's notes are in the trees, so these are never empty.
        let other = usk(9).to_unified_full_viewing_key();
        let other = IronwoodFvk(other.orchard().unwrap().clone());
        chain.generate_next_block(&other, external, Zatoshis::const_from_u64(1_000_000));
        let old = IronwoodFvk(old);
        for _ in 0..ironwood {
            chain.generate_next_block(&old, external, Zatoshis::const_from_u64(1_000_000));
        }
        let mut fixture = Self {
            network: NETWORK,
            dir,
            account,
            signer,
            chain,
            scanned: genesis,
            server: CapturingLwd::start_for_key_switch().await,
        };
        fixture.mine(None, 10);
        fixture.scan();
        fixture
    }

    pub(in crate::wallet) fn path(&self) -> String {
        self.dir.path().join("wallet.db").display().to_string()
    }

    fn tip(&self) -> u32 {
        self.chain.latest_cached_block().unwrap().height().into()
    }

    fn balance(&self) -> WalletBalance {
        get_wallet_balance(&self.path(), self.network, &self.account).unwrap()
    }

    pub(in crate::wallet) fn spendable(&self) -> u64 {
        self.balance().spendable
    }

    /// The blocks of the chain.
    fn blocks(&self) -> Vec<CompactBlock> {
        let mut blocks = vec![];
        let cache = self.chain.cache();
        cache
            .with_blocks::<_, ()>(None, None, |block| {
                blocks.push(block.clone());
                Ok(())
            })
            .unwrap();
        blocks
    }

    /// Mines `tx` and then `empty` blocks, which the wallet doesn't scan yet.
    pub(in crate::wallet) fn mine(&mut self, tx: Option<&Transaction>, empty: usize) {
        if let Some(tx) = tx {
            self.chain.generate_next_block_from_tx(1, tx);
        }
        for _ in 0..empty {
            self.chain.generate_empty_block();
        }
        self.server.set_blocks(self.blocks());
        let mut db = open_wallet_db(&self.path(), self.network).unwrap();
        db.update_chain_tip(self.tip().into()).unwrap();
    }

    async fn mine_and_check_joinsplit(&mut self) {
        let tx = self.sent();
        self.mine(Some(&tx), 3);
        let blocks = self.blocks();
        let mined = blocks
            .iter()
            .find(|b| b.vtx.iter().any(|t| t.txid == tx.txid().as_ref()))
            .unwrap();
        assert_joinsplit_views(&self.server, mined, &tx).await;
    }

    /// Scans the new blocks.
    pub(in crate::wallet) fn scan(&mut self) {
        let mut db = open_wallet_db(&self.path(), self.network).unwrap();
        let (cache, from) = (self.chain.cache(), self.scanned.block_height() + 1);
        scan_cached_blocks(
            &self.network,
            cache,
            &mut db,
            from,
            &self.scanned,
            (self.tip() - u32::from(from) + 1) as usize,
        )
        .unwrap();
        let tip = self.chain.latest_cached_block().unwrap();
        self.scanned = tip.chain_state().clone();
    }

    /// Pays each of `payments`, the index of a one-time address of the account and a value, in
    /// one block, and answers the wallet's lookups with them. Scanning alone doesn't find the
    /// notes at one-time addresses.
    fn receive_one_time(&mut self, payments: &[(u64, u64)]) {
        let account = parse_account_uuid(&self.account).unwrap();
        let db = open_wallet_db_for_read(&self.path(), self.network).unwrap();
        let owner = db.get_account(account).unwrap().unwrap();
        let parent = owner.ufvk().unwrap().orchard().unwrap();
        let key = |(index, _): &_| KeyId::new(Purpose::Receive, *index).derive(parent).unwrap();
        let keys: Vec<_> = payments.iter().map(key).collect();
        let outputs = keys.iter().zip(payments).map(|(key, (_, value))| {
            let (key, value) = (IronwoodFvk(key.clone()), Zatoshis::const_from_u64(*value));
            FakeCompactOutput::new(key, AddressType::DefaultExternal, value)
        });
        let outputs: Vec<_> = outputs.collect();
        let (height, _, _) = self.chain.generate_next_block_multi(&outputs);
        self.mine(None, 10);
        self.scan();

        // The chain's Ironwood notes in order, and what the directory says of each payment.
        let (mut leaves, mut end, mut paid) = (vec![], None, vec![]);
        let read = |block: &CompactBlock| {
            if block.height() == height {
                let tx = &block.vtx[0];
                for (index, (action, key)) in
                    crate::wallet::sync_engine::test_lwd::ironwood_outputs(tx)
                        .zip(&keys)
                        .enumerate()
                {
                    let payment = DirectoryPayment {
                        height: height.into(),
                        block_hash: block.hash().0,
                        txid: *tx.txid().as_ref(),
                        // The directory refuses index 0, that of a coinbase.
                        tx_index: tx.index as u32 + 1,
                        action_index: index as u32,
                        position: (leaves.len() + index) as u64,
                        action_nullifier: action.nullifier[..].try_into().unwrap(),
                        cmx: action.cmx[..].try_into().unwrap(),
                        ephemeral_key: action.ephemeral_key[..].try_into().unwrap(),
                        ciphertext_prefix: action.ciphertext[..].try_into().unwrap(),
                    };
                    let address = key.address_at(0u32, Scope::External);
                    paid.push((address.to_raw_address_bytes(), payment));
                }
            }
            let actions = block
                .vtx
                .iter()
                .flat_map(|tx| crate::wallet::sync_engine::test_lwd::ironwood_outputs(tx));
            leaves.extend(actions.map(|a| <[u8; 32]>::try_from(&a.cmx[..]).unwrap()));
            end = Some(PublicationEnd {
                height: block.height(),
                hash: block.hash().0,
                tree_size: leaves.len() as u64,
            });
            Ok(())
        };
        let cache = self.chain.cache();
        cache.with_blocks::<_, ()>(None, None, read).unwrap();
        let end = end.unwrap();
        let publication = RecoveryPublication {
            id: [1; 32],
            history_revision: 0,
            start_height: self
                .network
                .activation_height(NetworkUpgrade::Nu6_3)
                .unwrap(),
            end,
        };

        let mut db = open_wallet_db(&self.path(), self.network).unwrap();
        db.enable_one_time_recovery(account).unwrap();
        db.begin_one_time_recovery(account, publication, false)
            .unwrap();
        while let Some(work) = (db.one_time_recovery(account, 0, None).unwrap().lookups).pop() {
            let receiver = work.work.receiver;
            let found = paid.iter().filter(|(address, _)| *address == receiver);
            let total = found.clone().count() as u32;
            let records = (0..).zip(found).map(|(page, (_, payment))| LookupRecord {
                payload: payloads(&leaves, &[payment.position]).unwrap()[0],
                record: DirectoryRecord {
                    receiver,
                    page,
                    total,
                    payment: payment.clone(),
                    ordinal: page,
                },
            });
            let page = LookupPage {
                publication,
                inventory_shards: 1,
                shards: vec![StepShard {
                    index: 0,
                    start_height: publication.start_height,
                    end_height: end.height,
                    segments: 1,
                    excluded: false,
                }],
                segment: Some(SegmentRef {
                    shard: 0,
                    segment: 0,
                    directory: publication.id,
                    companion: [2; 32],
                    tree: end,
                }),
                records: records.collect(),
                checked_through: Some(end.height),
                next: None,
            };
            assert!(db.record_one_time_lookup(account, &work, &page, 0).unwrap());
        }
    }

    /// Mirror the server's coverage marker on empty NU9 blocks as well as payments.
    pub(in crate::wallet) fn scan_with_payloads(&mut self, prior: &ChainState) {
        use zcash_client_backend::data_api::testing::TestCache;
        let mut blocks = BlockCache::new();
        self.chain
            .cache()
            .with_blocks::<_, ()>(None, None, |block| {
                let mut block = block.clone();
                if self
                    .network
                    .is_nu_active(NetworkUpgrade::Nu9, block.height())
                {
                    block.ironwood_opaque_payloads_included = true;
                    zcash_client_backend::sync::validate_ironwood_payloads(&block).unwrap();
                }
                blocks.insert(&block);
                Ok(())
            })
            .unwrap();
        let mut db = open_wallet_db(&self.path(), self.network).unwrap();
        scan_cached_blocks(
            &self.network,
            blocks.block_source(),
            &mut db,
            prior.block_height() + 1,
            prior,
            (self.tip() - u32::from(prior.block_height())) as usize,
        )
        .unwrap();
        self.scanned = self
            .chain
            .latest_cached_block()
            .unwrap()
            .chain_state()
            .clone();
    }

    /// Reserves a payment to `to`.
    pub(in crate::wallet) fn vault_pay(&self, to: &str) -> Result<ProposalResult, WalletFailure> {
        let account = parse_account_uuid(&self.account).unwrap();
        propose_payment(
            &self.path(),
            self.network,
            account,
            FLOW,
            with_memo(to, 200_000, "Lunch"),
        )
    }

    /// Reserves a payment of `amount` to [`someone`].
    fn pay(&self, amount: u64) -> Result<ProposalResult, WalletFailure> {
        let account = parse_account_uuid(&self.account).unwrap();
        let payment = with_memo(&someone(), amount, "Lunch");
        propose_payment(&self.path(), NETWORK, account, FLOW, payment)
    }

    /// The largest payment and its fee.
    fn largest(&self) -> (u64, u64) {
        let account = parse_account_uuid(&self.account).unwrap();
        let max = estimate_largest_payment(&self.path(), NETWORK, account, &someone()).unwrap();
        (max.amount_zatoshi, max.fee_zatoshi)
    }

    /// Approves the reserved transaction `id` with the account's keys, and sends it. Also
    /// returns what a Keystone was asked to approve.
    fn approve(
        &self,
        id: u64,
    ) -> impl Future<Output = Result<(ExecuteProposalResult, Vec<u8>), WalletFailure>> {
        let (path, url, signer) = (self.path(), self.server.url.clone(), self.signer);
        async move {
            if signer == Signer::Software {
                let seed = |_, _| Ok(SecretVec::new(vec![7; 64]));
                let sent =
                    execute_proposal_with_seed_loader(&path, &url, id, FLOW, seed, None, None);
                return Ok((sent.await?, vec![]));
            }
            let request = sign_request(&path, &url, id, FLOW).await?.unwrap();
            assert_eq!(sign_request(&path, &url, id, FLOW).await?.unwrap(), request);
            let reply = answer(&path, id);
            let mut damaged = reply.clone();
            *damaged.last_mut().unwrap() ^= 1;
            // Neither of these ends the wait for the right reply.
            assert!(read_reply(id, FLOW, &reply[..reply.len() - 1]).is_err());
            assert!(read_reply(id, FLOW, &damaged).is_err());
            assert!(read_reply(id, FLOW, &reply)?);
            let sent = finish(&path, &url, id, FLOW, &reply).await?.unwrap();
            Ok((sent, request))
        }
    }

    /// The last transaction that the server got.
    pub(in crate::wallet) fn sent(&self) -> Transaction {
        let sent = self.server.sent_transactions();
        read_history_transaction(sent.last().unwrap(), BranchId::Nu9).unwrap()
    }
}

/// An address of the wallet with this `seed`.
fn address_of(seed: u8) -> String {
    let ufvk = usk(seed).to_unified_full_viewing_key();
    let (address, _) = ufvk.default_address(receive_address_request()).unwrap();
    address.encode(&NETWORK)
}

/// An address of another wallet.
fn someone() -> String {
    address_of(9)
}

/// A payment of `amount` to `address` that says `memo`.
fn with_memo(address: &str, amount: u64, memo: &str) -> NotePayment {
    let mut payment = NotePayment::to(address, amount).unwrap();
    let (to, amount) = (address.parse().unwrap(), Zatoshis::const_from_u64(amount));
    let memo = MemoBytes::from_bytes(memo.as_bytes()).unwrap();
    payment.payments =
        vec![Payment::new(to, Some(amount), Some(memo), None, None, vec![]).unwrap()];
    payment
}

/// The reply of the account's Keystone to the request of the reserved transaction `id`.
fn answer(db_path: &str, id: u64) -> Vec<u8> {
    let transfer = transfer::peek(id, FLOW).unwrap().unwrap();
    let Some(transfer::Device::Asked(draft)) = &transfer.device else {
        panic!("not asked");
    };
    let seed = SecretVec::new(vec![7; 64]);
    let reply = spending_keys(7).keystone_approval_reply(draft, |coins, effects| {
        let index = zip32::AccountId::ZERO;
        let signed = transfer.coin_scripts(db_path, coins, effects, &seed, index);
        Ok(signed.unwrap())
    });
    reply.unwrap()
}

/// Switches the Orchard funds of an account and pays from its new keys. The reply to the first
/// transaction gets lost, so the next sync sends it again. A block arrives while the account
/// approves the second one.
async fn switch_and_pay(signer: Signer) {
    let mut f = Fixture::new(signer, 1).await;
    let path = f.path();
    let plan = |f: &Fixture, pool| get_plan(&path, NETWORK, &f.account, pool).unwrap();
    // Each pool moves alone, and only what leaves Orchard is public.
    let [ironwood, orchard] = [OldPool::Ironwood, OldPool::Orchard].map(|pool| {
        let [batch] = &plan(&f, pool)[..] else {
            panic!("One key switch moves the note");
        };
        batch.clone()
    });
    let public = |batch: &PoolMigrationBatch| (batch.public_zatoshi, batch.needs_note_recovery);
    assert_eq!(
        (ironwood.input_zatoshi, ironwood.note_count),
        (1_000_000, 1)
    );
    assert_eq!(public(&ironwood), (0, false));
    assert_eq!((orchard.input_zatoshi, orchard.note_count), (500_000, 1));
    assert_eq!(public(&orchard), (500_000, true));
    // The same Orchard note has no other way out.
    let main = PoolCrossing::OrchardToIronwood;
    let other = get_pool_migration_plan(&path, NETWORK, &f.account, main);
    assert_eq!(other.unwrap(), []);

    let (value, fee) = (orchard.input_zatoshi, orchard.fee_zatoshi);
    let pool = OldPool::Orchard;
    let changed = propose(&path, NETWORK, &f.account, pool, FLOW, value, fee - 1);
    assert_eq!(changed.err().as_deref(), Some(PLAN_CHANGED));
    let proposal = propose(&path, NETWORK, &f.account, pool, FLOW, value, fee).unwrap();
    assert_eq!((&proposal.batch, proposal.remaining_batches), (&orchard, 0));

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

    f.mine_and_check_joinsplit().await;
    f.scan();
    assert_eq!(f.balance().ironwood, 1_000_000 + value - fee);
    assert_eq!(plan(&f, OldPool::Orchard), []);
    assert_eq!(plan(&f, OldPool::Ironwood), [ironwood.clone()]);

    let payment = f.pay(200_000).unwrap();
    assert!(!switches_keys(payment.proposal_id, FLOW).unwrap());
    f.mine(None, 1);
    let approved = f.approve(payment.proposal_id);
    let scanned = async {
        assert_eq!(f.pay(200_000).err().unwrap().message, MUST_SYNC);
        tokio::time::sleep(Duration::from_secs(2)).await;
        f.scan();
    };
    let (approved, ()) = tokio::join!(approved, scanned);
    let (result, request) = approved.unwrap();
    assert_eq!(result.status, "broadcasted");
    if signer != Signer::Software {
        let has = |text: &str| {
            request
                .windows(text.len())
                .any(|part| part == text.as_bytes())
        };
        assert!(has(&someone()) && has("Lunch"));
    }
    f.mine_and_check_joinsplit().await;
    f.scan();
    let left = value - fee - 200_000 - payment.fee_zatoshi;
    assert_eq!(f.balance().ironwood, 1_000_000 + left);
}

#[test]
fn a_block_scanned_while_the_history_is_read_is_retried() {
    let mut replies = vec![
        Ok(7),
        Err(message(Error::<String>::Invalid("Chain changed during replay"))),
    ];
    assert_eq!(transfer::once_scanned(|| replies.pop().unwrap()), Ok(7));
    let other = || Err::<u8, _>(message(Error::<String>::Invalid("Another problem")));
    assert!(transfer::once_scanned(other).is_err_and(|error| error != MUST_SYNC));
}

#[test]
fn hybrid_payment_uses_the_recipient_address_and_preserves_the_memo() {
    run(pay_hybrid(Signer::Software));
}

#[test]
fn a_keystone_pays_a_hybrid_address() {
    run(pay_hybrid(Signer::Keystone));
}

/// Pays a hybrid address of another wallet, which finds the payment.
async fn pay_hybrid(signer: Signer) {
    use hybrid_ironwood::{AccountTracker, ViewingKey};
    {
        let mut f = Fixture::new(signer, 1).await;
        let path = f.path();
        let pool = OldPool::Ironwood;
        let plan = get_plan(&path, NETWORK, &f.account, pool).unwrap();
        let batch = &plan[0];
        let switch = propose(
            &path,
            NETWORK,
            &f.account,
            pool,
            FLOW,
            batch.input_zatoshi,
            batch.fee_zatoshi,
        )
        .unwrap();
        f.approve(switch.proposal_id).await.unwrap();
        f.mine(Some(&f.sent()), 5);
        f.scan_with_payloads(&ChainState::empty(0.into(), BlockHash([0; 32])));

        // Simulate the last two blocks being scanned by a build without payloads.
        let prior = f.scanned.clone();
        f.mine(None, 2);
        f.scan();
        let account = parse_account_uuid(&f.account).unwrap();
        let ready = || {
            let db = open_wallet_db(&path, NETWORK).unwrap();
            let birthday = db.get_wallet_birthday().unwrap().unwrap();
            hybrid_ironwood::WalletHistory::restore(&db, NETWORK.hybrid_domain().unwrap(), birthday)
                .unwrap()
                .sender_ready(account)
        };
        assert!(!ready());
        {
            let mut db = open_wallet_db(&path, NETWORK).unwrap();
            assert!(db.suggest_scan_ranges().unwrap().is_empty());
            db.queue_blocks_without_payloads().unwrap();
            let ranges = db.suggest_scan_ranges().unwrap();
            assert_eq!(ranges.len(), 1);
            assert_eq!(
                ranges[0].block_range(),
                &(prior.block_height() + 1..f.scanned.block_height() + 1)
            );
        }
        f.scan_with_payloads(&prior);
        assert!(ready());
        {
            let mut db = open_wallet_db(&path, NETWORK).unwrap();
            db.queue_blocks_without_payloads().unwrap();
            assert!(db.suggest_scan_ranges().unwrap().is_empty());
        }

        let key = ViewingKey::new(spending_keys(9).payment_viewing_key().unwrap());
        let to = key
            .receiver_at(0u32, zip32::Scope::External)
            .encode(NETWORK.network_type());
        let mut recipient = AccountTracker::new(NETWORK.hybrid_domain().unwrap(), key);
        let account = parse_account_uuid(&f.account).unwrap();
        let payment = || with_memo(&to, 200_000, "Lunch");
        let estimate = estimate_payment_fee(&path, NETWORK, account, payment()).unwrap();
        let max = estimate_largest_payment(&path, NETWORK, account, &to).unwrap();
        assert!(max.amount_zatoshi >= 200_000);
        let payment = propose_payment(&path, NETWORK, account, FLOW, payment()).unwrap();
        assert_eq!(payment.fee_zatoshi, estimate);
        let lookups = f.server.count("/GetTransaction");
        let (sent, _) = f.approve(payment.proposal_id).await.unwrap();
        assert_eq!(f.server.count("/GetTransaction"), lookups);
        assert_eq!(sent.status, "broadcasted");
        let found = recipient.read(&f.sent());
        assert_eq!(found.received.len(), 1);
        assert_eq!(found.received[0].note.value().inner(), 200_000);
        assert!(found.received[0].memo.starts_with(b"Lunch"));

        use zcash_client_backend::sync::validate_ironwood_payloads as validate_block;
        let tx = f.sent();
        f.mine(Some(&tx), 0);
        let mut matched = false;
        f.chain
            .cache()
            .with_blocks::<_, ()>(None, None, |block| {
                if let Some(index) = block
                    .vtx
                    .iter()
                    .position(|item| item.txid == tx.txid().as_ref())
                {
                    matched = true;
                    validate_block(block).unwrap();
                    let mut changed = block.clone();
                    let compact = &mut changed.vtx[index];
                    let original = compact.clone();
                    compact.ironwood_payloads_mut().next().unwrap()[0] ^= 1;
                    hybrid_ironwood::take_payloads(compact, &tx);
                    assert_eq!(*compact, original);
                    compact.ironwood_payloads_mut().next().unwrap().clear();
                    assert!(validate_block(&changed).is_err());
                }
                Ok(())
            })
            .unwrap();
        assert!(
            matched,
            "the mined hybrid payment must appear in the compact block"
        );
    }
}

#[test]
fn a_software_account_switches_and_pays() {
    run(switch_and_pay(Signer::Software));
}

#[test]
fn a_keystone_switches_and_pays() {
    run(switch_and_pay(Signer::Keystone));
}

/// Pays someone from old notes, which moves the change to the account's new keys. An account that
/// was connected without those gets them with the Keystone's approval.
async fn pay_from_old_keys(signer: Signer) {
    let mut f = Fixture::new(signer, 2).await;
    let path = f.path();
    // Never the Orchard note, whose amount would be public.
    assert_eq!(f.spendable(), 2_000_000);
    let (largest, fee) = f.largest();
    assert_eq!(largest + fee, 2_000_000);
    assert_eq!(f.pay(largest + 1).err().unwrap().message, INSUFFICIENT);

    let moves = |f: &Fixture, amount| {
        estimate_moved_by_payment(&path, NETWORK, &f.account, &someone(), amount).unwrap()
    };
    let estimate = moves(&f, 1_200_000);
    let payment = f.pay(1_200_000).unwrap();
    assert!(switches_keys(payment.proposal_id, FLOW).unwrap());
    let left = 800_000 - payment.fee_zatoshi;
    assert_eq!(estimate, Some(left));
    assert_eq!(
        moved_by_payment(payment.proposal_id, FLOW).unwrap(),
        estimate
    );
    let (result, _) = f.approve(payment.proposal_id).await.unwrap();
    assert_eq!(result.status, "pending_broadcast");
    if signer != Signer::Software {
        assert!(!keys_missing(&path, NETWORK, &f.account).unwrap());
    }
    f.mine(Some(&f.sent()), 3);
    f.scanned = ChainState::empty(0.into(), BlockHash([0; 32]));
    f.scan();
    assert_eq!(f.spendable(), left);
    let progress = progress(&path, NETWORK, &f.account, OldPool::Ironwood).unwrap();
    assert_eq!((progress.mined, progress.confirming), (1, false));

    // The change pays the next one without a key switch, and only the Orchard note is left.
    assert_eq!(moves(&f, 100_000), None);
    let next = f.pay(100_000).unwrap();
    assert!(!switches_keys(next.proposal_id, FLOW).unwrap());
    assert_eq!(moved_by_payment(next.proposal_id, FLOW).unwrap(), None);
    let plan = |pool| get_plan(&path, NETWORK, &f.account, pool).unwrap();
    assert_eq!(plan(OldPool::Ironwood), []);
    assert_eq!(plan(OldPool::Orchard)[0].input_zatoshi, 500_000);
}

#[test]
fn a_software_account_pays_from_old_keys() {
    run(pay_from_old_keys(Signer::Software));
}

#[test]
fn a_keystone_pays_from_old_keys_before_it_shared_the_new_ones() {
    run(pay_from_old_keys(Signer::OldKeystone));
}

/// A wallet that falls behind while the Keystone works keeps the finished transaction, and the
/// same reply sends it later.
#[test]
fn a_finished_transaction_waits_for_the_wallet_to_scan() {
    run(async {
        let mut f = Fixture::new(Signer::Keystone, 1).await;
        let (path, url) = (f.path(), f.server.url.clone());
        let id = f.pay(200_000).unwrap().proposal_id;
        sign_request(&path, &url, id, FLOW).await.unwrap().unwrap();
        let reply = answer(&path, id);
        f.mine(None, 1);
        let late = finish(&path, &url, id, FLOW, &reply).await.err().unwrap();
        assert_eq!(late.code, Some(FailureCode::RetryAfterRecovery));
        assert!(f.server.sent_transactions().is_empty());
        f.scan();
        finish(&path, &url, id, FLOW, &reply)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(f.server.sent_transactions().len(), 1);
    });
}

/// A second wallet finds what the account holds at its new addresses once it has read the
/// connect code again.
#[test]
fn the_connect_code_fills_in_missing_keys() {
    activate();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").display().to_string();
    let shown = |seed, new_keys| KeystoneAccountInfo {
        name: "Keystone".into(),
        ufvk: (usk(seed).to_unified_full_viewing_key().encode(&NETWORK)).unwrap(),
        index: 0,
        seed_fingerprint: vec![1; 32],
        new_keys,
    };
    let kind = HardwareSignerKind::Keystone;
    let ufvk = shown(7, None).ufvk;
    let (account, _) =
        keys::import_hardware_account(&path, NETWORK, "Old", &ufvk, &[1; 32], 0, Some(1), kind)
            .unwrap();
    let store = |shown| store_keys(&path, NETWORK, &account, &[shown]);
    let shares = |seed| Some(spending_keys(seed).keystone_shares().to_vec());

    assert!(!store(shown(9, shares(9))).unwrap(), "another account");
    assert!(!store(shown(7, None)).unwrap(), "older firmware");
    assert!(store(shown(7, Some(vec![7; 67]))).is_err());
    assert!(keys_missing(&path, NETWORK, &account).unwrap());
    let saved_balance = || balance_cache::load(&path, "test", &account).unwrap();
    balance_cache::save(&path, "test", &account, "nothing").unwrap();
    assert!(saved_balance().is_some());
    assert!(store(shown(7, shares(7))).unwrap());
    assert!(!keys_missing(&path, NETWORK, &account).unwrap());
    assert_eq!(saved_balance(), None);
}

/// A wallet with more old notes than one key switch takes moves them in groups, and counts the
/// ones that are mined.
#[test]
fn many_notes_take_several_key_switches() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 25).await;
        let path = f.path();
        let pool = OldPool::Ironwood;
        let progress = |f: &Fixture, pool| {
            let progress = progress(&path, NETWORK, &f.account, pool).unwrap();
            (progress.mined, progress.confirming)
        };
        let plan = get_plan(&path, NETWORK, &f.account, pool).unwrap();
        let counts: Vec<_> = plan.iter().map(|batch| batch.note_count).collect();
        assert_eq!(counts, [10, 10, 5]);
        for (index, batch) in plan.iter().enumerate() {
            let left = get_plan(&path, NETWORK, &f.account, pool).unwrap();
            assert_eq!(left, plan[index..]);
            assert_eq!(progress(&f, pool), (index as u32, false));
            let (value, fee) = (batch.input_zatoshi, batch.fee_zatoshi);
            let proposal = propose(&path, NETWORK, &f.account, pool, FLOW, value, fee).unwrap();
            assert_eq!(proposal.remaining_batches as usize, plan.len() - index - 1);
            f.approve(proposal.proposal_id).await.unwrap();
            assert_eq!(progress(&f, pool), (index as u32, true));
            // An Orchard move waits for it too, but isn't further along.
            assert_eq!(progress(&f, OldPool::Orchard), (0, true));
            // Nor can a move that was reviewed before go out now.
            if let Some(next) = plan.get(index + 1) {
                let (value, fee) = (next.input_zatoshi, next.fee_zatoshi);
                let early = propose(&path, NETWORK, &f.account, pool, FLOW, value, fee);
                assert_eq!(early.err().as_deref(), Some(PLAN_CHANGED));
            }
            f.mine(Some(&f.sent()), 3);
            f.scan();
        }
        assert_eq!(progress(&f, pool), (3, false));
        assert_eq!(progress(&f, OldPool::Orchard), (0, false));
        let moved: u64 = plan.iter().map(|b| b.input_zatoshi - b.fee_zatoshi).sum();
        assert_eq!(f.spendable(), moved);
        assert_eq!(get_plan(&path, NETWORK, &f.account, pool).unwrap(), []);
    });
}

/// A key switch that expires doesn't hold the next one back, and its notes can move again.
#[test]
fn an_expired_key_switch_can_be_made_again() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        let (path, pool) = (f.path(), OldPool::Ironwood);
        let plan = |f: &Fixture| get_plan(&path, NETWORK, &f.account, pool).unwrap();
        let (value, fee) = (plan(&f)[0].input_zatoshi, plan(&f)[0].fee_zatoshi);
        let proposal = propose(&path, NETWORK, &f.account, pool, FLOW, value, fee).unwrap();
        f.approve(proposal.proposal_id).await.unwrap();
        assert_eq!(plan(&f), []);
        let expiry = u32::from(f.sent().expiry_height());
        while f.tip() < expiry {
            f.mine(None, 50.min(expiry - f.tip()) as usize);
            f.scan();
        }
        assert_eq!(plan(&f)[0].input_zatoshi, value);
        let progress = progress(&path, NETWORK, &f.account, pool).unwrap();
        assert_eq!(progress, Progress::default());
    });
}

/// Sapling funds move to the account's own Quantum-Safe address.
#[test]
fn a_sapling_note_moves_to_the_quantum_safe_address() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 0).await;
        let (path, pool) = (f.path(), PoolCrossing::SaplingToIronwood);
        let plan = |f: &Fixture| get_pool_migration_plan(&path, NETWORK, &f.account, pool).unwrap();
        let batch = PoolMigrationBatch {
            input_zatoshi: 700_000,
            fee_zatoshi: 56_000,
            note_count: 1,
            public_zatoshi: 700_000,
            needs_note_recovery: true,
        };
        assert_eq!(plan(&f), [batch]);
        let propose = |fee| {
            propose_pool_migration_batch(&path, NETWORK, &f.account, pool, FLOW, 700_000, fee)
        };
        assert_eq!(propose(55_000).err().as_deref(), Some(PLAN_CHANGED));
        let proposal = propose(56_000).unwrap();
        assert_eq!(plan(&f), []);

        f.approve(proposal.proposal_id).await.unwrap();
        let sent = f.sent();
        let paid = sent.pq_parts().unwrap().outputs()[0].value();
        assert_eq!(paid.into_u64(), 644_000);
        f.mine(Some(&sent), 3);
        f.scan();
        assert_eq!(plan(&f), []);
    });
}

/// A payment that the balance covers but one transaction doesn't says so. It isn't short of funds.
#[test]
fn a_payment_from_too_many_old_notes_takes_several_transactions() {
    run(async {
        let f = Fixture::new(Signer::Software, 25).await;
        let refusal = |amount| f.pay(amount).err().unwrap().message;
        assert!(refusal(22_000_000).starts_with("TX_LIMIT_EXCEEDED:"));
        assert_eq!(refusal(25_000_000), INSUFFICIENT);
    });
}

/// Key switches also move the notes at one-time addresses, each address with a transaction of its
/// own. One address has three notes, since a compact block lists the third spend of a proof
/// apart from its outputs.
#[test]
fn key_switches_move_the_notes_at_one_time_addresses() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        f.receive_one_time(&[(0, 400_000), (0, 200_000), (0, 100_000), (1, 500_000)]);
        let path = f.path();
        let pool = OldPool::Ironwood;
        let plan = get_plan(&path, NETWORK, &f.account, pool).unwrap();
        let moves: Vec<_> = (plan.iter())
            .map(|batch| (batch.input_zatoshi, batch.note_count))
            .collect();
        assert_eq!(moves, [(1_000_000, 1), (700_000, 3), (500_000, 1)]);
        // The balance at old addresses is what the plan moves, and one payment reaches as far
        // as one key switch.
        let old = f.balance().old_keys.unwrap();
        assert_eq!((old.spendable, old.pending), (2_200_000, 0));
        let (largest, fee) = f.largest();
        assert_eq!(largest + fee, 1_000_000);

        for batch in &plan {
            let (value, fee) = (batch.input_zatoshi, batch.fee_zatoshi);
            let proposal = propose(&path, NETWORK, &f.account, pool, FLOW, value, fee).unwrap();
            f.approve(proposal.proposal_id).await.unwrap();
            f.mine(Some(&f.sent()), 3);
            f.scan();
        }
        let moved: u64 = plan.iter().map(|b| b.input_zatoshi - b.fee_zatoshi).sum();
        let old = f.balance().old_keys.unwrap();
        assert_eq!((f.spendable(), old.spendable, old.pending), (moved, 0, 0));
        assert_eq!(get_plan(&path, NETWORK, &f.account, pool).unwrap(), []);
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

/// A transparent address of another wallet.
#[cfg(feature = "bonsai-regtest")]
fn transparent_address() -> String {
    let address = transparent::address::TransparentAddress::PublicKeyHash([9; 20]);
    Address::Transparent(address).encode(&NETWORK)
}

/// What a transparent coin or a vault coin of a [`Fixture`] is worth.
#[cfg(feature = "bonsai-regtest")]
const COIN: u64 = 1_000_000;

#[cfg(feature = "bonsai-regtest")]
impl Fixture {
    /// Gives the account a transparent coin and two vault coins. Returns its vault address.
    fn receive_coins(&self) -> String {
        use super::super::bonsai::tests::{receive_transparent, receive_vault, vault_receiver};
        use zakura_pq_keys::SeedPqSigner;
        use zcash_client_sqlite::wallet::pq_transparent::IssuedReceiver;

        let (path, next) = (self.path(), BlockHeight::from(self.tip() + 1));
        let outpoint = transparent::bundle::OutPoint::new([9; 32], 0);
        receive_transparent(&path, &self.account, COIN, outpoint);

        let account = parse_account_uuid(&self.account).unwrap();
        let seed = SecretVec::new(vec![7; 64]);
        let mut signer = SeedPqSigner::new(&seed, &NETWORK, next).unwrap();
        let mut db = open_wallet_db(&path, NETWORK).unwrap();
        let range = db.pq_transparent_refill_range(account).unwrap().unwrap();
        db.provision_pq_transparent_keys(account, &mut signer, range)
            .unwrap();
        self.search_vault();
        let IssuedReceiver::Fresh(address) = db.issue_pq_transparent_receiver(account).unwrap()
        else {
            panic!("The first address is a new one");
        };
        receive_vault(&path, &self.account, &vault_receiver(&seed, next), 2);
        address
    }

    /// Lets the vault catch up with the last block, as a sync does.
    fn search_vault(&self) {
        let conn = rusqlite::Connection::open(self.path()).unwrap();
        super::super::bonsai::tests::index_vault(&conn, self.tip());
    }

    /// Reserves a payment of `amount` to `to` from `pool`, as the app does.
    fn send(&self, to: &str, amount: u64, pool: &str) -> crate::api::sync::ProposalResult {
        let (path, account) = (self.path(), self.account.clone());
        let (network, flow) = ("regtest".into(), FLOW.into());
        let pool = Some(pool.into());
        crate::api::sync::propose_send(path, network, account, flow, to.into(), amount, None, pool)
            .unwrap()
    }

    /// Approves the reserved transaction `id`, mines it, and returns it.
    async fn finish(&mut self, id: u64) -> Transaction {
        self.approve(id).await.unwrap();
        let sent = self.sent();
        self.mine(Some(&sent), 3);
        self.scan();
        self.search_vault();
        sent
    }
}

/// Shields the coins of an account, whose new keys then pay every kind of address.
#[cfg(feature = "bonsai-regtest")]
async fn shield_and_pay(signer: Signer) {
    use super::super::send;

    let mut f = Fixture::new(signer, 0).await;
    let vault = f.receive_coins();
    let (path, url) = (f.path(), f.server.url.clone());

    // The Shield action takes the transparent coin and leaves the vault alone.
    let (shielded, fee) = if signer == Signer::Software {
        let seed = || Ok(SecretVec::new(vec![7; 64]));
        let sent = send::shield_transparent_balance(&path, &url, NETWORK, &f.account, seed);
        let sent = sent.await.unwrap();
        let tx = f.sent();
        f.mine(Some(&tx), 3);
        f.scan();
        f.search_vault();
        (sent.shielded_zatoshi, sent.fee_zatoshi)
    } else {
        let account = f.account.clone();
        let request = send::create_shield_transparent_pczt(&path, &url, NETWORK, &account, FLOW);
        let request = request.await.unwrap();
        assert!(request.pczt_bytes.is_none());
        f.finish(request.proposal_id).await;
        (request.shielded_zatoshi, request.fee_zatoshi)
    };
    assert_eq!((shielded, fee), (COIN - 64_400, 64_400));
    assert_eq!(f.spendable(), shielded);

    // The vault pays someone, and what is left of the coin goes back to the vault.
    let payment = f.send(&someone(), 300_000, "quantum_safe_only");
    let sent = f.finish(payment.proposal_id).await;
    let left = sent.pq_parts().unwrap().outputs()[0].value();
    assert_eq!(left.into_u64(), COIN - 300_000 - payment.fee_zatoshi);
    assert_eq!(f.spendable(), shielded);

    // The other vault coin moves to the shielded balance, which then pays from the new keys.
    let own = address_of(7);
    let move_all = COIN - 68_000;
    let withdrawal = f.send(&own, move_all, "quantum_safe_only");
    f.finish(withdrawal.proposal_id).await;
    let mut balance = shielded + COIN - withdrawal.fee_zatoshi;
    assert_eq!(f.spendable(), balance);
    let transparent = transparent_address();
    for (to, pool) in [(&transparent, "shielded_only"), (&vault, "ironwood")] {
        let payment = f.send(to, 100_000, pool);
        let sent = f.finish(payment.proposal_id).await;
        let paid = if to == &vault {
            sent.pq_parts().unwrap().outputs()[0].value()
        } else {
            sent.transparent_bundle().unwrap().vout[0].value()
        };
        assert_eq!(paid.into_u64(), 100_000);
        balance -= 100_000 + payment.fee_zatoshi;
        assert_eq!(f.spendable(), balance);
    }

    // Activity shows the last one as a move to the vault.
    let (network, account) = ("regtest".into(), f.account.clone());
    let rows = crate::api::sync::get_transaction_history(path.clone(), network, None, account);
    let row = &rows.unwrap()[0];
    let shown = (row.tx_kind.as_str(), row.display_amount, row.fee);
    assert_eq!(shown, ("vault_deposit", 100_000, 64_800));

    // One transaction funds several Gift Cards.
    let cards = [9, 10, 11, 12].map(|seed| (address_of(seed), 50_000));
    let payment = send::propose_payment_link_batch(&path, NETWORK, &f.account, FLOW, &cards);
    let payment = payment.unwrap();
    f.finish(payment.proposal_id).await;
    balance -= 200_000 + payment.fee_zatoshi;
    assert_eq!(f.spendable(), balance);
    let cards = [9, 10, 11, 12, 13].map(|seed| (address_of(seed), 50_000));
    let refusal = send::propose_payment_link_batch(&path, NETWORK, &f.account, FLOW, &cards);
    let code = refusal.err().unwrap().code;
    assert_eq!(code, Some(FailureCode::PaymentLinkBatchNotOneTransaction));
}

#[cfg(feature = "bonsai-regtest")]
#[test]
fn a_software_account_shields_and_pays_every_address() {
    run(shield_and_pay(Signer::Software));
}

#[cfg(feature = "bonsai-hardware")]
#[test]
fn a_keystone_shields_and_pays_every_address() {
    run(shield_and_pay(Signer::Keystone));
}

/// The change of a swap deposit has a memo that names the refund address, so a wallet restored
/// from the seed finds that address again.
#[cfg(feature = "bonsai-regtest")]
#[test]
fn a_restored_wallet_finds_the_refund_address_of_a_swap() {
    use super::super::send;
    use zcash_client_backend::data_api::wallet::decrypt_and_store_transaction;

    run(async {
        let mut f = Fixture::new(Signer::Software, 0).await;
        f.receive_coins();
        let (path, url) = (f.path(), f.server.url.clone());
        let seed = || Ok(SecretVec::new(vec![7; 64]));
        let sent = send::shield_transparent_balance(&path, &url, NETWORK, &f.account, seed);
        sent.await.unwrap();
        f.mine(Some(&f.sent()), 3);
        f.scan();

        let deposit = transparent_address();
        let account = parse_account_uuid(&f.account).unwrap();
        let now = crate::wallet::one_time_ivk::now().unwrap();
        let mut db = open_wallet_db(&path, NETWORK).unwrap();
        db.enable_one_time_recovery(account).unwrap();
        let refund = db.reserve_refund_key(account, f.tip().into());
        let refund = refund.unwrap().unwrap().key_id().index();
        db.record_refund_operation(account, refund, &deposit, now + 3_600, now)
            .unwrap();
        drop(db);
        // Nothing is left over, but the memo still needs a note.
        let fee = send::estimate_fee_with_swap_refund(&path, NETWORK, &f.account, &deposit, 1_000);
        let amount = f.spendable() - fee.unwrap();
        let propose = send::propose_send_with_swap_refund;
        let payment = propose(&path, NETWORK, &f.account, FLOW, &deposit, amount, refund).unwrap();
        f.approve(payment.proposal_id).await.unwrap();
        let sent = f.sent();
        f.mine(Some(&sent), 0);
        let height = f.tip();
        f.mine(None, 3);

        let restored = f.dir.path().join("restored.db").display().to_string();
        let seed = SecretVec::new(vec![7; 64]);
        keys::init_db_and_create_account(&restored, NETWORK, &seed, Some(1), "Restored").unwrap();
        let mut db = open_wallet_db(&restored, NETWORK).unwrap();
        db.update_chain_tip(f.tip().into()).unwrap();
        let genesis = ChainState::empty(0.into(), BlockHash([0; 32]));
        scan_cached_blocks(&NETWORK, f.chain.cache(), &mut db, 1.into(), &genesis, 100).unwrap();
        decrypt_and_store_transaction(&NETWORK, &mut db, &sent, Some(height.into())).unwrap();
        let conn = rusqlite::Connection::open(&restored).unwrap();
        let found: Vec<u8> = conn
            .query_row(
                "SELECT key_index FROM ironwood_one_time_keys WHERE purpose = 0",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(found, refund.to_be_bytes());
    });
}

#[test]
fn mainnet_vault_pairing_never_offers_a_shielded_key_update() {
    use crate::{api::vault, wallet::vault::synthetic_account_qr};
    use vizor_vault_protocol::NetworkId;

    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let qr = synthetic_account_qr(NetworkId::Mainnet, false);
    let draft = vault::validate_vault_account_export(qr.clone(), "main".into()).unwrap();
    assert!(!draft.has_shielded_keys);
    let account = vault::import_vault_account(
        path.into(),
        "main".into(),
        "Vault".into(),
        draft.canonical_bytes,
        4_800_000,
    )
    .unwrap();
    assert!(!vault_new_keys_missing(path, WalletNetwork::Main, &account.account_uuid).unwrap());
    assert_eq!(
        vault::vault_account_quantum_safe_keys(path.into(), "main".into(), qr).unwrap(),
        "none"
    );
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
    assert!(vault_new_keys_missing(path, network, &uuid).unwrap());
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
    assert!(!vault_new_keys_missing(path, network, &uuid).unwrap());
    assert_eq!(add(uuid.clone()).unwrap(), uuid);
    assert_eq!(
        keys::list_account_uuids_from_db(path).unwrap(),
        vec![uuid.clone()]
    );
    assert!(db.get_switched_viewing_keys(id).unwrap().is_some());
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

pub(super) mod vault_rounds;
