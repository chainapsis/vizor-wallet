//! Build the same three recovery proposals as the Vizor five-flow demo.
use crate::scan::{ACTIVATION, Fork, RECIPIENT, SOURCE, Seed, Wallet, keys};
use anyhow::{Context, Result, ensure};

use tonic::transport::Channel;
use zakura_pir_client::recovery_witness::ztreamer::{RootTrust, Ztreamer};
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, SeedPqSigner};
use zakura_recovery_tree::Pool;
use zcash_client_backend::{
    data_api::wallet::ConfirmationsPolicy,
    pq_shielded::{self, Proposal, Request, ReviewedTerms, propose},
    pq_transparent::{PqTransparentReceiver, export_pq_receivers},
};
use zcash_client_sqlite::AccountUuid;
use zcash_protocol::{TxId, consensus::BlockHeight};

pub fn transparent_receiver(seed: &Seed) -> Result<PqTransparentReceiver> {
    Ok(transparent_key(seed, 0)?.receiver)
}

pub fn transparent_key(
    seed: &Seed,
    index: u32,
) -> Result<zcash_client_backend::pq_transparent::PqExportedReceiver> {
    let params = Fork;
    let height = BlockHeight::from_u32(ACTIVATION);
    let mut signer = SeedPqSigner::new(seed, &params, height)
        .map_err(|_| anyhow::anyhow!("Cannot derive the demo signer"))?;
    let receivers = export_pq_receivers(
        &mut signer,
        &params,
        RECIPIENT.try_into()?,
        PqKeyPolicy::first_slice(),
        PqKeyIndex::new(index).context("Invalid demo index")?
            ..PqKeyIndex::new(index + 1).context("Invalid demo range")?,
        height,
    )
    .map_err(|_| anyhow::anyhow!("Cannot derive the PQ transparent receiver"))?;
    receivers.into_iter().next().context("Missing PQ receiver")
}

pub fn proposal(seed: &Seed, wallet: &Wallet, pool: Pool) -> Result<Proposal<AccountUuid>> {
    let request = match pool {
        Pool::Sapling => Request::SaplingWithdrawal(transparent_receiver(seed)?),
        Pool::Orchard => Request::OrchardKeySwitch,
        Pool::Ironwood => Request::IronwoodKeySwitch,
    };
    Ok(propose(
        &wallet.db,
        &Fork,
        wallet.account,
        request,
        ConfirmationsPolicy::MIN,
    )?)
}

pub async fn create(
    seed: &Seed,
    channel: Channel,
    wallet: &mut Wallet,
    reviewed: &ReviewedTerms,
) -> Result<TxId> {
    let pool = reviewed.pool();
    let live = propose(
        &wallet.db,
        &Fork,
        wallet.account,
        reviewed.request().clone(),
        ConfirmationsPolicy::MIN,
    )?;
    let current = live.terms();
    ensure!(
        current.inputs() == reviewed.inputs()
            && current.value() == reviewed.value()
            && current.outputs() == reviewed.outputs()
            && current.fee() == reviewed.fee(),
        "Inputs or amounts changed since review"
    );
    let iw = if pool == Pool::Sapling {
        None
    } else {
        Some(tree(channel.clone(), wallet, Pool::Ironwood).await?)
    };
    let frozen = if pool == Pool::Ironwood {
        None
    } else {
        Some(tree(channel, wallet, pool).await?)
    };
    let db = &mut wallet.db;
    let params = Fork;
    let keys = keys(seed, SOURCE)?;
    Ok(pq_shielded::create(
        db,
        &params,
        &keys,
        &live,
        iw.as_ref(),
        frozen.as_ref(),
    )?)
}

// The block stream may advance before the recovery service publishes its tree.
// Wait for that exact scanned block. Never retry proof creation or submission.
pub async fn tree(
    channel: Channel,
    wallet: &mut Wallet,
    pool: Pool,
) -> Result<zakura_recovery_tree::TreeState> {
    use zakura_pir_client::recovery_witness::ztreamer::Error;
    let service = Ztreamer::new(channel, "Testnet", RootTrust::TrustedEndpoint);
    for attempt in 0..=10 {
        let update = match pool {
            Pool::Ironwood => service.update_compact(&Fork, &mut wallet.db, pool).await,
            _ => {
                service
                    .update_compact_frozen(&Fork, &mut wallet.db, pool, ACTIVATION - 1)
                    .await
            }
        };
        match update {
            Err(Error::Behind) if attempt < 10 => {
                tokio::time::sleep(std::time::Duration::from_secs(2)).await
            }
            result => return result?.context("Missing recovery root"),
        }
    }
    unreachable!()
}
