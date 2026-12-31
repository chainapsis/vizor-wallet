//! One NU9 transfer at a time. The controller records a signed transaction's ID
//! before broadcast and can later verify it without sending it a second time.
mod coins;
mod hybrid;
mod inputs;
mod operations;
mod scan;
mod switched;
mod verify;
use anyhow::{Context, Result, bail, ensure};
use bip0039::{English, Mnemonic};
use coins::Step;
use scan::*;
use secrecy::SecretVec;
use serde::{Deserialize, Serialize};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{io::Write, time::Duration};
use zakura_recovery_tree::Pool;
use zcash_client_backend::{
    data_api::WalletRead,
    proto::service::{RawTransaction, TxFilter},
};
use zcash_primitives::transaction::{
    Transaction,
    v7::{Envelope, pq_shielded::Operation},
};

const POOLS: [(&str, Pool); 3] = [
    ("Sapling", Pool::Sapling),
    ("Orchard", Pool::Orchard),
    ("Ironwood", Pool::Ironwood),
];
/// What the devnet puts in each pool of the reserved wallet, as notes of 0.5 and 0.25 TAZ.
const FUNDS: u64 = 75_000_000;

#[derive(Deserialize, Serialize)]
struct Signed {
    flow: String,
    id: String,
    digest: String,
    input: u64,
    fee: u64,
    outputs: Vec<u64>,
}
#[derive(Deserialize)]
struct Request {
    words: String,
    flow: String,
    withdrawal: Option<String>,
    parent: Option<Signed>,
    initial_tip: Option<u32>,
    verify: Option<Signed>,
    #[serde(default)]
    broadcast: bool,
}

fn decode(bytes: &[u8]) -> Result<Transaction> {
    let mut wire = bytes;
    let envelope = Envelope::read(&mut wire)?;
    ensure!(wire.is_empty(), "Trailing transaction bytes");
    Transaction::from_v7_envelope_with_pq_shielded(envelope)
        .map_err(|_| anyhow::anyhow!("Invalid NU9 transaction"))
}

fn withdrawal_value(seed: &Seed, tx: &Transaction) -> Result<u64> {
    let Some(Operation::SaplingWithdrawal { output, .. }) = tx.pq_shielded() else {
        bail!("Expected a Sapling withdrawal")
    };
    ensure!(
        output.commitment() == operations::transparent_receiver(seed)?.commitment(),
        "Wrong PQ transparent receiver"
    );
    Ok(output.value().into())
}

async fn mined(client: &mut Client, id: &str) -> Result<RawTransaction> {
    let mut hash = hex::decode(id)?;
    ensure!(hash.len() == 32, "Invalid transaction ID");
    hash.reverse();
    let raw = client
        .get_transaction(TxFilter {
            hash,
            ..Default::default()
        })
        .await?
        .into_inner();
    ensure!(
        raw.height >= ACTIVATION as u64 && raw.height < u32::MAX as u64,
        "Not mined on NU9"
    );
    ensure!(
        decode(&raw.data)?.txid().to_string() == id,
        "Transaction ID mismatch"
    );
    Ok(raw)
}

fn invariant(name: &str, passed: bool) -> Result<()> {
    print_record(json!({"invariant":name,"passed":passed}))?;
    ensure!(passed, "Invariant failed: {name}");
    Ok(())
}

fn print_record(record: serde_json::Value) -> Result<()> {
    println!("{record}");
    std::io::stdout().flush()?;
    Ok(())
}

