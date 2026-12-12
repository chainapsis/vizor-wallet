//! Restore the public recipient of an Ironwood-funded payment without querying
//! an address service. Unknown or mixed-account effects remain ordinary history.
use super::*;

pub(super) struct Payment {
    pub txid: String,
    pub height: u64,
    pub expiry: u64,
    pub amount: u64,
    pub fee: u64,
    pub owned: bool,
    pub source: String,
    pub outputs: Vec<TransactionDetailOutput>,
}

pub(super) fn payments(
    conn: &rusqlite::Connection,
    account: AccountUuid,
) -> Result<Vec<Payment>, String> {
    // Until the recoverable key window is provisioned and initially searched,
    // absence of a commitment does not establish an external recipient.
    let keys_known: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM pq_transparent_accounts p JOIN accounts a ON a.id=p.account_id
         WHERE a.uuid=?1 AND p.initial_scan_required=0
         AND EXISTS (SELECT 1 FROM pq_transparent_keys k WHERE k.account_id=p.account_id
           AND k.scope=0 AND k.settled=0 AND k.key_index=(SELECT COUNT(*) FROM pq_transparent_keys prior
             WHERE prior.account_id=p.account_id AND prior.scope=0 AND prior.key_index<k.key_index AND prior.settled=1)))",
        [account.expose_uuid()], |r|r.get(0),
    ).map_err(error)?;
    if !keys_known {
        return Ok(vec![]);
    }
    let mut stmt = conn
        .prepare(
            "SELECT t.txid,t.raw,COALESCE(t.mined_height,0),SUM(n.value),
          (SELECT COALESCE(SUM(r.value),0) FROM ironwood_received_notes r
           WHERE r.transaction_id=t.id_tx AND r.account_id=a.id)
         FROM transactions t
         JOIN ironwood_received_note_spends s ON s.transaction_id=t.id_tx
         JOIN ironwood_received_notes n ON n.id=s.ironwood_received_note_id
         JOIN accounts a ON a.id=n.account_id
         WHERE a.uuid=?1 AND substr(t.raw,1,4)=X'07000080'
         GROUP BY t.id_tx,a.id",
        )
        .map_err(error)?;
    let mut rows = stmt.query([account.expose_uuid()]).map_err(error)?;
    let mut result = vec![];
    while let Some(row) = rows.next().map_err(error)? {
        let txid: Vec<u8> = row.get(0).map_err(error)?;
        let raw: Vec<u8> = row.get(1).map_err(error)?;
        let spent: u64 = row.get(3).map_err(error)?;
        let received: u64 = row.get(4).map_err(error)?;
        let Ok(tx) = zcash_client_backend::data_api::read_history_transaction(
            raw.as_slice(),
            zcash_protocol::consensus::BranchId::Nu8,
        ) else {
            continue;
        };
        if tx.txid().as_ref() != txid.as_slice()
            || tx.sapling_bundle().is_some()
            || tx.orchard_bundle().is_some()
            || tx
                .transparent_bundle()
                .is_some_and(|b| !b.vin.is_empty() || !b.vout.is_empty())
        {
            continue;
        }
        let (Some(ironwood), Some(pq)) = (tx.ironwood_bundle(), tx.pq_parts()) else {
            continue;
        };
        let net = i64::from(ironwood.value_balance());
        // This strict equality excludes transfers whose hidden outputs or other
        // accounts contribute to the public payment. Never infer their fees.
        if net <= 0
            || spent.checked_sub(received) != Some(net as u64)
            || !pq.inputs().is_empty()
            || pq.outputs().is_empty()
            || pq
                .outputs()
                .iter()
                .any(|o| o.format() != 0 || o.scheme() != 1)
        {
            continue;
        }
        let mut amount = 0u64;
        let mut owned_amount = 0u64;
        let mut outputs = vec![];
        for output in pq.outputs() {
            let value = output.value().into_u64();
            amount = amount
                .checked_add(value)
                .ok_or("Recovered payment overflow")?;
            let owned: bool = conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND k.scope=0 AND k.commitment=?2)",
                params![account.expose_uuid(),output.commitment().as_slice()], |r|r.get(0)
            ).map_err(error)?;
            if owned {
                owned_amount = owned_amount
                    .checked_add(value)
                    .ok_or("Recovered payment overflow")?;
            }
            let address = zcash_keys::address::UnifiedAddress::from_pq_transparent_receiver(
                zcash_address::unified::PqScheme::Bonsai,
                *output.commitment(),
                None,
                None,
            )
            .to_zcash_address(bonsai_network().network_type())
            .to_string();
            outputs.push(TransactionDetailOutput {
                address: Some(address),
                amount_zatoshi: value,
                pool: "quantum_safe".into(),
                activity_pool: Some("quantum_safe".into()),
                uses_orchard_receiver: false,
            });
        }
        let Some(fee) = (net as u64).checked_sub(amount) else {
            continue;
        };
        // The adapter's local-payment model has a single ownership flag. Keep
        // mixed ownership unknown rather than misreporting an account delta.
        if amount == 0 || (owned_amount != 0 && owned_amount != amount) {
            continue;
        }
        result.push(Payment {
            txid: hex::encode(txid),
            height: row.get(2).map_err(error)?,
            expiry: u64::from(u32::from(tx.expiry_height())),
            amount,
            fee,
            owned: owned_amount == amount,
            source: "ironwood".into(),
            outputs,
        });
    }
    result.extend(legacy_payments(conn, account)?);
    Ok(result)
}

