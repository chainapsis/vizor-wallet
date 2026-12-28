//! Restore the sent side of a mined Ironwood transfer shared by two accounts.
//! Account deletion can remove the sender's records while the recipient retains
//! the complete transaction. Replay local bytes without requesting a txid.

use rusqlite::Connection;
use zcash_client_backend::{
    data_api::{ll::LowLevelWalletRead, DecryptedTransaction, WalletRead, WalletWrite},
    decrypt_transaction_with_switched_keys, DecryptedOutput, TransferType,
};
use zcash_client_sqlite::{error::SqliteClientError, AccountUuid};
use zcash_primitives::transaction::TxId;

use crate::wallet::{
    db::{open_readonly_conn_with_timeout, with_wallet_db_write_lock, SYNC_DB_BUSY_TIMEOUT},
    network::WalletNetwork,
    sync_engine::WalletDatabase,
};

/// Only consider unresolved payments. In particular, never replace a recipient
/// address retained from the original send, or promote an old network request
/// to the current policy generation.
fn candidates(conn: &Connection) -> rusqlite::Result<Vec<TxId>> {
    let mut stmt = conn.prepare(
        "SELECT t.txid
         FROM tx_retrieval_queue q JOIN transactions t ON t.txid = q.txid
         WHERE q.query_type = 1 AND q.dependent_transaction_id IS NULL
           AND t.raw IS NOT NULL AND t.mined_height > 0
           AND NOT EXISTS (
             SELECT 1 FROM sent_notes sn WHERE sn.transaction_id = t.id_tx
               AND (sn.to_address IS NOT NULL OR sn.to_account_id IS NOT sn.from_account_id)
           )
           AND EXISTS (
             SELECT 1 FROM ironwood_received_note_spends s
             JOIN ironwood_received_notes spent ON spent.id = s.ironwood_received_note_id
             JOIN ironwood_received_notes received ON received.transaction_id = s.transaction_id
             WHERE s.transaction_id = t.id_tx AND spent.account_id != received.account_id
               AND received.recipient_key_scope = 0 AND received.value > 0
               AND NOT EXISTS (
                 SELECT 1 FROM sent_notes sn WHERE sn.transaction_id = t.id_tx
                  AND sn.output_pool = 4 AND sn.output_index = received.action_index
               )
           )",
    )?;
    let rows = stmt.query_map([], |r| r.get(0).map(TxId::from_bytes))?;
    rows.collect()
}

type Output = DecryptedOutput<(orchard::Note, orchard::ValuePool), AccountUuid>;

/// The SDK can decrypt a shared output twice. Its sent-note upsert keeps the
/// first address, but its key map has no stable iteration order. Prefer the
/// sender's shielded receiver over a recipient-side address that can include
/// an unrelated transparent receiver. Keep both records for account linkage.
fn ordered_outputs(outputs: &[Output], sender: AccountUuid) -> Option<Vec<Output>> {
    // Leave unpaired outputs, multi-recipient payments, and mixed funding to
    // the ordinary enhancement paths. Never infer a recipient from the debit.
    let mut outgoing = None;
    let mut incoming = None;
    for output in outputs {
        match output.transfer_type() {
            TransferType::Outgoing if *output.account() == sender && outgoing.is_none() => {
                outgoing = Some(output);
            }
            TransferType::Incoming if *output.account() != sender && incoming.is_none() => {
                incoming = Some(output);
            }
            TransferType::AccountInternal if *output.account() == sender => {}
            _ => return None,
        }
    }
    let (outgoing, incoming) = (outgoing?, incoming?);
    if incoming.index() != outgoing.index() || incoming.note() != outgoing.note() {
        return None;
    }

    let mut ordered: Vec<_> = outputs
        .iter()
        .map(|out| {
            DecryptedOutput::new(
                out.index(),
                *out.note(),
                out.value_pool(),
                *out.account(),
                out.memo().clone(),
                out.transfer_type(),
            )
        })
        .collect();
    ordered.sort_by_key(|out| out.transfer_type() != TransferType::Outgoing);
    Some(ordered)
}

fn recover(
    db: &mut WalletDatabase,
    network: WalletNetwork,
    txid: TxId,
) -> Result<(), SqliteClientError> {
    db.transactionally(|wallet| {
        let Some(height) = wallet.get_tx_height(txid)? else {
            return Ok(());
        };
        let Some(tx) = wallet.get_transaction(txid)? else {
            return Ok(());
        };
        if tx.txid() != txid
            || tx.ironwood_bundle().is_none()
            || tx.transparent_bundle().is_some()
            || tx.sapling_bundle().is_some()
            || tx.orchard_bundle().is_some()
            || tx.pq_parts().is_some()
        {
            return Ok(());
        }
        let mut funders = wallet.get_funding_accounts(&tx)?.into_iter();
        let (Some(sender), None) = (funders.next(), funders.next()) else {
            return Ok(());
        };
        let decrypted = decrypt_transaction_with_switched_keys(
            &network,
            Some(height),
            wallet.chain_height()?,
            &tx,
            &wallet.get_unified_full_viewing_keys()?,
            &wallet.get_switched_ironwood_keys()?,
        );
        let Some(outputs) = ordered_outputs(decrypted.ironwood_outputs(), sender) else {
            return Ok(());
        };
        wallet.store_decrypted_tx(DecryptedTransaction::new(
            Some(height),
            &tx,
            vec![],
            vec![],
            outputs,
        ))
    })
}

