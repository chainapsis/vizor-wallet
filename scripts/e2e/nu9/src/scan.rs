//! Restore a disposable wallet from the shared fork's checkpoint through a fixed tip.
use anyhow::{Context, Result, ensure};
use rand::{rand_core::UnwrapErr, rngs::SysRng};
use secrecy::{ExposeSecret, SecretVec};
use std::time::Duration;
use tonic::transport::{Channel, ClientTlsConfig, Endpoint};
use zcash_client_backend::{
    data_api::{
        Account, AccountBirthday, InputSource, OutputLockStore, WalletWrite,
        chain::{ChainState, scan_cached_blocks},
        testing::TestCache,
        wallet::{ConfirmationsPolicy, input_selection::LockFilter},
    },
    pq_shielded::SpendingKeys,
    proto::{
        compact_formats::CompactBlock,
        service::{BlockId, BlockRange, ChainSpec, Empty, PoolType},
    },
    wallet::{LockOwner, OutputRef, ReceivedNote},
};
use zcash_client_sqlite::{
    AccountUuid, ReceivedNoteId, WalletDb, testing::BlockCache, util::SystemClock,
    wallet::init::init_wallet_db,
};
use zcash_protocol::{
    PoolType as NotePool, ShieldedPool,
    consensus::{BlockHeight, NetworkType, NetworkUpgrade, Parameters, TEST_NETWORK},
};
pub const ACTIVATION: u32 = 4_795_153;
pub const BIRTHDAY: u32 = 4_793_853;
pub type Client =
    zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<
        Channel,
    >;
pub type Seed = SecretVec<u8>;
#[derive(Debug, Clone, Copy)]
pub struct Fork;
impl Parameters for Fork {
    fn network_type(&self) -> NetworkType {
        NetworkType::Test
    }
    fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        match nu {
            NetworkUpgrade::Nu9 => Some(ACTIVATION.into()),
            _ => TEST_NETWORK.activation_height(nu),
        }
    }
}

pub fn keys(seed: &Seed, account: u32) -> Result<SpendingKeys> {
    SpendingKeys::from_seed(&Fork, seed.expose_secret(), account.try_into()?)
        .context("Invalid devnet account")
}
pub const SOURCE: u32 = 0;
pub const RECIPIENT: u32 = 1;
pub const SHIELDED: u32 = 2;
pub async fn connect() -> Result<Channel> {
    Ok(
        Endpoint::from_static("https://nu9-devnet.valargroup.dev:443")
            .tls_config(ClientTlsConfig::new().with_webpki_roots())?
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(90))
            .connect()
            .await?,
    )
}
pub fn at(height: u64) -> BlockId {
    BlockId {
        height,
        hash: vec![],
    }
}
pub struct Scan {
    pub blocks: Vec<CompactBlock>,
    prior: ChainState,
}
impl Scan {
    pub async fn read(client: &mut Client) -> Result<Self> {
        let info = client.get_lightd_info(Empty {}).await?.into_inner();
        ensure!(
            info.chain_name == "test"
                && info.consensus_branch_id == "3d9f4c21"
                && info.pq_transparent_support,
            "Expected the active NU9 test fork"
        );
        zcash_client_backend::sync::require_nu9_support(&info)?;
        let tip = client.get_latest_block(ChainSpec {}).await?.into_inner();
        ensure!(
            tip.height >= ACTIVATION as u64 && tip.height < u32::MAX as u64,
            "NU9 is not active"
        );
        let state = client
            .get_tree_state(at((BIRTHDAY - 1) as u64))
            .await?
            .into_inner();
        ensure!(
            state.height == u64::from(BIRTHDAY - 1)
                && state.network == "test"
                && state.hash == "40eb8f560f587ebfa25d989f9e9ba17487f132d44186e52e6af0b169124b21cc",
            "Wrong fork checkpoint"
        );
        let prior = state.to_chain_state()?;
        let mut stream = client
            .get_block_range(BlockRange {
                start: Some(at(BIRTHDAY.into())),
                end: Some(at(tip.height)),
                pool_types: vec![
                    PoolType::Sapling as i32,
                    PoolType::Orchard as i32,
                    PoolType::Ironwood as i32,
                    PoolType::IronwoodOpaquePayloads as i32,
                ],
            })
            .await?
            .into_inner();
        let mut blocks: Vec<CompactBlock> = Vec::new();
        while let Some(next) = stream.message().await? {
            ensure!(
                next.height == BIRTHDAY as u64 + blocks.len() as u64
                    && next.height <= tip.height
                    && next.hash.len() == 32
                    && next.prev_hash.as_slice()
                        == blocks
                            .last()
                            .map_or(prior.block_hash().0.as_slice(), |b| b.hash.as_slice()),
                "Inconsistent block at {}",
                next.height
            );
            if next.height >= u64::from(ACTIVATION) {
                zcash_client_backend::sync::validate_ironwood_payloads(&next)
                    .map_err(|e| anyhow::anyhow!("Missing Ironwood payloads: {e}"))?;
            }
            blocks.push(next);
        }
        ensure!(
            blocks
                .last()
                .is_some_and(|b| b.height == tip.height && b.hash == tip.hash),
            "Incomplete scan or fork changed"
        );
        Ok(Self { blocks, prior })
    }
    pub fn restore(&self, seed: &Seed, index: u32, through: u32) -> Result<Wallet> {
        let mut wallet = self.empty(seed, index, through, std::path::Path::new(":memory:"))?;
        self.range(&mut wallet, &self.prior, through)?;
        Ok(wallet)
    }

