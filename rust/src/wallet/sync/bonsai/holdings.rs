//! Home accounting only. A reservation changes spendability, never ownership.
//! Signed transfers are identified by the wallet's durable, account-owned txids.
use super::*;
use crate::wallet::sync_engine::WalletReadInspection;
use zcash_primitives::transaction::{builder::NU7_DEFAULT_TX_EXPIRY_DELTA, fees::zip317};

type Read = (
    WalletBalance,
    transactions::PendingSpendableRead,
    Option<(u64, u64)>,
    Option<Option<u64>>,
);

/// The SDK opens separate transactions for the ordinary summary and PQ index.
/// Reject intervening commits, even at the same height. Never starve the
/// ordinary balance reader when sync is continuously writing.
pub(crate) fn read(path: &str, network: WalletNetwork, uuid: &str) -> Result<Read, String> {
    let account = keys::parse_account_uuid(uuid)?;
    for attempt in 0..2 {
        let inspection = WalletReadInspection::start(path).map_err(error)?;
        let (b, mut pending) = get_wallet_balance_with_pending(path, network, uuid)?;
        let conn = open_readonly_conn(path)?;
        let quantum = balance_with_pending(path, uuid, &mut pending)?;
        let owned = has_moves(&conn, account).map_err(error)?;
        let home = match quantum {
            // A direct PQ receive needs no local payment metadata. A lagging
            // index on a provisioned account is not an ordinary-only balance.
            None => {
                let active =
                    crate::wallet::network::bonsai_activation(network).is_some_and(|height| {
                        pending.tip_height.saturating_add(1) >= u32::from(height)
                    });
                (owned || (active && should_refresh_pq_account(&conn, account).map_err(error)?)).then_some(None)
            }
            Some((pq, _)) => {
                let delta = if owned {
                    adjustment(
                        &conn,
                        account,
                        pending.tip_height,
                        b.transparent_authority == TransparentBalanceAuthority::Current,
                    )
                } else {
                    Ok(0)
                };
                let transparent = match b.transparent_authority {
                    TransparentBalanceAuthority::Current => {
                        b.transparent + b.transparent_pending + b.transparent_locked
                    }
                    _ => b.transparent_last_known.unwrap_or_default(),
                };
                let base = b.ironwood + b.ironwood_locked + b.ironwood_pending + transparent + pq;
                Some(match delta {
                    Ok(value) => u64::try_from(i128::from(base) + value).ok(),
                    Err(_) => {
                        log::warn!("Vault transfer accounting unavailable");
                        None
                    }
                })
            }
        };
        if inspection.still_current().map_err(error)? {
            return Ok((b, pending, quantum, home));
        }
        if attempt == 1 {
            pending.entries.retain(|entry| entry.pool != "quantum_safe");
            return Ok((b, pending, None, Some(None)));
        }
    }
    unreachable!()
}

// Match the account-owned directions classified as vault moves by history.
const MOVES: &str = "FROM ext_vizor_bonsai_payments m
    WHERE m.account_uuid=?1 AND recipient_owned=1 AND m.txid IS NOT NULL AND
      ((source_pool IN ('ironwood','transparent') AND recipient_pool='quantum_safe')
        OR (source_pool='quantum_safe' AND recipient_pool IN ('ironwood','transparent')))";

fn has_moves(conn: &rusqlite::Connection, account: AccountUuid) -> rusqlite::Result<bool> {
    if !conn.table_exists(None, "ext_vizor_bonsai_payments")? {
        return Ok(false);
    }
    conn.query_row(
        &format!("SELECT EXISTS(SELECT 1 {MOVES})"),
        [account.expose_uuid()],
        |row| row.get(0),
    )
}

