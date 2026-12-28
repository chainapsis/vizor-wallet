//! Keep network trust and fixture key access in the demo. The wallet owns the proposal,
//! proof, signing and outgoing transaction record.
use super::scan::{ACTIVATION, RECIPIENT, SENDER, Wallet, network};
use anyhow::{Context, Result, ensure};
use orchard::keys::{FullViewingKey, Scope, SpendingKey};
use tonic::transport::Channel;
use zakura_pir_client::recovery_witness::ztreamer::{RootTrust, Ztreamer};
use zakura_recovery_tree::Pool;
use zcash_client_backend::recovery::transaction::{
    RecoveryKeys, RecoveryPayment, RecoveryProposal, create_proposed_recovery, propose_recovery,
};
use zcash_client_sqlite::AccountUuid;
use zcash_protocol::TxId;

pub fn proposal(wallet: &Wallet, pool: Pool) -> Result<RecoveryProposal<AccountUuid>> {
    let key = SpendingKey::from_zip32_seed(&[RECIPIENT; 32], 1, zip32::AccountId::ZERO)
        .expect("valid public Regtest fixture");
    let recipient = FullViewingKey::from(&key).address_at(0u32, Scope::External);
    Ok(propose_recovery(
        &wallet.db,
        &network(),
        wallet.account,
        pool,
        recipient,
    )?)
}

pub async fn create(
    channel: Channel,
    wallet: &mut Wallet,
    reviewed: &RecoveryPayment,
) -> Result<TxId> {
    let pool = reviewed.pool();
    let live = proposal(wallet, pool)?;
    ensure!(
        live.payment() == reviewed,
        "Inputs or amounts changed since review"
    );
    let service = Ztreamer::new(channel, "Regtest", RootTrust::TrustedEndpoint);
    let db = &mut wallet.db;
    let params = network();
    let iw = service
        .update_compact(&params, db, Pool::Ironwood)
        .await?
        .context("Missing Ironwood root")?;
    let frozen = if pool == Pool::Ironwood {
        None
    } else {
        service
            .update_compact_frozen(&params, db, pool, ACTIVATION - 1)
            .await?
    };
    let keys = RecoveryKeys::from_seed(&params, &[SENDER; 32], zip32::AccountId::ZERO)
        .context("Invalid sender account")?;
    Ok(create_proposed_recovery(
        db,
        &params,
        &keys,
        &live,
        &iw,
        frozen.as_ref(),
    )?)
}
