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
use zcash_protocol::{ShieldedPool, TxId, consensus::BlockHeight};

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

/// Move the notes of one pool. A key switch takes old Orchard and Ironwood notes together, so
/// hide those of the other pool to give each its own receipt.
pub fn proposal(seed: &Seed, wallet: &mut Wallet, pool: Pool) -> Result<Proposal<AccountUuid>> {
    let (account, tip) = (wallet.account, wallet.tip);
    let request = match pool {
        Pool::Sapling => Request::SaplingWithdrawal(transparent_receiver(seed)?),
        Pool::Orchard => {
            let other = wallet
                .db
                .get_unspent_ironwood_notes_at_historical_height(account, tip)?;
            wallet.hide(ShieldedPool::Ironwood, other.iter())?;
            Request::KeySwitch(pq_shielded::OldPool::Orchard)
        }
        Pool::Ironwood => {
            let other = wallet
                .db
                .get_unspent_orchard_notes_at_historical_height(account, tip)?;
            wallet.hide(ShieldedPool::Orchard, other.iter())?;
            Request::KeySwitch(pq_shielded::OldPool::Ironwood)
        }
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
    let iw = match reviewed.request() {
        Request::SaplingWithdrawal(_) => None,
        _ => Some(tree(channel.clone(), wallet, Pool::Ironwood).await?),
    };
    let frozen = match reviewed.released() {
        Some((pool, _)) => Some(tree(channel, wallet, pool).await?),
        None => None,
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
    use tonic::Code;
    use zakura_pir_client::recovery_witness::ztreamer::Error;
    use zcash_client_backend::recovery::UpdateError;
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
        // The library saves completed batches, so another read continues at
        // the last checkpoint and still verifies the root against the scanned tip.
        let retry = match &update {
            Err(Error::Behind) => attempt < 10,
            Err(Error::Rpc(Code::DeadlineExceeded | Code::Unavailable)) => attempt < 3,
            Err(Error::Compact(UpdateError::Server(status))) => {
                attempt < 3 && matches!(status.code(), Code::DeadlineExceeded | Code::Unavailable)
            }
            _ => false,
        };
        if !retry {
            return update?.context("Missing recovery root");
        }
        tokio::time::sleep(std::time::Duration::from_secs(2)).await;
    }
    unreachable!()
}
