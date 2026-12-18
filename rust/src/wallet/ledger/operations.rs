use std::{
    collections::HashSet,
    sync::{Mutex, OnceLock},
    time::{SystemTime, UNIX_EPOCH},
};

use rusqlite::{params, OptionalExtension};

use crate::wallet::failure::{FailureCode, WalletFailure};
use crate::wallet::sync::broadcast_notice::{self, BroadcastNotice};
use crate::wallet::sync::proposal_locks;

use crate::wallet::{
    db::{open_wallet_raw_conn_with_timeout, with_wallet_db_write_lock, WALLET_DB_BUSY_TIMEOUT},
    network::WalletNetwork,
};

const TABLE: &str = "vizor_ledger_signed_operations";
const PCZT_BATCH_MAGIC: &[u8; 4] = b"VLB1";
const STATE_SIGNED_PENDING_BROADCAST: &str = "signed_pending_broadcast";
const STATE_RESULT_PENDING_ACK: &str = "result_pending_ack";
static ACTIVE_BROADCASTS: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct SignedOperationMetadata {
    pub operation_id: String,
    pub account_uuid: String,
    pub kind: String,
    pub external_ref: Option<String>,
    pub expiry_height: Option<u32>,
    pub shielded_zatoshi: Option<u64>,
    pub state: String,
    pub txid: Option<String>,
    pub status: Option<String>,
    pub message: Option<String>,
    /// `message` as notices; empty for rows that earlier builds wrote and for
    /// retryable errors, whose `message` is shown as it is.
    pub notices: Vec<BroadcastNotice>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct BroadcastResult {
    pub operation_id: String,
    pub txid: String,
    pub status: String,
    pub message: Option<String>,
    pub notices: Vec<BroadcastNotice>,
    pub requires_ack: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum OperationKind {
    Send,
    SwapDeposit,
    PayDeposit,
    GiftCard,
    Shield,
}

impl OperationKind {
    fn parse(value: &str) -> Result<Self, String> {
        match value {
            "send" => Ok(Self::Send),
            "swap_deposit" => Ok(Self::SwapDeposit),
            "pay_deposit" => Ok(Self::PayDeposit),
            "gift_card" => Ok(Self::GiftCard),
            "shield" => Ok(Self::Shield),
            _ => Err(
                "Ledger operation kind must be send, swap_deposit, pay_deposit, gift_card, or shield".into(),
            ),
        }
    }

    fn requires_ack(self) -> bool {
        matches!(self, Self::SwapDeposit | Self::PayDeposit | Self::GiftCard)
    }
}

struct StoredOperation {
    kind: OperationKind,
    proof_pczts: Vec<Vec<u8>>,
    signature_pczts: Vec<Vec<u8>>,
}

struct BroadcastGuard {
    key: String,
}

impl BroadcastGuard {
    fn acquire(db_path: &str, network: WalletNetwork, operation_id: &str) -> Result<Self, String> {
        let key = format!("{db_path}\0{}\0{operation_id}", network_name(network));
        let mut active = ACTIVE_BROADCASTS
            .get_or_init(|| Mutex::new(HashSet::new()))
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if !active.insert(key.clone()) {
            return Err(format!(
                "Ledger operation {operation_id} is already being broadcast"
            ));
        }
        Ok(Self { key })
    }
}

impl Drop for BroadcastGuard {
    fn drop(&mut self) {
        ACTIVE_BROADCASTS
            .get_or_init(|| Mutex::new(HashSet::new()))
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&self.key);
    }
}

pub(crate) fn checkpoint(
    db_path: &str,
    network: WalletNetwork,
    operation_id: &str,
    account_uuid: &str,
    kind: &str,
    external_ref: Option<&str>,
    proof_pczt: &[u8],
    signature_pczt: &[u8],
) -> Result<SignedOperationMetadata, WalletFailure> {
    checkpoint_batch(
        db_path,
        network,
        operation_id,
        account_uuid,
        kind,
        external_ref,
        &[proof_pczt.to_vec()],
        &[signature_pczt.to_vec()],
    )
}

pub(crate) fn checkpoint_batch(
    db_path: &str,
    network: WalletNetwork,
    operation_id: &str,
    account_uuid: &str,
    kind: &str,
    external_ref: Option<&str>,
    proof_pczts: &[Vec<u8>],
    signature_pczts: &[Vec<u8>],
) -> Result<SignedOperationMetadata, WalletFailure> {
    validate_identifier("operation ID", operation_id)?;
    validate_identifier("account UUID", account_uuid)?;
    let operation_kind = OperationKind::parse(kind)?;
    validate_external_ref(operation_kind, external_ref)?;
    let expiry_height = validated_expiry_height(proof_pczts, signature_pczts)?;
    crate::wallet::sync::validate_signed_pczts(proof_pczts, signature_pczts, None, None)
        .map_err(|error| format!("Validate Ledger signed checkpoint: {error}"))?;
    let proof_pczt = encode_pczt_batch(proof_pczts)?;
    let signature_pczt = encode_pczt_batch(signature_pczts)?;
    let now = now_ms()?;
    let network = network_name(network);

    with_wallet_db_write_lock("ledger.operations.checkpoint", || {
        proposal_locks::require_active_session()?;
        let mut connection = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&connection)?;
        proposal_locks::ensure_schema(&connection)?;
        let conn = connection
            .transaction()
            .map_err(|e| format!("Begin signed checkpoint: {e}"))?;
        let inserted = conn
            .execute(
                &format!(
                    "INSERT INTO {TABLE} (
                    network, operation_id, account_uuid, kind, external_ref,
                    proof_pczt, signature_pczt, expiry_height, state,
                    txid, status, message, created_at_ms, updated_at_ms
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, NULL, NULL, NULL, ?10, ?10)
                 ON CONFLICT(network, operation_id) DO NOTHING"
                ),
                params![
                    network,
                    operation_id,
                    account_uuid,
                    kind,
                    external_ref,
                    &proof_pczt,
                    &signature_pczt,
                    expiry_height.map(i64::from),
                    STATE_SIGNED_PENDING_BROADCAST,
                    now,
                ],
            )
            .map_err(|error| format!("Checkpoint Ledger signed operation: {error}"))?;
        if inserted == 0 {
            let exact_match: bool = conn
                .query_row(
                    &format!(
                        "SELECT EXISTS(
                            SELECT 1 FROM {TABLE}
                            WHERE network = ?1 AND operation_id = ?2
                              AND account_uuid = ?3 AND kind = ?4
                              AND external_ref IS ?5
                              AND proof_pczt = ?6 AND signature_pczt = ?7
                              AND expiry_height IS ?8
                        )"
                    ),
                    params![
                        network,
                        operation_id,
                        account_uuid,
                        kind,
                        external_ref,
                        &proof_pczt,
                        &signature_pczt,
                        expiry_height.map(i64::from),
                    ],
                    |row| row.get(0),
                )
                .map_err(|e| format!("Verify repeated Ledger checkpoint: {e}"))?;
            // Another signed transaction already holds this operation ID.
            // Saving these signatures again can never succeed, so the caller
            // must stop offering retries rather than loop on the same refusal.
            if !exact_match {
                return Err(WalletFailure::coded(
                    FailureCode::LedgerOperationTerminal,
                    format!(
                        "Ledger operation {operation_id} is already checkpointed with different data"
                    ),
                ));
            }
        }
        if inserted != 0 {
            let mut owners = HashSet::new();
            for pczt in proof_pczts {
                if let Some(owner) = proposal_locks::pczt_owner(pczt)? {
                    if owners.insert(owner) {
                        proposal_locks::checkpoint_owner(&conn, owner, operation_id)?;
                    }
                }
            }
        }
        let metadata = load_metadata(&conn, network, operation_id)?.ok_or_else(|| {
            format!("Ledger operation {operation_id} was not found after checkpointing")
        })?;
        conn.commit()
            .map_err(|e| format!("Commit signed checkpoint: {e}"))?;
        Ok(metadata)
    })
}

