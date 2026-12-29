//! Pay from one switch at a time. The notes of both switches belong to the source
//! account, so an ordinary wallet proposal can mix them.
use super::*;
use zcash_client_backend::{
    data_api::{OutputLockStore, wallet::ConfirmationsPolicy},
    pq_shielded::{self, IronwoodReceiver, Payment},
    wallet::{LockOwner, OutputRef},
};
use zcash_keys::address::UnifiedAddress;
use zcash_protocol::{PoolType, ShieldedPool, consensus::NetworkType, value::Zatoshis};

/// What a payment that spends two notes costs. The proposal's own fee is checked on chain.
const PAYMENT_FEE: u64 = 64_000;

pub fn route(flow: &str) -> Option<(&'static str, u32)> {
    match flow {
        "SpendOrchard" => Some(("Orchard", 3)),
        "SpendIronwood" => Some(("Ironwood", 4)),
        _ => None,
    }
}

pub fn source<'a>(flow: &str, parent: Option<&'a Signed>) -> Result<&'a Signed> {
    let (expected, _) = route(flow).context("Unknown post-switch payment")?;
    let parent = parent.context("Missing key switch receipt")?;
    ensure!(parent.flow == expected, "Wrong key switch receipt");
    Ok(parent)
}

pub async fn pay(
    seed: &Seed,
    channel: tonic::transport::Channel,
    wallet: &mut Wallet,
    parent: &Signed,
    receiver: u32,
) -> Result<(zcash_protocol::TxId, u64, u64, Vec<u64>)> {
    let notes = wallet.switched_notes()?;
    // Only this freshly restored, in-memory wallet is affected by these locks.
    let other: Vec<_> = notes
        .iter()
        .filter(|n| n.txid().to_string() != parent.id)
        .map(|n| {
            OutputRef::new(
                *n.txid(),
                PoolType::Shielded(ShieldedPool::Ironwood),
                n.output_index().into(),
            )
        })
        .collect();
    if !other.is_empty() {
        let count = wallet
            .db
            .lock_outputs(&other, LockOwner::new([1; 32]), u32::MAX.into())?;
        ensure!(count == other.len(), "Could not isolate the switch outputs");
    }
    let recipient = IronwoodReceiver::from_keys(&keys(seed, receiver)?, 0)
        .context("Missing payment address")?;
    let address = UnifiedAddress::from_receivers(Some(recipient.address()), None, None, None, None)
        .context("Invalid payment address")?
        .to_zcash_address(NetworkType::Test);
    // Half of what the fee leaves is more than either note can pay alone, so it takes both.
    let source = wallet.received(&parent.id)?;
    let amount = source
        .iter()
        .sum::<u64>()
        .checked_sub(PAYMENT_FEE)
        .context("The switched notes do not cover the fee")?
        / 2;
    let proposal = pq_shielded::propose(
        &wallet.db,
        &Fork,
        wallet.account,
        pq_shielded::Request::IronwoodPayment(Payment::without_memo(
            address,
            Zatoshis::from_u64(amount)?,
        )),
        ConfirmationsPolicy::MIN,
    )?;
    let terms = proposal.terms();
    ensure!(
        source.len() == 2
            && source == parent.outputs
            && source.iter().sum::<u64>() == terms.value()
            && terms.inputs().len() == 2
            && terms
                .inputs()
                .iter()
                .all(|(n, _)| n.txid().to_string() == parent.id),
        "The payment must spend exactly the two switched notes"
    );
    let tree = operations::tree(channel, wallet, Pool::Ironwood).await?;
    let id = pq_shielded::create(
        &mut wallet.db,
        &Fork,
        &keys(seed, SOURCE)?,
        &proposal,
        Some(&tree),
        None,
    )?;
    Ok((id, terms.value(), terms.fee(), terms.outputs().to_vec()))
}
