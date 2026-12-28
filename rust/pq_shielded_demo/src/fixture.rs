//! External checks run after the Flutter process exits.
mod inputs;
use super::*;
use inputs::Inputs;
use orchard::keys::{FullViewingKey, Scope};
use zcash_address::unified::{self, Encoding};
use zcash_protocol::consensus::NetworkType;

pub fn miner(faucet: &str) -> Result<String> {
    let receiver = FullViewingKey::from(&inputs::key(SENDER)).address_at(0u32, Scope::External);
    let mut hash = [0; 20];
    hex::decode_to_slice(faucet, &mut hash)?;
    Ok(unified::Address::try_from_items(
        unified::Revision::R0,
        vec![
            unified::Uitem::Data(unified::Receiver::Orchard(receiver.to_raw_address_bytes())),
            unified::Uitem::Data(unified::Receiver::P2pkh(hash)),
        ],
    )
    .map_err(|_| anyhow::anyhow!("Invalid fixture receivers"))?
    .encode(&NetworkType::Regtest))
}

pub async fn verify(port: u16, transactions: [(String, String); 3]) -> Result<()> {
    let records = blocks(&mut Client::new(connect(port).await?)).await?;
    let historical = &records[..ACTIVATION as usize - 1];
    let sender = Wallet::restore(historical, SENDER)?;
    let recipient = Wallet::restore(&records, RECIPIENT)?;
    for ((name, pool), (id, raw)) in POOLS.into_iter().zip(transactions) {
        let inputs = Inputs::load(&sender, historical, pool)?;
        let bytes = hex::decode(raw)?;
        let tx = decode(&bytes)?;
        ensure!(tx.txid().to_string() == id, "Wrong {name} ID");
        let (spent, mut received, fee) = match (pool, tx.pq_shielded()) {
            (Pool::Sapling, Some(Operation::SaplingWithdrawal { withdrawal, .. })) => (
                withdrawal.statement().nullifiers.to_vec(),
                vec![withdrawal_value(&tx)?],
                56_000,
            ),
            (
                Pool::Orchard,
                Some(Operation::KeySwitch {
                    orchard: Some(source),
                    ..
                }),
            ) => (
                source
                    .spends()
                    .iter()
                    .flat_map(|spend| &spend.nullifiers)
                    .map(|nf| nf.to_bytes())
                    .collect(),
                recipient.received(&id)?,
                188_000,
            ),
            (
                Pool::Ironwood,
                Some(Operation::KeySwitch {
                    orchard: None,
                    ironwood,
                }),
            ) => (
                ironwood.nullifiers().map(|nf| nf.to_bytes()).collect(),
                recipient.received(&id)?,
                120_000,
            ),
            _ => anyhow::bail!("Wrong operation for {name}"),
        };
        let expected = inputs.nullifiers();
        ensure!(
            expected[0] != expected[1] && expected.iter().all(|nf| spent.contains(nf)),
            "Wrong source notes for {name}"
        );
        received.sort_unstable();
        let net = inputs
            .value()
            .checked_sub(fee)
            .context("Fee exceeds funds")?;
        let expected = if pool == Pool::Sapling {
            vec![net]
        } else {
            vec![net / 2, net - net / 2]
        };
        ensure!(received == expected, "Incorrect {name} proceeds");
        println!("{name} {id} received {received:?} zatoshis");
    }
    Ok(())
}