async fn run(request: Request) -> Result<()> {
    let phrase = Mnemonic::<English>::from_phrase(request.words.trim())
        .map_err(|_| anyhow::anyhow!("Invalid test wallet"))?;
    let seed = SecretVec::new(phrase.to_seed("").to_vec());
    let channel = connect().await?;
    let mut client = Client::new(channel.clone());
    if let Some(signed) = request.verify {
        ensure!(
            signed.flow == request.flow && !request.broadcast,
            "Cannot send during verification"
        );
        return verify::receipt(
            &mut client,
            &seed,
            &signed,
            request.parent.as_ref(),
            request.withdrawal.as_deref(),
        )
        .await;
    }
    let scan = Scan::read(&mut client).await?;

    if request.flow == "check" {
        let initial = request.initial_tip.unwrap_or(scan.tip());
        ensure!(
            initial >= ACTIVATION && initial <= scan.tip(),
            "Invalid initial scan height"
        );
        let mut source = scan.restore(&seed, SOURCE, initial)?;
        for (name, pool) in POOLS {
            let quote = operations::proposal(&seed, &mut source, pool)?;
            invariant(&format!("{name}_pair"), quote.terms().inputs().len() == 2)?;
            let expected = inputs::Inputs::load(&source, &scan.blocks, pool)?;
            invariant(
                &format!("{name}_funds"),
                expected.value() == FUNDS && quote.terms().value() == FUNDS,
            )?;
        }
        return print_record(json!({"ready":true,"tip":initial}));
    }
    ensure!(
        request.broadcast,
        "An explicit broadcast request is required"
    );
    let (id, wallet, input, fee, outputs) =
        if let Some((_, pool)) = POOLS.into_iter().find(|(name, _)| *name == request.flow) {
            let mut wallet = scan.restore(&seed, SOURCE, scan.tip())?;
            let proposal = operations::proposal(&seed, &mut wallet, pool)?;
            let terms = proposal.terms();
            ensure!(
                terms.inputs().len() == 2 && terms.value() == FUNDS,
                "Funding changed"
            );
            let id = operations::create(&seed, channel, &mut wallet, terms).await?;
            (
                id,
                wallet,
                terms.value(),
                terms.fee(),
                // The second output of a key switch is empty, and no wallet keeps it.
                terms
                    .outputs()
                    .iter()
                    .copied()
                    .filter(|&v| v != 0)
                    .collect(),
            )
        } else if let Some(step) = hybrid::step(&request.flow) {
            hybrid::pay(
                step,
                &seed,
                &scan,
                channel,
                &mut client,
                request
                    .parent
                    .as_ref()
                    .context("Missing previous payment")?,
            )
            .await?
        } else if let Some((_, receiver)) = switched::route(&request.flow) {
            let parent = switched::source(&request.flow, request.parent.as_ref())?;
            let mut wallet = scan.restore(&seed, SOURCE, scan.tip())?;
            let (id, input, fee, outputs) =
                switched::pay(&seed, channel, &mut wallet, parent, receiver).await?;
            (id, wallet, input, fee, outputs)
        } else {
            let step = match request.flow.as_str() {
                "Shield" => Step::Shield,
                "Unshield" => Step::Unshield,
                _ => bail!("Unknown transaction"),
            };
            let withdrawal = mined(
                &mut client,
                request
                    .withdrawal
                    .as_deref()
                    .context("Missing withdrawal")?,
            )
            .await?;
            let funding = decode(&withdrawal.data)?;
            let mut wallet = scan.restore(&seed, step.sender(), scan.tip())?;
            let quote = step.propose(&seed, &wallet, &funding)?;
            let terms = quote.terms();
            let input = match step {
                Step::Shield => withdrawal_value(&seed, &funding)?,
                Step::Unshield => {
                    let shield = &request
                        .parent
                        .as_ref()
                        .context("Missing shielding transaction")?
                        .id;
                    let notes = wallet.received(shield)?;
                    ensure!(
                        notes.len() == 2
                            && notes.iter().sum::<u64>() == terms.value()
                            && terms
                                .inputs()
                                .iter()
                                .all(|(note, _)| note.txid().to_string() == *shield),
                        "Shielded notes changed"
                    );
                    terms.value()
                }
            };
            let id = step.create(&seed, channel, &mut wallet, &quote).await?;
            (id, wallet, input, terms.fee(), terms.outputs().to_vec())
        };
    let stored = wallet
        .db
        .get_transaction(id)?
        .context("Missing signed transaction")?;
    ensure!(stored.txid() == id, "Wrong stored ID");
    let mut data = vec![];
    stored.write(&mut data)?;
    let signed = Signed {
        flow: request.flow,
        id: id.to_string(),
        digest: hex::encode(Sha256::digest(&data)),
        input,
        fee,
        outputs,
    };
    verify::shape(
        &seed,
        &signed,
        &decode(&data)?,
        request.withdrawal.as_deref(),
    )?;
    print_record(json!({"signed":signed}))?;
    // The controller checks the current generation and journals the ID first.
    let mut answer = String::new();
    std::io::stdin().read_line(&mut answer)?;
    ensure!(
        answer.trim() == format!("submit {id}"),
        "Broadcast cancelled"
    );
    // A transport timeout can precede acceptance by the node. The signed
    // ID is already durable. Poll that ID without broadcasting again.
    match client
        .send_transaction(RawTransaction { data, height: 0 })
        .await
    {
        Ok(response) => {
            let reply = response.into_inner();
            ensure!(
                reply.error_code == 0,
                "Ztreamer refused the transaction ({}): {}",
                reply.error_code,
                reply.error_message.chars().take(260).collect::<String>()
            );
            print_record(json!({"submitted":id.to_string()}))?;
        }
        Err(status)
            if matches!(
                status.code(),
                tonic::Code::Unavailable | tonic::Code::DeadlineExceeded | tonic::Code::Cancelled
            ) =>
        {
            eprintln!("Submission uncertain. Checking the saved ID.");
        }
        Err(status) => return Err(status.into()),
    }
    for _ in 0..75 {
        let reply = client
            .get_transaction(TxFilter {
                hash: id.as_ref().to_vec(),
                ..Default::default()
            })
            .await;
        if let Ok(raw) = reply {
            let h = raw.into_inner().height;
            if h >= ACTIVATION as u64 && h < u32::MAX as u64 {
                break;
            }
        }
        tokio::time::sleep(Duration::from_secs(2)).await;
    }
    verify::receipt(
        &mut client,
        &seed,
        &signed,
        request.parent.as_ref(),
        request.withdrawal.as_deref(),
    )
    .await
}

fn main() -> Result<()> {
    let mut line = String::new();
    std::io::stdin().read_line(&mut line)?;
    let request: Request =
        serde_json::from_str(&line).map_err(|_| anyhow::anyhow!("Invalid driver request"))?;
    // A fresh wallet may need hundreds of thousands of compact blocks to
    // recover the last Sapling or Orchard section over the public endpoint.
    let timeout = match (request.flow.as_str(), request.broadcast) {
        ("Sapling" | "Orchard", true) => Duration::from_secs(45 * 60),
        _ => Duration::from_secs(10 * 60),
    };
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(async {
            tokio::time::timeout(timeout, run(request))
                .await
                .context("Driver timed out. Check the saved ID before continuing")?
        })
}
