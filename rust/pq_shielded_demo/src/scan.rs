//! Every scan starts at genesis in an empty database. This is intentionally
//! specific to the short-lived Regtest fixture and its public test accounts.
use anyhow::{Context, Result, ensure};
use rand::{rand_core::UnwrapErr, rngs::SysRng};
use secrecy::SecretVec;
use std::time::Duration;
use tonic::transport::{Channel, Endpoint};
use zcash_client_backend::{
    data_api::{
        Account, AccountBirthday, AccountPurpose, WalletWrite,
        chain::{ChainState, scan_cached_blocks},
        testing::TestCache,
    },
    proto::{
        compact_formats::CompactBlock,
        service::{
            BlockId, BlockRange, ChainSpec, Empty, PoolType,
            compact_tx_streamer_client::CompactTxStreamerClient,
        },
    },
};
use zcash_client_sqlite::{
    AccountUuid, WalletDb, testing::BlockCache, util::SystemClock, wallet::init::init_wallet_db,
};
use zcash_protocol::{consensus::BlockHeight, local_consensus::LocalNetwork};

pub const ACTIVATION: u32 = 120;
pub const SENDER: u8 = 7;
pub const RECIPIENT: u8 = 8;
pub type Db = WalletDb<rusqlite::Connection, LocalNetwork, SystemClock, UnwrapErr<SysRng>>;
pub type Client = CompactTxStreamerClient<Channel>;

pub fn network() -> LocalNetwork {
    let first = Some(1.into());
    LocalNetwork {
        overwinter: first,
        sapling: first,
        blossom: first,
        heartwood: first,
        canopy: first,
        nu5: first,
        nu6: first,
        nu6_1: first,
        nu6_2: first,
        nu6_3: Some(110.into()),
        nu7: Some(112.into()),
        nu8: Some(114.into()),
        nu9: Some(ACTIVATION.into()),
    }
}

pub async fn connect(port: u16) -> Result<Channel> {
    ensure!(port != 0, "Missing local Ztreamer port");
    Ok(Endpoint::from_shared(format!("http://127.0.0.1:{port}"))?
        .connect_timeout(Duration::from_secs(5))
        .timeout(Duration::from_secs(90))
        .connect()
        .await?)
}

fn check_chain(name: &str, height: u64) -> Result<()> {
    ensure!(
        name.eq_ignore_ascii_case("regtest"),
        "Only local Regtest is supported"
    );
    ensure!(
        height >= u64::from(ACTIVATION),
        "NU9 activates at block {ACTIVATION}"
    );
    Ok(())
}

pub async fn blocks(client: &mut Client) -> Result<Vec<CompactBlock>> {
    let info = client.get_lightd_info(Empty {}).await?.into_inner();
    let tip = client.get_latest_block(ChainSpec {}).await?.into_inner();
    check_chain(&info.chain_name, tip.height)?;
    let block = |height| {
        Some(BlockId {
            height,
            hash: vec![],
        })
    };
    let mut stream = client
        .get_block_range(BlockRange {
            start: block(1),
            end: block(tip.height),
            pool_types: vec![
                PoolType::Sapling as i32,
                PoolType::Orchard as i32,
                PoolType::Ironwood as i32,
            ],
        })
        .await?
        .into_inner();
    let mut blocks = vec![];
    while let Some(next) = stream.message().await? {
        ensure!(
            next.height == blocks.len() as u64 + 1 && next.height <= tip.height,
            "Missing or reordered Regtest block"
        );
        blocks.push(next);
    }
    ensure!(
        blocks.len() as u64 == tip.height && blocks.last().is_some_and(|b| b.hash == tip.hash),
        "Ztreamer changed tips during the scan"
    );
    Ok(blocks)
}

pub struct Wallet {
    pub db: Db,
    pub account: AccountUuid,
    pub tip: BlockHeight,
}

impl Wallet {
    pub fn restore(records: &[CompactBlock], seed: u8) -> Result<Self> {
        let genesis = ChainState::empty(
            0.into(),
            records.first().context("Empty chain")?.prev_hash(),
        );
        let mut cache = BlockCache::new();
        for record in records {
            cache.insert(record);
        }
        let mut db = WalletDb::for_path(":memory:", network(), SystemClock, UnwrapErr(SysRng))?;
        init_wallet_db(&mut db, None)
            .map_err(|_| anyhow::anyhow!("Cannot initialize demo wallet"))?;
        let birthday = AccountBirthday::from_parts(genesis.clone(), None);
        let account = if seed == RECIPIENT {
            let viewing_key = super::operations::recipient_keys()?
                .payment_account()
                .context("Missing Ironwood payment account")?;
            db.import_account_ufvk(
                "Payment recipient",
                &viewing_key,
                &birthday,
                AccountPurpose::Spending { derivation: None },
                None,
            )?
            .id()
        } else {
            db.create_account(
                "Demo sender",
                &SecretVec::new(vec![seed; 32]),
                &birthday,
                None,
            )?
            .0
        };
        let tip = BlockHeight::from_u32(records.len().try_into()?);
        db.update_chain_tip(tip)?;
        let scan = scan_cached_blocks(
            &network(),
            cache.block_source(),
            &mut db,
            1.into(),
            &genesis,
            records.len(),
        )
        .map_err(|_| anyhow::anyhow!("Regtest wallet scan failed"))?;
        ensure!(
            scan.scanned_range().end == tip + 1,
            "Incomplete Regtest scan"
        );
        Ok(Self { db, account, tip })
    }

    pub fn received(&self, id: &str) -> Result<Vec<u64>> {
        Ok(self
            .db
            .get_unspent_ironwood_notes_at_historical_height(self.account, self.tip)?
            .into_iter()
            .filter(|n| n.txid().to_string() == id)
            .map(|n| n.note().value().inner())
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn require_a_regtest_chain_that_has_activated_nu9() {
        assert!(check_chain("Regtest", 119).is_err());
        assert!(check_chain("main", 120).is_err());
        assert!(check_chain("test", 120).is_err());
        assert!(check_chain("Regtest", 120).is_ok());
    }
}
