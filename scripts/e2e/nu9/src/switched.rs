//! Pay from one switch at a time. The notes of both switches belong to the source
//! account, so an ordinary wallet proposal can mix them.
use super::*;
use zcash_client_backend::{
    data_api::wallet::ConfirmationsPolicy,
    pq_shielded::{self, IronwoodReceiver, Payment},
};
use zcash_keys::address::UnifiedAddress;
use zcash_protocol::{ShieldedPool, consensus::NetworkType, value::Zatoshis};

/// What a payment that spends up to two notes costs. The proposal's own fee is checked on chain.
pub const PAYMENT_FEE: u64 = 64_000;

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
    wallet.hide(
        ShieldedPool::Ironwood,
        notes.iter().filter(|n| n.txid().to_string() != parent.id),
    )?;
    let recipient = IronwoodReceiver::from_keys(&keys(seed, receiver)?, 0)
        .context("Missing payment address")?;
    let address = UnifiedAddress::from_receivers(Some(recipient.address()), None, None, None, None)
        .context("Invalid payment address")?
        .to_zcash_address(NetworkType::Test);
    // Pay half of what the fee leaves, so that the change is checked too.
    let source = wallet.received(&parent.id)?;
    let amount = source
        .iter()
        .sum::<u64>()
        .checked_sub(PAYMENT_FEE)
        .context("The switched note does not cover the fee")?
        / 2;
    let proposal = pq_shielded::propose(
        &wallet.db,
        &Fork,
        wallet.account,
        pq_shielded::Request::IronwoodPayment(vec![Payment::without_memo(
            address,
            Zatoshis::from_u64(amount)?,
        )]),
        ConfirmationsPolicy::MIN,
    )?;
    let terms = proposal.terms();
    ensure!(
        source.len() == 1
            && source == parent.outputs
            && source.iter().sum::<u64>() == terms.value()
            && terms.inputs().len() == 1
            && terms
                .inputs()
                .iter()
                .all(|(n, _)| n.txid().to_string() == parent.id),
        "The payment must spend exactly the switched note"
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
