//! Activity adapters for indexed PQ receipts and durable, locally reviewed sends.
use super::super::transactions::{
    TransactionDetail, TransactionDetailOutput, TransactionFeeState, TransactionInfo,
};
use super::*;
use std::collections::{BTreeMap, BTreeSet};

mod recovered;

fn has_payments(conn: &rusqlite::Connection) -> Result<bool, String> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='ext_vizor_bonsai_payments')",
        [],
        |r| r.get(0),
    )
    .map_err(error)
}

fn mined_height(conn: &rusqlite::Connection, txid: &[u8]) -> Result<u64, String> {
    // Discovery now indexes the spender even without change. Keep the
    // checkpoint fallback only for old rows until their first full rescan,
    // so confirmed payments in existing wallets do not reappear as expired.
    conn.query_row(
        "SELECT COALESCE((SELECT MAX(mined_height) FROM (
            SELECT mined_height FROM pq_transparent_transactions WHERE txid=?1 AND mined_height>0
            UNION ALL SELECT mined_height FROM transactions WHERE txid=?1 AND mined_height>0
        )), (SELECT MIN(k.scanned_height) FROM pq_transparent_receipts r
            JOIN pq_transparent_keys k ON k.account_id=r.account_id AND k.scope=r.scope AND k.key_index=r.key_index
            WHERE r.spent_by=?1 AND k.scanned_height IS NOT NULL), 0)",
        [txid],
        |row| row.get(0),
    )
    .map_err(error)
}

struct PaymentSummary {
    amount: u64,
    fee: u64,
    owned: bool,
    expiry: u64,
    source: String,
    destination: String,
}

impl PaymentSummary {
    // display_pool always names the destination. For internal vault movements
    // the kind identifies the PQ side, so activity_pool names the other side.
    fn activity(&self) -> (&'static str, &str) {
        match (self.owned, self.source.as_str(), self.destination.as_str()) {
            (true, source @ ("ironwood" | "transparent" | "sapling"), "quantum_safe") => {
                ("vault_deposit", source)
            }
            (true, "quantum_safe", dest @ ("ironwood" | "transparent")) => {
                ("vault_withdrawal", dest)
            }
            (_, _, dest) => ("sent", dest),
        }
    }
}

/// Whether the payments table has its TEX columns. History can run before the
/// first refresh adds them.
fn tracks_tex(conn: &rusqlite::Connection) -> Result<bool, String> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM pragma_table_info('ext_vizor_bonsai_payments') WHERE name='payment_txid')",
        [],
        |r| r.get(0),
    )
    .map_err(error)
}