pub(in crate::wallet::sync_engine::enhancement) fn recover_shared_sends(
    db: &mut WalletDatabase,
    path: &str,
    network: WalletNetwork,
    should_exit: &impl Fn() -> bool,
) -> Result<(), String> {
    if should_exit() {
        return Ok(());
    }
    let pending = candidates(&open_readonly_conn_with_timeout(
        path,
        Some(SYNC_DB_BUSY_TIMEOUT),
    )?)
    .map_err(|e| e.to_string())?;
    for txid in pending {
        if should_exit() {
            break;
        }
        with_wallet_db_write_lock("sync_engine.recover_shared_send", || {
            if should_exit() {
                return;
            }
            if let Err(e) = recover(db, network, txid) {
                log::warn!("sync: could not recover a local shared payment: {e}");
            }
        });
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use zcash_protocol::{memo::MemoBytes, ShieldedPool};

    #[test]
    fn only_missing_shared_payments_are_candidates_regardless_of_generation() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE transactions(id_tx, txid, raw, mined_height);
             CREATE TABLE tx_retrieval_queue(txid, query_type, dependent_transaction_id, policy_generation);
             CREATE TABLE ironwood_received_note_spends(transaction_id, ironwood_received_note_id);
             CREATE TABLE ironwood_received_notes(id, transaction_id, account_id, action_index, recipient_key_scope, value);
             CREATE TABLE sent_notes(transaction_id, output_pool, output_index, from_account_id, to_account_id, to_address);
             INSERT INTO transactions VALUES (2, zeroblob(32), X'01', 10);
             INSERT INTO tx_retrieval_queue VALUES (zeroblob(32), 1, NULL, 0);
             INSERT INTO ironwood_received_note_spends VALUES (2, 1);
             INSERT INTO ironwood_received_notes VALUES (1,1,1,0,0,100), (2,2,1,0,1,0), (3,2,2,1,0,90);
             INSERT INTO sent_notes VALUES (2,4,0,1,1,NULL);",
        ).unwrap();
        for generation in [0, 7] {
            conn.execute(
                "UPDATE tx_retrieval_queue SET policy_generation=?1",
                [generation],
            )
            .unwrap();
            assert_eq!(candidates(&conn).unwrap(), [TxId::from_bytes([0; 32])]);
        }
        for change in [
            "UPDATE transactions SET mined_height=NULL",
            "UPDATE transactions SET raw=NULL",
            "UPDATE tx_retrieval_queue SET query_type=0",
            "UPDATE tx_retrieval_queue SET dependent_transaction_id=1",
            "UPDATE ironwood_received_notes SET account_id=1",
            "UPDATE ironwood_received_notes SET recipient_key_scope=1",
            "UPDATE ironwood_received_notes SET value=0",
            "INSERT INTO sent_notes VALUES (2,4,1,1,2,'original')",
            "INSERT INTO sent_notes VALUES (2,4,1,1,1,NULL)",
            "INSERT INTO sent_notes VALUES (2,4,2,1,NULL,'other')",
        ] {
            conn.execute_batch("SAVEPOINT scenario").unwrap();
            conn.execute(change, []).unwrap();
            assert!(candidates(&conn).unwrap().is_empty(), "{change}");
            conn.execute_batch("ROLLBACK TO scenario; RELEASE scenario")
                .unwrap();
        }
    }

    #[test]
    fn order_shared_payment_by_role_and_reject_ambiguous_outputs() {
        use orchard::{
            keys::{FullViewingKey, Scope, SpendingKey},
            note::{NoteVersion, RandomSeed, Rho},
            value::NoteValue,
        };
        use TransferType::{AccountInternal, Incoming, Outgoing};
        let sender = AccountUuid::from_uuid(uuid::Uuid::from_u128(1));
        let receiver = AccountUuid::from_uuid(uuid::Uuid::from_u128(2));
        let fvk = FullViewingKey::from(&SpendingKey::from_bytes([19; 32]).unwrap());
        let rho = Rho::from_bytes(&[1; 32]).unwrap();
        let seed = RandomSeed::from_bytes([2; 32], &rho).unwrap();
        let make = |index, account, role, value| {
            let note = orchard::Note::from_parts(
                fvk.address_at(0u32, Scope::External),
                NoteValue::from_raw(value),
                rho,
                seed,
                NoteVersion::V3,
            )
            .unwrap();
            DecryptedOutput::new(
                index,
                (note, orchard::ValuePool::Ironwood),
                ShieldedPool::Ironwood,
                account,
                MemoBytes::empty(),
                role,
            )
        };
        let sent = || make(1, sender, Outgoing, 90);
        let received = || make(1, receiver, Incoming, 90);
        for mut pair in [[sent(), received()], [received(), sent()]] {
            let sorted = ordered_outputs(&pair, sender).unwrap();
            assert_eq!(sorted[0].transfer_type(), Outgoing);
            assert_eq!(sorted[1].transfer_type(), Incoming);
            assert!(ordered_outputs(&pair, receiver).is_none());
            pair[1] = make(0, sender, AccountInternal, 0);
            assert!(ordered_outputs(&pair, sender).is_none());
        }
        let change = || make(0, sender, AccountInternal, 0);
        assert_eq!(
            ordered_outputs(&[received(), change(), sent()], sender)
                .unwrap()
                .len(),
            3
        );
        assert!(ordered_outputs(&[sent(), make(0, receiver, Incoming, 90)], sender).is_none());
        assert!(ordered_outputs(&[sent(), make(1, receiver, Incoming, 80)], sender).is_none());
        assert!(ordered_outputs(&[sent(), make(1, sender, Incoming, 90)], sender).is_none());
        assert!(ordered_outputs(&[sent(), received(), received()], sender).is_none());
    }
}
