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
        service::{
            BlockId, BlockRange, ChainSpec, Empty, PoolType,
            compact_tx_streamer_client::CompactTxStreamerClient,
        },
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
pub type Client = CompactTxStreamerClient<Channel>;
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
        let records = self
            .blocks
            .get(..=(through.checked_sub(BIRTHDAY).context("Before birthday")? as usize))
            .context("Missing blocks")?;
        let mut cache = BlockCache::new();
        for record in records {
            cache.insert(record);
        }
        let mut db = WalletDb::for_path(":memory:", Fork, SystemClock, UnwrapErr(SysRng))?;
        init_wallet_db(&mut db, None)
            .map_err(|_| anyhow::anyhow!("Wallet initialization failed"))?;
        let birthday = AccountBirthday::from_parts(self.prior.clone(), None);
        let account = db
            .import_account_hd("Devnet", seed, index.try_into()?, &birthday, None)?
            .0
            .id();
        // Stored before the scan, so that it finds the notes this key receives.
        let switched = keys(seed, index)?
            .payment_viewing_key()
            .context("Missing switched key")?;
        db.set_switched_ironwood_key(account, &switched)?;
        let tip = BlockHeight::from_u32(through);
        db.update_chain_tip(tip)?;
        let scan = scan_cached_blocks(
            &Fork,
            cache.block_source(),
            &mut db,
            BIRTHDAY.into(),
            &self.prior,
            records.len(),
        )
        .map_err(|e| anyhow::anyhow!("Incomplete wallet scan: {e:?}"))?;
        ensure!(scan.scanned_range().end == tip + 1, "Incomplete scan");
        Ok(Wallet { db, account, tip })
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
