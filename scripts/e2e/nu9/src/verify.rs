//! Compare signed bytes, independently identified source notes and the restored recipients.
use super::*;

pub fn shape(
    seed: &Seed,
    signed: &Signed,
    tx: &Transaction,
    withdrawal: Option<&str>,
) -> Result<()> {
    ensure!(
        tx.txid().to_string() == signed.id,
        "Wrong signed transaction"
    );
    let fee = tx
        .pq_shielded()
        .and_then(|op| op.fee_inputs())
        .and_then(|cost| cost.minimum_fee())
        .context("Missing fee")?;
    ensure!(u64::from(fee) == signed.fee, "Unexpected fee");
    let public = match (signed.flow.as_str(), tx.pq_shielded()) {
        ("Sapling", Some(Operation::SaplingWithdrawal { .. })) => {
            ensure!(
                signed.input == FUNDS && signed.outputs == [withdrawal_value(seed, tx)?],
                "Wrong withdrawal"
            );
            0
        }
        (
            "Orchard",
            Some(Operation::KeySwitch {
                orchard: Some(_), ..
            }),
        )
        | ("Ironwood", Some(Operation::KeySwitch { orchard: None, .. })) => {
            ensure!(signed.input == FUNDS, "Wrong switch amount");
            0
        }
        (
            "Shield",
            Some(Operation::Payment {
                pq: Some(pq),
                legacy: None,
                ..
            }),
        ) => {
            let [coin] = pq.inputs() else {
                bail!("Expected one withdrawal coin")
            };
            ensure!(
                pq.outputs().is_empty()
                    && coin.prevout().n() == 0
                    && hex::encode(
                        coin.prevout()
                            .hash()
                            .iter()
                            .rev()
                            .copied()
                            .collect::<Vec<_>>()
                    ) == withdrawal.context("Missing withdrawal")?,
                "Wrong shielding input"
            );
            0
        }
        (
            "Unshield",
            Some(Operation::Payment {
                pq: Some(pq),
                legacy: None,
                ..
            }),
        ) => {
            let [out] = pq.outputs() else {
                bail!("Expected one public output")
            };
            ensure!(
                pq.inputs().is_empty()
                    && out.commitment()
                        == operations::transparent_key(seed, 1)?.receiver.commitment()
                    && u64::from(out.value()) == coins::PUBLIC_AMOUNT,
                "Wrong PQ transparent output"
            );
            coins::PUBLIC_AMOUNT
        }
        _ => bail!("Wrong operation for {}", signed.flow),
    };
    amounts(signed, public)
}

fn amounts(signed: &Signed, public: u64) -> Result<()> {
    let remaining = signed
        .input
        .checked_sub(public)
        .and_then(|n| n.checked_sub(signed.fee))
        .context("Insufficient amount")?;
    let expected = if signed.flow == "Sapling" {
        vec![remaining]
    } else {
        vec![remaining / 2, remaining - remaining / 2]
    };
    ensure!(
        signed.outputs == expected,
        "Outputs do not balance after fees"
    );
    Ok(())
}