    fn empty(
        &self,
        seed: &Seed,
        index: u32,
        through: u32,
        path: &std::path::Path,
    ) -> Result<Wallet> {
        let mut db = WalletDb::for_path(path, Fork, SystemClock, UnwrapErr(SysRng))?;
        init_wallet_db(&mut db, None)
            .map_err(|_| anyhow::anyhow!("Wallet initialization failed"))?;
        let birthday = AccountBirthday::from_parts(self.prior.clone(), None);
        let account = db
            .import_account_hd("Devnet", seed, index.try_into()?, &birthday, None)?
            .0
            .id();
        // A historical snapshot ending before activation has only the old keys.
        // Register the switched key before any scan that includes NU9.
        if through >= ACTIVATION {
            let switched = keys(seed, index)?
                .payment_viewing_key()
                .context("Missing switched key")?;
            db.set_switched_ironwood_key(account, &switched)?;
        }
        let tip = BlockHeight::from_u32(through);
        db.update_chain_tip(tip)?;
        Ok(Wallet { db, account, tip })
    }

    fn range(&self, wallet: &mut Wallet, prior: &ChainState, end: u32) -> Result<()> {
        let start = u32::from(prior.block_height()) + 1;
        let mut cache = BlockCache::new();
        let first = u32::from(self.prior.block_height()) + 1;
        let records = self
            .blocks
            .get((start - first) as usize..=(end - first) as usize)
            .context("Missing range")?;
        for record in records {
            cache.insert(record);
        }
        let scan = scan_cached_blocks(
            &Fork,
            cache.block_source(),
            &mut wallet.db,
            start.into(),
            prior,
            records.len(),
        )
        .map_err(|e| anyhow::anyhow!("Incomplete wallet scan: {e:?}"))?;
        ensure!(
            scan.scanned_range().end == BlockHeight::from_u32(end) + 1,
            "Incomplete scan"
        );
        Ok(())
    }
    pub fn tip(&self) -> u32 {
        self.blocks.last().unwrap().height as u32
    }
}
pub struct Wallet {
    pub db: WalletDb<rusqlite::Connection, Fork, SystemClock, UnwrapErr<SysRng>>,
    pub account: AccountUuid,
    pub tip: BlockHeight,
}
impl Wallet {
    /// The unspent notes that the account's switched key received, locked or not.
    pub fn switched_notes(&self) -> Result<Vec<ReceivedNote<ReceivedNoteId, orchard::Note>>> {
        Ok(self.db.select_switched_ironwood_notes(
            self.account,
            (self.tip + 1).into(),
            ConfirmationsPolicy::MIN,
            &[],
            LockFilter::Unfiltered,
        )?)
    }

