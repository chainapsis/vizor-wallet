//! Each transfer starts in a new process. Only the test fixture and chain data
//! enter recovery. The previous receipt is used after sync to check the spend.
use super::*;
use zcash_client_backend::{
    data_api::{
        HybridHistory,
        wallet::{ConfirmationsPolicy, decrypt_and_store_transaction},
    },
    pq_shielded::{
        self, Payment,
        hybrid_ironwood::{self as hybrid, AccountTracker, Network, ViewingKey, WalletHistory},
    },
};
use zcash_client_sqlite::AccountUuid;
use zcash_protocol::{ShieldedPool, consensus::NetworkType, memo::Memo, value::Zatoshis};
use zip32::Scope;

const DOMAIN: Network = Network::TESTNET;
const FLOWS: [&str; 8] = [
    "HybridReceive",
    "HybridSend",
    "HybridChange",
    "HybridReturn",
    "HybridRepeat",
    "HybridRestore",
    "HybridSpend",
    "HybridAfter",
];

pub fn step(flow: &str) -> Option<usize> {
    FLOWS.iter().position(|&f| f == flow)
}

// A second reproducible test mnemonic keeps a resumed generation on the same
// pair of wallets. This is a devnet fixture, never a production key derivation.
fn peer(seed: &Seed) -> Result<Seed> {
    use secrecy::ExposeSecret;
    let entropy = Sha256::new()
        .chain_update(b"Vizor NU9 devnet peer fixture")
        .chain_update(seed.expose_secret())
        .finalize();
    let words = Mnemonic::<English>::from_entropy(entropy.to_vec())
        .map_err(|_| anyhow::anyhow!("Cannot create peer fixture"))?;
    let restored = Mnemonic::<English>::from_phrase(words.phrase())
        .map_err(|_| anyhow::anyhow!("Cannot restore peer fixture"))?;
    Ok(SecretVec::new(restored.to_seed("").to_vec()))
}

fn parties<'a>(step: usize, fixture: &'a Seed, other: &'a Seed) -> (&'a Seed, &'a Seed) {
    if step.is_multiple_of(2) {
        (fixture, other)
    } else {
        (other, fixture)
    }
}

fn viewing(seed: &Seed) -> Result<ViewingKey> {
    Ok(ViewingKey::new(
        keys(seed, SOURCE)?
            .payment_viewing_key()
            .context("Missing viewing key")?,
    ))
}

fn history(wallet: &Wallet) -> Result<WalletHistory<AccountUuid>> {
    Ok(WalletHistory::restore(&wallet.db, DOMAIN, BIRTHDAY.into())?)
}

// The public test fork allows transaction lookups. Discover the IDs from the
// scanned wallet itself. A private wallet would need its authorized transport.
async fn recover(client: &mut Client, wallet: &mut Wallet) -> Result<WalletHistory<AccountUuid>> {
    for (compact, funded) in wallet.db.hybrid_transactions(wallet.account)? {
        if !funded {
            continue;
        }
        let id = compact.txid();
        let height = wallet
            .db
            .get_tx_height(id)?
            .context("Unknown payment height")?;
        let raw = mined(client, &id.to_string()).await?;
        ensure!(raw.height == u64::from(u32::from(height)), "Payment moved");
        decrypt_and_store_transaction(&Fork, &mut wallet.db, &decode(&raw.data)?, Some(height))?;
    }
    let restored = history(wallet)?;
    ensure!(
        restored.sender_ready(wallet.account),
        "Incomplete sender history"
    );
    Ok(restored)
}

fn balance(wallet: &Wallet) -> Result<u64> {
    Ok(wallet
        .switched_notes()?
        .iter()
        .map(|n| n.note().value().inner())
        .sum())
}

fn check_parent(step: usize, parent: &Signed) -> Result<()> {
    let previous = if step == 0 {
        "SpendIronwood"
    } else {
        FLOWS[step - 1]
    };
    ensure!(parent.flow == previous, "Wrong previous payment");
    Ok(())
}