/// Upgrade ownerless shielding checkpoints before the first balance snapshot.
/// Wallet locks and outbox attribution share a transaction; no signed bytes change.
pub(crate) fn recover_shield_reservations(
    db_path: &str,
    network: WalletNetwork,
) -> Result<(), String> {
    use voting_crypto_deps::rand::rngs::OsRng;
    use zcash_client_backend::{
        data_api::OutputLockStore,
        wallet::{LockOwner, OutputRef},
    };
    use zcash_client_sqlite::util::SystemClock;
    use zcash_client_sqlite::{SqlTransaction, WalletDb};
    use zcash_primitives::transaction::TxId;
    use zcash_protocol::{consensus::BlockHeight, PoolType};
    with_wallet_db_write_lock("ledger.recover_shield_reservations", || {
        let mut conn = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&conn)?;
        proposal_locks::ensure_schema(&conn)?;
        let tx = conn.transaction().map_err(|e| e.to_string())?;
        let rows = {
            let mut stmt = tx.prepare(&format!("SELECT operation_id, proof_pczt, expiry_height FROM {TABLE} op
                WHERE network = ?1 AND kind = 'shield'
                AND (state = 'signed_pending_broadcast' OR
                    (state = 'result_pending_ack' AND status NOT IN ('broadcasted', 'expired')))
                AND NOT EXISTS (SELECT 1 FROM vizor_send_proposal_locks l WHERE l.operation_id = op.operation_id)"))
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map([network_name(network)], |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, Vec<u8>>(1)?,
                        row.get::<_, Option<u32>>(2)?,
                    ))
                })
                .map_err(|e| e.to_string())?;
            rows.collect::<rusqlite::Result<Vec<_>>>()
                .map_err(|e| e.to_string())?
        };
        for (operation_id, bytes, expiry) in rows {
            let mut inputs = std::collections::BTreeSet::new();
            let mut owner = None;
            for bytes in decode_pczt_batch(&bytes)? {
                if let Some(bound) = proposal_locks::pczt_owner(&bytes)? {
                    if owner.is_some_and(|old| old != bound) {
                        return Err("Shield checkpoint has different reservation owners".into());
                    }
                    owner = Some(bound);
                }
                let pczt = pczt::Pczt::parse(&bytes)
                    .map_err(|e| format!("Recover shield checkpoint: {e:?}"))?;
                for input in pczt.transparent().inputs() {
                    inputs.insert(OutputRef::new(
                        TxId::from_bytes(*input.prevout_txid()),
                        PoolType::TRANSPARENT,
                        *input.prevout_index(),
                    ));
                }
            }
            let inputs = inputs.into_iter().collect::<Vec<_>>();
            if inputs.is_empty() {
                return Err("Shield checkpoint has no transparent inputs".into());
            }
            let owner = owner.unwrap_or_else(|| LockOwner::random(&mut OsRng));
            let expiry = BlockHeight::from_u32(expiry.filter(|h| *h > 0).unwrap_or(u32::MAX));
            {
                let mut rng = OsRng;
                let clock = SystemClock;
                let mut db =
                    WalletDb::from_connection(SqlTransaction::new(&tx), &network, &clock, &mut rng);
                db.lock_outputs(&inputs, owner, expiry)
                    .map_err(|e| format!("Restore shield checkpoint inputs: {e:?}"))?;
            }
            proposal_locks::restore_signed_owner(&tx, owner, &inputs, expiry, &operation_id)?;
        }
        tx.commit()
            .map_err(|e| format!("Commit shield reservation recovery: {e}"))
    })
}

pub(crate) fn list(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: Option<&str>,
) -> Result<Vec<SignedOperationMetadata>, String> {
    if let Some(account_uuid) = account_uuid {
        validate_identifier("account UUID", account_uuid)?;
    }
    let network = network_name(network);
    with_wallet_db_write_lock("ledger.operations.list", || {
        let conn = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&conn)?;
        let sql = format!(
            "SELECT operation_id, account_uuid, kind, external_ref, expiry_height,
                    state, txid, status, message, created_at_ms, updated_at_ms,
                    CASE WHEN kind = 'shield' THEN proof_pczt END, notices
             FROM {TABLE}
             WHERE network = ?1 AND (?2 IS NULL OR account_uuid = ?2)
             ORDER BY created_at_ms, operation_id"
        );
        let mut statement = conn
            .prepare(&sql)
            .map_err(|e| format!("Prepare Ledger operation list: {e}"))?;
        let rows = statement
            .query_map(params![network, account_uuid], metadata_from_row)
            .map_err(|e| format!("Query Ledger operations: {e}"))?;
        rows.collect::<rusqlite::Result<Vec<_>>>()
            .map_err(|e| format!("Read Ledger operation metadata: {e}"))
    })
}

pub(crate) async fn broadcast(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    operation_id: &str,
    spend_params_path: Option<&str>,
    output_params_path: Option<&str>,
) -> Result<BroadcastResult, WalletFailure> {
    validate_identifier("operation ID", operation_id)?;
    let _broadcast_guard = BroadcastGuard::acquire(db_path, network, operation_id)?;
    let stored = load_for_broadcast(db_path, network, operation_id)?;
    let result = crate::wallet::sync::store_and_broadcast_signed_pczts(
        db_path,
        lightwalletd_url,
        network,
        &stored.proof_pczts,
        &stored.signature_pczts,
        spend_params_path,
        output_params_path,
    )
    .await;

    let outcome = match result {
        // A changed branch can return. Keep the signed checkpoint retryable
        // until submission, just as when storage could not keep both TEX rounds.
        Ok(result)
            if result.status
                == crate::wallet::sync::StoreAndBroadcastPcztsResult::PENDING_BROADCAST
                || (result.total_count == 2
                    && result.status == "broadcast_unknown"
                    && result_reports_storage_failure(
                        result.message.as_deref(),
                        &result.notices,
                    )) =>
        {
            if stored.kind.requires_ack() {
                // Deposit callers need a durable result before saving metadata.
                Err(WalletFailure::coded(
                    FailureCode::RetryAfterRecovery,
                    result.message.unwrap_or_default(),
                ))
            } else if result.status
                == crate::wallet::sync::StoreAndBroadcastPcztsResult::PENDING_BROADCAST
            {
                // Keep the signed operation retryable, but record its txids
                // so recovery can finish an open receipt on a final refusal.
                apply_broadcast_outcome(
                    db_path,
                    network,
                    operation_id,
                    stored.kind,
                    &result.txids,
                    &result.status,
                    result.message.as_deref(),
                    &result.notices,
                )
                .map_err(WalletFailure::from)
            } else {
                Ok(BroadcastResult {
                    operation_id: operation_id.to_string(),
                    txid: result.txids,
                    status: result.status,
                    message: result.message,
                    notices: result.notices,
                    requires_ack: false,
                })
            }
        }
        Ok(result) => apply_broadcast_outcome(
            db_path,
            network,
            operation_id,
            stored.kind,
            &result.txids,
            &result.status,
            result.message.as_deref(),
            &result.notices,
        )
        .map_err(WalletFailure::from),
        Err(error) => {
            if record_broadcast_failure(db_path, network, operation_id, &error)? {
                Err(WalletFailure::coded(
                    FailureCode::LedgerOperationTerminal,
                    format!("Ledger signed operation cannot be retried: {error}"),
                ))
            } else {
                Err(error)
            }
        }
    };
    // The terminal transition is durable already; failure here is safe to retry
    // on startup and must not turn a successful broadcast into a send failure.
    if let Err(error) = proposal_locks::recover_before_balance(db_path, network) {
        log::warn!("Ledger reservation cleanup pending: {error}");
    }
    outcome
}

pub(crate) fn delete_for_account_with_tx(
    tx: &rusqlite::Transaction<'_>,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<usize, String> {
    let table_exists: bool = tx
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1)",
            [TABLE],
            |row| row.get(0),
        )
        .map_err(|error| format!("Check Ledger signed-operation outbox: {error}"))?;
    if !table_exists {
        return Ok(0);
    }

    tx.execute(
        &format!("DELETE FROM {TABLE} WHERE network = ?1 AND account_uuid = ?2"),
        params![network_name(network), account_uuid],
    )
    .map_err(|error| format!("Delete Ledger signed operations for account: {error}"))
}

pub(crate) fn acknowledge(
    db_path: &str,
    network: WalletNetwork,
    operation_id: &str,
) -> Result<(), String> {
    validate_identifier("operation ID", operation_id)?;
    let release = with_wallet_db_write_lock("ledger.operations.acknowledge", || {
        let mut connection = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&connection)?;
        proposal_locks::ensure_schema(&connection)?;
        let conn = connection.transaction().map_err(|e| e.to_string())?;
        let (status, message, notices): (Option<String>, Option<String>, Option<String>) = conn
            .query_row(
                &format!(
                    "DELETE FROM {TABLE}
                     WHERE network = ?1 AND operation_id = ?2 AND state = ?3
                     RETURNING status, message, notices"
                ),
                params![
                    network_name(network),
                    operation_id,
                    STATE_RESULT_PENDING_ACK
                ],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .optional()
            .map_err(|e| format!("Acknowledge Ledger operation: {e}"))?
            .ok_or_else(|| {
                format!(
                "Ledger operation {operation_id} has no broadcast result awaiting acknowledgment"
            )
            })?;
        // Partial results may still report failed wallet storage. Caller metadata
        // alone cannot protect inputs while sync recovers an unrecorded spend.
        // store_and_broadcast_pczts_inner reports it when both wallet-storage
        // paths fail, regardless of the broadcast count. Rows from earlier
        // builds have only the English message.
        let storage_failed = result_reports_storage_failure(
            message.as_deref(),
            &broadcast_notice::notices_from_json(notices.as_deref()),
        );
        let release = status.as_deref() == Some("partial_broadcast") && !storage_failed;
        if release {
            proposal_locks::release_operation(&conn, operation_id)?;
        }
        conn.commit()
            .map_err(|e| format!("Commit Ledger acknowledgment: {e}"))?;
        Ok::<_, String>(release)
    })?;
    if release {
        // A durable release remains recoverable if wallet cleanup fails.
        if let Err(error) = proposal_locks::recover_before_balance(db_path, network) {
            log::warn!("Ledger reservation cleanup pending after acknowledgment: {error}");
        }
    }
    Ok(())
}