fn legacy_payments(
    conn: &rusqlite::Connection,
    account: AccountUuid,
) -> Result<Vec<Payment>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT DISTINCT t.txid,t.raw,COALESCE(t.mined_height,0)
        FROM transactions t JOIN transparent_received_output_spends s ON s.transaction_id=t.id_tx
        JOIN transparent_received_outputs o ON o.id=s.transparent_received_output_id
        JOIN accounts a ON a.id=o.account_id
        WHERE a.uuid=?1 AND substr(t.raw,1,4)=X'07000080'",
        )
        .map_err(error)?;
    let mut rows = stmt.query([account.expose_uuid()]).map_err(error)?;
    let mut result = vec![];
    while let Some(row) = rows.next().map_err(error)? {
        let txid: Vec<u8> = row.get(0).map_err(error)?;
        let raw: Vec<u8> = row.get(1).map_err(error)?;
        let Ok(tx) = zcash_client_backend::data_api::read_history_transaction(
            raw.as_slice(),
            zcash_protocol::consensus::BranchId::Nu8,
        ) else {
            continue;
        };
        if tx.txid().as_ref() != txid.as_slice()
            || tx.sapling_bundle().is_some()
            || tx.orchard_bundle().is_some()
            || tx.ironwood_bundle().is_some()
        {
            continue;
        }
        let (Some(legacy), Some(pq)) = (tx.transparent_bundle(), tx.pq_parts()) else {
            continue;
        };
        if legacy.vin.is_empty()
            || !legacy.vout.is_empty()
            || !pq.inputs().is_empty()
            || pq.outputs().is_empty()
        {
            continue;
        }
        // Every input must be an authenticated wallet output. A claimed signer
        // pubkey, a partial contribution, or an unknown parent is insufficient.
        let mut funding = Some(0u64);
        for input in &legacy.vin {
            let value: Option<u64> = conn
                .query_row(
                    "SELECT o.value_zat FROM transparent_received_outputs o
                JOIN transactions p ON p.id_tx=o.transaction_id JOIN accounts a ON a.id=o.account_id
                WHERE a.uuid=?1 AND p.txid=?2 AND o.output_index=?3",
                    params![
                        account.expose_uuid(),
                        input.prevout().hash(),
                        input.prevout().n()
                    ],
                    |r| r.get(0),
                )
                .optional()
                .map_err(error)?;
            funding = funding.zip(value).and_then(|(sum, v)| sum.checked_add(v));
        }
        let Some(funding) = funding else {
            continue;
        };
        let mut amount = 0u64;
        let mut owned_amount = 0u64;
        let mut outputs = vec![];
        for output in pq.outputs() {
            let value = output.value().into_u64();
            amount = amount
                .checked_add(value)
                .ok_or("Recovered payment overflow")?;
            let owned:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND k.scope=0 AND k.commitment=?2)",params![account.expose_uuid(),output.commitment().as_slice()],|r|r.get(0)).map_err(error)?;
            if owned {
                owned_amount = owned_amount
                    .checked_add(value)
                    .ok_or("Recovered payment overflow")?;
            }
            let address = zcash_keys::address::UnifiedAddress::from_pq_transparent_receiver(
                zcash_address::unified::PqScheme::Bonsai,
                *output.commitment(),
                None,
                None,
            )
            .to_zcash_address(bonsai_network().network_type())
            .to_string();
            outputs.push(TransactionDetailOutput {
                address: Some(address),
                amount_zatoshi: value,
                pool: "quantum_safe".into(),
                activity_pool: Some("quantum_safe".into()),
                uses_orchard_receiver: false,
            });
        }
        let Some(fee) = funding.checked_sub(amount) else {
            continue;
        };
        if amount == 0 || (owned_amount != 0 && owned_amount != amount) {
            continue;
        }
        result.push(Payment {
            txid: hex::encode(txid),
            height: row.get(2).map_err(error)?,
            expiry: u64::from(u32::from(tx.expiry_height())),
            amount,
            fee,
            owned: owned_amount == amount,
            source: "transparent".into(),
            outputs,
        });
    }
    Ok(result)
}

