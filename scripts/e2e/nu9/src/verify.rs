//! Compare signed bytes, independently identified source notes and the restored recipients.
use super::*;

pub fn shape(
    seed: &Seed,
    signed: &Signed,
    tx: &Transaction,
    withdrawal: Option<&str>,
) -> Result<()> {
    invariant("identity", tx.txid().to_string() == signed.id)?;
    let fee = tx
        .pq_shielded()
        .and_then(|op| op.fee_inputs())
        .and_then(|cost| cost.minimum_fee());
    invariant("fee", fee.map(u64::from) == Some(signed.fee))?;
    let public = match (signed.flow.as_str(), tx.pq_shielded()) {
        ("Sapling", Some(Operation::SaplingWithdrawal { output, .. })) => {
            invariant("operation", true)?;
            invariant(
                "destination",
                output.commitment() == operations::transparent_receiver(seed)?.commitment(),
            )?;
            invariant(
                "withdrawal_amount",
                signed.input == FUNDS && signed.outputs == [u64::from(output.value())],
            )?;
            0
        }
        (
            "Orchard",
            Some(Operation::KeySwitch {
                orchard: Some(_), ..
            }),
        )
        | ("Ironwood", Some(Operation::KeySwitch { orchard: None, .. })) => {
            invariant("operation", true)?;
            invariant("switch_input", signed.input == FUNDS)?;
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
            invariant("operation", true)?;
            invariant("no_public_output", pq.outputs().is_empty())?;
            invariant(
                "withdrawal_coin",
                matches!(pq.inputs(),[coin] if coin.prevout().n()==0
                 && Some(hex::encode(coin.prevout().hash().iter().rev().copied().collect::<Vec<_>>()).as_str())==withdrawal),
            )?;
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
            invariant("operation", true)?;
            invariant("no_public_input", pq.inputs().is_empty())?;
            invariant("one_public_output", pq.outputs().len() == 1)?;
            let out = &pq.outputs()[0];
            invariant(
                "destination",
                out.commitment() == operations::transparent_key(seed, 1)?.receiver.commitment(),
            )?;
            invariant(
                "public_amount",
                u64::from(out.value()) == coins::PUBLIC_AMOUNT,
            )?;
            coins::PUBLIC_AMOUNT
        }
        (flow, Some(Operation::Payment { pq, legacy, .. }))
            if switched::route(flow).is_some() || hybrid::step(flow).is_some() =>
        {
            invariant("operation", true)?;
            invariant("private_only", pq.is_none() && legacy.is_none())?;
            0
        }
        _ => {
            invariant("operation", false)?;
            bail!("Wrong operation")
        }
    };
    invariant("balance", amounts(signed, public).is_ok())
}

