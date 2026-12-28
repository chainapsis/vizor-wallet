//! Keep network trust and fixture key access in the demo. The wallet owns the proposal,
//! proof, signing and outgoing transaction record.
use super::scan::{ACTIVATION, RECIPIENT, SENDER, Wallet, network};
use anyhow::{Context, Result, ensure};
use secrecy::SecretVec;
use tonic::transport::Channel;
use zakura_pir_client::recovery_witness::ztreamer::{RootTrust, Ztreamer};
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, SeedPqSigner};
use zakura_recovery_tree::Pool;
use zcash_client_backend::{
    pq_shielded::{
        self, IronwoodReceiver, Proposal, Request, ReviewedTerms, SpendingKeys, propose,
    },
    pq_transparent::{PqTransparentReceiver, export_pq_receivers},
};
use zcash_client_sqlite::AccountUuid;
use zcash_protocol::{TxId, consensus::BlockHeight};

pub fn transparent_receiver() -> Result<PqTransparentReceiver> {
    Ok(transparent_key(0)?.receiver)
}

pub fn transparent_key(
    index: u32,
) -> Result<zcash_client_backend::pq_transparent::PqExportedReceiver> {
    let seed = SecretVec::new(vec![RECIPIENT; 32]);
    let params = network();
    let height = BlockHeight::from_u32(ACTIVATION);
    let mut signer = SeedPqSigner::new(&seed, &params, height)
        .map_err(|_| anyhow::anyhow!("Cannot derive the demo signer"))?;
    let receivers = export_pq_receivers(
        &mut signer,
        &params,
        zip32::AccountId::ZERO,
        PqKeyPolicy::first_slice(),
        PqKeyIndex::new(index).context("Invalid demo index")?
            ..PqKeyIndex::new(index + 1).context("Invalid demo range")?,
        height,
    )
    .map_err(|_| anyhow::anyhow!("Cannot derive the PQ transparent receiver"))?;
    receivers.into_iter().next().context("Missing PQ receiver")
}

pub fn keys(seed: u8) -> Result<SpendingKeys> {
    SpendingKeys::from_seed(&network(), &[seed; 32], zip32::AccountId::ZERO)
        .context("Invalid recipient account")
}

pub fn proposal(wallet: &Wallet, pool: Pool) -> Result<Proposal<AccountUuid>> {
    let receiver =
        || IronwoodReceiver::from_keys(&keys(RECIPIENT)?, 0).context("Invalid payment address");
    let request = match pool {
        Pool::Sapling => Request::SaplingWithdrawal(transparent_receiver()?),
        Pool::Orchard => Request::OrchardKeySwitch(receiver()?),
        Pool::Ironwood => Request::IronwoodKeySwitch(receiver()?),
    };
    Ok(propose(&wallet.db, &network(), wallet.account, request)?)
}

pub async fn create(
    channel: Channel,
    wallet: &mut Wallet,
    reviewed: &ReviewedTerms,
) -> Result<TxId> {
    let pool = reviewed.pool();
    let live = propose(&wallet.db, &network(), wallet.account, reviewed.request())?;
    let current = live.terms();
    ensure!(
        current.inputs() == reviewed.inputs()
            && current.value() == reviewed.value()
            && current.outputs() == reviewed.outputs()
            && current.fee() == reviewed.fee(),
        "Inputs or amounts changed since review"
    );
    let service = Ztreamer::new(channel, "Regtest", RootTrust::TrustedEndpoint);
    let db = &mut wallet.db;
    let params = network();
    let iw = if pool == Pool::Sapling {
        None
    } else {
        Some(
            service
                .update_compact(&params, db, Pool::Ironwood)
                .await?
                .context("Missing Ironwood root")?,
        )
    };
    let frozen = if pool == Pool::Ironwood {
        None
    } else {
        service
            .update_compact_frozen(&params, db, pool, ACTIVATION - 1)
            .await?
    };
    let keys = SpendingKeys::from_seed(&params, &[SENDER; 32], zip32::AccountId::ZERO)
        .context("Invalid sender account")?;
    Ok(pq_shielded::create(
        db,
        &params,
        &keys,
        &live,
        iw.as_ref(),
        frozen.as_ref(),
    )?)
}
