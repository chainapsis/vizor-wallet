//! External checks run after the Flutter process exits.
mod inputs;
use super::*;
use inputs::Inputs;
use orchard::keys::{FullViewingKey, Scope};
use zcash_address::unified::{self, Encoding};
use zcash_primitives::transaction::v7::{
    Envelope,
    ironwood_joinsplit::{
        Transaction,
        closed::{self, Transfer},
    },
};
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
        let envelope = Envelope::read(&bytes[..])?;
        let mut spent: [[u8; 32]; 2] = if pool == Pool::Ironwood {
            let tx = Transaction::parse(envelope)
                .map_err(|_| anyhow::anyhow!("Expected an Ironwood JoinSplit"))?;
            ensure!(tx.txid().to_string() == id, "Wrong Ironwood ID");
            tx.pairs()
                .map(|p| p.nullifier)
                .collect::<Vec<_>>()
                .try_into()
                .map_err(|_| anyhow::anyhow!("Expected two Ironwood inputs"))?
        } else {
            let tx =
                Transfer::parse(envelope).map_err(|_| anyhow::anyhow!("Expected a withdrawal"))?;
            ensure!(
                tx.txid().to_string() == id
                    && tx.pool()
                        == if pool == Pool::Sapling {
                            closed::SAPLING
                        } else {
                            closed::ORCHARD
                        },
                "Wrong {name} withdrawal"
            );
            tx.source().nullifiers
        };
        let mut expected = inputs.nullifiers();
        spent.sort_unstable();
        expected.sort_unstable();
        ensure!(
            spent == expected && spent[0] != spent[1],
            "Wrong source notes for {name}"
        );
        let mut received = recipient.received(&id)?;
        received.sort_unstable();
        let fee = if pool == Pool::Ironwood {
            64_000
        } else {
            128_000
        };
        ensure!(
            received.len() == 2
                && received.iter().all(|v| *v > 0)
                && received.iter().sum::<u64>() + fee == inputs.value(),
            "Incorrect {name} proceeds"
        );
        println!("{name} -> Ironwood {id} restored {received:?} zatoshis");
    }
    Ok(())
}