fn amounts(signed: &Signed, public: u64) -> Result<()> {
    let remaining = signed
        .input
        .checked_sub(public)
        .and_then(|n| n.checked_sub(signed.fee))
        .context("Insufficient amount")?;
    let expected = if POOLS.iter().any(|(name, _)| *name == signed.flow) {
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
    parent: Option<&Signed>,
    withdrawal: Option<&str>,
) -> Result<()> {
    let raw = mined(client, &signed.id).await?;
    invariant(
        "bytes",
        hex::encode(Sha256::digest(&raw.data)) == signed.digest,
    )?;
    let tx = decode(&raw.data)?;
    shape(seed, signed, &tx, withdrawal)?;
    // Ztreamer can return a mined transaction shortly before its compact blocks reach it.
    let mut scan = Scan::read(client).await?;
    for _ in 0..15 {
        if u64::from(scan.tip()) >= raw.height {
            break;
        }
        tokio::time::sleep(Duration::from_secs(2)).await;
        scan = Scan::read(client).await?;
    }
    let height = raw.height as u32;
    let block = scan
        .blocks
        .iter()
        .find(|b| b.height == raw.height)
        .context("Missing mined block")?;
    invariant(
        "inclusion",
        block.vtx.iter().filter(|t| t.txid() == tx.txid()).count() == 1,
    )?;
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
        invariant("source_value", inputs.value() == signed.input)?;
        invariant(
            "original_notes",
            expected[0] != expected[1] && expected.iter().all(|nf| spent.contains(nf)),
        )?;
    }
    if hybrid::step(&signed.flow).is_some() {
        hybrid::verify(
            seed,
            &scan,
            &tx,
            height,
            signed,
            parent.context("Missing previous payment")?,
            client,
        )
        .await?;
    } else if signed.flow != "Sapling" {
        let account = match switched::route(&signed.flow) {
            Some((_, destination)) => destination,
            None if signed.flow == "Shield" => SHIELDED,
            None if signed.flow == "Unshield" => RECIPIENT,
            _ => SOURCE,
        };
        let mut received = scan.restore(seed, account, height)?.received(&signed.id)?;
        if switched::route(&signed.flow).is_some() {
            // The recipient gets the first output and the sender keeps the second as change.
            invariant("paid", received.len() == 1)?;
            received.extend(scan.restore(seed, SOURCE, height)?.received(&signed.id)?);
        }
        if POOLS.iter().any(|(name, _)| *name == signed.flow) {
            invariant("one_output", received.len() == 1)?;
        } else {
            invariant("two_outputs", received.len() == 2)?;
        }
        invariant("restored", received == signed.outputs)?;
    }
    if signed.flow == "Shield" {
        let raw = mined(client, withdrawal.context("Missing withdrawal")?).await?;
        invariant(
            "coin_amount",
            withdrawal_value(seed, &decode(&raw.data)?)? == signed.input,
        )?;
    }
    if signed.flow == "Unshield" || switched::route(&signed.flow).is_some() {
        let (sender, parent) = if signed.flow == "Unshield" {
            (
                SHIELDED,
                parent
                    .filter(|p| p.flow == "Shield")
                    .context("Missing shield receipt")?,
            )
        } else {
            (SOURCE, switched::source(&signed.flow, parent)?)
        };
        let Some(Operation::Payment { ironwood, .. }) = tx.pq_shielded() else {
            bail!("Missing payment")
        };
        let before = scan.restore(seed, sender, height - 1)?;
        let notes = before.received(&parent.id)?;
        // Shielding makes two notes and a key switch makes one.
        let (name, count) = match signed.flow.as_str() {
            "Unshield" => ("parent_pair", 2),
            _ => ("parent_note", 1),
        };
        invariant(name, notes.len() == count && notes == parent.outputs)?;
        invariant("parent_value", notes.iter().sum::<u64>() == signed.input)?;
        let key = keys(seed, sender)?
            .payment_viewing_key()
            .context("Missing sender viewing key")?;
        let unspent = before.switched_notes()?;
        let expected: Vec<_> = unspent
            .iter()
            .filter(|n| n.txid().to_string() == parent.id)
            .map(|n| n.note().nullifier(&key))
            .collect();
        invariant(
            "payment_inputs",
            expected.len() == count
                && (count == 1 || expected[0] != expected[1])
                && expected
                    .iter()
                    .all(|nf| ironwood.nullifiers().any(|spent| spent == nf)),
        )?;
        let after = scan.restore(seed, sender, height)?;
        invariant("consumed", after.received(&parent.id)?.is_empty())?;
        let remaining = after.switched_notes()?;
        invariant(
            "unrelated",
            unspent
                .iter()
                .filter(|n| n.txid().to_string() != parent.id)
                .all(|n| {
                    remaining.iter().any(|other| {
                        other.txid() == n.txid() && other.output_index() == n.output_index()
                    })
                }),
        )?;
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
        let mut signed = quote("Sapling", FUNDS, 56_000, &[FUNDS - 56_000]);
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
        for (name, outputs) in [
            ("Orchard", &[280_000][..]),
            ("Ironwood", &[280_000]),
            ("Shield", &[140_000, 140_000]),
        ] {
            let mut signed = quote(name, 400_000, 120_000, outputs);
            amounts(&signed, 0).unwrap();
            *signed.outputs.last_mut().unwrap() -= 1;
            assert!(amounts(&signed, 0).is_err());
        }
    }
}