fn load_for_broadcast(
    db_path: &str,
    network: WalletNetwork,
    operation_id: &str,
) -> Result<StoredOperation, String> {
    let network = network_name(network);
    with_wallet_db_write_lock("ledger.operations.load_for_broadcast", || {
        let conn = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&conn)?;
        conn.query_row(
            &format!(
                "SELECT kind, proof_pczt, signature_pczt
                 FROM {TABLE}
                 WHERE network = ?1 AND operation_id = ?2 AND state = ?3"
            ),
            params![network, operation_id, STATE_SIGNED_PENDING_BROADCAST],
            |row| {
                let kind: String = row.get(0)?;
                let proof_pczt: Vec<u8> = row.get(1)?;
                let signature_pczt: Vec<u8> = row.get(2)?;
                Ok((kind, proof_pczt, signature_pczt))
            },
        )
        .optional()
        .map_err(|e| format!("Load Ledger operation for broadcast: {e}"))?
        .ok_or_else(|| {
            format!("Ledger operation {operation_id} is not pending broadcast on {network}")
        })
        .and_then(|(kind, proof_pczt, signature_pczt)| {
            Ok(StoredOperation {
                kind: OperationKind::parse(&kind)?,
                proof_pczts: decode_pczt_batch(&proof_pczt)?,
                signature_pczts: decode_pczt_batch(&signature_pczt)?,
            })
        })
    })
}

/// Whether a stored result says wallet storage failed after the broadcast.
/// Rows from earlier builds have only the English message.
fn result_reports_storage_failure(message: Option<&str>, notices: &[BroadcastNotice]) -> bool {
    if notices.is_empty() {
        return message.is_some_and(|message| message.contains("local storage failed"));
    }
    notices
        .iter()
        .any(|notice| notice.kind == broadcast_notice::kind::STORAGE_FAILED)
}

fn apply_broadcast_outcome(
    db_path: &str,
    network: WalletNetwork,
    operation_id: &str,
    kind: OperationKind,
    txid: &str,
    status: &str,
    message: Option<&str>,
    notices: &[BroadcastNotice],
) -> Result<BroadcastResult, String> {
    let clean_terminal = status == "broadcasted" && !kind.requires_ack();
    let pending = status == crate::wallet::sync::StoreAndBroadcastPcztsResult::PENDING_BROADCAST;
    let notices_json = broadcast_notice::notices_to_json(notices)?;
    let network = network_name(network);
    let now = now_ms()?;
    with_wallet_db_write_lock("ledger.operations.record_broadcast", || {
        let mut connection = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&connection)?;
        proposal_locks::ensure_schema(&connection)?;
        let conn = connection.transaction().map_err(|e| e.to_string())?;
        let changed = if clean_terminal {
            conn.execute(
                &format!("DELETE FROM {TABLE} WHERE network = ?1 AND operation_id = ?2"),
                params![network, operation_id],
            )
            .map_err(|e| format!("Complete Ledger operation: {e}"))?
        } else {
            conn.execute(
                &format!(
                    "UPDATE {TABLE}
                     SET state = ?3, txid = ?4, status = ?5, message = ?6, updated_at_ms = ?7,
                         notices = ?9
                     WHERE network = ?1 AND operation_id = ?2 AND state = ?8"
                ),
                params![
                    network,
                    operation_id,
                    if pending {
                        STATE_SIGNED_PENDING_BROADCAST
                    } else {
                        STATE_RESULT_PENDING_ACK
                    },
                    txid,
                    status,
                    message,
                    now,
                    STATE_SIGNED_PENDING_BROADCAST,
                    notices_json,
                ],
            )
            .map_err(|e| format!("Record Ledger broadcast result: {e}"))?
        };
        if changed != 1 {
            return Err(format!(
                "Ledger operation {operation_id} changed while its broadcast result was recorded"
            ));
        }
        if status == "broadcasted" || status == "expired" {
            proposal_locks::release_operation(&conn, operation_id)?;
        }
        conn.commit()
            .map_err(|e| format!("Commit Ledger result: {e}"))?;
        Ok(BroadcastResult {
            operation_id: operation_id.to_string(),
            txid: txid.to_string(),
            status: status.to_string(),
            message: message.map(str::to_string),
            notices: notices.to_vec(),
            requires_ack: !clean_terminal && !pending,
        })
    })
}

fn record_broadcast_failure(
    db_path: &str,
    network: WalletNetwork,
    operation_id: &str,
    failure: &WalletFailure,
) -> Result<bool, String> {
    let message = failure.message.as_str();
    let network = network_name(network);
    let now = now_ms()?;
    with_wallet_db_write_lock("ledger.operations.record_failure", || {
        let mut connection = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&connection)?;
        proposal_locks::ensure_schema(&connection)?;
        let conn = connection.transaction().map_err(|e| e.to_string())?;
        if is_terminal_broadcast_failure(failure) {
            conn.execute(
                &format!(
                    "DELETE FROM {TABLE}
                     WHERE network = ?1 AND operation_id = ?2 AND state = ?3"
                ),
                params![network, operation_id, STATE_SIGNED_PENDING_BROADCAST],
            )
            .map_err(|e| format!("Discard terminal Ledger operation: {e}"))?;
            proposal_locks::release_operation(&conn, operation_id)?;
            conn.commit()
                .map_err(|e| format!("Commit rejected Ledger operation: {e}"))?;
            return Ok(true);
        }
        conn.execute(
            &format!(
                "UPDATE {TABLE}
                 SET status = 'retryable_error', message = ?3, notices = NULL,
                     updated_at_ms = ?4
                 WHERE network = ?1 AND operation_id = ?2 AND state = ?5"
            ),
            params![
                network,
                operation_id,
                message,
                now,
                STATE_SIGNED_PENDING_BROADCAST
            ],
        )
        .map_err(|e| format!("Record Ledger broadcast failure: {e}"))?;
        conn.commit().map_err(|e| e.to_string())?;
        Ok(false)
    })
}

fn is_terminal_broadcast_failure(failure: &WalletFailure) -> bool {
    if failure.code == Some(FailureCode::AuthorityRefused) {
        return true;
    }
    let normalized = failure.message.to_ascii_lowercase();
    normalized.contains("expired before broadcast") || normalized.contains("broadcast rejected")
}

fn validated_expiry_height(
    proof_pczts: &[Vec<u8>],
    signature_pczts: &[Vec<u8>],
) -> Result<Option<u32>, String> {
    if proof_pczts.is_empty() || proof_pczts.len() != signature_pczts.len() {
        return Err("Invalid Ledger signed PCZT round count".to_string());
    }
    let mut expiry_height = None;
    for (index, (proof_pczt, signature_pczt)) in proof_pczts.iter().zip(signature_pczts).enumerate()
    {
        let proof = pczt::Pczt::parse(proof_pczt).map_err(|e| {
            format!(
                "Parse proof PCZT round {} for Ledger checkpoint: {e:?}",
                index + 1
            )
        })?;
        let signature = pczt::Pczt::parse(signature_pczt).map_err(|e| {
            format!(
                "Parse signature PCZT round {} for Ledger checkpoint: {e:?}",
                index + 1
            )
        })?;
        let proof_expiry = *proof.global().expiry_height();
        let signature_expiry = *signature.global().expiry_height();
        if proof_expiry != signature_expiry {
            return Err(format!(
                "Ledger PCZT expiry mismatch in round {}: proof height {proof_expiry}, signature height {signature_expiry}",
                index + 1
            ));
        }
        if let Some(expected) = expiry_height {
            if proof_expiry != expected {
                return Err(format!(
                    "Ledger PCZT batch expiry mismatch: round 1 height {expected}, round {} height {proof_expiry}",
                    index + 1
                ));
            }
        } else {
            expiry_height = Some(proof_expiry);
        }
    }
    Ok(expiry_height.filter(|height| *height != 0))
}