pub(super) struct Shield {
    pub txid: String,
    pub height: u64,
    pub expiry: u64,
    pub amount: u64,
    pub fee: u64,
}

/// Establish the complete account effect of a restored PQ-to-Ironwood transfer.
/// Every public input must belong to this account, and its decrypted Ironwood
/// receipts must explain the entire shielded value balance without own spends.
pub(super) fn shields(
    conn: &rusqlite::Connection,
    account: AccountUuid,
) -> Result<Vec<Shield>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT DISTINCT p.txid,p.raw,p.mined_height FROM transactions p
         JOIN pq_transparent_receipts r ON r.spent_by=p.txid
         JOIN accounts a ON a.id=r.account_id WHERE a.uuid=?1 AND p.mined_height>0 AND p.raw IS NOT NULL",
        )
        .map_err(error)?;
    let mut rows = stmt.query([account.expose_uuid()]).map_err(error)?;
    let mut result = vec![];
    while let Some(row) = rows.next().map_err(error)? {
        let txid: Vec<u8> = row.get(0).map_err(error)?;
        let raw: Vec<u8> = row.get(1).map_err(error)?;
        let Ok(tx) = zcash_client_backend::data_api::read_history_transaction(
            raw.as_slice(),
            zcash_protocol::consensus::BranchId::Nu8,
        ) else {
            continue;
        };
        if tx.txid().as_ref() != txid.as_slice()
            || tx.sapling_bundle().is_some()
            || tx.orchard_bundle().is_some()
            || tx
                .transparent_bundle()
                .is_some_and(|b| !b.vin.is_empty() || !b.vout.is_empty())
        {
            continue;
        }
        let (Some(pq), Some(ironwood)) = (tx.pq_parts(), tx.ironwood_bundle()) else {
            continue;
        };
        let net = i64::from(ironwood.value_balance());
        if pq.inputs().is_empty() || !pq.outputs().is_empty() || net >= 0 {
            continue;
        }
        let mut funding = Some(0u64);
        for input in pq.inputs() {
            let value: Option<u64> = conn.query_row(
                "SELECT r.value_zat FROM pq_transparent_receipts r JOIN accounts a ON a.id=r.account_id
                 WHERE a.uuid=?1 AND r.txid=?2 AND r.output_index=?3 AND r.spent_by=?4",
                params![account.expose_uuid(),input.prevout().hash(),input.prevout().n(),&txid],
                |r| r.get(0),
            ).optional().map_err(error)?;
            funding = funding
                .zip(value)
                .and_then(|(sum, value)| sum.checked_add(value));
        }
        let Some(funding) = funding else { continue };
        let (received,spent):(u64,bool)=conn.query_row(
            "SELECT COALESCE((SELECT SUM(n.value) FROM ironwood_received_notes n
               JOIN accounts a ON a.id=n.account_id WHERE a.uuid=?1 AND n.transaction_id=t.id_tx),0),
             EXISTS(SELECT 1 FROM ironwood_received_note_spends s JOIN ironwood_received_notes n
               ON n.id=s.ironwood_received_note_id JOIN accounts a ON a.id=n.account_id
               WHERE a.uuid=?1 AND s.transaction_id=t.id_tx)
             FROM transactions t WHERE t.txid=?2",
            params![account.expose_uuid(),&txid],|r|Ok((r.get(0)?,r.get(1)?)),
        ).optional().map_err(error)?.unwrap_or((0,false));
        if spent || received == 0 || received != net.unsigned_abs() {
            continue;
        }
        let Some(fee) = funding.checked_sub(received) else {
            continue;
        };
        result.push(Shield {
            txid: hex::encode(txid),
            height: row.get(2).map_err(error)?,
            expiry: u64::from(u32::from(tx.expiry_height())),
            amount: received,
            fee,
        });
    }
    Ok(result)
}
