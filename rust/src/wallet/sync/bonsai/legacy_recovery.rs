//! Bridge authenticated PQ receipts into the SDK's ordinary parent-recovery queue.
//! The SDK does not yet regard a PQ output as wallet involvement when ingesting
//! a transaction. Without this bridge, a restored legacy-to-PQ self-transfer can
//! lose its spent transparent ancestor entirely.
use super::*;
use zcash_client_backend::data_api::{
    ll::{LowLevelWalletRead, LowLevelWalletWrite},
    transparent_ledger::TransparentLedgerRead,
    TransactionStatus,
};

pub(super) fn enqueue(
    path: &str,
    db: &mut WalletDatabase,
    account: AccountUuid,
) -> Result<(), String> {
    let conn = open_readonly_conn(path)?;
    let records = {
        let mut stmt = conn
            .prepare(
                "SELECT DISTINCT p.txid,p.raw,p.mined_height
            FROM pq_transparent_transactions p JOIN pq_transparent_receipts r
              USING(txid)
            JOIN accounts a ON a.id=r.account_id
            LEFT JOIN transactions t ON t.txid=p.txid
            WHERE a.uuid=?1 AND p.mined_height>0 AND t.raw IS NULL",
            )
            .map_err(error)?;
        let rows = stmt
            .query_map([account.expose_uuid()], |r| {
                Ok((
                    r.get::<_, Vec<u8>>(0)?,
                    r.get::<_, Vec<u8>>(1)?,
                    r.get::<_, u32>(2)?,
                ))
            })
            .map_err(error)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(error)?
    };
    drop(conn);
    for (txid, raw, height) in records {
        let tx = zcash_client_backend::data_api::read_history_transaction(
            raw.as_slice(),
            zcash_protocol::consensus::BranchId::Nu8,
        )
        .map_err(error)?;
        if tx.txid().as_ref() != txid.as_slice() {
            return Err("PQ history transaction identity mismatch".into());
        }
        let Some(bundle) = tx
            .transparent_bundle()
            .filter(|b| !b.vin.is_empty() && !b.is_coinbase())
        else {
            continue;
        };
        if tx.sapling_bundle().is_some()
            || tx.orchard_bundle().is_some()
            || tx.ironwood_bundle().is_some()
            || tx
                .pq_parts()
                .is_none_or(|pq| !pq.inputs().is_empty() || pq.outputs().is_empty())
        {
            continue;
        }
        with_wallet_db_write_lock("bonsai.restore_legacy_funding", || {
            db.transactionally(|wallet| {
                if !wallet.transparent_ledger_mode()?.retains_public_authority() {
                    return Ok(());
                }
                let fee = tx.fee_paid(|outpoint| {
                    wallet
                        .get_wallet_transparent_output(outpoint, None)
                        .map(|o| o.map(|o| o.txout().value()))
                })?;
                let reference = wallet.put_tx_data(&tx, fee, None, None, height.into())?;
                LowLevelWalletWrite::set_transaction_status(
                    wallet,
                    tx.txid(),
                    TransactionStatus::Mined(height.into()),
                )?;
                for input in &bundle.vin {
                    wallet.mark_transparent_utxo_spent(input.prevout(), reference)?;
                }
                // These are ordinary enhancement intents, stamped by the SDK's
                // durable policy generation. Only the existing routed sync
                // worker may retrieve parents; no RPC is dispatched here.
                wallet.queue_tx_retrieval(
                    bundle.vin.iter().map(|i| *i.prevout().txid()),
                    Some(reference),
                )?;
                Ok::<_, zcash_client_sqlite::error::SqliteClientError>(())
            })
            .map_err(error)
        })?;
    }
    Ok(())
}