fn encode_pczt_batch(pczts: &[Vec<u8>]) -> Result<Vec<u8>, String> {
    let count = u32::try_from(pczts.len()).map_err(|_| "Ledger PCZT batch is too large")?;
    let mut encoded = Vec::new();
    encoded.extend_from_slice(PCZT_BATCH_MAGIC);
    encoded.extend_from_slice(&count.to_le_bytes());
    for pczt in pczts {
        let len = u32::try_from(pczt.len()).map_err(|_| "Ledger PCZT is too large")?;
        encoded.extend_from_slice(&len.to_le_bytes());
        encoded.extend_from_slice(pczt);
    }
    Ok(encoded)
}

fn decode_pczt_batch(encoded: &[u8]) -> Result<Vec<Vec<u8>>, String> {
    if encoded.get(..4) != Some(PCZT_BATCH_MAGIC.as_slice()) {
        return Err("Ledger signed-operation batch has an invalid format".to_string());
    }
    let mut offset = 4;
    let count = read_batch_u32(encoded, &mut offset)? as usize;
    if count == 0 {
        return Err("Ledger signed-operation batch is empty".to_string());
    }
    if count > encoded.len().saturating_sub(offset) / 4 {
        return Err("Ledger signed-operation batch has an invalid round count".to_string());
    }
    let mut pczts = Vec::with_capacity(count);
    for _ in 0..count {
        let len = read_batch_u32(encoded, &mut offset)? as usize;
        let end = offset
            .checked_add(len)
            .filter(|end| *end <= encoded.len())
            .ok_or("Ledger signed-operation batch is truncated")?;
        pczts.push(encoded[offset..end].to_vec());
        offset = end;
    }
    if offset != encoded.len() {
        return Err("Ledger signed-operation batch has trailing data".to_string());
    }
    Ok(pczts)
}

fn read_batch_u32(encoded: &[u8], offset: &mut usize) -> Result<u32, String> {
    let end = offset
        .checked_add(4)
        .filter(|end| *end <= encoded.len())
        .ok_or("Ledger signed-operation batch is truncated")?;
    let value = u32::from_le_bytes(encoded[*offset..end].try_into().expect("four bytes"));
    *offset = end;
    Ok(value)
}

fn create_table_sql(table: &str) -> String {
    format!(
        "CREATE TABLE IF NOT EXISTS {table} (
            network TEXT NOT NULL,
            operation_id TEXT NOT NULL,
            account_uuid TEXT NOT NULL,
            kind TEXT NOT NULL CHECK(kind IN ('send', 'swap_deposit', 'pay_deposit', 'shield', 'gift_card')),
            external_ref TEXT,
            proof_pczt BLOB NOT NULL,
            signature_pczt BLOB NOT NULL,
            expiry_height INTEGER,
            state TEXT NOT NULL CHECK(state IN ('signed_pending_broadcast', 'result_pending_ack')),
            txid TEXT,
            status TEXT,
            message TEXT,
            created_at_ms INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            PRIMARY KEY (network, operation_id)
        );"
    )
}

fn ensure_table(conn: &rusqlite::Connection) -> Result<(), String> {
    conn.execute_batch(&create_table_sql(TABLE))
        .map_err(|e| format!("Initialize Ledger signed-operation outbox: {e}"))?;
    let schema: String = conn
        .query_row(
            "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?1",
            [TABLE],
            |row| row.get(0),
        )
        .map_err(|e| format!("Read Ledger outbox schema: {e}"))?;
    if !schema.contains("'gift_card'") {
        // SQLite cannot extend a CHECK constraint in place. Preserve every
        // pending signed payload and result while widening the kind enum.
        let tx = conn
            .unchecked_transaction()
            .map_err(|e| format!("Begin Ledger outbox migration: {e}"))?;
        tx.execute_batch(&format!(
            "{} INSERT INTO vizor_ledger_operations_upgrade SELECT * FROM {TABLE};
             DROP TABLE {TABLE};
             ALTER TABLE vizor_ledger_operations_upgrade RENAME TO {TABLE};",
            create_table_sql("vizor_ledger_operations_upgrade"),
        ))
        .map_err(|e| format!("Migrate Ledger outbox kinds: {e}"))?;
        tx.commit()
            .map_err(|e| format!("Commit Ledger outbox migration: {e}"))?;
    }
    // Added after release; earlier builds ignore it and read `message`.
    let has_notices: bool = conn
        .query_row(
            &format!(
                "SELECT COUNT(*) > 0 FROM pragma_table_info('{TABLE}') WHERE name = 'notices'"
            ),
            [],
            |row| row.get(0),
        )
        .map_err(|e| format!("Read Ledger outbox columns: {e}"))?;
    if !has_notices {
        conn.execute_batch(&format!("ALTER TABLE {TABLE} ADD COLUMN notices TEXT;"))
            .map_err(|e| format!("Add Ledger outbox notices: {e}"))?;
    }
    conn.execute_batch(&format!(
        "CREATE INDEX IF NOT EXISTS vizor_ledger_signed_operations_account
         ON {TABLE}(network, account_uuid, created_at_ms);"
    ))
    .map_err(|e| format!("Index Ledger signed-operation outbox: {e}"))
}

fn load_metadata(
    conn: &rusqlite::Connection,
    network: &str,
    operation_id: &str,
) -> Result<Option<SignedOperationMetadata>, String> {
    conn.query_row(
        &format!(
            "SELECT operation_id, account_uuid, kind, external_ref, expiry_height,
                    state, txid, status, message, created_at_ms, updated_at_ms,
                    CASE WHEN kind = 'shield' THEN proof_pczt END, notices
             FROM {TABLE} WHERE network = ?1 AND operation_id = ?2"
        ),
        params![network, operation_id],
        metadata_from_row,
    )
    .optional()
    .map_err(|e| format!("Read Ledger operation metadata: {e}"))
}

fn metadata_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<SignedOperationMetadata> {
    let expiry_height: Option<i64> = row.get(4)?;
    // Reconstruct display metadata from the durable payload, including old
    // checkpoints. A malformed amount must not hide an operation from recovery.
    let proof_pczt: Option<Vec<u8>> = row.get(11)?;
    let shielded_zatoshi = proof_pczt
        .as_deref()
        .and_then(|bytes| checkpoint_shielded_zatoshi(bytes).ok());
    Ok(SignedOperationMetadata {
        operation_id: row.get(0)?,
        account_uuid: row.get(1)?,
        kind: row.get(2)?,
        external_ref: row.get(3)?,
        expiry_height: expiry_height.map(u32::try_from).transpose().map_err(|e| {
            rusqlite::Error::FromSqlConversionFailure(
                4,
                rusqlite::types::Type::Integer,
                Box::new(e),
            )
        })?,
        shielded_zatoshi,
        state: row.get(5)?,
        txid: row.get(6)?,
        status: row.get(7)?,
        message: row.get(8)?,
        notices: broadcast_notice::notices_from_json(row.get::<_, Option<String>>(12)?.as_deref()),
        created_at_ms: row.get(9)?,
        updated_at_ms: row.get(10)?,
    })
}

/// A shielding transaction moves transparent inputs into shielded pools. The
/// bundles' public value balances are spends minus outputs, so their negation
/// gives the shielded amount after fees, even when individual values are redacted.
fn checkpoint_shielded_zatoshi(encoded: &[u8]) -> Result<u64, String> {
    decode_pczt_batch(encoded)?
        .iter()
        .try_fold(0u64, |total, bytes| {
            let pczt = pczt::Pczt::parse(bytes)
                .map_err(|e| format!("Parse shielding checkpoint: {e:?}"))?;
            if pczt.transparent().inputs().is_empty()
                || !pczt.transparent().outputs().is_empty()
                || !pczt.sapling().spends().is_empty()
            {
                return Err("Checkpoint is not a transparent shielding transaction".into());
            }
            let amount = shielded_value_from_balances(
                *pczt.sapling().value_sum(),
                *pczt.orchard().value_sum(),
                *pczt.ironwood().value_sum(),
            )?;
            total
                .checked_add(amount)
                .ok_or_else(|| "Shielding checkpoint total overflow".into())
        })
}