/// Sum the difference between the intended net (-fee) and what the two
/// readers already counted for each move. Count historical outputs even if
/// later spent: a subsequent payment has its own, independent debit.
pub(super) fn adjustment(
    conn: &rusqlite::Connection,
    account: AccountUuid,
    tip: u32,
    current_transparent: bool,
) -> rusqlite::Result<i128> {
    // The receipt index is keyed by key_index before spent_by. Group spends
    // once per account instead of scanning all receipts for every payment.
    let mut payments = conn.prepare(&format!(
        "WITH debits AS (
            SELECT lower(hex(r.spent_by)) AS txid, SUM(r.value_zat) AS amount
            FROM pq_transparent_receipts r JOIN accounts a ON a.id=r.account_id
            WHERE a.uuid=?1 AND r.scope=0 AND r.spent_by IS NOT NULL GROUP BY r.spent_by
         ), moves AS (SELECT DISTINCT m.txid,fee,source_pool,recipient_pool {MOVES})
         SELECT moves.*, COALESCE(debits.amount,0)
         FROM moves LEFT JOIN debits ON moves.txid=debits.txid"
    ))?;
    let mut effects = conn.prepare(
        "SELECT
          (SELECT COALESCE(SUM(r.value_zat),0) FROM pq_transparent_receipts r
           WHERE r.account_id=a.id AND r.scope=0 AND r.txid=?2),
          (SELECT COALESCE(SUM(n.value),0) FROM ironwood_received_notes n
           WHERE n.transaction_id=t.id_tx AND n.account_id=a.id AND n.value>?4),
          (SELECT COALESCE(SUM(n.value),0) FROM ironwood_received_note_spends s
           JOIN ironwood_received_notes n ON n.id=s.ironwood_received_note_id
           WHERE s.transaction_id=t.id_tx AND n.account_id=a.id AND n.value>?4),
          (SELECT COALESCE(SUM(o.value_zat),0) FROM transparent_received_outputs o
           WHERE o.transaction_id=t.id_tx AND o.account_id=a.id AND o.value_zat>?4),
          (SELECT COALESCE(SUM(o.value_zat),0) FROM transparent_received_output_spends s
           JOIN transparent_received_outputs o ON o.id=s.transparent_received_output_id
           WHERE s.transaction_id=t.id_tx AND o.account_id=a.id AND o.value_zat>?4)
         FROM accounts a LEFT JOIN transactions t ON t.txid=?2 AND
           (t.mined_height<=?3 OR t.expiry_height=0 OR t.expiry_height>?3 OR
            (t.expiry_height IS NULL AND COALESCE(t.target_height,t.min_observed_height)+?5>?3))
         WHERE a.uuid=?1",
    )?;
    let mut rows = payments.query([account.expose_uuid()])?;
    let mut correction = 0i128;
    while let Some(row) = rows.next()? {
        let txid =
            hex::decode(row.get::<_, String>(0)?).map_err(|_| rusqlite::Error::InvalidQuery)?;
        let fee = i128::from(row.get::<_, u64>(1)?);
        let source: String = row.get(2)?;
        let dest: String = row.get(3)?;
        let transparent = source == "transparent" || dest == "transparent";
        let pq_out = i128::from(row.get::<_, u64>(4)?);
        let values = effects.query_row(
            params![
                account.expose_uuid(),
                txid,
                tip,
                zip317::MARGINAL_FEE.into_u64(),
                NU7_DEFAULT_TX_EXPIRY_DELTA
            ],
            |r| {
                let value = |i: usize| r.get::<_, u64>(i).map(i128::from);
                let ordinary = if transparent { 3 } else { 1 };
                Ok((value(0)?, pq_out, value(ordinary)?, value(ordinary + 1)?))
            },
        )?;
        let (pq_in, pq_out, other_in, other_out) = values;
        if values == (0, 0, 0, 0) {
            continue;
        }
        let residual = -fee - (pq_in - pq_out + other_in - other_out);
        if transparent && !current_transparent && residual != 0 {
            return Err(rusqlite::Error::InvalidQuery);
        }
        correction += residual;
    }
    Ok(correction)
}
