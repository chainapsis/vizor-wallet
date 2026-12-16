//! Home accounting only. A reservation changes spendability, never ownership.
//! Signed transfers are identified by the wallet's durable, account-owned txids.
use super::*;
use crate::api::sync::VaultHomeBalance;
use crate::wallet::sync_engine::WalletReadInspection;
use zcash_primitives::transaction::{builder::NU7_DEFAULT_TX_EXPIRY_DELTA, fees::zip317};

type Read = (
    WalletBalance,
    transactions::PendingSpendableRead,
    Option<(u64, u64)>,
    Option<VaultHomeBalance>,
);

/// The SDK opens separate transactions for the ordinary summary and PQ index.
/// Reject intervening commits, even at the same height. Never starve the
/// ordinary balance reader when sync is continuously writing.
pub(crate) fn read(path: &str, network: WalletNetwork, uuid: &str) -> Result<Read, String> {
    read_checked(path, network, uuid, |inspection| {
        inspection.still_current().map_err(error)
    })
}

pub(super) fn read_checked(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    mut still_current: impl FnMut(&WalletReadInspection<'_>) -> Result<bool, String>,
) -> Result<Read, String> {
    let account = keys::parse_account_uuid(uuid)?;
    for attempt in 0..2 {
        let inspection = WalletReadInspection::start(path).map_err(error)?;
        let (b, mut pending) = get_wallet_balance_with_pending(path, network, uuid)?;
        let conn = open_readonly_conn(path)?;
        let quantum = balance_with_pending(path, uuid, &mut pending)?;
        let owned = has_moves(&conn, account).map_err(error)?;
        if !owned {
            return Ok((b, pending, quantum, None));
        }
        let home = {
            let delta = adjustment(&conn, account, pending.tip_height);
            match delta {
                Ok(d) if d.locked <= i128::from(b.ironwood_locked) => {
                    let adjusted =
                        |base: u64, change: i128| u64::try_from(i128::from(base) + change).ok();
                    let ironwood = adjusted(b.ironwood + b.ironwood_pending, d.ironwood + d.locked);
                    let transparent = (b.transparent_authority
                        == TransparentBalanceAuthority::Current)
                        .then(|| {
                            adjusted(
                                b.transparent + b.transparent_pending + b.transparent_locked,
                                d.transparent,
                            )
                        })
                        .flatten();
                    let quantum_safe = quantum.and_then(|(pq, _)| adjusted(pq, d.pq));
                    if ironwood.is_none()
                        || (quantum.is_some() && quantum_safe.is_none())
                        || (b.transparent_authority == TransparentBalanceAuthority::Current
                            && transparent.is_none())
                    {
                        None
                    } else {
                        // Indexed receipts already contribute to the SDK total. Only
                        // count the missing portion of submitted deposits on top.
                        let confirming = pending
                            .entries
                            .iter()
                            .filter(|e| e.pool == "quantum_safe" && !e.is_change)
                            .try_fold(d.incoming, |sum, e| sum.checked_add(e.value));
                        Some(VaultHomeBalance {
                            quantum_safe_confirming: confirming.filter(|v| *v > 0),
                            ironwood,
                            transparent,
                            quantum_safe,
                        })
                    }
                }
                _ => {
                    log::warn!("Vault transfer accounting unavailable");
                    None
                }
            }
        };
        if still_current(&inspection)? {
            return Ok((b, pending, quantum, home));
        }
        if attempt == 1 {
            // The cross-pool display and its hints need a single revision.
            // The SDK's own tip-checked Vault read is still usable on its own.
            pending.entries.retain(|entry| entry.pool != "quantum_safe");
            return Ok((
                b,
                pending,
                quantum,
                Some(VaultHomeBalance {
                    ironwood: None,
                    transparent: None,
                    quantum_safe: None,
                    quantum_safe_confirming: None,
                }),
            ));
        }
    }
    unreachable!()
}

// Match the account-owned directions classified as vault moves by history.
const MOVES: &str = "FROM ext_vizor_bonsai_payments m
    WHERE m.account_uuid=?1 AND recipient_owned=1 AND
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

#[derive(Default)]
struct Adjustment {
    locked: i128,
    ironwood: i128,
    transparent: i128,
    pq: i128,
    incoming: u64,
}

// Reconcile both readers to the same transfer state. Only a successful
// broadcast or chain evidence can advance a deposit beyond its reservation.
fn adjustment(
    conn: &rusqlite::Connection,
    account: AccountUuid,
    tip: u32,
) -> rusqlite::Result<Adjustment> {
    // SDK pq_transparent::proposals::lock_owner encodes "pq payment"
    // padded to 16 bytes followed by the durable proposal UUID.
    let locked = conn.query_row(
        &format!("SELECT COALESCE(SUM(n.value),0) FROM ironwood_received_notes n
          JOIN accounts a ON a.id=n.account_id WHERE a.uuid=?1 AND n.lock_expiry_height>?2
          AND n.lock_owner IN (SELECT CAST(X'7071207061796D656E74000000000000' || m.proposal_id AS BLOB)
            {MOVES} AND source_pool='ironwood')
          AND NOT EXISTS (SELECT 1 FROM ironwood_received_note_spends s
            JOIN transactions t ON t.id_tx=s.transaction_id WHERE s.ironwood_received_note_id=n.id
            AND (t.mined_height<=?2 OR t.expiry_height=0 OR t.expiry_height>?2 OR
              (t.expiry_height IS NULL AND COALESCE(t.target_height,t.min_observed_height)+?3>?2)))"),
        params![account.expose_uuid(),tip,NU7_DEFAULT_TX_EXPIRY_DELTA], |r| r.get::<_,u64>(0))?;
    let mut delta = Adjustment {
        locked: locked.into(),
        ..Default::default()
    };
    // A review without a signed transfer only needs its lock. Avoid walking
    // the receipt index for accounts with unsigned proposals alone.
    if !conn.query_row(
        &format!("SELECT EXISTS(SELECT 1 {MOVES} AND m.txid IS NOT NULL)"),
        [account.expose_uuid()],
        |r| r.get::<_, bool>(0),
    )? {
        return Ok(delta);
    }
    // The receipt index is keyed by key_index before spent_by. Group spends
    // once per account instead of scanning all receipts for every payment.
    let mut payments = conn.prepare(&format!(
        "WITH debits AS (
            SELECT lower(hex(r.spent_by)) AS txid, SUM(r.value_zat) AS amount
            FROM pq_transparent_receipts r JOIN accounts a ON a.id=r.account_id
            WHERE a.uuid=?1 AND r.scope=0 AND r.spent_by IS NOT NULL GROUP BY r.spent_by
         ), moves AS (SELECT DISTINCT m.txid,fee,source_pool,recipient_pool,m.value,m.submitted,m.expiry_height {MOVES} AND m.txid IS NOT NULL)
         SELECT moves.*, COALESCE(debits.amount,0)
         FROM moves LEFT JOIN debits ON moves.txid=debits.txid"
    ))?;
    // Use only the ordinary pool involved in this move. The WHERE clause skips
    // the accounting queries when a later payment already consumed the credit.
    let mut ironwood = pool_effects(conn, false)?;
    let mut transparent_outputs = pool_effects(conn, true)?;
    let mut rows = payments.query([account.expose_uuid()])?;

    while let Some(row) = rows.next()? {
        let txid =
            hex::decode(row.get::<_, String>(0)?).map_err(|_| rusqlite::Error::InvalidQuery)?;
        let fee = i128::from(row.get::<_, u64>(1)?);
        let source: String = row.get(2)?;
        let dest: String = row.get(3)?;
        let transparent = source == "transparent" || dest == "transparent";
        let submitted = row.get::<_, bool>(5)?;
        let expiry = row.get::<_, u32>(6)?;
        let pq_out = i128::from(row.get::<_, u64>(7)?);
        let amount = i128::from(row.get::<_, u64>(4)?);
        let effects = if transparent {
            &mut transparent_outputs
        } else {
            &mut ironwood
        };
        let Some((pq_in, ordinary, mined, dust)) = effects
            .query_row(
                params![
                    account.expose_uuid(),
                    txid,
                    tip,
                    zip317::MARGINAL_FEE.into_u64(),
                    NU7_DEFAULT_TX_EXPIRY_DELTA,
                    source == "quantum_safe"
                ],
                |r| {
                    let value = |i: usize| r.get::<_, u64>(i).map(i128::from);
                    Ok((
                        value(0)?,
                        value(1)? - value(2)?,
                        r.get::<_, bool>(3)?,
                        value(4)?,
                    ))
                },
            )
            .optional()?
        else {
            continue;
        };
        let pq = pq_in - pq_out;
        let expected = if source == "quantum_safe" {
            (-amount - fee, amount)
        } else {
            (amount, -amount - fee)
        };
        // Include dust in settlement proof only. Only reuse of the destination
        // credit prevents reversal. Spending source change is independent.
        if mined && (pq, ordinary + dust) == expected {
            continue;
        }
        // A pending signature alone stays at source. When the receipt arrives
        // first, keep its credit and reconcile only the missing source effect.
        let active = submitted && (expiry == 0 || expiry > tip);
        if dest == "quantum_safe" && (active || mined || pq_in == amount) {
            let missing = amount - pq_in;
            let credit = u64::try_from(missing).map_err(|_| rusqlite::Error::InvalidQuery)?;
            delta.incoming = delta
                .incoming
                .checked_add(credit)
                .ok_or(rusqlite::Error::InvalidQuery)?;
            delta.pq += missing;
            let debit = -amount - fee - ordinary;
            if transparent {
                delta.transparent += debit;
            } else {
                delta.ironwood += debit;
            }
            continue;
        }
        delta.pq -= pq;
        if transparent {
            delta.transparent -= ordinary;
        } else {
            delta.ironwood -= ordinary;
        }
    }
    Ok(delta)
}

// All SQL identifiers come from the two fixed wallet schemas below.
fn pool_effects(
    conn: &rusqlite::Connection,
    transparent: bool,
) -> rusqlite::Result<rusqlite::Statement<'_>> {
    let (outputs, spends, key, value) = if transparent {
        (
            "transparent_received_outputs",
            "transparent_received_output_spends",
            "transparent_received_output_id",
            "value_zat",
        )
    } else {
        (
            "ironwood_received_notes",
            "ironwood_received_note_spends",
            "ironwood_received_note_id",
            "value",
        )
    };
    conn.prepare(&format!(
        "WITH payment AS (
            SELECT a.id AS account,t.id_tx AS tx,t.mined_height IS NOT NULL AS mined,
              CASE WHEN ?6 THEN EXISTS(
                SELECT 1 FROM {outputs} n JOIN {spends} s ON n.id=s.{key}
                WHERE n.transaction_id=t.id_tx AND n.account_id=a.id)
              ELSE EXISTS(SELECT 1 FROM pq_transparent_receipts
                WHERE txid=?2 AND account_id=a.id AND spent_by IS NOT NULL) END AS reused
            FROM accounts a LEFT JOIN transactions t ON t.txid=?2 AND
              (t.mined_height<=?3 OR t.expiry_height=0 OR t.expiry_height>?3 OR
                (t.expiry_height IS NULL AND COALESCE(t.target_height,t.min_observed_height)+?5>?3))
            WHERE a.uuid=?1)
         SELECT
          (SELECT COALESCE(SUM(r.value_zat),0) FROM pq_transparent_receipts r
           WHERE r.account_id=p.account AND r.scope=0 AND r.txid=?2),
          (SELECT COALESCE(SUM(n.{value}),0) FROM {outputs} n
           WHERE n.transaction_id=p.tx AND n.account_id=p.account AND n.{value}>?4),
          (SELECT COALESCE(SUM(n.{value}),0) FROM {spends} s
           JOIN {outputs} n ON n.id=s.{key}
           WHERE s.transaction_id=p.tx AND n.account_id=p.account AND n.{value}>?4),
          mined,
          (SELECT COALESCE(SUM(n.{value}),0) FROM {outputs} n
           WHERE n.transaction_id=p.tx AND n.account_id=p.account AND n.{value}<=?4)
         FROM payment p WHERE NOT reused"
    ))
}