pub async fn pay(
    step: usize,
    seed: &Seed,
    scan: &Scan,
    channel: tonic::transport::Channel,
    client: &mut Client,
    parent: &Signed,
) -> Result<(zcash_protocol::TxId, Wallet, u64, u64, Vec<u64>)> {
    check_parent(step, parent)?;
    let other = peer(seed)?;
    let (sender, recipient) = parties(step, seed, &other);
    let mut wallet = scan.restore(sender, SOURCE, scan.tip())?;
    let restored = recover(client, &mut wallet).await?;
    let address = viewing(recipient)?
        .receiver_at(0u32, Scope::External)
        .encode(NetworkType::Test);
    let source = wallet.received(&parent.id)?;
    ensure!(source.len() == 1, "Expected one recovered payment");
    let notes = wallet.switched_notes()?;
    wallet.hide(
        ShieldedPool::Ironwood,
        notes.iter().filter(|n| n.txid().to_string() != parent.id),
    )?;
    ensure!(
        parent.outputs.len() == 2 && source[0] == parent.outputs[usize::from(step == 0)],
        "Recovered input differs from the signed receipt"
    );
    let amount = source[0]
        .checked_sub(switched::PAYMENT_FEE)
        .context("Not enough for change")?
        / 2;
    let payment = Payment::new(
        address.parse()?,
        Some(Zatoshis::from_u64(amount)?),
        Some(Memo::from_bytes(FLOWS[step].as_bytes())?.into()),
        None,
        None,
        vec![],
    )?;
    let proposal = pq_shielded::propose(
        &wallet.db,
        &Fork,
        wallet.account,
        pq_shielded::Request::IronwoodPayment(vec![payment]),
        ConfirmationsPolicy::MIN,
    )?;
    let terms = proposal.terms();
    ensure!(
        terms.inputs().len() == 1
            && terms.inputs()[0].0.txid().to_string() == parent.id
            && terms.value() == source[0]
            && terms.outputs().len() == 2
            && terms.outputs()[0] == amount
            && terms.outputs()[1] > 0,
        "Unexpected hybrid proposal"
    );
    let tree = operations::tree(channel, &mut wallet, Pool::Ironwood).await?;
    let id = hybrid::create(
        &mut wallet.db,
        &Fork,
        &keys(sender, SOURCE)?,
        &proposal,
        &tree,
        &restored,
    )?;
    Ok((
        id,
        wallet,
        terms.value(),
        terms.fee(),
        terms.outputs().to_vec(),
    ))
}

pub async fn verify(
    seed: &Seed,
    scan: &Scan,
    tx: &Transaction,
    height: u32,
    signed: &Signed,
    parent: &Signed,
    client: &mut Client,
) -> Result<()> {
    let step = step(&signed.flow).context("Unknown hybrid payment")?;
    check_parent(step, parent)?;
    let other = peer(seed)?;
    let (sender, recipient) = parties(step, seed, &other);
    let before = scan.restore(sender, SOURCE, height - 1)?;
    let incoming = scan.restore(recipient, SOURCE, height - 1)?;
    let mut after = scan.restore(sender, SOURCE, height)?;
    let mut received = scan.restore(recipient, SOURCE, height)?;
    let key = viewing(sender)?;
    let notes = before.switched_notes()?;
    let input = notes
        .iter()
        .find(|n| n.txid().to_string() == parent.id)
        .context("Missing input")?;
    let Some(Operation::Payment { ironwood, .. }) = tx.pq_shielded() else {
        bail!("Expected payment")
    };
    let nf = input.note().nullifier(key.payment_viewing_key());
    invariant(
        "recovered_input",
        before.received(&parent.id)? == [signed.input]
            && ironwood.nullifiers().any(|n| *n == nf)
            && after.received(&parent.id)?.is_empty(),
    )?;
    let mut from = AccountTracker::new(DOMAIN, key);
    let mut to = AccountTracker::new(DOMAIN, viewing(recipient)?);
    let change = from.read(tx).received;
    let payment = to.read(tx).received;
    invariant(
        "hybrid_payment",
        payment.len() == 1
            && payment[0].at.0 == Scope::External
            && payment[0].note.value().inner() == signed.outputs[0]
            && payment[0].memo.starts_with(signed.flow.as_bytes())
            && received.received(&signed.id)? == [signed.outputs[0]],
    )?;
    invariant(
        "hybrid_change",
        change.len() == 1
            && change[0].at.0 == Scope::Internal
            && change[0].note.value().inner() == signed.outputs[1]
            && after.received(&signed.id)? == [signed.outputs[1]],
    )?;
    invariant(
        "both_balances",
        balance(&before)? == balance(&after)? + signed.outputs[0] + signed.fee
            && balance(&incoming)? + signed.outputs[0] == balance(&received)?,
    )?;
    // The controller independently reconstructs both inventories from the signed receipts.
    print_record(
        json!({"inventories":[before.inventory()?, incoming.inventory()?, after.inventory()?, received.inventory()?]}),
    )?;

    invariant("pending", !history(&after)?.sender_ready(after.account))?;
    let restored = recover(client, &mut after).await?;
    let peer_history = recover(client, &mut received).await?;
    invariant(
        "resume",
        restored.sender_ready(after.account) && peer_history.sender_ready(received.account),
    )?;
    if step == FLOWS.len() - 1 {
        scan.exercise_recovery(client, recipient, height, &received)
            .await?;
    }
    Ok(())
}
