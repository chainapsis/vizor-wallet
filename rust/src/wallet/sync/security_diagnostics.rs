//! Read-only facts for the hidden support diagnostics screen.
//!
//! The values come straight from the wallet tables, NULLs included: a missing
//! `created` / `target_height` is the evidence that this installation did not
//! build the transaction, so it must not be coalesced away.

use zcash_protocol::memo::{Memo, MemoBytes};

use super::open_readonly_conn;

/// Sends per page of the diagnostics screen, newest first.
pub const SECURITY_DIAGNOSTIC_SEND_LIMIT: u32 = 50;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SecurityDiagnosticRecipient {
    /// `sent_notes.to_address`; `None` when the wallet did not record one.
    pub address: Option<String>,
    pub value_zatoshi: u64,
    /// `sent_notes.output_pool` (0 transparent, 2 Sapling, 3 Orchard, ...).
    pub output_pool: i64,
    /// Whether the output carried a non-empty memo. The memo itself is never
    /// read out.
    pub has_memo: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SecurityDiagnosticSend {
    pub txid_hex: String,
    /// `transactions.created`, set only when this installation built the
    /// transaction.
    pub created: Option<String>,
    /// `transactions.target_height`, set only for locally created
    /// transactions (including hardware fallback stores).
    pub target_height: Option<u32>,
    pub expiry_height: Option<u32>,
    pub mined_height: Option<u32>,
    pub block_time: Option<i64>,
    pub account_balance_delta: Option<i64>,
    /// Unmined and past its expiry height in the wallet's view.
    pub expired_unmined: bool,
    pub recipients: Vec<SecurityDiagnosticRecipient>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SecurityDiagnostics {
    pub sends: Vec<SecurityDiagnosticSend>,
    /// Whether older sends remain after this page.
    pub has_more: bool,
    /// The oldest `created` value in the whole wallet DB. A marked send older
    /// than an unmarked one shows the DB predates the unmarked send.
    pub oldest_local_created: Option<String>,
    pub oldest_local_target_height: Option<u32>,
}

/// Reads a page of sends. `before_txid_hex` is the last send of the previous
/// page (same byte order as `txid_hex`); `None` starts from the newest.
pub fn get_security_diagnostics(
    db_path: &str,
    account_uuid: &str,
    before_txid_hex: Option<&str>,
) -> Result<SecurityDiagnostics, String> {
    let uuid = uuid::Uuid::parse_str(account_uuid).map_err(|e| format!("Invalid UUID: {e}"))?;
    let before = before_txid_hex
        .map(|hex_txid| hex::decode(hex_txid).map_err(|e| format!("Bad txid hex: {e}")))
        .transpose()?;
    let conn = open_readonly_conn(db_path)?;
    read_security_diagnostics(
        &conn,
        uuid.as_bytes(),
        before.as_deref(),
        false,
        SECURITY_DIAGNOSTIC_SEND_LIMIT,
    )
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SecurityDiagnosticUnminedSends {
    pub sends: Vec<SecurityDiagnosticSend>,
    /// Whether older unmined sends were left out.
    pub has_more: bool,
}

/// Sends not yet mined, including expired ones, newest first.
pub fn get_security_diagnostic_unmined_sends(
    db_path: &str,
    account_uuid: &str,
) -> Result<SecurityDiagnosticUnminedSends, String> {
    let uuid = uuid::Uuid::parse_str(account_uuid).map_err(|e| format!("Invalid UUID: {e}"))?;
    let conn = open_readonly_conn(db_path)?;
    read_security_diagnostics(
        &conn,
        uuid.as_bytes(),
        None,
        true,
        SECURITY_DIAGNOSTIC_SEND_LIMIT,
    )
    .map(|report| SecurityDiagnosticUnminedSends {
        sends: report.sends,
        has_more: report.has_more,
    })
}

fn read_security_diagnostics(
    conn: &rusqlite::Connection,
    account_uuid: &[u8],
    before_txid: Option<&[u8]>,
    only_unmined: bool,
    limit: u32,
) -> Result<SecurityDiagnostics, String> {
    let err = |e: rusqlite::Error| format!("Security diagnostics query error: {e}");

    // A send pays someone outside the wallet, or debits the account with no
    // recovered outputs at all. Self-transfers (shielding, pool migration)
    // are left out so they don't crowd the list.
    let mut stmt = conn
        .prepare(
            r#"
        WITH acc AS (SELECT id FROM accounts WHERE uuid = ?1),
        cursor AS (
            SELECT (mined_height IS NULL) AS unmined,
                   COALESCE(mined_height, -1) AS height,
                   id_tx
            FROM transactions WHERE txid = ?3
        ),
        sends AS (
            SELECT sn.transaction_id AS id_tx
            FROM sent_notes sn
            WHERE sn.from_account_id = (SELECT id FROM acc)
              AND sn.to_account_id IS NULL
            UNION
            SELECT t.id_tx
            FROM v_transactions vt
            JOIN transactions t ON t.txid = vt.txid
            WHERE vt.account_uuid = ?1
              AND vt.account_balance_delta < 0
              AND NOT EXISTS (
                  SELECT 1 FROM sent_notes own
                  WHERE own.transaction_id = t.id_tx
                    AND own.from_account_id = (SELECT id FROM acc)
              )
        )
        SELECT
            t.id_tx,
            t.txid,
            t.created,
            t.target_height,
            t.expiry_height,
            t.mined_height,
            vt.block_time,
            vt.account_balance_delta,
            COALESCE(vt.expired_unmined, 0)
        FROM sends s
        JOIN transactions t ON t.id_tx = s.id_tx
        LEFT JOIN v_transactions vt
            ON vt.txid = t.txid AND vt.account_uuid = ?1
        -- Keyset paging in the ORDER BY's order: strictly after the cursor.
        WHERE (?4 = 0 OR t.mined_height IS NULL)
          AND (?3 IS NULL OR EXISTS (
            SELECT 1 FROM cursor c
            WHERE (t.mined_height IS NULL) < c.unmined
               OR ((t.mined_height IS NULL) = c.unmined
                   AND (COALESCE(t.mined_height, -1) < c.height
                        OR (COALESCE(t.mined_height, -1) = c.height
                            AND t.id_tx < c.id_tx)))
        ))
        ORDER BY (t.mined_height IS NULL) DESC, t.mined_height DESC, t.id_tx DESC
        LIMIT ?2
        "#,
        )
        .map_err(err)?;
    let mut rows = stmt
        .query_map(
            rusqlite::params![account_uuid, limit + 1, before_txid, only_unmined],
            |row| {
                // Same byte order as `TransactionInfo::txid_hex`.
                let txid: Vec<u8> = row.get(1)?;
                Ok((
                    row.get::<_, i64>(0)?,
                    SecurityDiagnosticSend {
                        txid_hex: hex::encode(txid),
                        created: row.get(2)?,
                        target_height: row.get(3)?,
                        expiry_height: row.get(4)?,
                        mined_height: row.get(5)?,
                        block_time: row.get(6)?,
                        account_balance_delta: row.get(7)?,
                        expired_unmined: row.get(8)?,
                        recipients: Vec::new(),
                    },
                ))
            },
        )
        .map_err(err)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(err)?;
    let has_more = rows.len() > limit as usize;
    rows.truncate(limit as usize);

    let mut recipients_stmt = conn
        .prepare(
            r#"
        SELECT sn.to_address, sn.value, sn.output_pool, sn.memo
        FROM sent_notes sn
        WHERE sn.transaction_id = ?1
          AND sn.from_account_id = (SELECT id FROM accounts WHERE uuid = ?2)
          -- Outputs to the wallet's own accounts (change) would reveal what
          -- is left; only what left the wallet is read.
          AND sn.to_account_id IS NULL
        ORDER BY sn.output_pool, sn.output_index
        "#,
        )
        .map_err(err)?;
    let mut sends = Vec::with_capacity(rows.len());
    for (id_tx, mut send) in rows {
        send.recipients = recipients_stmt
            .query_map(rusqlite::params![id_tx, account_uuid], |row| {
                Ok(SecurityDiagnosticRecipient {
                    address: row.get(0)?,
                    value_zatoshi: row.get::<_, i64>(1)?.max(0) as u64,
                    output_pool: row.get(2)?,
                    has_memo: memo_present(row.get::<_, Option<Vec<u8>>>(3)?.as_deref()),
                })
            })
            .map_err(err)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(err)?;
        sends.push(send);
    }

    let (oldest_local_created, oldest_local_target_height) = conn
        .query_row(
            "SELECT MIN(created), MIN(target_height) FROM transactions",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .map_err(err)?;

    Ok(SecurityDiagnostics {
        sends,
        has_more,
        oldest_local_created,
        oldest_local_target_height,
    })
}

/// A memo that decodes to anything but the empty memo counts, including
/// bytes that fail to decode.
fn memo_present(memo: Option<&[u8]>) -> bool {
    let Some(memo) = memo else { return false };
    match MemoBytes::from_bytes(memo).ok().map(|b| Memo::try_from(&b)) {
        Some(Ok(Memo::Empty)) => false,
        Some(Ok(_)) | Some(Err(_)) => true,
        None => !memo.iter().all(|byte| *byte == 0),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::network::WalletNetwork;

    const LOCAL_TXID: [u8; 32] = [0x11; 32];
    const SYNCED_TXID: [u8; 32] = [0x22; 32];

    fn wallet() -> (tempfile::TempDir, String, String) {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        let seed = crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic())
            .unwrap();
        let (uuid, _) = crate::wallet::keys::init_db_and_create_account(
            &path,
            WalletNetwork::Regtest,
            &seed,
            Some(100),
            "a",
        )
        .unwrap();
        (dir, path, uuid)
    }

    fn insert_send(
        conn: &rusqlite::Connection,
        txid: [u8; 32],
        created: Option<&str>,
        target_height: Option<u32>,
        mined_height: u32,
        to_address: &str,
    ) {
        conn.execute(
            "INSERT INTO transactions (txid, created, target_height, expiry_height, mined_height, min_observed_height)
             VALUES (?1, ?2, ?3, ?4, ?5, ?5)",
            rusqlite::params![txid.as_slice(), created, target_height, mined_height + 40, mined_height],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO sent_notes (transaction_id, output_pool, output_index, from_account_id, to_address, value)
             VALUES ((SELECT id_tx FROM transactions WHERE txid = ?1), 3, 0,
                     (SELECT MIN(id) FROM accounts), ?2, 12345)",
            rusqlite::params![txid.as_slice(), to_address],
        )
        .unwrap();
    }

    #[test]
    fn keeps_missing_local_creation_markers_distinct() {
        let (_dir, path, uuid) = wallet();
        {
            let conn = rusqlite::Connection::open(&path).unwrap();
            insert_send(
                &conn,
                LOCAL_TXID,
                Some("2026-11-24 08:00:00.000000000Z"),
                Some(150),
                150,
                "u1local",
            );
            insert_send(&conn, SYNCED_TXID, None, None, 160, "u1synced");
        }

        let report = get_security_diagnostics(&path, &uuid, None).unwrap();

        assert_eq!(report.sends.len(), 2);
        let synced = &report.sends[0];
        assert_eq!(synced.txid_hex, hex::encode(SYNCED_TXID));
        assert_eq!(synced.created, None);
        assert_eq!(synced.target_height, None);
        assert_eq!(synced.mined_height, Some(160));
        assert_eq!(synced.expiry_height, Some(200));
        assert_eq!(
            synced.recipients,
            vec![SecurityDiagnosticRecipient {
                address: Some("u1synced".into()),
                value_zatoshi: 12345,
                output_pool: 3,
                has_memo: false,
            }]
        );
        let local = &report.sends[1];
        assert_eq!(
            local.created.as_deref(),
            Some("2026-11-24 08:00:00.000000000Z")
        );
        assert_eq!(local.target_height, Some(150));
        assert_eq!(
            report.oldest_local_created.as_deref(),
            Some("2026-11-24 08:00:00.000000000Z")
        );
        assert_eq!(report.oldest_local_target_height, Some(150));
    }

    #[test]
    fn pages_continue_after_the_cursor() {
        let (_dir, path, uuid) = wallet();
        let conn = rusqlite::Connection::open(&path).unwrap();
        // Two sends share a height, so the cursor must also order by row id.
        for (i, height) in [150u32, 160, 160, 170, 180].into_iter().enumerate() {
            insert_send(&conn, [i as u8 + 1; 32], None, None, height, "u1x");
        }
        let account = uuid::Uuid::parse_str(&uuid).unwrap();

        let mut seen = Vec::new();
        let mut before: Option<Vec<u8>> = None;
        loop {
            let page =
                read_security_diagnostics(&conn, account.as_bytes(), before.as_deref(), false, 2)
                    .unwrap();
            seen.extend(page.sends.iter().map(|s| s.mined_height.unwrap()));
            before = page.sends.last().map(|s| hex::decode(&s.txid_hex).unwrap());
            if !page.has_more {
                break;
            }
        }
        assert_eq!(seen, vec![180, 170, 160, 160, 150]);
    }

    #[test]
    fn unmined_sends_and_memos_are_reported() {
        let (_dir, path, uuid) = wallet();
        {
            let conn = rusqlite::Connection::open(&path).unwrap();
            insert_send(&conn, LOCAL_TXID, None, None, 150, "u1mined");
            insert_send(&conn, SYNCED_TXID, None, None, 160, "u1pending");
            conn.execute(
                "UPDATE transactions SET mined_height = NULL WHERE txid = ?1",
                [SYNCED_TXID.as_slice()],
            )
            .unwrap();
            let mut memo = vec![0u8; 512];
            memo[..2].copy_from_slice(b"hi");
            conn.execute("UPDATE sent_notes SET memo = ?1", [memo])
                .unwrap();
        }

        let pending = get_security_diagnostic_unmined_sends(&path, &uuid).unwrap();
        assert!(!pending.has_more);
        assert_eq!(pending.sends.len(), 1);
        assert_eq!(pending.sends[0].txid_hex, hex::encode(SYNCED_TXID));
        assert!(pending.sends[0].recipients[0].has_memo);
    }

    #[test]
    fn unmined_sends_report_when_older_ones_are_left_out() {
        let (_dir, path, uuid) = wallet();
        let conn = rusqlite::Connection::open(&path).unwrap();
        insert_send(&conn, LOCAL_TXID, None, None, 150, "u1older");
        insert_send(&conn, SYNCED_TXID, None, None, 160, "u1newer");
        conn.execute("UPDATE transactions SET mined_height = NULL", [])
            .unwrap();
        let account = uuid::Uuid::parse_str(&uuid).unwrap();

        let page = read_security_diagnostics(&conn, account.as_bytes(), None, true, 1).unwrap();
        assert_eq!(page.sends.len(), 1);
        assert!(page.has_more);
    }

    #[test]
    fn empty_memos_do_not_count() {
        let mut empty = vec![0u8; 512];
        empty[0] = 0xF6;
        assert!(!memo_present(Some(&empty)));
        assert!(!memo_present(None));
        let mut text = vec![0u8; 512];
        text[0] = b'a';
        assert!(memo_present(Some(&text)));
    }

    #[test]
    fn change_outputs_are_never_read() {
        let (_dir, path, uuid) = wallet();
        {
            let conn = rusqlite::Connection::open(&path).unwrap();
            insert_send(&conn, LOCAL_TXID, None, None, 150, "u1payee");
            conn.execute(
                "INSERT INTO sent_notes (transaction_id, output_pool, output_index, from_account_id,
                                         to_address, to_account_id, value)
                 VALUES ((SELECT id_tx FROM transactions WHERE txid = ?1), 3, 1,
                         (SELECT MIN(id) FROM accounts), NULL, (SELECT MIN(id) FROM accounts),
                         1000000)",
                [LOCAL_TXID.as_slice()],
            )
            .unwrap();
        }
        let report = get_security_diagnostics(&path, &uuid, None).unwrap();
        assert_eq!(report.sends.len(), 1);
        let values: Vec<u64> = report.sends[0]
            .recipients
            .iter()
            .map(|r| r.value_zatoshi)
            .collect();
        assert_eq!(values, vec![12345]);
    }

    #[test]
    fn self_transfers_are_not_listed() {
        let (_dir, path, uuid) = wallet();
        {
            let conn = rusqlite::Connection::open(&path).unwrap();
            insert_send(&conn, LOCAL_TXID, None, None, 150, "u1self");
            conn.execute(
                "UPDATE sent_notes SET to_account_id = (SELECT MIN(id) FROM accounts)",
                [],
            )
            .unwrap();
        }
        let report = get_security_diagnostics(&path, &uuid, None).unwrap();
        assert!(report.sends.is_empty());
    }

    #[test]
    fn other_accounts_sends_are_excluded() {
        let (_dir, path, _uuid) = wallet();
        {
            let conn = rusqlite::Connection::open(&path).unwrap();
            insert_send(&conn, LOCAL_TXID, None, None, 150, "u1x");
        }
        let other = uuid::Uuid::new_v4().to_string();
        let report = get_security_diagnostics(&path, &other, None).unwrap();
        assert!(report.sends.is_empty());
    }
}
