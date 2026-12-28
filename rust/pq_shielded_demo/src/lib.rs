//! PQ shielded transactions for the opt-in demo. The fixture has one sender, one
//! recipient and a fresh chain per run. Only Ztreamer is reachable from here.
#[cfg(feature = "driver")]
pub mod fixture;
mod operations;
mod scan;

use anyhow::{Context, Result, ensure};
use scan::{ACTIVATION, Client, RECIPIENT, SENDER, Wallet, blocks, connect};
use serde::Serialize;
use std::{collections::BTreeMap, sync::Mutex};
use zakura_recovery_tree::Pool;
use zcash_client_backend::data_api::WalletRead;
use zcash_client_backend::proto::service::{RawTransaction, TxFilter};
use zcash_primitives::transaction::{
    Transaction,
    v7::{Envelope, pq_shielded::Operation},
};

fn decode(bytes: &[u8]) -> Result<Transaction> {
    let mut wire = bytes;
    let envelope = Envelope::read(&mut wire)?;
    ensure!(wire.is_empty(), "Trailing transaction bytes");
    Transaction::from_v7_envelope_with_pq_shielded(envelope)
        .map_err(|_| anyhow::anyhow!("Invalid NU9 transaction"))
}

fn withdrawal_value(tx: &Transaction) -> Result<u64> {
    let Some(Operation::SaplingWithdrawal { output, .. }) = tx.pq_shielded() else {
        anyhow::bail!("Expected a Sapling withdrawal")
    };
    ensure!(
        output.commitment() == operations::transparent_receiver()?.commitment(),
        "Wrong PQ transparent recipient"
    );
    Ok(u64::from(output.value()))
}

const POOLS: [(&str, Pool); 3] = [
    ("Sapling", Pool::Sapling),
    ("Orchard", Pool::Orchard),
    ("Ironwood", Pool::Ironwood),
];

#[derive(Serialize)]
struct Receipt {
    id: String,
    status: &'static str,
}

#[derive(Default)]
struct Session {
    anchor: String,
    receipts: BTreeMap<String, Receipt>,
    // Keep the in-memory SQLite snapshots and their signed bytes for the demo session.
    senders: BTreeMap<String, Wallet>,
}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);

/// One bridge action at a time, including the interval between signing and
/// receiving a reply. An uncertain submission is reconciled by scanning only.
pub fn run(request: &str) -> Result<String, String> {
    let mut session = SESSION
        .try_lock()
        .map_err(|_| "A transaction is in progress")?;
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| e.to_string())?;
    runtime
        .block_on(
            session
                .get_or_insert_with(Session::default)
                .execute(request),
        )
        .map_err(|e| format!("{e:#}"))
}