pub async fn receipt(
    client: &mut Client,
    seed: &Seed,
    signed: &Signed,
    shield: Option<&str>,
    withdrawal: Option<&str>,
) -> Result<()> {
    let raw = mined(client, &signed.id).await?;
    ensure!(
        hex::encode(Sha256::digest(&raw.data)) == signed.digest,
        "Mined bytes differ from signed bytes"
    );
    let tx = decode(&raw.data)?;
    shape(seed, signed, &tx, withdrawal)?;
    let scan = Scan::read(client).await?;
    let height = raw.height as u32;
    let block = scan
        .blocks
        .iter()
        .find(|b| b.height == raw.height)
        .context("Missing mined block")?;
    ensure!(
        block.vtx.iter().filter(|t| t.txid() == tx.txid()).count() == 1,
        "Missing transaction in compact block"
    );
    if let Some((_, pool)) = POOLS.into_iter().find(|(name, _)| *name == signed.flow) {
        let source = scan.restore(seed, SOURCE, ACTIVATION - 1)?;
        let inputs = inputs::Inputs::load(
            &source,
            &scan.blocks[..(ACTIVATION - BIRTHDAY) as usize],
            pool,
        )?;
        let spent: Vec<_> = match tx.pq_shielded().context("Expected recovery")? {
            Operation::SaplingWithdrawal { withdrawal, .. } => {
                withdrawal.statement().nullifiers.to_vec()
            }
            Operation::KeySwitch {
                orchard: Some(source),
                ..
            } => source
                .spends()
                .iter()
                .flat_map(|s| &s.nullifiers)
                .map(|nf| nf.to_bytes())
                .collect(),
            Operation::KeySwitch {
                orchard: None,
                ironwood,
            } => ironwood.nullifiers().map(|nf| nf.to_bytes()).collect(),
            _ => bail!("Unexpected operation"),
        };
        let expected = inputs.nullifiers(seed);
        ensure!(
            inputs.value() == signed.input
                && expected[0] != expected[1]
                && expected.iter().all(|nf| spent.contains(nf)),
            "Wrong source notes"
        );
    }
    if signed.flow != "Sapling" {
        let account = if signed.flow == "Shield" {
            SHIELDED
        } else {
            RECIPIENT
        };
        let recipient = scan.restore(seed, account, height)?;
        ensure!(
            recipient.received(&signed.id)? == signed.outputs,
            "Wrong restored notes"
        );
    }
    if signed.flow == "Shield" {
        let raw = mined(client, withdrawal.context("Missing withdrawal")?).await?;
        ensure!(
            withdrawal_value(seed, &decode(&raw.data)?)? == signed.input,
            "Wrong withdrawal value"
        );
    }
    if signed.flow == "Unshield" {
        let id = shield.context("Missing shield ID")?;
        let notes = scan.restore(seed, SHIELDED, height - 1)?.received(id)?;
        ensure!(
            notes.len() == 2
                && notes.iter().sum::<u64>() == signed.input
                && scan
                    .restore(seed, SHIELDED, height)?
                    .received(id)?
                    .is_empty(),
            "Expected both shielded notes spent"
        );
    }
    let hash = hex::encode(block.hash.iter().rev().copied().collect::<Vec<_>>());
    print_record(
        json!({"verified":{"height":height,"hash":hash,"bytes":raw.data.len(),"tip":scan.tip(),"id":signed.id}}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    fn quote(flow: &str, input: u64, fee: u64, outputs: &[u64]) -> Signed {
        Signed {
            flow: flow.into(),
            input,
            fee,
            outputs: outputs.to_vec(),
            digest: String::new(),
            id: String::new(),
        }
    }

    #[test]
    fn a_withdrawal_must_return_the_full_net_amount() {
        let mut signed = quote("Sapling", FUNDS, 56_000, &[149_944_000]);
        amounts(&signed, 0).unwrap();
        signed.outputs[0] -= 1;
        assert!(amounts(&signed, 0).is_err());
        signed.fee = FUNDS + 1;
        assert!(amounts(&signed, 0).is_err());
    }

    #[test]
    fn both_change_notes_and_the_public_amount_count() {
        let mut signed = quote("Unshield", 400_001, 70_000, &[115_000, 115_001]);
        amounts(&signed, 100_000).unwrap();
        assert!(amounts(&signed, 0).is_err());
        signed.outputs = vec![230_001];
        assert!(amounts(&signed, 100_000).is_err());
    }

    #[test]
    fn switches_and_shielding_do_not_lose_change() {
        for name in ["Orchard", "Ironwood", "Shield"] {
            let mut signed = quote(name, 400_000, 120_000, &[140_000, 140_000]);
            amounts(&signed, 0).unwrap();
            signed.outputs[1] -= 1;
            assert!(amounts(&signed, 0).is_err());
        }
    }
}