    /// Leave these notes of `pool`, and no others, out of the next proposals. The locks only
    /// exist in this freshly restored, in-memory wallet.
    pub fn hide<'a>(
        &mut self,
        pool: ShieldedPool,
        notes: impl Iterator<Item = &'a ReceivedNote<ReceivedNoteId, orchard::Note>>,
    ) -> Result<()> {
        let notes: Vec<_> = notes
            .map(|n| OutputRef::new(*n.txid(), NotePool::Shielded(pool), n.output_index().into()))
            .collect();
        self.db.clear_locked_outputs(self.account)?;
        let count = self
            .db
            .lock_outputs(&notes, LockOwner::new([1; 32]), u32::MAX.into())?;
        ensure!(count == notes.len(), "Could not isolate the inputs");
        Ok(())
    }

    pub fn received(&self, id: &str) -> Result<Vec<u64>> {
        let mut amounts: Vec<_> = self
            .switched_notes()?
            .into_iter()
            .filter(|n| n.txid().to_string() == id)
            .map(|n| n.note().value().inner())
            .collect();
        amounts.sort_unstable();
        Ok(amounts)
    }
}

impl Scan {
    /// Exercise reordering and rewinds only on local copies of mined blocks.
    pub async fn exercise_recovery(
        &self,
        client: &mut Client,
        seed: &Seed,
        height: u32,
        expected: &Wallet,
    ) -> Result<()> {
        use crate::invariant;
        let last = &self.blocks[(height - BIRTHDAY) as usize];
        let prior = client
            .get_tree_state(at(u64::from(height - 1)))
            .await?
            .into_inner()
            .to_chain_state()?;
        ensure!(
            prior.block_height() + 1 == expected.tip
                && prior.block_hash().0.as_slice() == last.prev_hash,
            "Fork changed"
        );
        let mut incomplete = last.clone();
        let tx = incomplete
            .vtx
            .iter_mut()
            .find(|tx| !tx.ironwood_join_splits.is_empty())
            .context("Missing hybrid transaction")?;
        tx.ironwood_join_splits[0].outputs[0].opaque_payload.clear();
        invariant(
            "missing_payload",
            zcash_client_backend::sync::validate_ironwood_payloads(&incomplete).is_err(),
        )?;

        let directory = tempfile::tempdir()?;
        let path = directory.path().join("restart.sqlite");
        let mut restart = self.empty(seed, SOURCE, height, &path)?;
        self.range(&mut restart, &self.prior, height - 1)?;
        let account = restart.account;
        drop(restart);
        let mut restart = Wallet {
            db: WalletDb::for_path(&path, Fork, SystemClock, UnwrapErr(SysRng))?,
            account,
            tip: expected.tip,
        };
        let original = restart.inventory()?;
        self.range(&mut restart, &prior, height)?;
        let target = expected.inventory()?;
        invariant(
            "restart",
            original != target && restart.inventory()? == target,
        )?;
        restart.db.truncate_to_chain_state(prior.clone())?;
        restart.db.update_chain_tip(expected.tip)?;
        invariant("rewind", restart.inventory()? == original)?;
        self.range(&mut restart, &prior, height)?;
        invariant("replay", restart.inventory()? == target)?;

        let mut reverse = self.empty(seed, SOURCE, height, std::path::Path::new(":memory:"))?;
        self.range(&mut reverse, &prior, height)?;
        self.range(&mut reverse, &self.prior, height - 1)?;
        self.range(&mut reverse, &prior, height)?;
        invariant("tip_first", reverse.inventory()? == target)?;
        Ok(())
    }
}

impl Wallet {
    pub fn inventory(&self) -> Result<Vec<(String, u16, u64)>> {
        let mut notes: Vec<_> = self
            .switched_notes()?
            .iter()
            .map(|n| {
                (
                    n.txid().to_string(),
                    n.output_index(),
                    n.note().value().inner(),
                )
            })
            .collect();
        notes.sort();
        Ok(notes)
    }
}