/// Leg B of `account`'s TEX payments. Each one's Vault payment row stands for it.
pub(crate) fn tex_payments(
    conn: &rusqlite::Connection,
    account: AccountUuid,
) -> Result<BTreeSet<Vec<u8>>, String> {
    if !tracks_tex(conn)? {
        return Ok(BTreeSet::new());
    }
    let mut stmt = conn
        .prepare("SELECT unhex(payment_txid) FROM ext_vizor_bonsai_payments WHERE account_uuid=?1 AND payment_txid IS NOT NULL")
        .map_err(error)?;
    let txids = stmt
        .query_map([account.expose_uuid()], |r| r.get(0))
        .map_err(error)?
        .collect::<Result<_, _>>()
        .map_err(error);
    txids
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
    let mut stmt=conn.prepare("SELECT r.txid,r.value_zat,t.mined_height,r.spent_by FROM pq_transparent_receipts r JOIN pq_transparent_transactions t USING(txid) JOIN accounts a ON a.id=r.account_id WHERE a.uuid=?1").map_err(error)?;
    let mut query = stmt.query([id.expose_uuid()]).map_err(error)?;
    while let Some(r) = query.next().map_err(error)? {
        let txid: Vec<u8> = r.get(0).map_err(error)?;
        let value: u64 = r.get(1).map_err(error)?;
        let height: u64 = r.get(2).map_err(error)?;
        let entry = values.entry(hex::encode(txid)).or_default();
        entry.0 = height;
        entry.1 = entry.1.checked_add(value).ok_or("Receipt overflow")?;
        if let Some(spent) = r.get::<_, Option<Vec<u8>>>(3).map_err(error)? {
            let height = mined_height(conn, &spent)?;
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
        let mut stmt=conn.prepare("SELECT m.txid,m.value,m.fee,m.created,m.recipient_owned,m.source_pool,m.expiry_height,m.recipient_pool FROM ext_vizor_bonsai_payments m WHERE m.account_uuid=?1 AND m.txid IS NOT NULL").map_err(error)?;
        let mut query = stmt.query([id.expose_uuid()]).map_err(error)?;
        while let Some(r) = query.next().map_err(error)? {
            let txid: String = r.get(0).map_err(error)?;
            let value: u64 = r.get(1).map_err(error)?;
            let fee: u64 = r.get(2).map_err(error)?;
            let created: u64 = r.get(3).map_err(error)?;
            let bytes = hex::decode(&txid).map_err(error)?;
            let height = mined_height(conn, &bytes)?;
            let entry = values.entry(txid.clone()).or_default();
            entry.0 = height;
            entry.3 = created;
            local.insert(
                txid,
                PaymentSummary {
                    amount: value,
                    fee,
                    owned: r.get(4).map_err(error)?,
                    source: r.get(5).map_err(error)?,
                    expiry: r.get(6).map_err(error)?,
                    destination: r.get(7).map_err(error)?,
                },
            );
        }
    }
    // Seed restoration loses local review metadata. Recover only transactions
    // whose public effects are fully explained by this account's owned inputs.
    for payment in recovered::payments(conn, id)? {
        let entry = values.entry(payment.txid.clone()).or_default();
        entry.0 = payment.height;
        local.entry(payment.txid).or_insert(PaymentSummary {
            amount: payment.amount,
            fee: payment.fee,
            owned: payment.owned,
            source: payment.source,
            expiry: payment.expiry,
            destination: "quantum_safe".into(),
        });
    }
    for withdrawal in recovered::withdrawals(conn, id)? {
        let entry = values.entry(withdrawal.txid.clone()).or_default();
        entry.0 = withdrawal.height;
        local.entry(withdrawal.txid).or_insert(PaymentSummary {
            amount: withdrawal.amount,
            fee: withdrawal.fee,
            owned: withdrawal.recipient.is_none(),
            source: "quantum_safe".into(),
            expiry: withdrawal.expiry,
            destination: withdrawal.destination.into(),
        });
    }
    // A TEX payment is done when leg B mines, which the ordinary wallet records, even
    // after a long gap (see `tex::reconcile_mined`). Until then it is pending.
    let mut tex = HashMap::new();
    if tracks_tex(conn)? {
        let mut stmt = conn
            .prepare(
                "SELECT m.txid, COALESCE(t.mined_height,0)
                 FROM ext_vizor_bonsai_payments m
                 LEFT JOIN transactions t ON t.txid=unhex(m.payment_txid)
                 WHERE m.account_uuid=?1 AND m.txid IS NOT NULL AND m.payment_txid IS NOT NULL",
            )
            .map_err(error)?;
        let mut query = stmt.query([id.expose_uuid()]).map_err(error)?;
        while let Some(r) = query.next().map_err(error)? {
            tex.insert(
                r.get::<_, String>(0).map_err(error)?,
                r.get(1).map_err(error)?,
            );
        }
    }
    values
        .into_iter()
        .map(|(txid, (height, received, spent, created))| {
            let height = tex.get(&txid).copied().unwrap_or(height);
            let known = local.get(&txid);
            let sent = known.is_some() || spent > received;
            let delta = if let Some(payment) = known {
                -(i64::try_from(
                    (if payment.owned { 0 } else { payment.amount })
                        .checked_add(payment.fee)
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
            let (kind, activity_pool) = known.map_or(
                (if sent { "sent" } else { "received" }, "quantum_safe"),
                PaymentSummary::activity,
            );
            Ok(TransactionInfo {
                hybrid_encryption: None,
                discovered_by_pir: None,
                txid_hex: txid,
                mined_height: height,
                expired_unmined: height == 0
                    && known.is_some_and(|p| p.expiry != 0 && p.expiry <= tip),
                account_balance_delta: delta,
                fee: known.map_or(0, |p| p.fee),
                fee_state: if known.is_some() {
                    TransactionFeeState::Known
                } else if sent {
                    TransactionFeeState::Unknown
                } else {
                    TransactionFeeState::NotApplicable
                },
                block_time,
                is_transparent: true,
                tx_kind: kind.into(),
                consolidation_input_count: None,
                display_amount: known.map_or(delta.unsigned_abs(), |p| p.amount),
                display_pool: known
                    .map_or("quantum_safe", |p| p.destination.as_str())
                    .into(),
                activity_pool: Some(activity_pool.into()),
                // The move out of Sapling is a vault deposit too.
                migration_source_pool: known
                    .map(|payment| payment.source.clone())
                    .filter(|source| source == "sapling"),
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
            pq.created_time = pq.created_time.max(old.created_time);
            if pq.fee_state != TransactionFeeState::Known {
                let inbound = pq.tx_kind == "received"
                    && matches!(old.tx_kind.as_str(), "received" | "receiving")
                    && old.account_balance_delta >= 0;
                pq.account_balance_delta = pq
                    .account_balance_delta
                    .checked_add(old.account_balance_delta)
                    .ok_or("History overflow")?;
                // Opposite balance signs alone cannot prove an internal transfer.
                // Without a verified payment, show only the combined net change.
                pq.tx_kind = if inbound {
                    "received"
                } else if pq.account_balance_delta < 0 {
                    // The debit role carries the sign for a net-change row.
                    "sent"
                } else {
                    "unknown"
                }
                .into();
                pq.display_amount = pq.account_balance_delta.unsigned_abs();
                pq.amount_includes_fee = !inbound;
                pq.provisional = !inbound || old.provisional;
                if old.fee_state == TransactionFeeState::Known {
                    pq.fee = old.fee;
                    pq.fee_state = old.fee_state;
                }
                pq.details_complete &= inbound && old.details_complete;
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

// Ordinary receipt source attribution describes who funded a receive, not the
// inputs of a sent record. Recover the latter from account-owned spend facts.
fn spent_source_pool(
    conn: &rusqlite::Connection,
    id: AccountUuid,
    txid: &str,
) -> Result<Option<String>, String> {
    let bytes = hex::decode(txid).map_err(error)?;
    let mut stmt = conn
        .prepare(
            "SELECT CASE s.pool WHEN 0 THEN 'transparent' WHEN 2 THEN 'sapling'
             WHEN 3 THEN 'orchard' WHEN 4 THEN 'ironwood' ELSE 'unknown' END
         FROM v_received_output_spends s JOIN transactions t ON t.id_tx=s.transaction_id
         JOIN accounts a ON a.id=s.account_id WHERE a.uuid=?1 AND t.txid=?2
         UNION SELECT 'quantum_safe' FROM pq_transparent_receipts r
         JOIN accounts a ON a.id=r.account_id WHERE a.uuid=?1 AND r.spent_by=?2",
        )
        .map_err(error)?;
    let pools = stmt
        .query_map(params![id.expose_uuid(), bytes], |r| r.get::<_, String>(0))
        .map_err(error)?
        .collect::<Result<BTreeSet<_>, _>>()
        .map_err(error)?;
    Ok(if pools.is_empty() || pools.contains("unknown") {
        None
    } else if pools.len() == 1 {
        pools.into_iter().next()
    } else {
        Some("mixed".into())
    })
}

fn shielded_receipt_outputs(
    path: &str,
    conn: &rusqlite::Connection,
    id: AccountUuid,
    txid: &str,
    expected: u64,
) -> Result<Vec<TransactionDetailOutput>, String> {
    use orchard::keys::{Diversifier, Scope};
    use zcash_keys::address::UnifiedAddress;
    let db = crate::wallet::db::open_wallet_db_readonly_with_timeout(
        path,
        bonsai_network(),
        READ_DB_BUSY_TIMEOUT,
    )?;
    let fvk = shielded::fvk(&db, id)?;
    let mut stmt = conn
        .prepare(
            "SELECT n.diversifier,n.value,n.recipient_key_scope,n.one_time_key_id,n.switched_recipient
        FROM ironwood_received_notes n JOIN transactions t ON t.id_tx=n.transaction_id
        JOIN accounts a ON a.id=n.account_id WHERE a.uuid=?1 AND t.txid=?2 AND n.value>0
        ORDER BY n.action_index",
        )
        .map_err(error)?;
    let bytes = hex::decode(txid).map_err(error)?;
    let mut rows = stmt
        .query(params![id.expose_uuid(), bytes])
        .map_err(error)?;
    let mut outputs = vec![];
    let mut total = 0u64;
    while let Some(row) = rows.next().map_err(error)? {
        let diversifier: [u8; 11] = row.get(0).map_err(error)?;
        let amount: u64 = row.get(1).map_err(error)?;
        total = total
            .checked_add(amount)
            .ok_or("Shielded receipt overflow")?;
        let scope = match row.get::<_, Option<i64>>(2).map_err(error)? {
            Some(0) => Some(Scope::External),
            Some(1) => Some(Scope::Internal),
            _ => None,
        };
        let ordinary_key = row.get::<_, Option<i64>>(3).map_err(error)?.is_none();
        let switched = row.get::<_, Option<[u8; 43]>>(4).map_err(error)?;
        let receiver = match switched {
            Some(bytes) => orchard::Address::from_raw_address_bytes(&bytes).into_option(),
            None => scope
                .filter(|_| ordinary_key)
                .map(|scope| fvk.address(Diversifier::from_bytes(diversifier), scope)),
        };
        let address = receiver
            .and_then(|receiver| {
                let receiver = Some(receiver);
                UnifiedAddress::from_receivers(receiver, None, None, None, None)
            })
            .map(|a| {
                a.to_zcash_address(bonsai_network().network_type())
                    .to_string()
            });
        outputs.push(TransactionDetailOutput {
            address,
            amount_zatoshi: amount,
            pool: "ironwood".into(),
            activity_pool: Some("ironwood".into()),
            uses_orchard_receiver: true,
        });
    }
    // Do not substitute unrelated change or partial effects for a transfer.
    if total != expected {
        return Err("Shielded receipt does not match the reconciled transfer".into());
    }
    Ok(outputs)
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
        super::super::transactions::get_transaction_rows(path, bonsai_network(), uuid, txid)?
            .into_iter()
            .find(|r| r.txid_hex == txid)
            .ok_or("Quantum-Safe activity row is unavailable")?;
    let ordinary = super::super::transactions::get_ordinary_transaction_detail(
        path,
        bonsai_network(),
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
    } else if info.tx_kind == "vault_withdrawal" {
        source_pool = Some("quantum_safe".into());
        if info.display_pool == "ironwood" {
            outputs = shielded_receipt_outputs(path, &conn, id, txid, info.display_amount)?;
        } else {
            let bytes = hex::decode(txid).map_err(error)?;
            let mut stmt = conn
                .prepare(
                    "SELECT o.address,o.value_zat FROM transparent_received_outputs o
                JOIN transactions t ON t.id_tx=o.transaction_id JOIN accounts a ON a.id=o.account_id
                WHERE a.uuid=?1 AND t.txid=?2 ORDER BY o.output_index",
                )
                .map_err(error)?;
            outputs = stmt
                .query_map(params![id.expose_uuid(), bytes], |row| {
                    Ok(TransactionDetailOutput {
                        address: Some(row.get(0)?),
                        amount_zatoshi: row.get(1)?,
                        pool: "transparent".into(),
                        activity_pool: Some("transparent".into()),
                        uses_orchard_receiver: false,
                    })
                })
                .map_err(error)?
                .collect::<Result<Vec<_>, _>>()
                .map_err(error)?;
        }
    } else if let Some(recovered) = recovered::payments(&conn, id)?
        .into_iter()
        .find(|payment| payment.txid == txid)
    {
        source_pool = Some(recovered.source);
        outputs = recovered.outputs;
    } else if let Some(paid) = recovered::withdrawals(&conn, id)?
        .into_iter()
        .find(|paid| paid.txid == txid && paid.recipient.is_some())
    {
        source_pool = Some("quantum_safe".into());
        outputs.push(TransactionDetailOutput {
            address: paid.recipient,
            amount_zatoshi: paid.amount,
            pool: paid.destination.into(),
            activity_pool: Some(paid.destination.into()),
            uses_orchard_receiver: false,
        });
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
            .to_zcash_address(bonsai_network().network_type())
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
        if let Some(old) = &ordinary {
            if old.account_balance_delta < 0 && !outputs.is_empty() {
                source_pool = spent_source_pool(&conn, id, txid)?;
            }
        }
    }
    Ok(Some(TransactionDetail {
        hybrid_encryption: ordinary
            .as_ref()
            .and_then(|detail| detail.hybrid_encryption),
        discovered_by_pir: ordinary
            .as_ref()
            .and_then(|detail| detail.discovered_by_pir),
        txid_hex: txid.into(),
        tx_kind: info.tx_kind,
        // An unverified net movement may contain only our own PQ change.
        // Keep the raw outputs without presenting one as the counterparty.
        primary_address: if info.amount_includes_fee {
            None
        } else {
            outputs.first().and_then(|r| r.address.clone())
        },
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

#[cfg(test)]
mod source_tests {
    use super::*;

    #[test]
    fn restored_source_uses_owned_spends_and_preserves_mixed_or_unknown_sources() {
        let conn = rusqlite::Connection::open_in_memory().unwrap();
        // Columns of the SDK spend view. Real-wallet coverage lives in the
        // native seed-restore acceptance test; this covers attribution boundaries.
        conn.execute_batch("CREATE TABLE accounts(id INTEGER,uuid BLOB);
            CREATE TABLE transactions(id_tx INTEGER,txid BLOB);
            CREATE TABLE v_received_output_spends(pool INTEGER,transaction_id INTEGER,account_id INTEGER);
            CREATE TABLE pq_transparent_receipts(account_id INTEGER,spent_by BLOB);").unwrap();
        let id = keys::parse_account_uuid(&Uuid::new_v4().to_string()).unwrap();
        let txid = "ab".repeat(32);
        let bytes = hex::decode(&txid).unwrap();
        conn.execute("INSERT INTO accounts VALUES(1,?1)", [id.expose_uuid()])
            .unwrap();
        conn.execute("INSERT INTO transactions VALUES(1,?1)", [&bytes])
            .unwrap();
        assert_eq!(spent_source_pool(&conn, id, &txid).unwrap(), None);
        conn.execute_batch("INSERT INTO v_received_output_spends VALUES(4,1,99),(0,1,1)")
            .unwrap();
        assert_eq!(
            spent_source_pool(&conn, id, &txid).unwrap().as_deref(),
            Some("transparent")
        );
        conn.execute("INSERT INTO pq_transparent_receipts VALUES(1,?1)", [&bytes])
            .unwrap();
        assert_eq!(
            spent_source_pool(&conn, id, &txid).unwrap().as_deref(),
            Some("mixed")
        );
        conn.execute_batch("DELETE FROM v_received_output_spends")
            .unwrap();
        assert_eq!(
            spent_source_pool(&conn, id, &txid).unwrap().as_deref(),
            Some("quantum_safe")
        );
        conn.execute_batch("INSERT INTO v_received_output_spends VALUES(99,1,1)")
            .unwrap();
        assert_eq!(spent_source_pool(&conn, id, &txid).unwrap(), None);
    }

    /// Sapling notes that only pay a Quantum-Safe address of the account are a vault deposit,
    /// even before its first PQ scan. A payment to anyone else isn't.
    #[test]
    fn sapling_notes_paid_to_the_own_vault_are_a_deposit() {
        use zcash_primitives::transaction::v7::{sapling_withdrawal::Effects, Header, PqTxOut};
        let conn = rusqlite::Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE accounts(id INTEGER,uuid BLOB);
            CREATE TABLE transactions(id_tx INTEGER,txid BLOB,raw BLOB,mined_height INTEGER);
            CREATE TABLE sapling_received_notes(id INTEGER,account_id INTEGER,value INTEGER);
            CREATE TABLE sapling_received_note_spends(
                sapling_received_note_id INTEGER,transaction_id INTEGER);
            CREATE TABLE pq_transparent_accounts(account_id INTEGER,initial_scan_required INTEGER);
            CREATE TABLE pq_transparent_keys(
                account_id INTEGER,scope INTEGER,key_index INTEGER,commitment BLOB);
            CREATE TABLE pq_transparent_transactions(txid BLOB,raw BLOB);
            INSERT INTO sapling_received_notes VALUES(1,1,31000000),(2,1,32000000);
            INSERT INTO sapling_received_note_spends VALUES(1,1),(2,1);",
        )
        .unwrap();
        let id = keys::parse_account_uuid(&Uuid::new_v4().to_string()).unwrap();
        conn.execute("INSERT INTO accounts VALUES(1,?1)", [id.expose_uuid()])
            .unwrap();
        let tx = Effects::new(
            Header {
                consensus_branch_id: zcash_protocol::consensus::BranchId::Nu9.into(),
                expiry_height: 0,
            },
            orchard::ClosedPoolStatement {
                root: [1; 32],
                nullifiers: [[2; 32], [3; 32]],
                balance: 63_000_000,
            },
            PqTxOut::new(
                Zatoshis::const_from_u64(62_944_000),
                transparent::pq::ParameterSet::Bonsai,
                [5; 32],
            ),
            Zatoshis::const_from_u64(56_000),
        )
        .unwrap()
        .authorize(vec![1])
        .unwrap();
        let mut raw = Vec::new();
        tx.write(&mut raw).unwrap();
        conn.execute(
            "INSERT INTO transactions VALUES(1,?1,?2,NULL)",
            params![tx.txid().as_ref(), raw],
        )
        .unwrap();
        assert!(recovered::payments(&conn, id).unwrap().is_empty());

        conn.execute(
            "INSERT INTO pq_transparent_keys VALUES(1,0,0,?1)",
            [[5u8; 32]],
        )
        .unwrap();
        let [payment] = recovered::payments(&conn, id)
            .unwrap()
            .try_into()
            .ok()
            .unwrap();
        assert_eq!((payment.amount, payment.fee), (62_944_000, 56_000));
        let summary = PaymentSummary {
            amount: payment.amount,
            fee: payment.fee,
            owned: payment.owned,
            source: payment.source,
            expiry: payment.expiry,
            destination: "quantum_safe".into(),
        };
        assert_eq!(summary.activity(), ("vault_deposit", "sapling"));

        // A restored wallet stores the transaction only with its Quantum-Safe address.
        conn.execute_batch(
            "INSERT INTO pq_transparent_transactions SELECT txid,raw FROM transactions;
            UPDATE transactions SET raw=NULL;",
        )
        .unwrap();
        assert_eq!(recovered::payments(&conn, id).unwrap().len(), 1);
    }
}
