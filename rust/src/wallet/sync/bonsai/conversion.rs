//! Same-account conversions. Funding pools never borrow from one another.
use super::*;

pub(super) fn largest_legacy(source: &mut Inputs, limit: usize) {
    // Keep signer metadata and funding bytes aligned while choosing economical
    // largest-first batches. This source is strictly legacy-only.
    let mut coins = source
        .selected
        .drain(..)
        .zip(source.funding.drain(..))
        .zip(source.legacy.drain(..))
        .zip(source.locks.drain(..))
        .collect::<Vec<_>>();
    coins.sort_by_key(|(((coin, _), _), _)| {
        std::cmp::Reverse(match coin {
            SelectedCoin::Legacy { coin, .. } => coin.value().into_u64(),
            _ => 0,
        })
    });
    for (((coin, funding), key), lock) in coins.into_iter().take(limit) {
        source.selected.push(coin);
        source.funding.push(funding);
        source.legacy.push(key);
        source.locks.push(lock);
    }
}

fn legacy_quote(
    source: &mut Inputs,
    recipient: &Destination,
    height: BlockHeight,
) -> Result<QuotedPayment, String> {
    largest_legacy(
        source,
        zcash_client_sqlite::wallet::pq_transparent::MAX_SHIELDED_COINS,
    );
    let mut best = None;
    for count in 1..=source.selected.len() {
        match payment::propose(
            &bonsai_network(),
            height,
            &source.selected[..count],
            recipient,
            PaymentAmount::Max,
            None,
            &shielded::rule(height)?,
        ) {
            Ok(q)
                if best
                    .as_ref()
                    .is_none_or(|(old, _): &(QuotedPayment, usize)| {
                        q.recipient_value > old.recipient_value
                    }) =>
            {
                best = Some((q, count))
            }
            Ok(_) | Err(payment::PaymentError::InsufficientFunds) => {}
            Err(e) => return Err(format!("Transparent conversion: {e:?}")),
        }
    }
    let (q, count) = best.ok_or("Not enough spendable Transparent funds to convert")?;
    source.truncate(count);
    Ok(q)
}

pub(crate) fn propose(
    path: &str,
    uuid: &str,
    flow: &str,
    source: &str,
) -> Result<(send::ProposalResult, u64, String), String> {
    if source == "quantum_safe" {
        return shielded::shield(path, uuid, flow);
    }
    if !matches!(source, "ironwood" | "transparent") {
        return Err("Unsupported conversion source".into());
    }
    with_wallet_db_write_lock("bonsai.conversion", || {
        proposal_locks::require_active_session()?;
        if flow.trim().is_empty() {
            return Err("Signing flow ID must not be empty".into());
        }
        schema(path)?;
        let id = keys::parse_account_uuid(uuid)?;
        let mut db = open_wallet_db_for_read(path, bonsai_network())?;
        if source == "transparent"
            && keys::get_verified_vault_signing_account(path, bonsai_network(), uuid)?.is_some()
        {
            let key = vault::describe::receiving_key(path, id)?;
            let to = BonsaiReceiver::from_provisioned_key(&bonsai_network(), &key, target(&db)?)
                .map_err(|_| "Invalid Vault receiver")?
                .address();
            return vault::propose_move(path, uuid, flow, to, Funding::Legacy);
        }
        software_account(&db, id)?;
        let height = target(&db)?;
        require_index(path, id, height)?;
        // Preflight with an already provisioned key before issuing a receiver.
        // The fixed-size receiver has the same fee as the one issued below.
        let conn = open_readonly_conn(path)?;
        let commitment:[u8;32]=conn.query_row("SELECT commitment FROM pq_transparent_keys WHERE account_id=(SELECT id FROM accounts WHERE uuid=?1) ORDER BY key_index LIMIT 1",[id.expose_uuid()],|r|r.get(0)).map_err(error)?;
        let probe = zcash_keys::address::UnifiedAddress::from_pq_transparent_receiver(
            zcash_address::unified::PqScheme::Bonsai,
            commitment,
            None,
            None,
        )
        .to_zcash_address(bonsai_network().network_type())
        .to_string();
        let probe_recipient = shielded::destination(&db, id, &probe, height)?;
        let mut legacy = if source == "transparent" {
            Some(inputs_with_source(
                path, &db, id, height, false, true, false,
            )?)
        } else {
            None
        };
        if let Some(inputs) = legacy.as_mut() {
            legacy_quote(inputs, &probe_recipient, height)?;
        } else {
            shielded::quote(path, uuid, &probe, None)?;
        }
        let to = match db.issue_pq_transparent_receiver(id).map_err(error)? {
            IssuedReceiver::Fresh(to) | IssuedReceiver::Reused(to) => to,
            _ => return Err("A recoverable Quantum-Safe receiver is not ready".into()),
        };
        // Issued receive addresses remain recoverable, including after cancel.
        // They must not be rolled back as though they were unexposed change.
        let recipient = shielded::destination(&db, id, &to, height)?;
        let (durable, q) = if let Some(inputs) = legacy.as_mut() {
            let q = legacy_quote(inputs, &recipient, height)?;
            let durable = db
                .reserve_pq_transparent_payment(id, &q.pczt)
                .map_err(error)?;
            (durable, q)
        } else {
            db.propose_ironwood_payment(
                id,
                &shielded::tip(path, id)?,
                &recipient,
                PaymentAmount::Max,
                crate::wallet::confirmations_policy(),
                &shielded::rule(height)?,
            )
            .map_err(error)?
        };
        let amount = q.recipient_value.into_u64();
        let proposal = shielded::register(path, uuid, &to, flow, durable, q, source, true)?;
        if let Some(inputs) = legacy {
            let mut requests = REQUESTS.lock().map_err(error)?;
            let request = requests
                .get_mut(&proposal.proposal_id)
                .ok_or("Conversion request is unavailable")?;
            request.funding = inputs.funding;
            request.legacy = inputs.legacy;
        }
        Ok((proposal, amount, to))
    })
}
