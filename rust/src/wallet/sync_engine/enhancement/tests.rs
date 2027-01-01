//! Transaction enhancement pass for the sync engine.
//!
//! `scan_cached_blocks` walks compact blocks and discovers transactions
//! that are relevant to the wallet, but a compact block only carries
//! the subset of transaction data needed for shielded-note discovery.
//! Things the wallet still has to learn afterwards:
//!
//!   - The full transaction bytes (for memo decryption, transparent
//!     input/output tracking, etc.).
//!   - Mined status for a transaction the wallet knows about but
//!     hasn't confirmed on-chain yet.
//!   - Transparent-address history in a given block range (used when
//!     the wallet imports or derives a new t-address and has to
//!     backfill its activity).
//!
//! Librustzcash exposes payload retrieval through `transaction_enhancement_work()`,
//! status through `transaction_status_work()`, and transparent-address history
//! through `transaction_data_requests()`. The parent session services these snapshots in
//! a fixed order and keeps their completion independent.

use zcash_client_backend::data_api::status::{TransactionStatusMode, TransactionStatusRead};
use zcash_client_backend::{
    data_api::{WalletRead, WalletWrite},
    proto::service::compact_tx_streamer_client::CompactTxStreamerClient,
};

use crate::wallet::network::WalletNetwork;

use super::super::{SyncError, WalletDatabase};

use super::EnhancementSession;

#[cfg(test)]
use {
    super::super::block_source::MemoryBlockSource,
    super::{
        auxiliary::fees::*,
        payload::{public::*, queue::*},
        status::persist_status_observation as store_transaction_observation,
    },
    crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
    std::collections::BTreeMap,
    tonic::{Code, Status},
    transparent::bundle::OutPoint,
    zcash_client_backend::proto::service::RawTransaction,
    zcash_primitives::transaction::{Transaction, TxId},
    zcash_protocol::{
        consensus::{BlockHeight, BranchId},
        value::Zatoshis,
    },
};

