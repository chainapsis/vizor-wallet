//! Activity adapters for indexed PQ receipts and durable, locally reviewed sends.
use super::super::transactions::{
    TransactionDetail, TransactionDetailOutput, TransactionFeeState, TransactionInfo,
};
use super::*;
use std::collections::BTreeMap;

mod recovered;

fn has_payments(conn: &rusqlite::Connection) -> Result<bool, String> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='ext_vizor_bonsai_payments')",
        [],
        |r| r.get(0),
    )
    .map_err(error)
}

pub(crate) fn rows(path: &str, uuid: &str) -> Result<Vec<TransactionInfo>, String> {
    let conn = open_readonly_conn(path)?;
    let tx = conn.unchecked_transaction().map_err(error)?;
    rows_on(&tx, uuid)
}

pub(crate) fn rows_on(
    conn: &rusqlite::Connection,
    uuid: &str,
) -> Result<Vec<TransactionInfo>, String> {
    let id = keys::parse_account_uuid(uuid)?;
    let mut values: BTreeMap<String, (u64, u64, u64, u64)> = BTreeMap::new();
    let mut stmt=conn.prepare("SELECT r.txid,r.value_zat,r.mined_height,r.spent_by FROM pq_transparent_receipts r JOIN accounts a ON a.id=r.account_id WHERE a.uuid=?1").map_err(error)?;
    let mut query = stmt.query([id.expose_uuid()]).map_err(error)?;
    while let Some(r) = query.next().map_err(error)? {
        let txid: Vec<u8> = r.get(0).map_err(error)?;
        let value: u64 = r.get(1).map_err(error)?;
        let height: u64 = r.get(2).map_err(error)?;
        let entry = values.entry(hex::encode(txid)).or_default();
        entry.0 = height;
        entry.1 = entry.1.checked_add(value).ok_or("Receipt overflow")?;
        if let Some(spent) = r.get::<_, Option<Vec<u8>>>(3).map_err(error)? {
            let height:u64=conn.query_row("SELECT COALESCE(MAX(mined_height),0) FROM pq_transparent_transactions WHERE account_id=(SELECT id FROM accounts WHERE uuid=?1) AND txid=?2",params![id.expose_uuid(),&spent],|r|r.get(0)).map_err(error)?;
            let entry = values.entry(hex::encode(spent)).or_default();
            entry.0 = height;
            entry.2 = entry.2.checked_add(value).ok_or("Receipt overflow")?;
        }
    }
    let tip: u64 = conn
        .query_row("SELECT COALESCE(MAX(height),0) FROM blocks", [], |r| {
            r.get(0)
        })
        .map_err(error)?;
    let mut local = HashMap::new();
    if has_payments(&conn)? {
        let mut stmt=conn.prepare("SELECT m.txid,m.value,m.fee,m.created,m.recipient_owned,m.address,m.expiry_height,m.recipient_pool FROM ext_vizor_bonsai_payments m WHERE m.account_uuid=?1 AND m.txid IS NOT NULL").map_err(error)?;
        let mut query = stmt.query([id.expose_uuid()]).map_err(error)?;
        while let Some(r) = query.next().map_err(error)? {
            let txid: String = r.get(0).map_err(error)?;
            let value: u64 = r.get(1).map_err(error)?;
            let fee: u64 = r.get(2).map_err(error)?;
            let created: u64 = r.get(3).map_err(error)?;
            let bytes = hex::decode(&txid).map_err(error)?;
            let height:u64=conn.query_row("SELECT COALESCE(MAX(height),0) FROM (SELECT mined_height AS height FROM pq_transparent_transactions WHERE txid=?1 UNION ALL SELECT mined_height FROM transactions WHERE txid=?1)",[bytes],|r|r.get(0)).map_err(error)?;
            let entry = values.entry(txid.clone()).or_default();
            entry.0 = height;
            entry.3 = created;
            local.insert(
                txid,
                (
                    value,
                    fee,
                    r.get::<_, bool>(4).map_err(error)?,
                    r.get::<_, String>(5).map_err(error)?,
                    r.get::<_, u64>(6).map_err(error)?,
                    r.get::<_, String>(7).map_err(error)?,
                ),
            );
        }
    }
    // Seed restoration loses local review metadata. Recover only transactions
    // whose public effects are fully explained by this account's Ironwood spend.
    for payment in recovered::payments(conn, id)? {
        let entry = values.entry(payment.txid.clone()).or_default();
        entry.0 = payment.height;
        local.entry(payment.txid).or_insert((
            payment.amount,
            payment.fee,
            payment.owned,
            payment.outputs[0].address.clone().unwrap(),
            payment.expiry,
            "quantum_safe".into(),
        ));
    }
    values
        .into_iter()
        .map(|(txid, (height, received, spent, created))| {
            let known = local.get(&txid);
            let sent = known.is_some() || spent > received;
            let delta = if let Some((amount, fee, owned, _, _, _)) = known {
                -(i64::try_from(
                    (if *owned { 0 } else { *amount })
                        .checked_add(*fee)
                        .ok_or("Payment overflow")?,
                )
                .map_err(error)?)
            } else {
                i64::try_from(received).map_err(error)? - i64::try_from(spent).map_err(error)?
            };
            let block_time = if height > 0 {
                conn.query_row("SELECT time FROM blocks WHERE height=?1", [height], |r| {
                    r.get(0)
                })
                .optional()
                .map_err(error)?
                .unwrap_or(0)
            } else {
                0
            };
            let pending = height == 0;
            Ok(TransactionInfo {
                txid_hex: txid,
                mined_height: height,
                expired_unmined: height == 0
                    && known.is_some_and(|(_, _, _, _, expiry, _)| *expiry != 0 && *expiry <= tip),
                account_balance_delta: delta,
                fee: known.map_or(0, |(_, fee, _, _, _, _)| *fee),
                fee_state: if known.is_some() {
                    TransactionFeeState::Known
                } else if sent {
                    TransactionFeeState::Unknown
                } else {
                    TransactionFeeState::NotApplicable
                },
                block_time,
                is_transparent: true,
                tx_kind: if known
                    .is_some_and(|(_, _, owned, _, _, pool)| *owned && pool == "ironwood")
                {
                    "shielded"
                } else if sent {
                    "sent"
                } else {
                    "received"
                }
                .into(),
                display_amount: known.map_or(delta.unsigned_abs(), |(v, _, _, _, _, _)| *v),
                display_pool: known
                    .map_or("quantum_safe", |(_, _, _, _, _, pool)| pool.as_str())
                    .into(),
                activity_pool: Some(
                    known
                        .map_or("quantum_safe", |(_, _, _, _, _, pool)| pool.as_str())
                        .into(),
                ),
                funding_parent_txid: None,
                funding_parent_mined_height: None,
                funding_parent_expired: None,
                created_time: created,
                details_complete: known.is_some() || !sent,
                provisional: sent && known.is_none(),
                awaits_private_check: false,
                effects_settled: !pending,
                amount_includes_fee: sent && known.is_none(),
            })
        })
        .collect()
}

