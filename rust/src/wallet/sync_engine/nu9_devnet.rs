//! Read-only restore against a local Ztreamer following the NU9 testnet fork.
use super::{download_scan_batch, lwd, validate_scan_batch, ScanClient, WalletNetwork};
use anyhow::{ensure, Context, Result};
use secrecy::ExposeSecret;
use voting_crypto_deps::rand::rngs::OsRng;
use zcash_client_backend::{
    data_api::{
        chain::scan_cached_blocks,
        wallet::{input_selection::LockFilter, ConfirmationsPolicy},
        Account, AccountBirthday, InputSource, WalletWrite,
    },
    pq_shielded::SpendingKeys,
};
use zcash_client_sqlite::{util::SystemClock, wallet::init::init_wallet_db};

#[tokio::test]
#[ignore = "requires NU9_ZTREAMER_PORT and the reserved all-pools-9 devnet fixture on stdin"]
async fn restore_switched_account() -> Result<()> {
    const ACTIVATION: u32 = 4_795_153;
    const START: u32 = 4_793_853;
    crate::wallet::network::configure_testnet_nu9_activation_height(ACTIVATION)
        .map_err(anyhow::Error::msg)?;
    let network = WalletNetwork::Test;
    let port: u16 = std::env::var("NU9_ZTREAMER_PORT")?.parse()?;
    let channel = tonic::transport::Endpoint::from_shared(format!("http://127.0.0.1:{port}"))?
        .connect()
        .await?;
    let mut client = ScanClient::new(channel);
    let tip = lwd::get_latest_block(&mut client).await?;
    let end = u32::try_from(tip.height)?;
    ensure!(end >= ACTIVATION);
    let mut phrase = zeroize::Zeroizing::new(String::new());
    std::io::stdin().read_line(&mut phrase)?;
    let seed = crate::wallet::keys::mnemonic_to_seed(phrase.trim())
        .ok()
        .context("Invalid fixture")?;
    let mut db =
        crate::wallet::db::WalletDatabase::for_path(":memory:", network, SystemClock, OsRng)?;
    init_wallet_db(&mut db, None).map_err(|_| anyhow::anyhow!("Wallet initialization failed"))?;
    let mut account = None;
    let mut payments = 0;
    let mut switches = 0;
    for start in (START..=end).step_by(250) {
        let last = end.min(start + 249);
        let (source, prior) =
            download_scan_batch(&mut client, start.into(), last.into(), network).await?;
        validate_scan_batch(&source, &prior, start.into(), (last + 1).into())?;
        if start == START {
            let birthday = AccountBirthday::from_parts(prior.clone(), None);
            let id = db
                .import_account_hd("Devnet", &seed, 0u32.try_into()?, &birthday, None)?
                .0
                .id();
            let key = SpendingKeys::from_seed(&network, seed.expose_secret(), 0u32.try_into()?)
                .context("Invalid account")?
                .payment_viewing_key()
                .context("Missing switched key")?;
            db.set_switched_ironwood_key(id, &key)?;
            db.update_chain_tip(end.into())?;
            account = Some(id);
        }
        for h in start..=last {
            let block = source.block_at(h.into()).context("Missing block")?;
            if h == end {
                ensure!(block.hash == tip.hash);
            }
            for tx in block.vtx {
                if tx.ironwood_bundle_variant == 1 {
                    if tx.ironwood_spend_nullifiers.is_empty() {
                        if payments == 0 {
                            compare_transaction(&mut client, h, &tx).await?;
                        }
                        payments += 1;
                    } else {
                        if switches == 0 {
                            compare_transaction(&mut client, h, &tx).await?;
                        }
                        switches += 1;
                    }
                }
            }
        }
        let scanned = scan_cached_blocks(
            &network,
            &source,
            &mut db,
            start.into(),
            &prior,
            (last - start + 1) as usize,
        )
        .map_err(|e| anyhow::anyhow!("Scan at {start} failed: {e:?}"))?;
        ensure!(u32::from(scanned.scanned_range().end) == last + 1);
    }
    let notes = db.select_switched_ironwood_notes(
        account.context("Missing account")?,
        zcash_protocol::consensus::BlockHeight::from_u32(end + 1).into(),
        ConfirmationsPolicy::MIN,
        &[],
        LockFilter::Unfiltered,
    )?;
    eprintln!(
        "Scanned {START}..={end}, {payments} payments, {switches} key switches, {} switched notes",
        notes.len()
    );
    ensure!(
        payments > 0 && switches > 0 && notes.iter().any(|note| note.note().value().inner() > 0)
    );
    Ok(())
}

// The devnet fixture is public. Personal wallet scans must never reveal
// which transactions were interesting by making these extra requests.
async fn compare_transaction(
    client: &mut ScanClient,
    height: u32,
    compact: &zcash_client_backend::proto::compact_formats::CompactTx,
) -> Result<()> {
    use zcash_client_backend::proto::service::TxFilter;
    use zcash_primitives::transaction::{
        v7::{pq_shielded::Operation, Envelope},
        Transaction,
    };
    let raw = client
        .get_transaction(TxFilter {
            hash: compact.txid.clone(),
            ..Default::default()
        })
        .await?
        .into_inner();
    ensure!(raw.height == u64::from(height));
    let tx = Transaction::from_v7_envelope_with_pq_shielded(
        Envelope::read(raw.data.as_slice())
            .map_err(|_| anyhow::anyhow!("Invalid v7 transaction"))?,
    )
    .map_err(|_| anyhow::anyhow!("Invalid shielded operation"))?;
    ensure!(tx.txid().as_ref().as_slice() == compact.txid);
    let bundle = match tx.pq_shielded() {
        Some(Operation::KeySwitch { ironwood, .. } | Operation::Payment { ironwood, .. }) => {
            ironwood
        }
        _ => anyhow::bail!("Expected an Ironwood transaction"),
    };
    let blocks = lwd::download_nullifiers(client, height, height, true).await?;
    let projected = blocks
        .iter()
        .flat_map(|b| &b.vtx)
        .find(|t| t.txid == compact.txid)
        .context("Transaction missing from the nullifier stream")?;
    ensure!(projected.ironwood_actions.is_empty());
    let mut all = projected.ironwood_spend_nullifiers.iter();
    let mut extra = compact.ironwood_spend_nullifiers.iter();
    let mut actions = compact.ironwood_actions.iter();
    for record in bundle.joinsplits() {
        for (i, nf) in record.nullifiers.iter().enumerate() {
            let bytes = nf.to_bytes();
            ensure!(all.next().context("Missing spend")? == &bytes);
            if let Some(output) = record.outputs.get(i) {
                let action = actions.next().context("Missing compact output")?;
                ensure!(
                    action.nullifier == bytes
                        && action.cmx == output.cmx().to_bytes()
                        && action.ephemeral_key == output.ephemeral_key().0
                        && action.ciphertext == output.enc_ciphertext()[..52]
                );
            } else {
                ensure!(extra.next().context("Missing unpaired spend")? == &bytes);
            }
        }
    }
    ensure!(all.next().is_none() && extra.next().is_none() && actions.next().is_none());
    ensure!(bundle
        .payloads()
        .iter()
        .map(|p| p.as_bytes())
        .eq(compact.ironwood_opaque_payloads.iter().map(Vec::as_slice)));
    Ok(())
}