/// Whether the wallet's routed payload snapshot holds a public request for `txid`.
#[cfg(test)]
fn has_public_payload_work(db: &WalletDatabase, txid: TxId) -> bool {
    use zcash_client_backend::data_api::{
        enhance_pir::{EnhancePirRead, TransactionEnhancementWork},
        PublicTransactionEnhancementRequest,
    };
    db.transaction_enhancement_work()
        .unwrap()
        .contains(&TransactionEnhancementWork::Public(
            PublicTransactionEnhancementRequest::new(txid),
        ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use zcash_client_backend::proto::compact_formats::{CompactBlock, CompactTx};

    /// A gate that authorizes every public lookup, whatever policy the test
    /// wallet holds.
    fn allowed_gate() -> crate::wallet::sync_engine::TransparentLookupGate {
        crate::wallet::sync_engine::TransparentLookupGate::pre_db(
            super::super::PublicTransparentLookups::Allowed { generation: None },
        )
    }

    #[test]
    fn queue_stored_transactions_is_batch_scoped_idempotent_and_non_destructive() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        rusqlite::vtab::array::load_module(&conn).unwrap();
        conn.execute_batch(
            "CREATE TABLE transactions (txid BLOB PRIMARY KEY, raw BLOB, mined_height INTEGER);
             CREATE TABLE tx_retrieval_queue (
                txid BLOB, query_type INTEGER, dependent_transaction_id INTEGER,
                PRIMARY KEY(txid, query_type));
             INSERT INTO transactions VALUES (X'01', X'AB', NULL), (X'02', NULL, 10),
                (X'03', X'CD', 11), (X'05', X'EF', 10), (X'06', X'EF', 9);
             INSERT INTO tx_retrieval_queue VALUES (X'01', 0, 7), (X'03', 1, 9);",
        )
        .unwrap();
        // 01: stored raw, missing details; 02: newly scanned, no raw yet;
        // 03/06: outside this batch; 04: unrelated chain transaction;
        // 05: transparent-only transaction omitted from compact data.
        let blocks = MemoryBlockSource::new(vec![CompactBlock {
            height: 10,
            vtx: [1, 2, 4]
                .into_iter()
                .map(|id| CompactTx {
                    txid: vec![id],
                    ..Default::default()
                })
                .collect(),
            ..Default::default()
        }]);
        queue_stored_transactions(file.path().to_str().unwrap(), &blocks).unwrap();
        queue_stored_transactions(file.path().to_str().unwrap(), &blocks).unwrap();
        drop(conn);
        // Reopen without running enhancement: a cancelled scan retains intent.
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        let rows: Vec<(Vec<u8>, i64, Option<i64>)> = conn.prepare(
            "SELECT txid, query_type, dependent_transaction_id FROM tx_retrieval_queue ORDER BY txid, query_type"
        ).unwrap().query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
            .unwrap().collect::<Result<_, _>>().unwrap();
        assert_eq!(
            rows,
            vec![
                (vec![1], 0, Some(7)),
                (vec![1], 1, None),
                (vec![3], 1, Some(9)),
                (vec![5], 1, None)
            ]
        );
    }

    #[test]
    fn queue_stored_transactions_on_conn_reuses_open_db_fast_path_and_rarray() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        let mut db = crate::wallet::sync_engine::open_db(db_path, WalletNetwork::Regtest).unwrap();
        zcash_client_sqlite::wallet::init::init_wallet_db(&mut db, None).unwrap();

        let txid = [0xAAu8; 32];
        let blocks = MemoryBlockSource::new(vec![CompactBlock {
            height: 10,
            vtx: vec![CompactTx {
                txid: txid.to_vec(),
                ..Default::default()
            }],
            ..Default::default()
        }]);

        // No stored raw transaction yet: hits the EXISTS fast path and queues nothing.
        queue_stored_transactions_on_conn(db.conn(), &blocks).unwrap();
        let queued_before: i64 = db
            .conn()
            .query_row("SELECT COUNT(*) FROM tx_retrieval_queue", [], |row| {
                row.get(0)
            })
            .unwrap();
        assert_eq!(queued_before, 0);

        // Insert a stored raw tx with mined_height = NULL so matching must go through rarray(?1).
        db.conn()
            .execute(
                "INSERT INTO transactions (txid, mined_height, raw, min_observed_height)
                 VALUES (?1, NULL, X'AB', 10)",
                rusqlite::params![txid.as_slice()],
            )
            .unwrap();

        // Calling again on the same connection must not observe stale prepare_cached results
        // and must execute rarray(?1) cleanly on the connection returned by open_db().
        queue_stored_transactions_on_conn(db.conn(), &blocks).unwrap();
        let rows: Vec<(Vec<u8>, i64, Option<i64>)> = db
            .conn()
            .prepare(
                "SELECT txid, query_type, dependent_transaction_id
                 FROM tx_retrieval_queue
                 ORDER BY txid, query_type",
            )
            .unwrap()
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        assert_eq!(rows, vec![(txid.to_vec(), 1, None)]);
    }

    #[test]
    fn queue_stored_transactions_on_conn_participates_in_wallet_db_transaction() {
        #[derive(Debug)]
        #[allow(dead_code)]
        enum TxErr {
            Db(rusqlite::Error),
            Sync(SyncError),
            ForceRollback,
        }
        impl From<rusqlite::Error> for TxErr {
            fn from(err: rusqlite::Error) -> Self {
                Self::Db(err)
            }
        }

        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        let mut db = crate::wallet::sync_engine::open_db(db_path, WalletNetwork::Regtest).unwrap();
        zcash_client_sqlite::wallet::init::init_wallet_db(&mut db, None).unwrap();

        let txid = [0xBBu8; 32];
        db.conn()
            .execute(
                "INSERT INTO transactions (txid, mined_height, raw, min_observed_height)
                 VALUES (?1, NULL, X'CD', 10)",
                rusqlite::params![txid.as_slice()],
            )
            .unwrap();
        let blocks = MemoryBlockSource::new(vec![CompactBlock {
            height: 10,
            vtx: vec![CompactTx {
                txid: txid.to_vec(),
                ..Default::default()
            }],
            ..Default::default()
        }]);

        // Rollback path: queued row must be rolled back with the enclosing transaction.
        let rollback_res: Result<(), TxErr> = db.transactionally(|wdb| {
            queue_stored_transactions_on_conn(wdb.conn(), &blocks).map_err(TxErr::Sync)?;
            Err(TxErr::ForceRollback)
        });
        assert!(matches!(rollback_res, Err(TxErr::ForceRollback)));
        let count_after_rollback: i64 = db
            .conn()
            .query_row("SELECT COUNT(*) FROM tx_retrieval_queue", [], |row| {
                row.get(0)
            })
            .unwrap();
        assert_eq!(count_after_rollback, 0);

        // Commit path: queued row must be persisted when the enclosing transaction commits.
        let commit_res: Result<(), TxErr> = db.transactionally(|wdb| {
            queue_stored_transactions_on_conn(wdb.conn(), &blocks).map_err(TxErr::Sync)?;
            Ok(())
        });
        commit_res.unwrap();
        let rows: Vec<(Vec<u8>, i64, Option<i64>)> = db
            .conn()
            .prepare(
                "SELECT txid, query_type, dependent_transaction_id
                 FROM tx_retrieval_queue
                 ORDER BY txid, query_type",
            )
            .unwrap()
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        assert_eq!(rows, vec![(txid.to_vec(), 1, None)]);
    }

    fn scanned_transaction_missing_fee_test_db(
        mined_height: BlockHeight,
        wallet_funded: bool,
    ) -> (tempfile::NamedTempFile, WalletDatabase, Transaction) {
        let (tx, raw) = transparent_fee_test_tx_and_bytes();
        let txid = tx.txid();
        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            db_path,
            WalletNetwork::Regtest,
            SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        zcash_client_sqlite::wallet::init::init_wallet_db(&mut db, None).unwrap();
        db.update_chain_tip(mined_height + 10).unwrap();
        drop(db);

        let conn = rusqlite::Connection::open(db_path).unwrap();
        conn.execute(
            "INSERT INTO transactions
                (txid, mined_height, raw, fee, min_observed_height)
             VALUES (?1, ?2, ?3, NULL, ?2)",
            rusqlite::params![txid.as_ref(), u32::from(mined_height), raw],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO accounts
                (uuid, account_kind, uivk, birthday_height, has_spend_key)
             VALUES (randomblob(16), 1, 'test-uivk', 1, 0)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO sapling_received_notes
                (transaction_id, output_index, account_id, diversifier, value,
                 rcm, is_change, commitment_tree_position, recipient_key_scope)
             SELECT id_tx, 0, 1, X'00', 1, X'00', 1, 1, 1
             FROM transactions WHERE txid = ?1",
            rusqlite::params![txid.as_ref()],
        )
        .unwrap();
        if wallet_funded {
            // The transaction spends a note the wallet received earlier.
            conn.execute(
                "INSERT INTO transactions (txid, mined_height, min_observed_height)
                 VALUES (?1, ?2, ?2)",
                rusqlite::params![[3u8; 32].as_slice(), u32::from(mined_height) - 1],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO sapling_received_notes
                    (transaction_id, output_index, account_id, diversifier, value,
                     rcm, is_change, commitment_tree_position, recipient_key_scope)
                 SELECT id_tx, 0, 1, X'00', 2, X'00', 0, 0, 0
                 FROM transactions WHERE txid = ?1",
                rusqlite::params![[3u8; 32].as_slice()],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO sapling_received_note_spends (sapling_received_note_id, transaction_id)
                 SELECT n.id, t.id_tx
                 FROM sapling_received_notes n, transactions t
                 WHERE n.transaction_id = (SELECT id_tx FROM transactions WHERE txid = ?1)
                 AND t.txid = ?2",
                rusqlite::params![[3u8; 32].as_slice(), txid.as_ref()],
            )
            .unwrap();
        }
        conn.execute(
            "INSERT INTO tx_retrieval_queue (txid, query_type)
             VALUES (?1, 0)",
            rusqlite::params![txid.as_ref()],
        )
        .unwrap();
        drop(conn);

        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            db_path,
            WalletNetwork::Regtest,
            SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        db.set_status_mode(TransactionStatusMode::Public);
        db.set_enhancement_mode(
            zcash_client_backend::data_api::enhance_pir::EnhancementMode::Standard,
        );
        (file, db, tx)
    }

    #[test]
    fn observation_does_not_hydrate_payload_or_fees() {
        use crate::wallet::transaction_data::TransactionObservation;
        let (file, mut db, tx) =
            scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(100), false);
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        conn.execute(
            "UPDATE transactions SET raw = NULL, mined_height = NULL",
            [],
        )
        .unwrap();
        store_transaction_observation(&mut db, tx.txid(), TransactionObservation::Mempool).unwrap();
        let row: (Option<Vec<u8>>, Option<i64>, Option<i64>) = conn
            .query_row(
                "SELECT raw, fee, confirmed_unmined_at_height FROM transactions WHERE txid = ?1",
                rusqlite::params![tx.txid().as_ref()],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .unwrap();
        assert_eq!(row, (None, None, Some(110)));
    }

    #[test]
    fn status_observation_preserves_pending_payload_work() {
        use crate::wallet::transaction_data::TransactionObservation;
        let (file, mut db, tx) =
            scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(100), false);
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        conn.execute(
            "UPDATE transactions SET raw = NULL, mined_height = NULL",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 1)",
            rusqlite::params![tx.txid().as_ref()],
        )
        .unwrap();
        for observation in [
            TransactionObservation::NotFound,
            TransactionObservation::Mempool,
            TransactionObservation::Forked,
            TransactionObservation::Mined(BlockHeight::from_u32(100)),
        ] {
            store_transaction_observation(&mut db, tx.txid(), observation).unwrap();
            assert!(has_public_payload_work(&db, tx.txid()));
        }
        // Payload completion does not affect status persistence.
        conn.execute("DELETE FROM tx_retrieval_queue WHERE query_type = 1", [])
            .unwrap();
        store_transaction_observation(&mut db, tx.txid(), TransactionObservation::Mempool).unwrap();
    }

    #[test]
    fn payload_not_found_and_status_complete_independently() {
        use crate::wallet::transaction_data::TransactionObservation;
        for status_first in [false, true] {
            let (file, mut db, tx) =
                scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(100), false);
            let conn = rusqlite::Connection::open(file.path()).unwrap();
            conn.execute(
                "UPDATE transactions SET raw = NULL, mined_height = NULL",
                [],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 1)",
                rusqlite::params![tx.txid().as_ref()],
            )
            .unwrap();
            if status_first {
                store_transaction_observation(&mut db, tx.txid(), TransactionObservation::Mempool)
                    .unwrap();
            }
            db.notify_transaction_enhancement_not_found(tx.txid())
                .unwrap();
            assert!(!has_public_payload_work(&db, tx.txid()));
            let requests = db.transaction_status_work().unwrap();
            if !status_first {
                assert!(requests.iter().any(|work| work.txid() == tx.txid()));
                store_transaction_observation(&mut db, tx.txid(), TransactionObservation::Mempool)
                    .unwrap();
            }
        }
    }

    #[tokio::test]
    async fn payload_only_recovery_configures_the_wallet_mode() {
        use zcash_client_backend::data_api::enhance_pir::EnhancePirRead;

        let file = tempfile::NamedTempFile::new().unwrap();
        let db_path = file.path().to_str().unwrap();
        let network = WalletNetwork::Regtest;
        let mut db =
            crate::wallet::db::open_wallet_db_with_timeout(db_path, network, SYNC_DB_BUSY_TIMEOUT)
                .unwrap();
        zcash_client_sqlite::wallet::init::init_wallet_db(&mut db, None).unwrap();
        let channel = tonic::transport::Endpoint::from_static("http://127.0.0.1:1").connect_lazy();
        let mut client = CompactTxStreamerClient::new(channel);
        let _ = rustls::crypto::ring::default_provider().install_default();
        let mut enhancement = EnhancementSession::new(network, db_path);

        assert!(!enhancement
            .run_payload_recovery(&mut db, &mut client, None, &|| false)
            .await
            .unwrap());
        assert!(db.transaction_enhancement_work().unwrap().is_empty());
    }

    #[tokio::test]
    async fn checkpoint_observes_status_before_retryable_payload_failure() {
        use bytes::Bytes;
        use http_body_util::Full;
        use hyper::service::service_fn;
        use prost::Message;
        use std::sync::atomic::{AtomicUsize, Ordering};

        let (file, mut db, tx) =
            scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(100), false);
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        conn.execute(
            "UPDATE transactions SET raw = NULL, mined_height = NULL",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 1)",
            rusqlite::params![tx.txid().as_ref()],
        )
        .unwrap();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let calls = std::sync::Arc::new(AtomicUsize::new(0));
        let calls_for_server = calls.clone();
        let (_, raw_bytes) = transparent_fee_test_tx_and_bytes();
        let server = tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            let io = hyper_util::rt::TokioIo::new(stream);
            let service = service_fn(move |request: hyper::Request<hyper::body::Incoming>| {
                let calls = calls_for_server.clone();
                let raw_bytes = raw_bytes.clone();
                async move {
                    assert!(request.uri().path().ends_with("/GetTransaction"));
                    let response = if calls.fetch_add(1, Ordering::SeqCst) == 0 {
                        let raw = RawTransaction {
                            data: raw_bytes,
                            height: 0,
                        };
                        let message = raw.encode_to_vec();
                        let mut frame = vec![0];
                        frame.extend_from_slice(&(message.len() as u32).to_be_bytes());
                        frame.extend_from_slice(&message);
                        hyper::Response::builder()
                            .header("content-type", "application/grpc")
                            .header("grpc-status", "0")
                            .body(Full::new(Bytes::from(frame)))
                            .unwrap()
                    } else {
                        hyper::Response::builder()
                            .header("content-type", "application/grpc")
                            .header("grpc-status", "14")
                            .header("grpc-message", "temporary failure")
                            .body(Full::new(Bytes::new()))
                            .unwrap()
                    };
                    Ok::<_, std::convert::Infallible>(response)
                }
            });
            hyper::server::conn::http2::Builder::new(hyper_util::rt::TokioExecutor::new())
                .serve_connection(io, service)
                .await
                .unwrap();
        });
        let channel = tonic::transport::Endpoint::from_shared(format!("http://{address}"))
            .unwrap()
            .connect()
            .await
            .unwrap();
        let mut client = CompactTxStreamerClient::new(channel);
        let db_path = file.path().to_str().unwrap();
        let should_exit = || false;
        let _ = rustls::crypto::ring::default_provider().install_default();
        let mut enhancement = EnhancementSession::new(WalletNetwork::Regtest, db_path);
        let result = tokio::time::timeout(
            std::time::Duration::from_secs(5),
            enhancement.run_checkpoint(&mut db, &mut client, None, &should_exit),
        )
        .await
        .expect("enhancement checkpoint timed out");

        // The failed payload stays queued without failing the sync.
        assert!(matches!(result, Ok(false)), "{result:?}");
        assert_eq!(calls.load(Ordering::SeqCst), 2);
        assert!(has_public_payload_work(&db, tx.txid()));

        // A later drain in the same session holds it back instead of asking
        // again before its retry time.
        let again = tokio::time::timeout(
            std::time::Duration::from_secs(5),
            enhancement.run_payload_recovery(&mut db, &mut client, None, &should_exit),
        )
        .await
        .expect("payload recovery timed out");
        server.abort();
        assert!(matches!(again, Ok(false)), "{again:?}");
        assert_eq!(calls.load(Ordering::SeqCst), 2);
        assert!(has_public_payload_work(&db, tx.txid()));
        let observed: Option<i64> = conn
            .query_row(
                "SELECT confirmed_unmined_at_height FROM transactions WHERE txid = ?1",
                rusqlite::params![tx.txid().as_ref()],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(observed, Some(110));
    }

    fn transparent_fee_test_tx_and_bytes() -> (Transaction, Vec<u8>) {
        let tx_bytes = hex::decode(
            "0400008085202f8901aee37187e843da597683c26c01457f5fd3b1a038996ef74dc8d60d483aaf395a000000006b483045022100874c70db77ea9e93f75cc83a9e141e17c8eb97588e29fe4e307631fdde4f162a02203493df62d648cd86a1189eaf9bcafc652bc14c5df02519d9e45e25b32aaffb5b012102106a2dcaaac2ae3b24358a03f4264e05db420c5b090399bc23885fa02fef7716ffffffff02764e1900000000001976a914fb451987556f7a19b726966ee6cff917e0bb3bfb88ac560ca400000000001976a9141634f5ff0b8f6603a17570436d6c12a91f4b1fed88ac00000000000000000000000000000000000000",
        )
        .unwrap();
        let tx = Transaction::read(&tx_bytes[..], BranchId::Sapling).unwrap();
        (tx, tx_bytes)
    }

    fn transparent_fee_test_tx() -> Transaction {
        transparent_fee_test_tx_and_bytes().0
    }

    fn no_transparent_inputs_test_tx() -> Transaction {
        use zcash_primitives::transaction::{Authorized, TransactionData, TxVersion};

        TransactionData::<Authorized>::from_parts(
            TxVersion::V5,
            BranchId::Nu5,
            0,
            BlockHeight::from_u32(1),
            None,
            None,
            None,
            None,
        )
        .freeze()
        .unwrap()
    }

    fn transparent_fee_test_db(tx: &Transaction, total_spent: i64) -> tempfile::NamedTempFile {
        transparent_fee_test_db_with_optional_wallet_row(tx, Some(total_spent))
    }

    fn transparent_fee_test_db_with_optional_wallet_row(
        tx: &Transaction,
        total_spent: Option<i64>,
    ) -> tempfile::NamedTempFile {
        let file = tempfile::NamedTempFile::new().unwrap();
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        conn.execute_batch(
            "CREATE TABLE transactions (
                 id_tx INTEGER PRIMARY KEY,
                 txid BLOB NOT NULL UNIQUE,
                 raw BLOB,
                 fee INTEGER
             );
             CREATE TABLE sapling_received_notes (id INTEGER PRIMARY KEY, value INTEGER);
             CREATE TABLE sapling_received_note_spends (
                 sapling_received_note_id INTEGER, transaction_id INTEGER
             );
             CREATE TABLE orchard_received_notes (id INTEGER PRIMARY KEY, value INTEGER);
             CREATE TABLE orchard_received_note_spends (
                 orchard_received_note_id INTEGER, transaction_id INTEGER
             );
             CREATE TABLE ironwood_received_notes (id INTEGER PRIMARY KEY, value INTEGER);
             CREATE TABLE ironwood_received_note_spends (
                 ironwood_received_note_id INTEGER, transaction_id INTEGER
             );
             CREATE TABLE transparent_received_output_spends (
                 transparent_received_output_id INTEGER, transaction_id INTEGER
             );
             CREATE TABLE transparent_received_outputs (
                 id INTEGER PRIMARY KEY,
                 transaction_id INTEGER NOT NULL,
                 output_index INTEGER NOT NULL,
                 value_zat INTEGER NOT NULL
             );",
        )
        .unwrap();
        conn.execute(
            "INSERT INTO transactions (txid, fee) VALUES (?1, NULL)",
            rusqlite::params![tx.txid().as_ref()],
        )
        .unwrap();
        if let Some(total_spent) = total_spent {
            conn.execute(
                "INSERT INTO sapling_received_notes (id, value) VALUES (1, ?1)",
                [total_spent],
            )
            .unwrap();
            conn.execute("INSERT INTO sapling_received_note_spends VALUES (1, 1)", [])
                .unwrap();
        }
        file
    }

    #[test]
    fn get_transaction_not_found_completes_enhancement_only() {
        let status = Status::new(Code::NotFound, "txid not recognized");

        assert_eq!(
            classify_get_transaction_error(&status),
            GetTransactionErrorAction::CompleteEnhancementNotFound,
        );
    }

    #[test]
    fn get_transaction_transient_errors_retry_as_network() {
        for code in [
            Code::Unavailable,
            Code::DeadlineExceeded,
            Code::Cancelled,
            Code::Unknown,
            Code::Internal,
        ] {
            let status = Status::new(code, "temporary failure");
            assert_eq!(
                classify_get_transaction_error(&status),
                GetTransactionErrorAction::RetryAsNetwork,
            );
        }
    }

    #[test]
    fn failed_public_payloads_are_held_with_growing_waits() {
        use std::collections::HashSet;
        use std::time::{Duration, Instant};

        let first = TxId::from_bytes([1; 32]);
        let second = TxId::from_bytes([2; 32]);
        let start = Instant::now();
        let at = |seconds: u64| start + Duration::from_secs(seconds);
        let mut retries = PublicPayloadRetries::default();
        assert!(retries.held(start).is_empty());

        retries.record_failures(vec![first], start);
        assert!(retries.held(at(29)).contains(&first));
        assert!(retries.held(at(30)).is_empty());

        // Each further failure waits longer, up to the last wait.
        retries.record_failures(vec![first, second], at(30));
        assert_eq!(retries.held(at(59)), HashSet::from([first, second]));
        assert_eq!(retries.held(at(60)), HashSet::from([first]));
        assert_eq!(retries.held(at(89)), HashSet::from([first]));
        assert!(retries.held(at(90)).is_empty());
        for _ in 0..4 {
            retries.record_failures(vec![first], at(1_000));
        }
        assert!(retries.held(at(1_299)).contains(&first));
        assert!(!retries.held(at(1_300)).contains(&first));
    }

    #[test]
    fn scanned_transaction_missing_fee_is_selected_when_status_request_is_dormant() {
        let mined_height = BlockHeight::from_u32(500);
        let (file, db, tx) = scanned_transaction_missing_fee_test_db(mined_height, true);
        let txid = tx.txid();

        assert!(!db
            .transaction_status_work()
            .unwrap()
            .iter()
            .any(|work| work.txid() == txid));
        assert_eq!(
            stored_transaction_ids_missing_fee(file.path().to_str().unwrap()).unwrap(),
            vec![txid]
        );
        assert_eq!(db.get_transaction(txid).unwrap().unwrap().txid(), txid);
    }

    #[test]
    fn fee_backfill_matches_history_for_each_pool_and_ignores_zero_value_inputs() {
        let (file, _db, tx) =
            scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(500), true);
        let db_path = file.path().to_str().unwrap();
        let conn = rusqlite::Connection::open(db_path).unwrap();
        let check = |expected: bool| {
            let from_history: bool = conn.query_row(
                "SELECT EXISTS (SELECT 1 FROM v_transactions WHERE txid = ?1 AND total_spent > 0)",
                [tx.txid().as_ref()],
                |row| row.get(0),
            ).unwrap();
            assert_eq!(from_history, expected);
            assert_eq!(should_fill_missing_fee(db_path, &tx).unwrap(), expected);
            let selected = stored_transaction_ids_missing_fee(db_path).unwrap();
            assert_eq!(selected, if expected { vec![tx.txid()] } else { vec![] });
        };
        check(true);
        conn.execute_batch("UPDATE sapling_received_notes SET value = 0")
            .unwrap();
        check(false);

        // Spend outputs from the earlier transaction, leaving the zero-value
        // inputs in place as each additional pool is checked.
        for pool in ["orchard", "ironwood"] {
            conn.execute_batch(&format!(
                "INSERT INTO {pool}_received_notes
                    (transaction_id, action_index, account_id, diversifier, value,
                     rho, rseed, is_change, note_version)
                 VALUES (2, 0, 1, X'00', 1, X'00', X'00', 0, 2);
                 INSERT INTO {pool}_received_note_spends ({pool}_received_note_id, transaction_id)
                 VALUES (1, 1);"
            ))
            .unwrap();
            check(true);
            conn.execute_batch(&format!("UPDATE {pool}_received_notes SET value = 0"))
                .unwrap();
            check(false);
        }
        conn.execute_batch(
            "INSERT INTO addresses (account_id, key_scope, diversifier_index_be, address, receiver_flags)
             VALUES (1, 0, zeroblob(11), 'test', 0);
             INSERT INTO transparent_received_outputs
                (transaction_id, output_index, account_id, address, script, value_zat, address_id)
             VALUES (2, 0, 1, 'test', X'00', 1, 1);
             INSERT INTO transparent_received_output_spends (transparent_received_output_id, transaction_id)
             VALUES (1, 1);"
        ).unwrap();
        check(true);
        // A mixed-pool spend must still produce exactly one candidate.
        conn.execute_batch("UPDATE orchard_received_notes SET value = 1")
            .unwrap();
        check(true);
        conn.execute_batch("UPDATE orchard_received_notes SET value = 0")
            .unwrap();
        conn.execute_batch("UPDATE transparent_received_outputs SET value_zat = 0")
            .unwrap();
        check(false);
    }

    #[test]
    fn coinbase_transaction_is_not_selected_for_fee_backfill() {
        let mined_height = BlockHeight::from_u32(500);
        let (file, _db, tx) = scanned_transaction_missing_fee_test_db(mined_height, true);
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        conn.execute(
            "UPDATE transactions SET tx_index = 0 WHERE txid = ?1",
            rusqlite::params![tx.txid().as_ref()],
        )
        .unwrap();

        assert!(
            stored_transaction_ids_missing_fee(file.path().to_str().unwrap())
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn fee_without_transparent_inputs_is_persisted() {
        // Fully shielded transactions follow this path: no transparent
        // prevouts are required to compute their fee from public value
        // balances. This minimal transaction isolates that property.
        let tx = no_transparent_inputs_test_tx();
        let db = transparent_fee_test_db(&tx, 1);
        let fee = fee_from_prevout_values(&tx, &BTreeMap::new())
            .unwrap()
            .unwrap();

        assert!(should_fill_missing_fee(db.path().to_str().unwrap(), &tx).unwrap());
        persist_fee_if_missing(db.path().to_str().unwrap(), &tx, fee).unwrap();
        assert!(!should_fill_missing_fee(db.path().to_str().unwrap(), &tx).unwrap());

        let conn = rusqlite::Connection::open(db.path()).unwrap();
        let stored_fee: i64 = conn
            .query_row(
                "SELECT fee FROM transactions WHERE txid = ?1",
                rusqlite::params![tx.txid().as_ref()],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(stored_fee, 0);
    }

    #[test]
    fn transparent_fee_uses_exact_prevout_output_index() {
        let tx = transparent_fee_test_tx();
        let prevout = tx.transparent_bundle().unwrap().vin[0].prevout().clone();
        let input_value = Zatoshis::from_nonnegative_i64(12_449_548).unwrap();

        let mut wrong_prevout_values = BTreeMap::new();
        wrong_prevout_values.insert(OutPoint::new(*prevout.hash(), prevout.n() + 1), input_value);
        assert_eq!(
            fee_from_prevout_values(&tx, &wrong_prevout_values).unwrap(),
            None
        );

        let mut prevout_values = BTreeMap::new();
        prevout_values.insert(prevout, input_value);
        assert_eq!(
            fee_from_prevout_values(&tx, &prevout_values)
                .unwrap()
                .map(u64::from),
            Some(40_000),
        );
    }

    #[test]
    fn transparent_fee_backfill_requires_wallet_relevance() {
        let tx = transparent_fee_test_tx();
        let db = transparent_fee_test_db_with_optional_wallet_row(&tx, None);

        assert!(!should_fill_missing_fee(db.path().to_str().unwrap(), &tx).unwrap());
    }

    #[test]
    fn received_transaction_fee_is_not_wanted() {
        let tx = transparent_fee_test_tx();
        let db = transparent_fee_test_db(&tx, 0);

        assert!(!should_fill_missing_fee(db.path().to_str().unwrap(), &tx).unwrap());
    }

    #[test]
    fn wallet_funded_transaction_fee_is_wanted() {
        let tx = transparent_fee_test_tx();
        let db = transparent_fee_test_db(&tx, 12_449_548);

        assert!(should_fill_missing_fee(db.path().to_str().unwrap(), &tx).unwrap());
    }

    #[test]
    fn enhancement_accepts_an_unfamiliar_branch_only_for_the_expected_transaction() {
        use zcash_primitives::transaction::{
            Authorized, TransactionBranch, TransactionData, TxVersion,
        };
        let tx = TransactionData::<Authorized>::from_parts(
            TxVersion::V5,
            BranchId::Nu8,
            0,
            3_685_100.into(),
            None,
            None,
            None,
            None,
        )
        .freeze()
        .unwrap();
        let mut data = Vec::new();
        tx.write(&mut data).unwrap();
        data[8..12].copy_from_slice(&0x12345678u32.to_le_bytes());
        let branch = TransactionBranch::compatible_nu8(0x12345678).unwrap();
        let expected = Transaction::read_for_branch(&data[..], branch)
            .unwrap()
            .txid();
        let raw = RawTransaction {
            data,
            height: 3_685_010,
        };
        let (decoded, height) = decode_enhancement_payload(&raw, expected).unwrap();
        assert_eq!(decoded.txid(), expected);
        assert_eq!(height, Some(3_685_010.into()));
        assert!(decode_enhancement_payload(&raw, tx.txid()).is_err());
    }

    #[test]
    fn raw_height_out_of_u32_range_is_parse_error() {
        assert!(matches!(
            mined_height_from_raw_height(u32::MAX as u64 + 1),
            Err(SyncError::Parse(_)),
        ));
    }

    #[test]
    fn enhancement_payload_requires_matching_identity_and_valid_height() {
        let (tx, data) = transparent_fee_test_tx_and_bytes();
        let raw = RawTransaction { data, height: 100 };
        assert!(decode_enhancement_payload(&raw, tx.txid()).is_ok());
        assert!(matches!(
            decode_enhancement_payload(&raw, TxId::from_bytes([0; 32])),
            Err(SyncError::Parse(_))
        ));
        assert!(matches!(
            decode_enhancement_payload(
                &RawTransaction {
                    height: u32::MAX as u64 + 1,
                    ..raw
                },
                tx.txid()
            ),
            Err(SyncError::Parse(_))
        ));
    }
    struct FakeStatusSource {
        opens: std::sync::Arc<std::sync::atomic::AtomicUsize>,
        requests:
            std::sync::Arc<std::sync::Mutex<Vec<zakura_pir_client::status::policy::StatusRequest>>>,
        response: Result<
            zakura_pir_client::status::policy::StatusObservation,
            zakura_pir_client::status::policy::StatusError,
        >,
        /// Answers given first, in order, before `response`.
        script: std::collections::VecDeque<
            Result<
                zakura_pir_client::status::policy::StatusObservation,
                zakura_pir_client::status::policy::StatusError,
            >,
        >,
        /// Runs as each reply is given, standing in for what the reply
        /// changes in the wallet.
        on_reply: Option<Box<dyn Fn()>>,
    }
    impl zakura_pir_client::status::policy::StatusSource for FakeStatusSource {
        type Session = Self;
        async fn open(self) -> Result<Self, zakura_pir_client::status::policy::StatusError> {
            self.opens.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Ok(self)
        }
    }
    impl zakura_pir_client::status::policy::StatusSession for FakeStatusSource {
        async fn observe(
            &mut self,
            request: zakura_pir_client::status::policy::StatusRequest,
        ) -> Result<
            zakura_pir_client::status::policy::StatusObservation,
            zakura_pir_client::status::policy::StatusError,
        > {
            self.requests.lock().unwrap().push(request);
            if let Some(on_reply) = &self.on_reply {
                on_reply();
            }
            self.script.pop_front().unwrap_or(self.response)
        }
    }
    fn status_source(
        response: Result<
            zakura_pir_client::status::policy::StatusObservation,
            zakura_pir_client::status::policy::StatusError,
        >,
    ) -> FakeStatusSource {
        FakeStatusSource {
            opens: Default::default(),
            requests: Default::default(),
            response,
            script: Default::default(),
            on_reply: None,
        }
    }

    #[tokio::test]
    async fn routed_recovery_status_retains_guard_until_verified_tip() {
        use crate::wallet::sync_engine::{
            complete_verified_recovery_statuses, RefreshedTipRelation,
        };
        use zakura_pir_client::status::policy::StatusObservation;
        use zcash_client_backend::data_api::status::{
            PublicTransactionStatusRequest, TransactionStatusWork,
        };
        for private in [false, true] {
            for observation in [
                StatusObservation::NotFound,
                StatusObservation::Mempool,
                StatusObservation::Forked,
            ] {
                let file = tempfile::NamedTempFile::new().unwrap();
                let path = file.path().to_str().unwrap();
                let txid = TxId::from_bytes([0x61; 32]);
                crate::wallet::sync::populate_recovery_wallet(path, txid.as_ref(), &[1, 2, 3]);
                let mut db =
                    crate::wallet::sync::open_wallet_db(path, WalletNetwork::Test).unwrap();
                db.update_chain_tip(BlockHeight::from_u32(900_000)).unwrap();
                let conn = rusqlite::Connection::open(path).unwrap();
                conn.execute("INSERT INTO blocks (height, hash, time, sapling_tree) VALUES (900000, ?1, 0, X'000000')", [[7u8; 32].as_slice()]).unwrap();
                db.set_status_mode(if private {
                    TransactionStatusMode::Private
                } else {
                    TransactionStatusMode::Public
                });
                let work = if private {
                    db.transaction_status_work_for(txid).unwrap()
                } else {
                    TransactionStatusWork::Public(PublicTransactionStatusRequest::new(txid))
                };
                assert_eq!(matches!(work, TransactionStatusWork::Private(_)), private);
                let mut reader = super::super::status::RoutedStatusReader::new(
                    status_source(Ok(observation)),
                    status_source(Ok(observation)),
                );
                let mut ready = std::collections::HashSet::new();
                if private && matches!(observation, StatusObservation::NotFound) {
                    conn.execute("DELETE FROM blocks WHERE height = 900000", [])
                        .unwrap();
                    super::super::status::run_requests(
                        &mut reader,
                        &mut db,
                        &[work],
                        &allowed_gate(),
                        &mut Default::default(),
                        &mut false,
                        path,
                        &mut ready,
                        &|| false,
                    )
                    .await
                    .unwrap();
                    assert!(
                        ready.is_empty(),
                        "private absence without a decision hash is inconclusive"
                    );
                    assert!(
                        crate::wallet::sync::has_recovered_status_work(&conn, txid.as_ref())
                            .unwrap()
                    );
                    conn.execute("INSERT INTO blocks (height, hash, time, sapling_tree) VALUES (900000, ?1, 0, X'000000')", [[7u8; 32].as_slice()]).unwrap();
                    // A private txid is asked once per block: the retry
                    // comes with the next one.
                    super::super::content_failures::at_tip(path, 900_001);
                }
                super::super::status::run_requests(
                    &mut reader,
                    &mut db,
                    &[work],
                    &allowed_gate(),
                    &mut Default::default(),
                    &mut false,
                    path,
                    &mut ready,
                    &|| false,
                )
                .await
                .unwrap();
                assert_eq!(
                    ready,
                    std::collections::HashSet::from([txid.as_ref().to_vec()])
                );
                assert!(
                    crate::wallet::sync::has_recovered_status_work(&conn, txid.as_ref()).unwrap()
                );
                complete_verified_recovery_statuses(
                    path,
                    &ready,
                    RefreshedTipRelation::UnchangedUnverified,
                )
                .unwrap();
                assert!(
                    crate::wallet::sync::has_recovered_status_work(&conn, txid.as_ref()).unwrap()
                );
                complete_verified_recovery_statuses(path, &ready, RefreshedTipRelation::Unchanged)
                    .unwrap();
                assert!(
                    !crate::wallet::sync::has_recovered_status_work(&conn, txid.as_ref()).unwrap()
                );
                let payload: bool = conn.query_row("SELECT EXISTS (SELECT 1 FROM tx_retrieval_queue WHERE txid = ?1 AND query_type = 1)", [txid.as_ref()], |row| row.get(0)).unwrap();
                assert!(payload);
            }
        }
    }

    #[tokio::test]
    async fn incomplete_private_status_trips_feedback_gate_without_public_fallback() {
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};
        let (file, mut db, tx) =
            scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(100), false);
        rusqlite::Connection::open(file.path())
            .unwrap()
            .execute(
                "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 1)",
                rusqlite::params![tx.txid().as_ref()],
            )
            .unwrap();
        db.set_status_mode(TransactionStatusMode::Private);
        let work = vec![db.transaction_status_work_for(tx.txid()).unwrap()];
        let public = status_source(Ok(StatusObservation::NotFound));
        let public_opens = public.opens.clone();
        let private = status_source(Err(StatusError::CoverageIncomplete));
        let requests = private.requests.clone();
        let mut reader = super::super::status::RoutedStatusReader::new(public, private);
        let mut attempted = std::collections::HashSet::new();
        assert!(matches!(
            super::super::status::run_requests(
                &mut reader,
                &mut db,
                &work,
                &allowed_gate(),
                &mut attempted,
                &mut false,
                file.path().to_str().unwrap(),
                &mut std::collections::HashSet::new(),
                &|| false
            )
            .await,
            Err(SyncError::PrivateStatusCoverageIncomplete)
        ));
        assert_eq!(public_opens.load(std::sync::atomic::Ordering::SeqCst), 0);
        let requests = requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].coverage.earliest_possible_inclusion, None);
        assert_eq!(requests[0].coverage.required_through, Some(110));
        assert!(has_public_payload_work(&db, tx.txid()));
        // An inconclusive lookup cannot replace a previously mined observation with absence.
        assert_eq!(
            db.get_tx_height(tx.txid()).unwrap(),
            Some(BlockHeight::from_u32(100))
        );
    }

    /// A durable private status obligation with no payload work must still
    /// count toward a recovery-only restart, or a deferred Status PIR failure
    /// is never retried until a new block or a manual action.
    #[test]
    fn recovery_status_counts_private_status_obligations() {
        let (file, mut db, tx) =
            scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(100), false);
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        conn.execute("UPDATE transactions SET mined_height = NULL", [])
            .unwrap();
        conn.execute(
            "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 0)
             ON CONFLICT (txid, query_type) DO NOTHING",
            rusqlite::params![tx.txid().as_ref()],
        )
        .unwrap();

        db.set_status_mode(TransactionStatusMode::Private);
        let status = super::super::super::recovery_status_for(&db, "", String::new()).unwrap();
        assert_eq!(status.status, 1, "the private obligation is recovery work");

        // A public status failure fails the sync instead of being deferred, so
        // public status work never needs a recovery-only restart.
        db.set_status_mode(TransactionStatusMode::Public);
        let status = super::super::super::recovery_status_for(&db, "", String::new()).unwrap();
        assert_eq!(status.status, 0);
    }

    /// Migration creation evidence records an earliest-inclusion bound only.
    /// It queues no status or payload work, so retiring an unbroadcast run
    /// leaves nothing for a later sync to query.
    #[test]
    fn migration_creation_evidence_alone_queues_no_work() {
        use zcash_client_backend::data_api::enhance_pir::EnhancePirRead;
        use zcash_client_backend::data_api::status::TransactionStatusWrite;
        let (_file, mut db, _tx) =
            scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(100), false);
        let txid = TxId::from_bytes([0x5a; 32]);
        db.record_transaction_created(txid, BlockHeight::from_u32(90))
            .unwrap();
        for mode in [
            TransactionStatusMode::Private,
            TransactionStatusMode::Public,
        ] {
            db.set_status_mode(mode);
            assert!(!db
                .transaction_status_work()
                .unwrap()
                .iter()
                .any(|work| work.txid() == txid));
            use zcash_client_backend::data_api::enhance_pir::{
                EnhancePirWork, TransactionEnhancementWork,
            };
            assert!(!db
                .transaction_enhancement_work()
                .unwrap()
                .iter()
                .any(|work| match work {
                    TransactionEnhancementWork::Public(request) => request.txid() == txid,
                    TransactionEnhancementWork::Private(EnhancePirWork::Query(request)) => {
                        request.request_id().txid() == txid
                    }
                    TransactionEnhancementWork::Private(_) => false,
                }));
            let status = super::super::super::recovery_status_for(&db, "", String::new()).unwrap();
            assert_eq!(
                (status.status, status.queries, status.rediscovery),
                (0, 0, 0)
            );
        }
    }

    fn private_status_work_db() -> (tempfile::NamedTempFile, WalletDatabase, TxId) {
        let (file, mut db, tx) =
            scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(100), false);
        rusqlite::Connection::open(file.path())
            .unwrap()
            .execute(
                "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 1)",
                rusqlite::params![tx.txid().as_ref()],
            )
            .unwrap();
        db.set_status_mode(TransactionStatusMode::Private);
        (file, db, tx.txid())
    }

    #[tokio::test]
    async fn private_status_errors_are_deferred_for_the_session_without_failing_sync() {
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};
        for error in [
            StatusError::Unsupported,
            StatusError::Unavailable,
            StatusError::Stale,
            StatusError::Timeout,
            StatusError::Transport { code: 14 },
        ] {
            let (_file, mut db, txid) = private_status_work_db();
            let work = vec![db.transaction_status_work_for(txid).unwrap()];
            let public = status_source(Ok(StatusObservation::NotFound));
            let public_opens = public.opens.clone();
            let private = status_source(Err(error));
            let requests = private.requests.clone();
            let mut reader = super::super::status::RoutedStatusReader::new(public, private);
            let mut private_failed = false;

            assert!(
                super::super::status::run_requests(
                    &mut reader,
                    &mut db,
                    &work,
                    &allowed_gate(),
                    &mut std::collections::HashSet::new(),
                    &mut private_failed,
                    _file.path().to_str().unwrap(),
                    &mut std::collections::HashSet::new(),
                    &|| false,
                )
                .await
                .unwrap(),
                "{error:?} must not fail the sync"
            );
            assert!(private_failed, "{error:?} must latch private status off");

            // A later checkpoint in the same session starts with a fresh attempted
            // set but must not query the failed private service again.
            assert!(!super::super::status::run_requests(
                &mut reader,
                &mut db,
                &work,
                &allowed_gate(),
                &mut std::collections::HashSet::new(),
                &mut private_failed,
                _file.path().to_str().unwrap(),
                &mut std::collections::HashSet::new(),
                &|| false,
            )
            .await
            .unwrap());

            assert_eq!(requests.lock().unwrap().len(), 1, "{error:?}");
            assert_eq!(public_opens.load(std::sync::atomic::Ordering::SeqCst), 0);
            assert_eq!(
                db.transaction_status_work_for(txid).unwrap(),
                work[0],
                "{error:?} must leave the status obligation pending"
            );
            assert_eq!(
                db.get_tx_height(txid).unwrap(),
                Some(BlockHeight::from_u32(100))
            );
        }
    }

    /// A private status reply that does not decode concerns its own
    /// transaction's row, which a service could choose: the work stays for a
    /// later sync, private status stays on, and the rest of the status work
    /// is still asked.
    #[tokio::test]
    async fn a_malformed_private_status_reply_defers_only_its_transaction() {
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};
        let (_file, mut db, txid) = private_status_work_db();
        let item = db.transaction_status_work_for(txid).unwrap();
        // The same obligation twice stands in for the next transaction.
        let work = vec![item, item];
        let mut private = status_source(Ok(StatusObservation::NotFound));
        private.script.push_back(Err(StatusError::Malformed));
        let requests = private.requests.clone();
        let public = status_source(Ok(StatusObservation::NotFound));
        let mut reader = super::super::status::RoutedStatusReader::new(public, private);
        let mut private_failed = false;

        super::super::status::run_requests(
            &mut reader,
            &mut db,
            &work,
            &allowed_gate(),
            &mut std::collections::HashSet::new(),
            &mut private_failed,
            _file.path().to_str().unwrap(),
            &mut std::collections::HashSet::new(),
            &|| false,
        )
        .await
        .unwrap();

        assert!(!private_failed, "private status stays on");
        assert_eq!(requests.lock().unwrap().len(), 2, "the next item is asked");
    }

    /// A request outcome (here the service refusing with 503) is not about
    /// any row: it still defers the rest of the checkpoint's private status
    /// work and leaves the refused work in the queue for a later sync.
    #[tokio::test]
    async fn a_refused_status_request_still_defers_the_checkpoint() {
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};
        use zcash_client_backend::data_api::status::{
            PrivateTransactionStatusRequest, TransactionStatusWork,
        };
        let (file, mut db, txid) = unmined_private_status_db();
        let path = file.path().to_str().unwrap().to_owned();
        let mut work = db.transaction_status_work().unwrap();
        assert_eq!(work.len(), 1);
        let other = TxId::from_bytes([0xb2; 32]);
        work.push(TransactionStatusWork::Private(
            PrivateTransactionStatusRequest::new(other, None),
        ));
        let mut private = status_source(Ok(StatusObservation::NotFound));
        private.script.push_back(Err(StatusError::Unavailable));
        let requests = private.requests.clone();
        let mut reader = super::super::status::RoutedStatusReader::new(
            status_source(Ok(StatusObservation::NotFound)),
            private,
        );
        let mut private_failed = false;

        super::super::status::run_requests(
            &mut reader,
            &mut db,
            &work,
            &allowed_gate(),
            &mut std::collections::HashSet::new(),
            &mut private_failed,
            &path,
            &mut std::collections::HashSet::new(),
            &|| false,
        )
        .await
        .unwrap();

        let asked: Vec<_> = requests.lock().unwrap().iter().map(|r| r.txid).collect();
        assert_eq!(asked, [txid], "the 503 defers {other} to a later sync");
        assert!(private_failed, "a refusal defers private status");
        assert!(
            db.transaction_status_work()
                .unwrap()
                .iter()
                .any(
                    |work| matches!(work, TransactionStatusWork::Private(_)) && work.txid() == txid
                ),
            "the refused work stays in the queue"
        );
    }

    /// Private status work for one unmined transaction.
    fn unmined_private_status_db() -> (tempfile::NamedTempFile, WalletDatabase, TxId) {
        let (file, mut db, tx) =
            scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(100), false);
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        conn.execute("UPDATE transactions SET mined_height = NULL", [])
            .unwrap();
        conn.execute(
            "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 0)
             ON CONFLICT (txid, query_type) DO NOTHING",
            rusqlite::params![tx.txid().as_ref()],
        )
        .unwrap();
        db.set_status_mode(TransactionStatusMode::Private);
        (file, db, tx.txid())
    }

    /// No private status txid is asked twice at one block, whatever its
    /// reply. An honest "not found" for an unmined transaction leaves its work
    /// in place, as a malformed reply does; neither counts towards a
    /// recovery-only restart, and neither is asked again, until the next
    /// block. An honest "mined" completes the work, so a forged reply must not
    /// be asked again either. A request failure is not a reply: it still
    /// counts.
    #[tokio::test]
    async fn private_status_is_asked_once_per_block_whatever_the_reply() {
        use super::super::content_failures;
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};

        for (reply, counted) in [
            (Ok(StatusObservation::NotFound), false),
            (Err(StatusError::Malformed), false),
            (Err(StatusError::Unavailable), true),
        ] {
            let (file, mut db, _) = unmined_private_status_db();
            let path = file.path().to_str().unwrap().to_owned();
            content_failures::at_tip(&path, 100);
            let restart_units = |db: &WalletDatabase| {
                super::super::super::recovery_status_for(db, &path, String::new())
                    .unwrap()
                    .status
            };
            let private = status_source(reply);
            let requests = private.requests.clone();
            let mut reader = super::super::status::RoutedStatusReader::new(
                status_source(Ok(StatusObservation::NotFound)),
                private,
            );
            // One sync's status lookups.
            let mut sync = async |db: &mut WalletDatabase| {
                let work = db.transaction_status_work().unwrap();
                super::super::status::run_requests(
                    &mut reader,
                    db,
                    &work,
                    &allowed_gate(),
                    &mut std::collections::HashSet::new(),
                    &mut false,
                    &path,
                    &mut std::collections::HashSet::new(),
                    &|| false,
                )
                .await
                .unwrap();
            };
            assert_eq!(restart_units(&db), 1);
            sync(&mut db).await;
            assert_eq!(requests.lock().unwrap().len(), 1, "{reply:?}");
            assert_eq!(restart_units(&db), u32::from(counted), "{reply:?}");
            if counted {
                continue;
            }
            // Another sync at the same block, as after a resume, asks nothing.
            sync(&mut db).await;
            assert_eq!(requests.lock().unwrap().len(), 1, "{reply:?}");
            // The next block asks again.
            content_failures::at_tip(&path, 101);
            assert_eq!(restart_units(&db), 1, "{reply:?}");
            sync(&mut db).await;
            assert_eq!(requests.lock().unwrap().len(), 2, "{reply:?}");
        }
    }

    /// Work that failed on content at this chain tip is not counted towards a
    /// recovery-only restart: an honest reply would have completed it, so a
    /// bad one must not bring the next request sooner. A new block counts it
    /// again.
    #[test]
    fn content_failures_at_this_tip_do_not_count_towards_a_restart() {
        use super::super::content_failures;
        use zcash_client_backend::data_api::enhance_pir::EnhancementMode;

        let (file, db, txid) = unmined_private_status_db();
        let path = file.path().to_str().unwrap().to_owned();
        content_failures::at_tip(&path, 100);
        let status = |db: &WalletDatabase| {
            super::super::super::recovery_status_for(db, &path, String::new())
                .unwrap()
                .status
        };
        assert_eq!(status(&db), 1);
        content_failures::status_answered(&path, txid);
        assert_eq!(
            status(&db),
            0,
            "a malformed reply leaves nothing to restart for"
        );
        content_failures::at_tip(&path, 100);
        assert_eq!(status(&db), 0, "the same block");
        content_failures::at_tip(&path, 101);
        assert_eq!(status(&db), 1, "the next block asks again");

        // One private Enhance query.
        let (_dir, path, request) =
            crate::wallet::sync::private_shielding_tests::wallet_with_a_private_memo_query();
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            crate::wallet::network::WalletNetwork::Regtest,
            crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        db.set_enhancement_mode(EnhancementMode::PrivateIronwood);
        db.set_status_mode(TransactionStatusMode::Private);
        content_failures::at_tip(&path, 100);
        let queries = |db: &WalletDatabase| {
            super::super::super::recovery_status_for(db, &path, String::new())
                .unwrap()
                .queries
        };
        assert_eq!(queries(&db), 1);
        content_failures::enhance(&path, [request]);
        assert_eq!(
            queries(&db),
            0,
            "an unreadable reply leaves nothing to restart for"
        );
        content_failures::at_tip(&path, 101);
        assert_eq!(queries(&db), 1, "the next block asks again");
    }

    /// A row without the transaction's status record is a reply about that
    /// transaction. It waits for the next block like any other answer: it is
    /// neither counted towards a restart nor asked again at this tip.
    #[tokio::test]
    async fn a_missing_status_record_waits_for_the_next_block() {
        use super::super::content_failures;
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};

        let (file, mut db, _) = unmined_private_status_db();
        let path = file.path().to_str().unwrap().to_owned();
        content_failures::at_tip(&path, 100);
        let private = status_source(Err(StatusError::CoverageIncomplete));
        let requests = private.requests.clone();
        let mut reader = super::super::status::RoutedStatusReader::new(
            status_source(Ok(StatusObservation::NotFound)),
            private,
        );
        let mut sync = async |db: &mut WalletDatabase| {
            let work = db.transaction_status_work().unwrap();
            super::super::status::run_requests(
                &mut reader,
                db,
                &work,
                &allowed_gate(),
                &mut std::collections::HashSet::new(),
                &mut false,
                &path,
                &mut std::collections::HashSet::new(),
                &|| false,
            )
            .await
        };
        assert!(matches!(
            sync(&mut db).await,
            Err(SyncError::PrivateStatusCoverageIncomplete)
        ));
        let restart_units = |db: &WalletDatabase| {
            super::super::super::recovery_status_for(db, &path, String::new())
                .unwrap()
                .status
        };
        assert_eq!(restart_units(&db), 0);
        sync(&mut db).await.unwrap();
        assert_eq!(requests.lock().unwrap().len(), 1, "not asked again here");

        content_failures::at_tip(&path, 101);
        assert_eq!(restart_units(&db), 1, "the next block counts it");
        let _ = sync(&mut db).await;
        assert_eq!(requests.lock().unwrap().len(), 2, "and asks it");
    }

    /// The fixture transaction with `expiry` as its expiry height, which
    /// gives it its own txid.
    fn expiring_test_tx(expiry: u32) -> (Transaction, Vec<u8>) {
        let (_, mut raw) = transparent_fee_test_tx_and_bytes();
        // A v4 transaction ends with expiry (4), value balance (8) and three
        // empty counts.
        let at = raw.len() - 15;
        raw[at..at + 4].copy_from_slice(&expiry.to_le_bytes());
        (Transaction::read(&raw[..], BranchId::Sapling).unwrap(), raw)
    }

    /// Queues private status work for a transaction this wallet built at
    /// height 105 that expires at `expiry`, as a sent ZIP 320 payment round
    /// has. `reconfirm_mined` keeps the work eligible however old it is.
    fn queue_created_status(path: &std::path::Path, expiry: u32) -> TxId {
        let (tx, raw) = expiring_test_tx(expiry);
        let conn = rusqlite::Connection::open(path).unwrap();
        conn.execute(
            "INSERT INTO transactions
                (txid, raw, expiry_height, target_height, min_observed_height)
             VALUES (?1, ?2, ?3, 105, 105)
             ON CONFLICT (txid) DO UPDATE SET
                expiry_height = excluded.expiry_height, target_height = 105",
            rusqlite::params![tx.txid().as_ref(), raw, expiry],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO tx_retrieval_queue (txid, query_type, reconfirm_mined)
             VALUES (?1, 0, 1)",
            rusqlite::params![tx.txid().as_ref()],
        )
        .unwrap();
        tx.txid()
    }

    /// A transaction this wallet built is absent from the status snapshot
    /// until it is mined. Its missing record does not fail the sync: the
    /// other lookups are still asked, and it waits for the next block like
    /// any other answer.
    #[tokio::test]
    async fn a_missing_record_of_a_created_transaction_waits_without_failing_the_sync() {
        use super::super::content_failures;
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};

        let (file, mut db, imported) = unmined_private_status_db();
        let path = file.path().to_str().unwrap().to_owned();
        // Leave only work the wallet created.
        rusqlite::Connection::open(file.path())
            .unwrap()
            .execute(
                "DELETE FROM tx_retrieval_queue WHERE txid = ?1",
                [imported.as_ref()],
            )
            .unwrap();
        queue_created_status(file.path(), 150);
        queue_created_status(file.path(), 151);
        content_failures::at_tip(&path, 100);
        let private = status_source(Err(StatusError::CoverageIncomplete));
        let requests = private.requests.clone();
        let public = status_source(Ok(StatusObservation::NotFound));
        let public_opens = public.opens.clone();
        let mut reader = super::super::status::RoutedStatusReader::new(public, private);
        let mut sync = async |db: &mut WalletDatabase| {
            let work = db.transaction_status_work().unwrap();
            super::super::status::run_requests(
                &mut reader,
                db,
                &work,
                &allowed_gate(),
                &mut std::collections::HashSet::new(),
                &mut false,
                &path,
                &mut std::collections::HashSet::new(),
                &|| false,
            )
            .await
        };
        let restart_units = |db: &WalletDatabase| {
            super::super::super::recovery_status_for(db, &path, String::new())
                .unwrap()
                .status
        };

        sync(&mut db).await.unwrap();
        assert_eq!(requests.lock().unwrap().len(), 2, "both are asked");
        assert_eq!(
            requests.lock().unwrap()[0]
                .coverage
                .earliest_possible_inclusion,
            Some(105)
        );
        assert_eq!(restart_units(&db), 0);
        sync(&mut db).await.unwrap();
        assert_eq!(requests.lock().unwrap().len(), 2, "not asked again here");

        content_failures::at_tip(&path, 101);
        assert_eq!(restart_units(&db), 2, "the next block counts them");
        sync(&mut db).await.unwrap();
        assert_eq!(requests.lock().unwrap().len(), 4, "and asks them");
        assert_eq!(public_opens.load(std::sync::atomic::Ordering::SeqCst), 0);
        assert_eq!(db.transaction_status_work().unwrap().len(), 2);
    }

    /// The wait is bounded by the wallet's own data. Status work revived for a
    /// transaction that expired long ago would otherwise be asked at every
    /// block, so it keeps the feedback gate.
    #[tokio::test]
    async fn a_created_transaction_long_past_expiry_keeps_the_feedback_gate() {
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};

        // The fixture's chain tip is 110.
        for (expiry, waits) in [(11, true), (10, false), (0, false)] {
            let (file, mut db, imported) = unmined_private_status_db();
            rusqlite::Connection::open(file.path())
                .unwrap()
                .execute(
                    "DELETE FROM tx_retrieval_queue WHERE txid = ?1",
                    [imported.as_ref()],
                )
                .unwrap();
            queue_created_status(file.path(), expiry);
            let mut reader = super::super::status::RoutedStatusReader::new(
                status_source(Ok(StatusObservation::NotFound)),
                status_source(Err(StatusError::CoverageIncomplete)),
            );
            let work = db.transaction_status_work().unwrap();
            assert_eq!(work.len(), 1, "expiry {expiry}");
            let result = super::super::status::run_requests(
                &mut reader,
                &mut db,
                &work,
                &allowed_gate(),
                &mut std::collections::HashSet::new(),
                &mut false,
                file.path().to_str().unwrap(),
                &mut std::collections::HashSet::new(),
                &|| false,
            )
            .await;
            if waits {
                result.unwrap();
            } else {
                assert!(
                    matches!(result, Err(SyncError::PrivateStatusCoverageIncomplete)),
                    "expiry {expiry}: {result:?}"
                );
            }
        }
    }

    /// Through a whole checkpoint: after the missing record of a created
    /// transaction, the checkpoint succeeds and its payload drain still runs.
    #[tokio::test]
    async fn a_checkpoint_continues_past_a_created_transaction_without_a_record() {
        use super::super::content_failures;
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        use zakura_pir_client::status::policy::StatusError;
        use zcash_client_backend::data_api::transparent_ledger::TransparentLedgerMode;
        use zcash_client_backend::data_api::WalletRead;

        let (_dir, path, _) =
            crate::wallet::sync::private_shielding_tests::wallet_with_a_private_memo_query();
        let network = WalletNetwork::Regtest;
        let policy = super::super::EnhancementPolicy::current(network)
            .with_private_queries()
            .with_transparent_mode(TransparentLedgerMode::PrivateRequired);
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            network,
            crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        let tip = u32::from(db.chain_height().unwrap().unwrap());
        queue_created_status(std::path::Path::new(&path), tip + 20);
        let status = status_source(Err(StatusError::CoverageIncomplete));
        let requests = status.requests.clone();
        let mut lwd = CapturingLwd::start(Vec::new()).await;
        let enhance = RefusingEnhance::default();
        content_failures::at_tip(&path, 1_000);

        let mut session = super::EnhancementSession::with_policy(network, &path, policy);
        session.payload.set_endpoint("https://example.test");
        session
            .checkpoint_with(&mut db, &mut lwd.client, None, status, &enhance, &|| false)
            .await
            .unwrap();
        assert_eq!(requests.lock().unwrap().len(), 1, "the status is asked");
        assert!(
            enhance.0.load(std::sync::atomic::Ordering::SeqCst) > 0,
            "the payload drain still asks the memo query"
        );
    }

    /// An Enhance transport that refuses every request and counts them.
    #[derive(Default)]
    struct RefusingEnhance(std::sync::atomic::AtomicUsize);

    impl zakura_pir_client::enhance::transport::Transport for RefusingEnhance {
        async fn execute(
            &self,
            _: zakura_pir_client::enhance::transport::Request,
        ) -> Result<
            zakura_pir_client::enhance::transport::ResponseBody,
            zakura_pir_client::enhance::ClientError,
        > {
            self.0.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Err(zakura_pir_client::enhance::ClientError::Transport(
                "offline".into(),
            ))
        }
    }

    /// A status reply that makes a transaction mined unlocks its Enhance
    /// query. Through whole checkpoints: the query is not asked in the
    /// checkpoint whose reply created it, nor in another checkpoint at the
    /// same block, and it does not count towards a recovery-only restart
    /// there. The next block counts it and asks it. Whether more lookups
    /// follow never depends on what a reply said.
    #[tokio::test]
    async fn work_a_status_reply_unlocks_waits_for_the_next_block() {
        use super::super::content_failures;
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        use zakura_pir_client::status::policy::StatusObservation;
        use zcash_client_backend::data_api::transparent_ledger::TransparentLedgerMode;

        let (_dir, path, _) =
            crate::wallet::sync::private_shielding_tests::wallet_with_a_private_memo_query();
        let network = WalletNetwork::Regtest;
        let conn = rusqlite::Connection::open(&path).unwrap();
        let (txid, height): (Vec<u8>, u32) = conn
            .query_row(
                "SELECT q.txid, t.mined_height FROM tx_retrieval_queue q
                 JOIN transactions t ON t.txid = q.txid WHERE q.query_type = 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap();
        // The query appears only when the status reply arrives.
        conn.execute("DELETE FROM tx_retrieval_queue WHERE query_type = 1", [])
            .unwrap();
        // Status is asked for transactions the wallet does not see mined.
        conn.execute(
            "UPDATE transactions SET mined_height = NULL WHERE txid = ?1",
            [&txid],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 0)",
            [&txid],
        )
        .unwrap();
        let mut status = status_source(Ok(StatusObservation::Mined(BlockHeight::from_u32(height))));
        let requests = status.requests.clone();
        let unlock_path = path.clone();
        let unlock_txid = txid.clone();
        status.on_reply = Some(Box::new(move || {
            rusqlite::Connection::open(&unlock_path)
                .unwrap()
                .execute(
                    "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 1)
                     ON CONFLICT (txid, query_type) DO NOTHING",
                    [&unlock_txid],
                )
                .unwrap();
        }));

        let policy = super::super::EnhancementPolicy::current(network)
            .with_private_queries()
            .with_transparent_mode(TransparentLedgerMode::PrivateRequired);
        let session = || {
            let mut session = super::EnhancementSession::with_policy(network, &path, policy);
            session.payload.set_endpoint("https://example.test");
            session
        };
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            network,
            crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        let mut lwd = CapturingLwd::start(Vec::new()).await;
        let enhance = RefusingEnhance::default();
        let queries = |db: &mut WalletDatabase| {
            policy.configure_db(db);
            super::super::super::recovery_status_for(db, &path, String::new())
                .unwrap()
                .queries
        };
        let tip = 1_000;
        content_failures::at_tip(&path, tip);

        session()
            .checkpoint_with(&mut db, &mut lwd.client, None, status, &enhance, &|| false)
            .await
            .unwrap();
        assert_eq!(requests.lock().unwrap().len(), 1, "the status is asked");
        assert_eq!(queries(&mut db), 0, "the unlocked query is not counted");
        assert_eq!(enhance.0.load(std::sync::atomic::Ordering::SeqCst), 0);

        // Another checkpoint at the same block.
        session()
            .checkpoint_with(
                &mut db,
                &mut lwd.client,
                None,
                status_source(Ok(StatusObservation::NotFound)),
                &enhance,
                &|| false,
            )
            .await
            .unwrap();
        assert_eq!(queries(&mut db), 0);
        assert_eq!(enhance.0.load(std::sync::atomic::Ordering::SeqCst), 0);

        // The next block.
        content_failures::at_tip(&path, tip + 1);
        assert_eq!(queries(&mut db), 1, "the next block counts it");
        session()
            .checkpoint_with(
                &mut db,
                &mut lwd.client,
                None,
                status_source(Ok(StatusObservation::NotFound)),
                &enhance,
                &|| false,
            )
            .await
            .unwrap();
        assert!(
            enhance.0.load(std::sync::atomic::Ordering::SeqCst) > 0,
            "and asks it"
        );
    }

    /// A scanned batch that does not check the chain tip asks no status; the
    /// next batch that checks it does.
    #[tokio::test]
    async fn status_waits_for_a_batch_that_checks_the_tip() {
        use super::super::content_failures;
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        use zakura_pir_client::status::policy::StatusObservation;
        use zcash_client_backend::data_api::transparent_ledger::TransparentLedgerMode;

        let (_dir, path, _) =
            crate::wallet::sync::private_shielding_tests::wallet_with_a_private_memo_query();
        let network = WalletNetwork::Regtest;
        let conn = rusqlite::Connection::open(&path).unwrap();
        let txid: Vec<u8> = conn
            .query_row(
                "SELECT txid FROM tx_retrieval_queue WHERE query_type = 1",
                [],
                |row| row.get(0),
            )
            .unwrap();
        conn.execute("DELETE FROM tx_retrieval_queue WHERE query_type = 1", [])
            .unwrap();
        conn.execute(
            "UPDATE transactions SET mined_height = NULL WHERE txid = ?1",
            [&txid],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO tx_retrieval_queue (txid, query_type) VALUES (?1, 0)",
            [&txid],
        )
        .unwrap();
        let policy = super::super::EnhancementPolicy::current(network)
            .with_private_queries()
            .with_transparent_mode(TransparentLedgerMode::PrivateRequired);
        let mut session = super::EnhancementSession::with_policy(network, &path, policy);
        session.payload.set_endpoint("https://example.test");
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            network,
            crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        let mut lwd = CapturingLwd::start(Vec::new()).await;
        let enhance = RefusingEnhance::default();
        content_failures::at_tip(&path, 1_000);

        let between = status_source(Ok(StatusObservation::NotFound));
        let asked_between = between.requests.clone();
        session.status_due = false;
        session
            .checkpoint_with(&mut db, &mut lwd.client, None, between, &enhance, &|| false)
            .await
            .unwrap();
        assert!(
            asked_between.lock().unwrap().is_empty(),
            "no status between tip checks"
        );

        let checked = status_source(Ok(StatusObservation::NotFound));
        let asked_checked = checked.requests.clone();
        session.status_due = true;
        session
            .checkpoint_with(&mut db, &mut lwd.client, None, checked, &enhance, &|| false)
            .await
            .unwrap();
        assert_eq!(
            asked_checked.lock().unwrap().len(),
            1,
            "the batch that checks the tip asks it"
        );
    }

    /// After an absence, scanning passes a payment's expiry height by more than
    /// 100 blocks before the first status lookup can run. The backend offers
    /// the lookup no more, so the checkpoint asks it anyway, until one answer.
    #[tokio::test]
    async fn a_status_the_backend_stopped_offering_is_asked_until_answered() {
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        use zcash_client_backend::data_api::transparent_ledger::TransparentLedgerMode;

        const TIP: u32 = 110;
        for (mined, private) in [(true, false), (false, false), (true, true)] {
            let (file, mut db, tx) =
                scanned_transaction_missing_fee_test_db(BlockHeight::from_u32(TIP - 10), false);
            let path = file.path().to_str().unwrap();
            let conn = rusqlite::Connection::open(path).unwrap();
            conn.execute(
                "DELETE FROM tx_retrieval_queue WHERE txid = ?1",
                [tx.txid().as_ref()],
            )
            .unwrap();
            let txid = queue_created_status(file.path(), TIP - 105);
            conn.execute("UPDATE tx_retrieval_queue SET reconfirm_mined = 0", [])
                .unwrap();
            for height in 1..=TIP {
                conn.execute(
                    "INSERT INTO blocks (height, hash, time, sapling_tree,
                         sapling_commitment_tree_size, orchard_commitment_tree_size,
                         ironwood_commitment_tree_size)
                     VALUES (?1, ?2, 0, x'00', 0, 0, 0)",
                    rusqlite::params![height, [height as u8; 32].as_slice()],
                )
                .unwrap();
            }
            conn.execute("DELETE FROM scan_queue", []).unwrap();
            conn.execute(
                "INSERT INTO scan_queue (block_range_start, block_range_end, priority)
                 VALUES (1, ?1, 10)",
                [TIP + 1],
            )
            .unwrap();
            assert!(db.transaction_status_work().unwrap().is_empty(), "dormant");

            let _mode = private.then(|| {
                super::super::test_mode::set(path, TransparentLedgerMode::PrivateRequired)
            });
            let (_, raw) = expiring_test_tx(TIP - 105);
            let served = if mined { *txid.as_ref() } else { [9; 32] };
            let mut lwd =
                CapturingLwd::start_serving(vec![(served, raw, 4)], TIP.into(), |_| {}).await;
            let mut session = super::EnhancementSession::new(WalletNetwork::Regtest, path);
            // A server that cannot answer does not fail the sync.
            let channel =
                tonic::transport::Endpoint::from_static("http://127.0.0.1:1").connect_lazy();
            session
                .run_checkpoint(
                    &mut db,
                    &mut CompactTxStreamerClient::new(channel),
                    None,
                    &|| false,
                )
                .await
                .unwrap();
            // The rest of this sync does not ask again; the next one does.
            session
                .run_checkpoint(&mut db, &mut lwd.client, None, &|| false)
                .await
                .unwrap();
            assert_eq!(lwd.count("/GetTransaction"), 0, "deferred to the next sync");
            let mut session = super::EnhancementSession::new(WalletNetwork::Regtest, path);
            for _ in 0..2 {
                session
                    .run_checkpoint(&mut db, &mut lwd.client, None, &|| false)
                    .await
                    .unwrap();
            }

            let state: (Option<u32>, Option<u32>, bool) = conn
                .query_row(
                    "SELECT mined_height, confirmed_unmined_at_height,
                         EXISTS (SELECT 1 FROM tx_retrieval_queue q
                                 WHERE q.txid = t.txid AND q.query_type = 0)
                     FROM transactions t WHERE txid = ?1",
                    [txid.as_ref()],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
                )
                .unwrap();
            let case = format!("mined {mined}, private {private}");
            if private {
                assert_eq!(lwd.count("/GetTransaction"), 0, "{case}");
                assert_eq!(state, (None, None, true), "{case}");
            } else {
                assert_eq!(lwd.count("/GetTransaction"), 1, "{case}: asked once");
                let answer = if mined {
                    (Some(4), None)
                } else {
                    (None, Some(TIP))
                };
                assert_eq!((state.0, state.1), answer, "{case}");
            }
        }
    }

    /// Newly queued payload work is eligible without an artificial first-query delay.
    #[test]
    fn a_new_enhance_position_is_eligible_without_a_first_query_delay() {
        use zcash_client_backend::data_api::enhance_pir::EnhancementMode;
        let (dir, due, _) =
            crate::wallet::sync::private_shielding_tests::wallet_with_a_private_memo_query();
        // Read a fresh wallet handle before any write.
        let path = dir.path().join("fresh.db").to_str().unwrap().to_owned();
        std::fs::copy(&due, &path).unwrap();
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            crate::wallet::network::WalletNetwork::Regtest,
            crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        db.set_enhancement_mode(EnhancementMode::PrivateIronwood);
        db.set_status_mode(TransactionStatusMode::Private);
        let status = super::super::super::recovery_status_for(&db, &path, String::new()).unwrap();
        assert_eq!(status.queries, 1, "new work is eligible immediately");
        assert_eq!(status.suspended, 0, "no artificial wait is suspended");
    }

    #[tokio::test]
    async fn local_storage_status_errors_fail_sync_without_deferring() {
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};
        let (_file, mut db, txid) = private_status_work_db();
        let work = vec![db.transaction_status_work_for(txid).unwrap()];
        let public = status_source(Ok(StatusObservation::NotFound));
        let public_opens = public.opens.clone();
        let mut reader = super::super::status::RoutedStatusReader::new(
            public,
            status_source(Err(StatusError::LocalStorage)),
        );
        let mut private_failed = false;

        let result = super::super::status::run_requests(
            &mut reader,
            &mut db,
            &work,
            &allowed_gate(),
            &mut std::collections::HashSet::new(),
            &mut private_failed,
            _file.path().to_str().unwrap(),
            &mut std::collections::HashSet::new(),
            &|| false,
        )
        .await;

        assert!(
            matches!(result, Err(SyncError::Db(_))),
            "a local read failure must fail the sync, got {result:?}"
        );
        assert!(!private_failed, "a local failure is not a service outage");
        assert_eq!(public_opens.load(std::sync::atomic::Ordering::SeqCst), 0);
        assert_eq!(
            db.transaction_status_work_for(txid).unwrap(),
            work[0],
            "the status obligation stays pending"
        );
    }

    #[tokio::test]
    async fn public_status_errors_still_fail_sync() {
        use zakura_pir_client::status::policy::{StatusError, StatusObservation};
        use zcash_client_backend::data_api::status::{
            PublicTransactionStatusRequest, TransactionStatusWork,
        };
        let (_file, mut db, txid) = private_status_work_db();
        let work = vec![TransactionStatusWork::Public(
            PublicTransactionStatusRequest::new(txid),
        )];
        let mut reader = super::super::status::RoutedStatusReader::new(
            status_source(Err(StatusError::Unavailable)),
            status_source(Ok(StatusObservation::NotFound)),
        );
        let mut private_failed = false;
        assert!(matches!(
            super::super::status::run_requests(
                &mut reader,
                &mut db,
                &work,
                &allowed_gate(),
                &mut std::collections::HashSet::new(),
                &mut private_failed,
                _file.path().to_str().unwrap(),
                &mut std::collections::HashSet::new(),
                &|| false,
            )
            .await,
            Err(SyncError::Network(_))
        ));
        assert!(!private_failed);
    }

    #[tokio::test]
    async fn policy_transition_withholds_remaining_public_status_work() {
        use zakura_pir_client::status::policy::StatusObservation;
        use zcash_client_backend::data_api::status::{
            PublicTransactionStatusRequest, TransactionStatusWork,
        };
        let (file, mut db, private_txid) = private_status_work_db();
        let path = file.path().to_str().unwrap().to_owned();
        // The first public request asks about a stored mined transaction, so a
        // persisted absence would visibly clear its height.
        let first = private_txid;
        let second = TxId::from_bytes([0x72; 32]);
        let private_work = db.transaction_status_work_for(private_txid).unwrap();
        let work = vec![
            TransactionStatusWork::Public(PublicTransactionStatusRequest::new(first)),
            TransactionStatusWork::Public(PublicTransactionStatusRequest::new(second)),
        ];
        let gate = crate::wallet::sync_engine::TransparentLookupGate::for_wallet(
            super::super::EnhancementPolicy::for_preference(WalletNetwork::Regtest, false)
                .public_transparent_lookups(&db)
                .unwrap(),
            &path,
            WalletNetwork::Regtest,
        )
        .unwrap();
        // Another connection toggles private queries on and off as the first
        // public request is dispatched. The wallet ends Public, so only the
        // generation change revokes the captured lookups.
        let _transition = crate::wallet::sync_engine::test_lwd::transition_on_first_dispatch(
            &path,
            WalletNetwork::Regtest,
        );
        let public = status_source(Ok(StatusObservation::NotFound));
        let public_requests = public.requests.clone();
        let public = super::super::status::gated(public, gate.clone());
        let private = status_source(Ok(StatusObservation::Mined(BlockHeight::from_u32(100))));
        let private_requests = private.requests.clone();
        let mut reader = super::super::status::RoutedStatusReader::new(public, private);
        let mut attempted = std::collections::HashSet::new();

        assert!(super::super::status::run_requests(
            &mut reader,
            &mut db,
            &work,
            &gate,
            &mut attempted,
            &mut false,
            &path,
            &mut std::collections::HashSet::new(),
            &|| false,
        )
        .await
        .unwrap());

        let public_txids: Vec<_> = public_requests
            .lock()
            .unwrap()
            .iter()
            .map(|r| r.txid)
            .collect();
        assert_eq!(
            public_txids,
            vec![first],
            "no public dispatch after the transition"
        );
        assert_eq!(
            db.get_tx_height(first).unwrap(),
            Some(BlockHeight::from_u32(100)),
            "an absence answered after the transition is not persisted"
        );
        assert!(
            !attempted.contains(&second),
            "withheld work stays unattempted"
        );

        // A later pass under the revoked lookups treats public work as not actionable.
        assert!(!super::super::status::run_requests(
            &mut reader,
            &mut db,
            &work[1..2],
            &gate,
            &mut attempted,
            &mut false,
            &path,
            &mut std::collections::HashSet::new(),
            &|| false,
        )
        .await
        .unwrap());
        assert_eq!(public_requests.lock().unwrap().len(), 1);

        // Private work is unaffected by the revoked public lookups.
        super::super::status::run_requests(
            &mut reader,
            &mut db,
            &[private_work],
            &gate,
            &mut std::collections::HashSet::new(),
            &mut false,
            &path,
            &mut std::collections::HashSet::new(),
            &|| false,
        )
        .await
        .unwrap();
        assert_eq!(
            private_requests.lock().unwrap().len(),
            1,
            "private work continues"
        );
    }

    #[tokio::test]
    async fn status_work_variant_selects_source_and_preserves_coverage_context() {
        use zakura_pir_client::status::policy::StatusObservation;
        use zcash_client_backend::data_api::status::{
            PrivateTransactionStatusRequest, PublicTransactionStatusRequest, TransactionStatusWork,
        };
        let public = status_source(Ok(StatusObservation::Mempool));
        let private = status_source(Ok(StatusObservation::Mined(BlockHeight::from_u32(100))));
        let public_requests = public.requests.clone();
        let private_requests = private.requests.clone();
        let mut reader = super::super::status::RoutedStatusReader::new(public, private);
        let txid = TxId::from_bytes([42; 32]);
        let work = TransactionStatusWork::Private(PrivateTransactionStatusRequest::new(
            txid,
            Some(BlockHeight::from_u32(80)),
        ));
        assert_eq!(
            reader.observe(work, Some(110)).await,
            Ok(StatusObservation::Mined(BlockHeight::from_u32(100)))
        );
        assert!(public_requests.lock().unwrap().is_empty());
        let request = private_requests.lock().unwrap()[0];
        assert_eq!(request.coverage.earliest_possible_inclusion, Some(80));
        assert_eq!(request.coverage.required_through, Some(110));
        assert_eq!(
            reader
                .observe(
                    TransactionStatusWork::Public(PublicTransactionStatusRequest::new(txid)),
                    None
                )
                .await,
            Ok(StatusObservation::Mempool)
        );
        assert_eq!(public_requests.lock().unwrap().len(), 1);
        assert_eq!(private_requests.lock().unwrap().len(), 1);
    }

    #[test]
    fn received_transaction_is_not_selected_for_fee_backfill() {
        let mined_height = BlockHeight::from_u32(500);
        let (file, _db, _tx) = scanned_transaction_missing_fee_test_db(mined_height, false);

        assert!(
            stored_transaction_ids_missing_fee(file.path().to_str().unwrap())
                .unwrap()
                .is_empty()
        );
    }

    fn stored_fee(db: &tempfile::NamedTempFile, tx: &Transaction) -> Option<i64> {
        rusqlite::Connection::open(db.path())
            .unwrap()
            .query_row(
                "SELECT fee FROM transactions WHERE txid = ?1",
                rusqlite::params![tx.txid().as_ref()],
                |row| row.get(0),
            )
            .unwrap()
    }

    fn transparent_parent_raw(value: u64) -> Vec<u8> {
        // A v1 transaction whose only output is the requested prevout value.
        let mut parent = 1u32.to_le_bytes().to_vec();
        parent.push(1);
        parent.extend_from_slice(&[9; 32]);
        parent.extend_from_slice(&0u32.to_le_bytes());
        parent.push(0);
        parent.extend_from_slice(&u32::MAX.to_le_bytes());
        parent.push(1);
        parent.extend_from_slice(&value.to_le_bytes());
        parent.push(0);
        parent.extend_from_slice(&0u32.to_le_bytes());
        parent
    }

    #[test]
    fn transparent_fee_comes_from_wallet_output_already_known() {
        let tx = transparent_fee_test_tx();
        let db = transparent_fee_test_db(&tx, 12_449_548);
        let prevout = tx.transparent_bundle().unwrap().vin[0].prevout().clone();
        let conn = rusqlite::Connection::open(db.path()).unwrap();
        conn.execute(
            "INSERT INTO transactions (txid, raw, fee) VALUES (?1, NULL, NULL)",
            rusqlite::params![prevout.hash().as_slice()],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO transparent_received_outputs (transaction_id, output_index, value_zat)
             VALUES (?1, ?2, ?3)",
            rusqlite::params![conn.last_insert_rowid(), prevout.n(), 12_449_548u64],
        )
        .unwrap();
        drop(conn);

        fill_fee_from_local(db.path().to_str().unwrap(), &tx).unwrap();
        assert_eq!(stored_fee(&db, &tx), Some(40_000));
    }

    #[test]
    fn transparent_fee_comes_from_parent_raw_already_stored() {
        let tx = transparent_fee_test_tx();
        let db = transparent_fee_test_db(&tx, 12_449_548);
        let prevout = tx.transparent_bundle().unwrap().vin[0].prevout().clone();
        assert_eq!(prevout.n(), 0);
        rusqlite::Connection::open(db.path())
            .unwrap()
            .execute(
                "INSERT INTO transactions (txid, raw, fee) VALUES (?1, ?2, NULL)",
                rusqlite::params![
                    prevout.hash().as_slice(),
                    transparent_parent_raw(12_449_548)
                ],
            )
            .unwrap();

        fill_fee_from_local(db.path().to_str().unwrap(), &tx).unwrap();
        assert_eq!(stored_fee(&db, &tx), Some(40_000));
    }

    #[test]
    fn missing_parent_leaves_transparent_fee_unknown() {
        let tx = transparent_fee_test_tx();
        let db = transparent_fee_test_db(&tx, 12_449_548);

        fill_fee_from_local(db.path().to_str().unwrap(), &tx).unwrap();
        assert_eq!(stored_fee(&db, &tx), None);
    }
}