pub(crate) fn combine(
    mut ordinary: Vec<TransactionInfo>,
    quantum: Vec<TransactionInfo>,
    limit: Option<u32>,
) -> Result<Vec<TransactionInfo>, String> {
    if quantum.is_empty() {
        return Ok(ordinary);
    }
    for mut pq in quantum {
        if let Some(index) = ordinary.iter().position(|r| r.txid_hex == pq.txid_hex) {
            let old = ordinary.remove(index);
            ordinary.retain(|r| r.txid_hex != pq.txid_hex);
            if pq.fee_state != TransactionFeeState::Known {
                pq.account_balance_delta = pq
                    .account_balance_delta
                    .checked_add(old.account_balance_delta)
                    .ok_or("History overflow")?;
                // Recovered same-account transfers include both public and shielded effects.
                if old.account_balance_delta > 0 && pq.account_balance_delta <= 0 {
                    pq.tx_kind = "shielded".into();
                    pq.display_amount = old.display_amount;
                    pq.display_pool = "ironwood".into();
                    pq.activity_pool = Some("ironwood".into());
                } else {
                    pq.tx_kind = if pq.account_balance_delta > 0 {
                        "received"
                    } else {
                        "sent"
                    }
                    .into();
                    pq.display_amount = if old.account_balance_delta < 0 && pq.display_amount > 0 {
                        pq.display_amount
                    } else {
                        pq.account_balance_delta.unsigned_abs()
                    };
                }
                if old.fee_state == TransactionFeeState::Known {
                    pq.fee = old.fee;
                    pq.fee_state = old.fee_state;
                    pq.amount_includes_fee = false;
                }
                pq.details_complete &= old.details_complete;
                pq.provisional |= old.provisional;
            }
        }
        ordinary.push(pq);
    }
    ordinary.sort_by(|a, b| {
        b.created_time
            .max(b.block_time)
            .cmp(&a.created_time.max(a.block_time))
            .then_with(|| b.mined_height.cmp(&a.mined_height))
            .then_with(|| a.txid_hex.cmp(&b.txid_hex))
    });
    if let Some(n) = limit {
        ordinary.truncate(n as usize);
    }
    Ok(ordinary)
}

