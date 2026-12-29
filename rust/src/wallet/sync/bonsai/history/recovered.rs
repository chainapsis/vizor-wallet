//! Restore the public recipient of an Ironwood-funded payment without querying
//! an address service. Unknown or mixed-account effects remain ordinary history.
use super::*;
use zcash_primitives::transaction::v7::PqTxOut;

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
    // The initial scan covers the fixed receiver and any previously saved keys.
    // Settlement does not change which recipients the wallet recognizes.
    let keys_known: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM pq_transparent_accounts p JOIN accounts a ON a.id=p.account_id
         JOIN pq_transparent_keys k ON k.account_id=p.account_id
         WHERE a.uuid=?1 AND p.initial_scan_required=0 AND k.scope=0 AND k.key_index=0)",
        [account.expose_uuid()], |r|r.get(0),
    ).map_err(error)?;
    let mut result = sapling_moves(conn, account)?;
    if !keys_known {
        return Ok(result);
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
    while let Some(row) = rows.next().map_err(error)? {
        let txid: Vec<u8> = row.get(0).map_err(error)?;
        let raw: Vec<u8> = row.get(1).map_err(error)?;
        let spent: u64 = row.get(3).map_err(error)?;
        let received: u64 = row.get(4).map_err(error)?;
        let Ok(tx) = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8)
        else {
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
        let (amount, owned_amount, outputs) = paid(conn, account, pq.outputs())?;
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

/// The withdrawals that moved the account's Sapling notes to its own Quantum-Safe address, the
/// only way out of that pool from NU9 on. Nothing else can fund one.
fn sapling_moves(
    conn: &rusqlite::Connection,
    account: AccountUuid,
) -> Result<Vec<Payment>, String> {
    let mut stmt = conn
        .prepare(
            // A restored wallet has only the copy that its Quantum-Safe address came with.
            "SELECT DISTINCT t.txid,COALESCE(t.raw,p.raw),COALESCE(t.mined_height,0)
             FROM transactions t
             LEFT JOIN pq_transparent_transactions p ON p.txid=t.txid
             JOIN sapling_received_note_spends s ON s.transaction_id=t.id_tx
             JOIN sapling_received_notes n ON n.id=s.sapling_received_note_id
             JOIN accounts a ON a.id=n.account_id
             WHERE a.uuid=?1 AND substr(COALESCE(t.raw,p.raw),1,4)=X'07000080'",
        )
        .map_err(error)?;
    let mut rows = stmt.query([account.expose_uuid()]).map_err(error)?;
    let mut result = vec![];
    while let Some(row) = rows.next().map_err(error)? {
        let (txid, raw): (Vec<u8>, Vec<u8>) =
            (row.get(0).map_err(error)?, row.get(1).map_err(error)?);
        let Ok(tx) = read_history_transaction(&raw, BranchId::Nu8) else {
            continue;
        };
        let (Some(withdrawal), Some(pq)) = (tx.sapling_withdrawal(), tx.pq_parts()) else {
            continue;
        };
        let (amount, owned_amount, outputs) = paid(conn, account, pq.outputs())?;
        if owned_amount != amount {
            continue;
        }
        let spent = u64::try_from(withdrawal.statement().balance).map_err(error)?;
        result.push(Payment {
            txid: hex::encode(txid),
            height: row.get(2).map_err(error)?,
            expiry: u64::from(u32::from(tx.expiry_height())),
            amount,
            fee: spent.checked_sub(amount).ok_or("Sapling move overflow")?,
            owned: true,
            source: "sapling".into(),
            outputs,
        });
    }
    Ok(result)
}

/// What `outputs` pay: in all, to the account's own external addresses, and each one.
fn paid(
    conn: &rusqlite::Connection,
    account: AccountUuid,
    outputs: &[PqTxOut],
) -> Result<(u64, u64, Vec<TransactionDetailOutput>), String> {
    let mut amount = 0u64;
    let mut owned_amount = 0u64;
    let mut details = vec![];
    for output in outputs {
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
        details.push(TransactionDetailOutput {
            address: Some(address),
            amount_zatoshi: value,
            pool: "quantum_safe".into(),
            activity_pool: Some("quantum_safe".into()),
            uses_orchard_receiver: false,
        });
    }
    Ok((amount, owned_amount, details))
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
        let Ok(tx) = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8)
        else {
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
            || legacy.vout.len() > 1
            || !pq.inputs().is_empty()
            || pq.outputs().is_empty()
        {
            continue;
        }
        // Every input must be an authenticated wallet output. A claimed signer
        // pubkey, a partial contribution, or an unknown parent is insufficient.
        let mut funding = Some(0u64);
        let mut input_scripts = BTreeSet::new();
        for input in &legacy.vin {
            let coin: Option<(u64, Vec<u8>)> = conn
                .query_row(
                    "SELECT o.value_zat, o.script FROM transparent_received_outputs o
                JOIN transactions p ON p.id_tx=o.transaction_id JOIN accounts a ON a.id=o.account_id
                WHERE a.uuid=?1 AND p.txid=?2 AND o.output_index=?3",
                    params![
                        account.expose_uuid(),
                        input.prevout().hash(),
                        input.prevout().n()
                    ],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()
                .map_err(error)?;
            let Some((value, script)) = coin else {
                funding = None;
                break;
            };
            input_scripts.insert(script);
            funding = funding.and_then(|sum| sum.checked_add(value));
        }
        // Older deposits reused an input receiver. Otherwise require a known
        // internal receiver of this account, even when the send record is gone.
        if let Some(change) = legacy.vout.first() {
            if !input_scripts.contains(&change.script_pubkey().0 .0) {
                let Some(address @ transparent::address::TransparentAddress::PublicKeyHash(_)) =
                    change.recipient_address()
                else {
                    continue;
                };
                let encoded =
                    zcash_keys::encoding::encode_transparent_address_p(&bonsai_network(), &address);
                let internal: bool = conn.query_row(
                    "SELECT EXISTS(SELECT 1 FROM addresses a JOIN accounts acct ON acct.id=a.account_id
                     WHERE acct.uuid=?1 AND a.key_scope=1 AND a.transparent_child_index IS NOT NULL
                       AND a.cached_transparent_receiver_address=?2)",
                    params![account.expose_uuid(), encoded], |r| r.get(0),
                ).map_err(error)?;
                if !internal {
                    continue;
                }
            }
            funding = funding.and_then(|sum| sum.checked_sub(change.value().into_u64()));
        }
        let Some(funding) = funding else {
            continue;
        };
        let (amount, owned_amount, outputs) = paid(conn, account, pq.outputs())?;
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

pub(super) struct Withdrawal {
    pub destination: &'static str,
    /// The address it paid, if that isn't the account's own.
    pub recipient: Option<String>,
    pub txid: String,
    pub height: u64,
    pub expiry: u64,
    pub amount: u64,
    pub fee: u64,
}

/// Establish the complete account effect of a restored vault withdrawal, or of a
/// payment from the vault to someone else's transparent address.
/// Every public input must belong to this account, and its decrypted Ironwood
/// receipts must explain the entire shielded value balance without own spends.
pub(super) fn withdrawals(
    conn: &rusqlite::Connection,
    account: AccountUuid,
) -> Result<Vec<Withdrawal>, String> {
    let mut stmt = conn
        .prepare(
            // A restored wallet has a payment to someone else only from its vault scan.
            "SELECT DISTINCT r.spent_by,COALESCE(t.raw,p.raw),COALESCE(t.mined_height,p.mined_height)
         FROM pq_transparent_receipts r
         JOIN accounts a ON a.id=r.account_id
         LEFT JOIN transactions t ON t.txid=r.spent_by
         LEFT JOIN pq_transparent_transactions p ON p.txid=r.spent_by
         WHERE a.uuid=?1 AND COALESCE(t.mined_height,p.mined_height)>0
           AND COALESCE(t.raw,p.raw) IS NOT NULL",
        )
        .map_err(error)?;
    let mut rows = stmt.query([account.expose_uuid()]).map_err(error)?;
    let mut result = vec![];
    while let Some(row) = rows.next().map_err(error)? {
        let txid: Vec<u8> = row.get(0).map_err(error)?;
        let raw: Vec<u8> = row.get(1).map_err(error)?;
        let Ok(tx) = read_history_transaction(&raw, BranchId::Nu8) else {
            continue;
        };
        if tx.txid().as_ref() != txid.as_slice()
            || tx.sapling_bundle().is_some()
            || tx.orchard_bundle().is_some()
            || tx.transparent_bundle().is_some_and(|b| !b.vin.is_empty())
        {
            continue;
        }
        let Some(pq) = tx.pq_parts() else { continue };
        if pq.inputs().is_empty() || pq.outputs().len() > 1 {
            continue;
        }
        let mut funding = Some(0u64);
        let mut spent_keys = BTreeSet::new();
        for input in pq.inputs() {
            let coin: Option<(u64,Vec<u8>)> = conn.query_row(
                "SELECT r.value_zat,k.commitment FROM pq_transparent_receipts r JOIN accounts a ON a.id=r.account_id
                 JOIN pq_transparent_keys k USING(account_id,scope,key_index)
                 WHERE a.uuid=?1 AND r.txid=?2 AND r.output_index=?3 AND r.spent_by=?4",
                params![account.expose_uuid(),input.prevout().hash(),input.prevout().n(),&txid],
                |r| Ok((r.get(0)?,r.get(1)?)),
            ).optional().map_err(error)?;
            let Some((value, commitment)) = coin else {
                funding = None;
                break;
            };
            spent_keys.insert(commitment);
            funding = funding.and_then(|sum| sum.checked_add(value));
        }
        // The SDK returns PQ change to a spent key. Any other output
        // could be a third-party payment.
        if let Some(change) = pq.outputs().first() {
            if change.format() != 0
                || change.scheme() != 1
                || !spent_keys.contains(change.commitment().as_slice())
            {
                continue;
            }
            funding = funding.and_then(|sum| sum.checked_sub(change.value().into_u64()));
        }
        let Some(funding) = funding else { continue };
        let shields = tx.ironwood_bundle().is_some() || tx.ironwood_joinsplits().is_some();
        let (destination, received, recipient) = if shields {
            let net = i64::from(tx.ironwood_value_balance());
            if net >= 0 || tx.transparent_bundle().is_some_and(|b| !b.vout.is_empty()) {
                continue;
            }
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
            ("ironwood", received, None)
        } else if let Some(legacy) = tx.transparent_bundle() {
            let [output] = legacy.vout.as_slice() else {
                continue;
            };
            let value = output.value().into_u64();
            let owned: bool = conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM transparent_received_outputs o
                 JOIN transactions t ON t.id_tx=o.transaction_id JOIN accounts a ON a.id=o.account_id
                 WHERE a.uuid=?1 AND t.txid=?2 AND o.output_index=0 AND o.value_zat=?3 AND o.script=?4)",
                params![account.expose_uuid(), &txid, value, &output.script_pubkey().0.0], |r|r.get(0)
            ).map_err(error)?;
            if value == 0 {
                continue;
            }
            let recipient = if owned {
                None
            } else {
                let Some(address) = output.recipient_address() else {
                    continue;
                };
                let address =
                    zcash_keys::encoding::encode_transparent_address_p(&bonsai_network(), &address);
                // The wallet hasn't found this coin of its own yet.
                let own_address: bool = conn.query_row(
                    "SELECT EXISTS(SELECT 1 FROM addresses d JOIN accounts a ON a.id=d.account_id
                     WHERE a.uuid=?1 AND d.cached_transparent_receiver_address=?2)",
                    params![account.expose_uuid(), address],
                    |r| r.get(0),
                ).map_err(error)?;
                if own_address {
                    continue;
                }
                Some(address)
            };
            ("transparent", value, recipient)
        } else {
            continue;
        };
        let Some(fee) = funding.checked_sub(received) else {
            continue;
        };
        result.push(Withdrawal {
            destination,
            recipient,
            txid: hex::encode(txid),
            height: row.get(2).map_err(error)?,
            expiry: u64::from(u32::from(tx.expiry_height())),
            amount: received,
            fee,
        });
    }
    Ok(result)
}