impl Session {
    async fn execute(&mut self, request: &str) -> Result<String> {
        let (port, action) = request
            .split_once(':')
            .context("Missing PQ shielded action")?;
        let channel = connect(port.parse()?).await?;
        let mut client = Client::new(channel.clone());
        let records = blocks(&mut client).await?;
        let anchor = hex::encode(&records[ACTIVATION as usize - 2].hash);
        ensure!(anchor.len() == 64, "Invalid Regtest block hash");
        if self.anchor.is_empty() {
            self.anchor = anchor.clone();
        }
        ensure!(
            self.anchor == anchor,
            "Regtest chain changed. Restart the demo."
        );
        // Read all quotes at the same pre-activation block, even after a
        // withdrawal, so confirmed transfers still show the original quote.
        let historical = &records[..ACTIVATION as usize - 1];
        let original = Wallet::restore(historical, SENDER)?;
        let receiver = Wallet::restore(&records, RECIPIENT)?;
        let mut rows = vec![];
        for (name, pool) in POOLS {
            let proposal = operations::proposal(&original, pool)?;
            let inputs = proposal.payment();
            if let Some(receipt) = self.receipts.get_mut(name) {
                let mut amounts = if pool == Pool::Sapling {
                    // The compact spend identifies the mined transaction. Check its full
                    // output because a transparent destination has no decryptable note.
                    if let Some(tx) = records
                        .iter()
                        .flat_map(|block| &block.vtx)
                        .find(|tx| tx.txid().to_string() == receipt.id)
                    {
                        let raw = client
                            .get_transaction(TxFilter {
                                hash: tx.txid.clone(),
                                ..Default::default()
                            })
                            .await?
                            .into_inner();
                        let mined = decode(&raw.data)?;
                        ensure!(mined.txid() == tx.txid(), "Wrong mined transaction");
                        vec![withdrawal_value(&mined)?]
                    } else {
                        vec![]
                    }
                } else {
                    receiver.received(&receipt.id)?
                };
                amounts.sort_unstable();
                if !amounts.is_empty() {
                    ensure!(amounts == inputs.outputs(), "Wrong {name} output values");
                    receipt.status = "Mined";
                } else if receipt.status == "Mined" {
                    receipt.status = "Unknown";
                }
            }
            rows.push(serde_json::json!({
                "pool":name, "notes":inputs.inputs().len(), "value":inputs.value(), "fee":inputs.fee(),
                "receipt":self.receipts.get(name)
            }));
        }
        if action == "scan" {
            return Ok(
                serde_json::json!({"anchor":anchor,"height":records.len(),"rows":rows}).to_string(),
            );
        }
        let (name, reviewed) = action.split_once(':').context("Missing reviewed block")?;
        let pool = self.authorize(name, reviewed)?;
        let mut live = Wallet::restore(&records, SENDER)?;
        let quote = operations::proposal(&original, pool)?;
        let id = operations::create(channel, &mut live, quote.payment()).await?;
        let receipt = self.receipts.entry(name.into()).or_insert(Receipt {
            id: id.to_string(),
            status: "Unknown",
        });
        let stored = self
            .senders
            .entry(name.into())
            .or_insert(live)
            .db
            .get_transaction(id)?
            .context("Missing signed transaction")?;
        ensure!(stored.txid() == id, "Stored transaction ID mismatch");
        let mut data = vec![];
        stored.write(&mut data)?;
        if let Ok(reply) = client
            .send_transaction(RawTransaction { data, height: 0 })
            .await
        {
            receipt.status = if reply.into_inner().error_code == 0 {
                "Submitted"
            } else {
                "Rejected"
            };
        }
        Ok(serde_json::to_string(receipt)?)
    }

    fn authorize(&self, name: &str, anchor: &str) -> Result<Pool> {
        ensure!(
            !self.anchor.is_empty() && self.anchor == anchor,
            "Review the current chain first"
        );
        ensure!(
            !self.receipts.contains_key(name),
            "Already attempted this transaction"
        );
        ensure!(
            self.receipts
                .values()
                .all(|r| matches!(r.status, "Mined" | "Rejected")),
            "Wait for the previous transaction"
        );
        POOLS
            .into_iter()
            .find(|(label, _)| *label == name)
            .map(|(_, p)| p)
            .context("Unknown source pool")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn review_is_bound_to_the_chain_and_outstanding_spends_block_new_submissions() {
        let mut session = Session {
            anchor: "chain".into(),
            ..Default::default()
        };
        assert!(session.authorize("Sapling", "other").is_err());
        assert!(session.authorize("Unknown", "chain").is_err());
        assert_eq!(
            session.authorize("Sapling", "chain").unwrap(),
            Pool::Sapling
        );
        for status in ["Unknown", "Submitted", "Mined", "Rejected"] {
            session.receipts.insert(
                "Sapling".into(),
                Receipt {
                    id: "test".into(),
                    status,
                },
            );
            assert!(session.authorize("Sapling", "chain").is_err());
            assert_eq!(
                session.authorize("Orchard", "chain").is_ok(),
                matches!(status, "Mined" | "Rejected")
            );
        }
    }
}