pub(crate) fn detail(
    path: &str,
    uuid: &str,
    txid: &str,
) -> Result<Option<TransactionDetail>, String> {
    if !rows(path, uuid)?.iter().any(|r| r.txid_hex == txid) {
        return Ok(None);
    }
    let info =
        super::super::transactions::get_transaction_rows(path, WalletNetwork::Regtest, uuid, txid)?
            .into_iter()
            .find(|r| r.txid_hex == txid)
            .ok_or("Quantum-Safe activity row is unavailable")?;
    let ordinary = super::super::transactions::get_ordinary_transaction_detail(
        path,
        WalletNetwork::Regtest,
        uuid,
        txid,
        &info.tx_kind,
    )
    .ok();
    let conn = open_readonly_conn(path)?;
    let id = keys::parse_account_uuid(uuid)?;
    let local: Option<(String, u64, String)> = if has_payments(&conn)? {
        conn.query_row(
            "SELECT address,value,recipient_pool FROM ext_vizor_bonsai_payments WHERE account_uuid=?1 AND txid=?2",
            params![id.expose_uuid(), txid],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()
        .map_err(error)?
    } else {
        None
    };
    let mut source_pool = if has_payments(&conn)? {
        conn.query_row(
            "SELECT source_pool FROM ext_vizor_bonsai_payments WHERE account_uuid=?1 AND txid=?2",
            params![id.expose_uuid(), txid],
            |r| r.get::<_, String>(0),
        )
        .optional()
        .map_err(error)?
    } else {
        None
    };
    let mut outputs = vec![];
    if let Some((address, value, pool)) = local {
        outputs.push(TransactionDetailOutput {
            address: Some(address),
            amount_zatoshi: value,
            pool: pool.clone(),
            activity_pool: Some(pool.into()),
            uses_orchard_receiver: false,
        });
    } else if let Some(recovered) = recovered::payments(&conn, id)?
        .into_iter()
        .find(|payment| payment.txid == txid)
    {
        source_pool = Some("ironwood".into());
        outputs = recovered.outputs;
    } else if info.tx_kind == "received" || ordinary.is_some() {
        let bytes = hex::decode(txid).map_err(error)?;
        let mut stmt=conn.prepare("SELECT k.commitment,r.value_zat FROM pq_transparent_receipts r JOIN pq_transparent_keys k USING(account_id,key_index) JOIN accounts a ON a.id=r.account_id WHERE a.uuid=?1 AND r.txid=?2").map_err(error)?;
        let mut query = stmt
            .query(params![id.expose_uuid(), bytes])
            .map_err(error)?;
        while let Some(r) = query.next().map_err(error)? {
            let commitment: [u8; 32] = r.get(0).map_err(error)?;
            let address = zcash_keys::address::UnifiedAddress::from_pq_transparent_receiver(
                zcash_address::unified::PqScheme::Bonsai,
                commitment,
                None,
                None,
            )
            .to_zcash_address(NetworkType::Regtest)
            .to_string();
            outputs.push(TransactionDetailOutput {
                address: Some(address),
                amount_zatoshi: r.get(1).map_err(error)?,
                pool: "quantum_safe".into(),
                activity_pool: Some("quantum_safe".into()),
                uses_orchard_receiver: false,
            });
        }
    }
    if source_pool.is_none() {
        if let Some(old) = ordinary {
            if info.tx_kind == "shielded" {
                source_pool = Some("quantum_safe".into());
                outputs = old.outputs;
            } else if old.account_balance_delta < 0 && !outputs.is_empty() {
                source_pool = Some("ironwood".into());
            }
        }
    }
    Ok(Some(TransactionDetail {
        txid_hex: txid.into(),
        tx_kind: info.tx_kind,
        primary_address: outputs.first().and_then(|r| r.address.clone()),
        source_address: None,
        source_pool,
        source_account_uuid: None,
        memo: None,
        outputs,
        details_complete: info.details_complete,
        provisional: info.provisional,
        effects_settled: info.effects_settled,
        transparent_details: None,
        account_balance_delta: info.account_balance_delta,
        fee: if info.fee_state == TransactionFeeState::Known {
            Some(info.fee)
        } else {
            None
        },
        network_fee: if info.fee_state == TransactionFeeState::Known {
            Some(info.fee)
        } else {
            None
        },
    }))
}
