//! Read-only restore against a local Ztreamer following the NU9 testnet fork.
use super::scan::{Client, SOURCE, Scan, Seed, at};
use anyhow::{Context, Result, ensure};
use bip0039::{English, Mnemonic};
use secrecy::{ExposeSecret, SecretString};
use zcash_client_backend::proto::{
    compact_formats::CompactBlock,
    ironwood::IronwoodProjection,
    service::{BlockRange, PoolType},
};

#[test]
#[ignore = "requires NU9_ZTREAMER_PORT and the reserved all-pools-9 devnet fixture on stdin"]
fn restore_switched_account() -> Result<()> {
    let port: u16 = std::env::var("NU9_ZTREAMER_PORT")?.parse()?;
    let mut line = String::new();
    std::io::stdin().read_line(&mut line)?;
    let phrase = SecretString::new(line);
    let mnemonic = Mnemonic::<English>::from_phrase(phrase.expose_secret().trim())
        .map_err(|_| anyhow::anyhow!("Invalid fixture"))?;
    let seed = Seed::new(mnemonic.to_seed("").to_vec());
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(async {
            tokio::time::timeout(std::time::Duration::from_secs(600), restore(port, &seed))
                .await
                .context("Restore timed out")?
        })
}

async fn restore(port: u16, seed: &Seed) -> Result<()> {
    let mut client = Client::connect(format!("http://127.0.0.1:{port}")).await?;
    let scan = Scan::read(&mut client).await?;
    let mut payment = false;
    let mut switch = false;
    for block in &scan.blocks {
        for tx in &block.vtx {
            if tx.ironwood_join_splits.is_empty() {
                continue;
            }
            let is_payment = tx
                .ironwood_join_splits
                .iter()
                .all(|r| r.nullifiers.len() == r.outputs.len());
            let seen = if is_payment {
                &mut payment
            } else {
                &mut switch
            };
            if !*seen {
                compare_transaction(&mut client, block, tx, is_payment).await?;
                *seen = true;
            }
        }
    }
    ensure!(
        payment && switch,
        "Expected both a payment and a key switch"
    );
    let wallet = scan.restore(seed, SOURCE, scan.tip())?;
    ensure!(
        wallet
            .switched_notes()?
            .iter()
            .any(|note| note.note().value().inner() > 0),
        "No spendable switched notes recovered"
    );
    Ok(())
}

// The devnet fixture is public. Personal wallet scans must never reveal
// which transactions were interesting by making these extra requests.
async fn compare_transaction(
    client: &mut Client,
    block: &CompactBlock,
    compact: &zcash_client_backend::proto::compact_formats::CompactTx,
    is_payment: bool,
) -> Result<()> {
    use zcash_client_backend::proto::service::TxFilter;
    use zcash_primitives::transaction::v7::pq_shielded::Operation;
    let raw = client
        .get_transaction(TxFilter {
            hash: compact.txid.clone(),
            ..Default::default()
        })
        .await?
        .into_inner();
    ensure!(raw.height == block.height);
    let tx = super::decode(&raw.data)?;
    ensure!(tx.txid().as_ref().as_slice() == compact.txid);
    let bundle = match tx.pq_shielded() {
        Some(Operation::KeySwitch { ironwood, .. }) if !is_payment => ironwood,
        Some(Operation::Payment { ironwood, .. }) if is_payment => ironwood,
        _ => anyhow::bail!("Compact JoinSplit shape disagrees with the transaction type"),
    };
    // Exercise the same nullifier-only RPC as the wallet’s gift card probe.
    #[allow(deprecated)]
    let mut stream = client
        .get_block_range_nullifiers(BlockRange {
            start: Some(at(block.height)),
            end: Some(at(block.height)),
            pool_types: vec![PoolType::Ironwood as i32],
        })
        .await?
        .into_inner();
    let probe = stream.message().await?.context("Missing nullifier block")?;
    ensure!(stream.message().await?.is_none());
    ensure!(probe.height == block.height && probe.hash == block.hash);
    zcash_client_backend::sync::validate_ironwood_projection(
        &probe,
        IronwoodProjection::NullifiersOnly,
    )
    .map_err(|_| anyhow::anyhow!("Invalid nullifier projection"))?;
    let projected = probe
        .vtx
        .iter()
        .find(|t| t.txid == compact.txid)
        .context("Transaction missing from the nullifier stream")?;
    ensure!(projected.ironwood_actions.is_empty());
    ensure!(projected.ironwood_join_splits.len() == bundle.joinsplits().len());
    ensure!(compact.ironwood_join_splits.len() == bundle.joinsplits().len());
    for ((record, projection), full) in compact
        .ironwood_join_splits
        .iter()
        .zip(&projected.ironwood_join_splits)
        .zip(bundle.joinsplits())
    {
        ensure!(projection.outputs.is_empty() && projection.nullifiers == record.nullifiers);
        ensure!(
            record
                .nullifiers
                .iter()
                .map(Vec::as_slice)
                .eq(full.nullifiers.iter().map(|nf| nf.to_bytes()))
        );
        ensure!(record.outputs.len() == full.outputs.len());
        for (out, expected) in record.outputs.iter().zip(&full.outputs) {
            ensure!(
                out.cmx == expected.cmx().to_bytes()
                    && out.ephemeral_key == expected.ephemeral_key().0
                    && out.ciphertext == expected.enc_ciphertext()[..52]
            );
        }
    }
    ensure!(
        bundle.payloads().iter().map(|p| p.as_bytes()).eq(compact
            .validated_ironwood(IronwoodProjection::CompactWithPayloads)
            .map_err(|_| anyhow::anyhow!("Invalid JoinSplit outputs"))?
            .outputs()
            .map(|o| o.opaque_payload))
    );
    Ok(())
}