fn shielded_value_from_balances(
    sapling: i128,
    orchard: (u64, bool),
    ironwood: (u64, bool),
) -> Result<u64, String> {
    let signed_value = |(magnitude, negative): (u64, bool)| {
        if negative {
            -i128::from(magnitude)
        } else {
            i128::from(magnitude)
        }
    };
    sapling
        .checked_add(signed_value(orchard))
        .and_then(|value| value.checked_add(signed_value(ironwood)))
        .and_then(i128::checked_neg)
        .and_then(|value| u64::try_from(value).ok())
        .filter(|value| *value > 0)
        .ok_or_else(|| "Shielding checkpoint has no valid positive shielded value".into())
}

fn validate_identifier(label: &str, value: &str) -> Result<(), String> {
    if value.trim().is_empty() {
        Err(format!("Ledger {label} must not be empty"))
    } else {
        Ok(())
    }
}

fn validate_external_ref(kind: OperationKind, external_ref: Option<&str>) -> Result<(), String> {
    match kind {
        OperationKind::SwapDeposit | OperationKind::PayDeposit | OperationKind::GiftCard => {
            if external_ref.is_some_and(|value| !value.trim().is_empty()) {
                Ok(())
            } else {
                Err("Ledger deposit and gift_card operations require an external reference".into())
            }
        }
        OperationKind::Send | OperationKind::Shield => {
            if external_ref.is_none() {
                Ok(())
            } else {
                Err("Ledger send and shield operations must not have an external reference".into())
            }
        }
    }
}

fn network_name(network: WalletNetwork) -> &'static str {
    match network {
        WalletNetwork::Main => "main",
        WalletNetwork::Test => "test",
        WalletNetwork::Regtest => "regtest",
    }
}

fn now_ms() -> Result<i64, String> {
    let millis = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|e| format!("Read clock for Ledger operation: {e}"))?
        .as_millis();
    i64::try_from(millis).map_err(|_| "Ledger operation timestamp exceeds SQLite range".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use pczt::roles::{
        creator::Creator, io_finalizer::IoFinalizer, signer::Signer, updater::Updater,
    };
    use transparent::{
        address::TransparentAddress,
        bundle::{OutPoint, TxOut},
    };
    use voting_crypto_deps::rand::rngs::OsRng;
    use zcash_primitives::transaction::{
        builder::{BuildConfig, Builder, BundlePadding, PcztResult},
        fees::zip317,
    };
    use zcash_protocol::{
        consensus::{BlockHeight, NetworkType, NetworkUpgrade, Parameters},
        value::Zatoshis,
    };

    #[derive(Clone, Copy, Debug)]
    struct TestNetwork;

    impl Parameters for TestNetwork {
        fn network_type(&self) -> NetworkType {
            NetworkType::Test
        }

        fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
            match nu {
                NetworkUpgrade::Nu6_3 | NetworkUpgrade::Nu7 | NetworkUpgrade::Nu8 => None,
                _ => Some(BlockHeight::from_u32(1)),
            }
        }
    }

    fn signed_pczt(target_height: u32) -> (Vec<u8>, Vec<u8>, u32) {
        let sk = secp256k1::SecretKey::from_secret_bytes([7; 32]).unwrap();
        signed_pczt_with_input(target_height, sk, OutPoint::new([1; 32], 0), 1_000_000)
    }

    pub(super) fn signed_pczt_with_input(
        target_height: u32,
        sk: secp256k1::SecretKey,
        prevout: OutPoint,
        value: u64,
    ) -> (Vec<u8>, Vec<u8>, u32) {
        signed_pczt_on_branch(target_height, sk, prevout, value, None)
    }

    pub(super) fn signed_pczt_on_branch(
        target_height: u32,
        sk: secp256k1::SecretKey,
        prevout: OutPoint,
        value: u64,
        branch: Option<zcash_primitives::transaction::TransactionBranch>,
    ) -> (Vec<u8>, Vec<u8>, u32) {
        let pubkey = sk.public_key();
        let pubkey_bytes = pubkey.serialize();
        let address = TransparentAddress::from_pubkey(&pubkey);

        let mut builder = Builder::new(
            TestNetwork,
            target_height.into(),
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: None,
                ironwood_anchor: None,
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        builder
            .add_transparent_p2pkh_input(
                pubkey,
                prevout,
                TxOut::new(Zatoshis::from_u64(value).unwrap(), address.script().into()),
            )
            .unwrap();
        builder
            .add_transparent_output(&address, Zatoshis::from_u64(value - 10_000).unwrap())
            .unwrap();
        let PcztResult { pczt_parts, .. } = builder
            .build_for_pczt(OsRng, &zip317::FeeRule::standard())
            .unwrap();
        let created = if let Some(branch) = branch {
            let mut parts = pczt_parts;
            parts.consensus_branch_id = branch.rules();
            Creator::build_from_parts_on_branch(parts, branch).unwrap()
        } else {
            Creator::build_from_parts(pczt_parts).unwrap()
        };
        let proof = IoFinalizer::new(created).finalize_io().unwrap();
        let derivation = transparent::pczt::Bip32Derivation::parse(
            [0x22; 32],
            vec![0x8000_002c, 0x8000_0001, 0x8000_0000, 0, 0],
        )
        .unwrap();
        let proof = Updater::new(proof)
            .update_transparent_with(|mut bundle| {
                bundle.update_input_with(0, |mut input| {
                    input.set_bip32_derivation(pubkey_bytes, derivation);
                    Ok(())
                })
            })
            .unwrap()
            .finish();
        let expiry_height = *proof.global().expiry_height();
        let proof_bytes = proof.serialize().unwrap();
        let parsed = super::super::parse_pczt(&proof_bytes).unwrap();
        let sighash = Signer::new(crate::wallet::sync::parse_payment_pczt(&proof_bytes).unwrap())
            .unwrap()
            .transparent_sighash(0)
            .unwrap();
        let signature = secp256k1::ecdsa::sign(secp256k1::Message::from_digest(sighash), &sk);
        let mut ledger_der = signature.serialize_der().to_vec();
        ledger_der[0] |= 1;
        let signature_bytes = super::super::apply_signatures(
            &proof_bytes,
            &parsed,
            &[super::super::TransparentInputSignature {
                signature: ledger_der,
                sighash_type: 1,
            }],
            &[],
        )
        .unwrap();
        (proof_bytes, signature_bytes, expiry_height)
    }

    fn checkpoint_test_operation(
        db_path: &str,
        operation_id: &str,
        kind: &str,
    ) -> SignedOperationMetadata {
        let (proof, signature, _) = signed_pczt(1_234_500);
        let external_ref =
            matches!(kind, "swap_deposit" | "pay_deposit" | "gift_card").then_some("external-1");
        checkpoint(
            db_path,
            WalletNetwork::Main,
            operation_id,
            "account-1",
            kind,
            external_ref,
            &proof,
            &signature,
        )
        .unwrap()
    }

    fn shielding_pczt(amount: u64) -> Vec<u8> {
        #[derive(Clone, Copy, Debug)]
        struct ShieldNetwork;
        impl Parameters for ShieldNetwork {
            fn network_type(&self) -> NetworkType {
                NetworkType::Test
            }
            fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
                let _ = nu;
                Some(BlockHeight::from_u32(1))
            }
        }
        let fvk = orchard::keys::FullViewingKey::from(
            &orchard::keys::SpendingKey::from_bytes([0x43; 32]).unwrap(),
        );
        let pubkey = secp256k1::SecretKey::from_secret_bytes([7; 32])
            .unwrap()
            .public_key();
        let address = TransparentAddress::from_pubkey(&pubkey);
        let mut builder = Builder::new(
            ShieldNetwork,
            100.into(),
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: None,
                ironwood_anchor: Some(orchard::Anchor::empty_tree()),
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        let recipient = fvk.address_at(0u32, orchard::keys::Scope::Internal);
        builder
            .add_ironwood_output::<zip317::FeeError>(
                None,
                recipient,
                Zatoshis::from_u64(amount).unwrap(),
                zcash_protocol::memo::MemoBytes::empty(),
            )
            .unwrap();
        let fee = 15_000;
        builder
            .add_transparent_p2pkh_input(
                pubkey,
                OutPoint::new([1; 32], 0),
                TxOut::new(
                    Zatoshis::from_u64(amount + fee).unwrap(),
                    address.script().into(),
                ),
            )
            .unwrap();
        let PcztResult { pczt_parts, .. } = builder
            .build_for_pczt(OsRng, &zip317::FeeRule::standard())
            .unwrap();
        Creator::build_from_parts(pczt_parts)
            .unwrap()
            .serialize()
            .unwrap()
    }

    #[test]
    fn recovers_shielded_amount_from_pczt_and_batch_without_fees() {
        let orchard = shielding_pczt(990_000);
        let ironwood = shielding_pczt(1_970_000);
        for (pczt, expected) in [(&orchard, 990_000), (&ironwood, 1_970_000)] {
            assert_eq!(
                checkpoint_shielded_zatoshi(&encode_pczt_batch(&[pczt.clone()]).unwrap()).unwrap(),
                expected
            );
        }
        assert_eq!(
            checkpoint_shielded_zatoshi(&encode_pczt_batch(&[orchard, ironwood]).unwrap()).unwrap(),
            2_960_000
        );
        assert!(checkpoint_shielded_zatoshi(b"invalid").is_err());
        assert!(
            checkpoint_shielded_zatoshi(&encode_pczt_batch(&[signed_pczt(100).0]).unwrap())
                .is_err()
        );
    }

    #[test]
    fn shielding_balances_cover_legacy_orchard_and_ironwood_and_reject_invalid_totals() {
        assert_eq!(
            shielded_value_from_balances(0, (990_000, true), (0, false)).unwrap(),
            990_000
        );
        assert_eq!(
            shielded_value_from_balances(0, (0, false), (1_970_000, true)).unwrap(),
            1_970_000
        );
        assert_eq!(
            shielded_value_from_balances(0, (990_000, true), (1_970_000, true)).unwrap(),
            2_960_000
        );
        assert!(shielded_value_from_balances(0, (0, false), (0, false)).is_err());
        assert!(shielded_value_from_balances(0, (1, false), (0, false)).is_err());
        assert!(shielded_value_from_balances(i128::MIN, (0, false), (0, false)).is_err());
        assert!(shielded_value_from_balances(0, (u64::MAX, true), (1, true)).is_err());
    }

    #[test]
    fn existing_shield_checkpoint_gets_amount_without_schema_change() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        checkpoint_test_operation(path, "old-shield", "shield");
        let conn = rusqlite::Connection::open(path).unwrap();
        let proof = encode_pczt_batch(&[shielding_pczt(990_000)]).unwrap();
        conn.execute(
            &format!("UPDATE {TABLE} SET proof_pczt = ?1 WHERE operation_id = 'old-shield'"),
            [&proof],
        )
        .unwrap();
        let recovered = list(path, WalletNetwork::Main, Some("account-1")).unwrap();
        assert_eq!(recovered[0].shielded_zatoshi, Some(990_000));
        // Unreadable display metadata does not suppress durable recovery work.
        conn.execute(
            &format!("UPDATE {TABLE} SET proof_pczt = x'00' WHERE operation_id = 'old-shield'"),
            [],
        )
        .unwrap();
        let recovered = list(path, WalletNetwork::Main, None).unwrap();
        assert_eq!(recovered.len(), 1);
        assert_eq!(recovered[0].shielded_zatoshi, None);
    }

    #[test]
    fn signed_checkpoint_atomically_owns_reservation_and_rejects_cancelled_pczt() {
        use zcash_client_backend::wallet::{LockOwner, OutputRef};
        use zcash_primitives::transaction::TxId;
        use zcash_protocol::PoolType;
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let owner = LockOwner::new([21; 32]);
        let (proof, signature, expiry) = signed_pczt(1_234_500);
        let proof = proposal_locks::bind_pczt(pczt::Pczt::parse(&proof).unwrap(), owner)
            .serialize()
            .unwrap();
        let output = OutputRef::new(TxId::from_bytes([1; 32]), PoolType::TRANSPARENT, 0);
        proposal_locks::persist(path, owner, &[output], BlockHeight::from_u32(expiry)).unwrap();
        checkpoint(
            path,
            WalletNetwork::Main,
            "bound-op",
            "account-1",
            "send",
            None,
            &proof,
            &signature,
        )
        .unwrap();
        let conn = rusqlite::Connection::open(path).unwrap();
        let state: (bool, String, String) = conn
            .query_row(
                "SELECT retain_until_expiry, phase, operation_id FROM vizor_send_proposal_locks",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .unwrap();
        assert_eq!(state, (true, "signed".into(), "bound-op".into()));
        // An idempotent retry does not try to acquire ownership again.
        checkpoint(
            path,
            WalletNetwork::Main,
            "bound-op",
            "account-1",
            "send",
            None,
            &proof,
            &signature,
        )
        .unwrap();
        // A different outbox ID cannot steal an already transferred reservation.
        assert!(checkpoint(
            path,
            WalletNetwork::Main,
            "other-op",
            "account-1",
            "send",
            None,
            &proof,
            &signature
        )
        .is_err());
        assert_eq!(list(path, WalletNetwork::Main, None).unwrap().len(), 1);
        proposal_locks::remove(path, owner).unwrap();
        assert!(checkpoint(
            path,
            WalletNetwork::Main,
            "cancelled-op",
            "account-1",
            "send",
            None,
            &proof,
            &signature
        )
        .is_err());
        assert_eq!(list(path, WalletNetwork::Main, None).unwrap().len(), 1);
    }

    #[test]
    fn checkpoint_roundtrip_lists_metadata_without_pczt_bytes() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let metadata = checkpoint_test_operation(file.path().to_str().unwrap(), "op-1", "send");
        assert_eq!(metadata.expiry_height, Some(signed_pczt(1_234_500).2));
        assert_eq!(metadata.state, STATE_SIGNED_PENDING_BROADCAST);

        let listed = list(
            file.path().to_str().unwrap(),
            WalletNetwork::Main,
            Some("account-1"),
        )
        .unwrap();
        assert_eq!(listed, vec![metadata]);

        let conn = rusqlite::Connection::open(file.path()).unwrap();
        let stored_lengths: (i64, i64) = conn
            .query_row(
                &format!(
                    "SELECT length(proof_pczt), length(signature_pczt) FROM {TABLE} WHERE operation_id = 'op-1'"
                ),
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap();
        assert!(stored_lengths.0 > 0 && stored_lengths.1 > 0);
    }

    #[test]
    fn pczt_batch_encoding_preserves_round_boundaries_and_rejects_corruption() {
        let batch = vec![vec![1, 2, 3], vec![4, 5], vec![6]];
        let encoded = encode_pczt_batch(&batch).unwrap();
        assert_eq!(decode_pczt_batch(&encoded).unwrap(), batch);

        let mut truncated = encoded.clone();
        truncated.pop();
        assert!(decode_pczt_batch(&truncated)
            .unwrap_err()
            .contains("truncated"));

        let mut trailing = encoded;
        trailing.push(0);
        assert!(decode_pczt_batch(&trailing)
            .unwrap_err()
            .contains("trailing data"));

        let mut oversized_count = PCZT_BATCH_MAGIC.to_vec();
        oversized_count.extend_from_slice(&u32::MAX.to_le_bytes());
        assert!(decode_pczt_batch(&oversized_count)
            .unwrap_err()
            .contains("invalid round count"));
    }

    #[test]
    fn checkpoint_rejects_mismatched_pczt_expiry() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let (proof, _, _) = signed_pczt(100);
        let (_, signature, _) = signed_pczt(101);
        let error = checkpoint(
            file.path().to_str().unwrap(),
            WalletNetwork::Main,
            "op-1",
            "account-1",
            "send",
            None,
            &proof,
            &signature,
        )
        .unwrap_err();
        assert!(error.message.contains("expiry mismatch"));
        assert_eq!(error.code, None);
    }

    #[test]
    fn checkpoint_is_idempotent_only_for_exactly_matching_data() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        let first = checkpoint_test_operation(db_path, "op-1", "send");
        let second = checkpoint_test_operation(db_path, "op-1", "send");
        assert_eq!(second, first);

        let (different_proof, different_signature, _) = signed_pczt(1_234_501);
        let error = checkpoint(
            db_path,
            WalletNetwork::Main,
            "op-1",
            "account-1",
            "send",
            None,
            &different_proof,
            &different_signature,
        )
        .unwrap_err();
        assert!(error.message.contains("different data"));
        assert_eq!(list(db_path, WalletNetwork::Main, None).unwrap().len(), 1);
    }

    #[test]
    fn checkpoint_conflict_with_different_data_is_terminal() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        let saved = checkpoint_test_operation(db_path, "op-1", "send");

        let (different_proof, different_signature, _) = signed_pczt(1_234_501);
        let conflict = || {
            checkpoint(
                db_path,
                WalletNetwork::Main,
                "op-1",
                "account-1",
                "send",
                None,
                &different_proof,
                &different_signature,
            )
            .unwrap_err()
        };
        // The app stops offering "Retry saving" on this code: a retry repeats
        // the same refusal and must leave the saved transaction untouched.
        assert_eq!(conflict().code, Some(FailureCode::LedgerOperationTerminal));
        assert_eq!(conflict().code, Some(FailureCode::LedgerOperationTerminal));
        assert_eq!(
            list(db_path, WalletNetwork::Main, None).unwrap(),
            vec![saved]
        );
    }

    #[test]
    fn operation_kind_enforces_external_reference_contract() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        let (proof, signature, _) = signed_pczt(100);
        assert!(checkpoint(
            db_path,
            WalletNetwork::Main,
            "swap",
            "account-1",
            "swap_deposit",
            None,
            &proof,
            &signature,
        )
        .unwrap_err()
        .message
        .contains("require an external reference"));
        assert!(checkpoint(
            db_path,
            WalletNetwork::Main,
            "send",
            "account-1",
            "send",
            Some("unexpected"),
            &proof,
            &signature,
        )
        .unwrap_err()
        .message
        .contains("must not have"));
    }

    #[test]
    fn checkpoint_rejects_a_signature_pczt_that_cannot_be_extracted() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let (proof, _, expiry_height) = signed_pczt(100);
        let signature = Creator::new(
            *pczt::Pczt::parse(&proof)
                .unwrap()
                .global()
                .consensus_branch_id(),
            expiry_height,
            133,
            None,
            None,
        )
        .unwrap()
        .build()
        .unwrap()
        .serialize()
        .unwrap();

        let error = checkpoint(
            file.path().to_str().unwrap(),
            WalletNetwork::Main,
            "op-1",
            "account-1",
            "send",
            None,
            &proof,
            &signature,
        )
        .unwrap_err();

        assert!(error.message.contains("Validate Ledger signed checkpoint"));
        assert!(
            list(file.path().to_str().unwrap(), WalletNetwork::Main, None,)
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn broadcast_guard_serializes_only_the_same_operation() {
        let first = BroadcastGuard::acquire("wallet.db", WalletNetwork::Main, "op-1").unwrap();
        let error = BroadcastGuard::acquire("wallet.db", WalletNetwork::Main, "op-1")
            .err()
            .expect("duplicate broadcast must be rejected");
        assert!(error.contains("already being broadcast"));

        let other = BroadcastGuard::acquire("wallet.db", WalletNetwork::Main, "op-2").unwrap();
        drop(other);
        drop(first);

        BroadcastGuard::acquire("wallet.db", WalletNetwork::Main, "op-1").unwrap();
    }

    #[test]
    fn old_outbox_migrates_without_losing_pending_payloads() {
        let conn = rusqlite::Connection::open_in_memory().unwrap();
        conn.execute_batch(&create_table_sql(TABLE).replace(", 'gift_card'", ""))
            .unwrap();
        conn.execute_batch(&format!("INSERT INTO {TABLE} VALUES ('main', 'op', 'account', 'swap_deposit', 'external', X'010203', X'040506', 4000000, 'result_pending_ack', 'txid', 'broadcasted', NULL, 1, 2);")).unwrap();
        ensure_table(&conn).unwrap();
        ensure_table(&conn).unwrap();
        let notices: Option<String> = conn
            .query_row(&format!("SELECT notices FROM {TABLE}"), [], |row| {
                row.get(0)
            })
            .unwrap();
        assert_eq!(notices, None);
        let payloads: (Vec<u8>, Vec<u8>, String) = conn.query_row(
            &format!("SELECT proof_pczt, signature_pczt, txid FROM {TABLE} WHERE operation_id = 'op'"), [],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        ).unwrap();
        assert_eq!(payloads, (vec![1, 2, 3], vec![4, 5, 6], "txid".into()));
        conn.execute(&format!("UPDATE {TABLE} SET kind = 'gift_card'"), [])
            .unwrap();
    }

    #[test]
    fn gift_card_requires_reference_and_acknowledgement() {
        assert!(validate_external_ref(OperationKind::GiftCard, None).is_err());
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        checkpoint_test_operation(db_path, "gift-1", "gift_card");
        let result = apply_broadcast_outcome(
            db_path,
            WalletNetwork::Main,
            "gift-1",
            OperationKind::GiftCard,
            "gift-txid",
            "broadcasted",
            None,
            &[],
        )
        .unwrap();
        assert!(result.requires_ack);
        assert_eq!(
            list(db_path, WalletNetwork::Main, None).unwrap()[0].state,
            STATE_RESULT_PENDING_ACK
        );
        acknowledge(db_path, WalletNetwork::Main, "gift-1").unwrap();
        assert!(list(db_path, WalletNetwork::Main, None).unwrap().is_empty());
    }

    #[test]
    fn broadcast_outcomes_transition_and_ack_without_network() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        checkpoint_test_operation(db_path, "swap-1", "swap_deposit");
        let result = apply_broadcast_outcome(
            db_path,
            WalletNetwork::Main,
            "swap-1",
            OperationKind::SwapDeposit,
            "txid-1",
            "broadcasted",
            None,
            &[],
        )
        .unwrap();
        assert!(result.requires_ack);
        let listed = list(db_path, WalletNetwork::Main, None).unwrap();
        assert_eq!(listed[0].state, STATE_RESULT_PENDING_ACK);
        assert_eq!(listed[0].txid.as_deref(), Some("txid-1"));
        acknowledge(db_path, WalletNetwork::Main, "swap-1").unwrap();
        assert!(list(db_path, WalletNetwork::Main, None).unwrap().is_empty());

        checkpoint_test_operation(db_path, "send-1", "send");
        let result = apply_broadcast_outcome(
            db_path,
            WalletNetwork::Main,
            "send-1",
            OperationKind::Send,
            "txid-2",
            "broadcasted",
            None,
            &[],
        )
        .unwrap();
        assert!(!result.requires_ack);
        assert!(list(db_path, WalletNetwork::Main, None).unwrap().is_empty());
    }

    #[test]
    fn broadcast_notices_round_trip_through_the_outbox() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        checkpoint_test_operation(db_path, "swap-1", "swap_deposit");
        let notices = vec![
            BroadcastNotice::transaction_unknown(2, 2, "deadline exceeded"),
            BroadcastNotice::stored_locally(),
        ];
        let message = broadcast_notice::english(&notices);
        let result = apply_broadcast_outcome(
            db_path,
            WalletNetwork::Main,
            "swap-1",
            OperationKind::SwapDeposit,
            "txid-1",
            "partial_broadcast",
            message.as_deref(),
            &notices,
        )
        .unwrap();
        assert_eq!(result.notices, notices);
        let listed = list(db_path, WalletNetwork::Main, None).unwrap();
        assert_eq!(listed[0].notices, notices);
        assert_eq!(listed[0].message, message);
    }

    #[test]
    fn storage_failure_reads_notices_and_falls_back_to_legacy_text() {
        let legacy = "Transaction 2 of 2 has an unknown broadcast result: x A transaction may \
                      already be on the network, but local storage failed: disk full.";
        assert!(result_reports_storage_failure(Some(legacy), &[]));
        assert!(!result_reports_storage_failure(
            Some("Transaction 2 of 2 has an unknown broadcast result: x"),
            &[]
        ));
        assert!(!result_reports_storage_failure(None, &[]));
        assert!(result_reports_storage_failure(
            None,
            &[
                BroadcastNotice::transaction_unknown(2, 2, "x"),
                BroadcastNotice::storage_failed("disk full"),
            ]
        ));
        assert!(!result_reports_storage_failure(
            Some(legacy),
            &[
                BroadcastNotice::transaction_unknown(2, 2, "x"),
                BroadcastNotice::stored_locally(),
            ]
        ));
    }

    #[test]
    fn retryable_failure_preserves_signed_operation() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        checkpoint_test_operation(db_path, "send-1", "send");
        let terminal = record_broadcast_failure(
            db_path,
            WalletNetwork::Main,
            "send-1",
            &"network unavailable".into(),
        )
        .unwrap();
        assert!(!terminal);

        let listed = list(db_path, WalletNetwork::Main, None).unwrap();
        assert_eq!(listed[0].state, STATE_SIGNED_PENDING_BROADCAST);
        assert_eq!(listed[0].status.as_deref(), Some("retryable_error"));
        assert!(listed[0].notices.is_empty());
        assert!(acknowledge(db_path, WalletNetwork::Main, "send-1").is_err());
    }

    /// A refusal transparent broadcast authority made for good, such as
    /// quarantine or a hold, discards the operation and releases its inputs;
    /// a busy wallet or recovery still catching up keeps it for a retry.
    #[test]
    fn a_final_authority_refusal_discards_the_signed_operation() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        checkpoint_test_operation(db_path, "send-1", "send");
        let retryable = WalletFailure::coded(
            FailureCode::RetryAfterRecovery,
            "Reserve transparent broadcast authority: database is locked",
        );
        assert!(
            !record_broadcast_failure(db_path, WalletNetwork::Main, "send-1", &retryable).unwrap()
        );
        assert_eq!(list(db_path, WalletNetwork::Main, None).unwrap().len(), 1);

        let refused = WalletFailure::coded(
            FailureCode::AuthorityRefused,
            "Transparent broadcast authority unavailable: Transparent funds are unavailable",
        );
        assert!(
            record_broadcast_failure(db_path, WalletNetwork::Main, "send-1", &refused).unwrap()
        );
        assert!(list(db_path, WalletNetwork::Main, None).unwrap().is_empty());
    }

    #[test]
    fn terminal_failure_discards_signed_operation() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        checkpoint_test_operation(db_path, "send-1", "send");
        let terminal = record_broadcast_failure(
            db_path,
            WalletNetwork::Main,
            "send-1",
            &"Hardware signing request expired before broadcast".into(),
        )
        .unwrap();

        assert!(terminal);
        assert!(list(db_path, WalletNetwork::Main, None).unwrap().is_empty());
    }
    #[tokio::test]
    async fn ledger_recovery_child() {
        let Ok(path) = std::env::var("VIZOR_TEST_LEDGER_DB") else {
            return;
        };
        let url = std::env::var("VIZOR_TEST_LEDGER_URL").unwrap();
        let rows = list(&path, WalletNetwork::Regtest, None).unwrap();
        if rows[0].state == STATE_SIGNED_PENDING_BROADCAST {
            let result = broadcast(
                &path,
                &url,
                WalletNetwork::Regtest,
                "restart-op",
                None,
                None,
            )
            .await
            .unwrap();
            assert_eq!(result.status, "broadcasted");
            assert!(result.requires_ack);
            let rows = list(&path, WalletNetwork::Regtest, None).unwrap();
            assert_eq!(rows[0].state, STATE_RESULT_PENDING_ACK);
            assert_eq!(rows[0].txid.as_deref(), Some(result.txid.as_str()));
        } else {
            // Startup consumes an outcome awaiting acknowledgement through metadata
            // recovery, rather than invoking the pending-broadcast API again.
            assert_eq!(rows[0].state, STATE_RESULT_PENDING_ACK);
            assert_eq!(rows[0].status.as_deref(), Some("broadcasted"));
            assert!(rows[0].txid.is_some());
            assert_eq!(rows[0].external_ref.as_deref(), Some("deposit-1"));
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn restart_recovers_after_wallet_commit_and_before_outbox_commit() {
        use crate::wallet::{
            db::{open_wallet_db_with_timeout, WALLET_DB_BUSY_TIMEOUT},
            keys,
        };
        use secrecy::ExposeSecret;
        use transparent::keys::{AccountPrivKey, NonHardenedChildIndex, TransparentKeyScope};
        use zcash_client_backend::{
            data_api::{wallet::decrypt_and_store_transaction, WalletWrite},
            wallet::WalletTransparentOutput,
        };
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        let (uuid, _) = keys::init_db_and_create_account(
            &path,
            WalletNetwork::Regtest,
            &seed,
            Some(1),
            "Ledger",
        )
        .unwrap();
        let account = keys::parse_account_uuid(&uuid).unwrap();
        let sk = AccountPrivKey::from_seed(
            &WalletNetwork::Regtest,
            seed.expose_secret(),
            zip32::AccountId::ZERO,
        )
        .unwrap()
        .derive_external_secret_key(NonHardenedChildIndex::from_index(0).unwrap())
        .unwrap();
        let address = TransparentAddress::from_pubkey(&sk.public_key());
        let (proof, signature, _) =
            signed_pczt_with_input(200, sk, OutPoint::new([1; 32], 0), 1_000_000);
        let mut db =
            open_wallet_db_with_timeout(&path, WalletNetwork::Regtest, WALLET_DB_BUSY_TIMEOUT)
                .unwrap();
        db.update_chain_tip(BlockHeight::from_u32(200)).unwrap();
        db.put_received_transparent_utxo(
            &WalletTransparentOutput::from_parts(
                OutPoint::new([1; 32], 0),
                TxOut::new(Zatoshis::const_from_u64(1_000_000), address.script().into()),
                Some(BlockHeight::from_u32(150)),
                Some(account),
                Some(TransparentKeyScope::EXTERNAL),
                None,
            )
            .unwrap(),
        )
        .unwrap();
        drop(db);
        checkpoint(
            &path,
            WalletNetwork::Regtest,
            "restart-op",
            &uuid,
            "swap_deposit",
            Some("deposit-1"),
            &proof,
            &signature,
        )
        .unwrap();
        let conn = rusqlite::Connection::open(&path).unwrap();
        conn.execute_batch("CREATE TRIGGER interrupt_outbox BEFORE UPDATE ON vizor_ledger_signed_operations WHEN NEW.state = 'result_pending_ack' BEGIN SELECT RAISE(ABORT, 'interrupted outcome write'); END").unwrap();
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
            WalletNetwork::Regtest,
            200,
        )
        .await;
        assert!(broadcast(
            &path,
            &server.url,
            WalletNetwork::Regtest,
            "restart-op",
            None,
            None
        )
        .await
        .is_err());
        assert_eq!(server.count("/SendTransaction"), 1);
        let own_spends: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM transparent_received_output_spends",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(own_spends, 1);
        assert_eq!(
            list(&path, WalletNetwork::Regtest, None).unwrap()[0].state,
            STATE_SIGNED_PENDING_BROADCAST
        );
        conn.execute_batch("DROP TRIGGER interrupt_outbox").unwrap();
        drop(conn);
        // Execute the actual outbox broadcast API with a fresh process and fresh globals.
        let child_path = path.clone();
        let child_url = server.url.clone();
        let status = tokio::task::spawn_blocking(move || {
            std::process::Command::new(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "wallet::ledger::operations::tests::ledger_recovery_child",
                    "--nocapture",
                ])
                .env("VIZOR_TEST_LEDGER_DB", child_path)
                .env("VIZOR_TEST_LEDGER_URL", child_url)
                .status()
                .unwrap()
        })
        .await
        .unwrap();
        assert!(status.success());
        assert_eq!(server.count("/SendTransaction"), 2);
        // Restart after outcome commit must preserve the acknowledgement checkpoint.
        assert_eq!(
            list(&path, WalletNetwork::Regtest, None).unwrap()[0].state,
            STATE_RESULT_PENDING_ACK
        );
        let child_path = path.clone();
        let child_url = server.url.clone();
        let status = tokio::task::spawn_blocking(move || {
            std::process::Command::new(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "wallet::ledger::operations::tests::ledger_recovery_child",
                    "--nocapture",
                ])
                .env("VIZOR_TEST_LEDGER_DB", child_path)
                .env("VIZOR_TEST_LEDGER_URL", child_url)
                .status()
                .unwrap()
        })
        .await
        .unwrap();
        assert!(status.success());
        assert_eq!(server.count("/SendTransaction"), 2);
        acknowledge(&path, WalletNetwork::Regtest, "restart-op").unwrap();
        assert!(list(&path, WalletNetwork::Regtest, None)
            .unwrap()
            .is_empty());
        // Recreate the interrupted checkpoint, now with reliable mined evidence and an
        // unreachable route. Recovery must succeed even beyond the transaction's expiry.
        checkpoint(
            &path,
            WalletNetwork::Regtest,
            "restart-op",
            &uuid,
            "swap_deposit",
            Some("deposit-1"),
            &proof,
            &signature,
        )
        .unwrap();
        let mut db =
            open_wallet_db_with_timeout(&path, WalletNetwork::Regtest, WALLET_DB_BUSY_TIMEOUT)
                .unwrap();
        let raw: Vec<u8> = rusqlite::Connection::open(&path)
            .unwrap()
            .query_row(
                "SELECT raw FROM transactions WHERE raw IS NOT NULL",
                [],
                |r| r.get(0),
            )
            .unwrap();
        let tx = zcash_primitives::transaction::Transaction::read(
            &raw[..],
            zcash_protocol::consensus::BranchId::Nu5,
        )
        .unwrap();
        decrypt_and_store_transaction(
            &WalletNetwork::Regtest,
            &mut db,
            &tx,
            Some(BlockHeight::from_u32(201)),
        )
        .unwrap();
        db.update_chain_tip(BlockHeight::from_u32(1000)).unwrap();
        drop(db);
        let result = broadcast(
            &path,
            "http://127.0.0.1:1",
            WalletNetwork::Regtest,
            "restart-op",
            None,
            None,
        )
        .await
        .unwrap();
        assert_eq!(result.status, "broadcasted");
        assert_eq!(server.count("/SendTransaction"), 2);
    }
}

#[cfg(test)]
#[path = "operations/mined_recovery_tests.rs"]
mod mined_recovery_tests;
