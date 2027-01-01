//! A reviewed wave spends only original notes. Its earlier outputs still
//! count toward the target once each, even if they mature between signatures.
use super::*;
use crate::wallet::sync::open_readonly_conn;

type Input = ([u8; 32], u16, u64);

/// The wallet records spends in chain order, not the planner's value order.
pub(super) fn batch_id(pool: ShieldedPool, mut inputs: Vec<Input>, output: u64) -> [u8; 32] {
    inputs.sort_unstable();
    let mut hash = Sha256::new();
    hash.update(b"Vizor NU9 preparation batch v1");
    hash.update(pool_name_str(Some(pool)));
    hash.update(output.to_le_bytes());
    for (txid, index, value) in inputs {
        hash.update(txid);
        hash.update(index.to_le_bytes());
        hash.update(value.to_le_bytes());
    }
    hash.finalize().into()
}

/// Each token carries the original anchor and one digest per previous batch.
/// The UI already returns the approved suffix, so this needs no persistent
/// session, raw input identifiers or new bridge fields.
pub(super) struct History {
    anchor: u32,
    pub(super) batches: Vec<[u8; 32]>,
}

impl History {
    pub(super) fn new(anchor: BlockHeight) -> Self {
        Self {
            anchor: anchor.into(),
            batches: Vec::new(),
        }
    }

    pub(super) fn encode(&self) -> Vec<u8> {
        let mut bytes = self.anchor.to_le_bytes().to_vec();
        for id in &self.batches {
            bytes.extend(id);
        }
        bytes
    }

    // Hex-encoded shape (2 bytes), commitment (32), then anchor and batch IDs.
    const HEADER_HEX: usize = (2 + 32) * 2;

    pub(super) fn token_len(prior: usize) -> usize {
        Self::HEADER_HEX + 2 * (4 + 32 * prior)
    }

    pub(super) fn read(token: &str) -> Result<Self, String> {
        let encoded = token.as_bytes().get(Self::HEADER_HEX..).ok_or(CHANGED)?;
        let bytes = hex::decode(encoded).map_err(|_| CHANGED)?;
        let (anchor, rest) = bytes.split_first_chunk().ok_or(CHANGED)?;
        let (batches, tail) = rest.as_chunks::<32>();
        if !tail.is_empty() {
            return Err(CHANGED.into());
        }
        Ok(Self {
            anchor: u32::from_le_bytes(*anchor),
            batches: batches.to_vec(),
        })
    }

    pub(super) fn exclude_confirmed(
        &self,
        db_path: &str,
        account: AccountUuid,
        spendable: &mut AuthoritativeSpendableNotes,
    ) -> Result<(), String> {
        if self.batches.is_empty() {
            return Ok(());
        }
        let mut available: HashSet<_> = self.batches.iter().copied().collect();
        let mut conn = None;
        for (pool, notes) in [
            (ShieldedPool::Ironwood, &mut spendable.ironwood),
            (ShieldedPool::Orchard, &mut spendable.orchard),
        ] {
            for index in (0..notes.len()).rev() {
                let note = &notes[index];
                if note.one_time_key_id().is_some()
                    || note
                        .mined_height()
                        .is_none_or(|h| u32::from(h) <= self.anchor)
                {
                    continue;
                }
                // Never accept an unrelated deposit or ordinary change as a
                // prior output, even when its value and pool match.
                if note.spending_key_scope() != zip32::Scope::Internal || available.is_empty() {
                    return Err(CHANGED.into());
                }
                let db = match conn {
                    Some(ref db) => db,
                    None => conn.insert(open_readonly_conn(db_path)?),
                };
                let inputs = spent_inputs(db, account, pool, note.txid())
                    .map_err(|e| format!("Read NU9 consolidation inputs: {e}"))?;
                let id = batch_id(pool, inputs, note.note().value().inner());
                if !available.remove(&id) {
                    return Err(CHANGED.into());
                }
                notes.swap_remove(index);
            }
        }
        Ok(())
    }
}

fn spent_inputs(
    conn: &rusqlite::Connection,
    account: AccountUuid,
    pool: ShieldedPool,
    txid: &TxId,
) -> rusqlite::Result<Vec<Input>> {
    let table = pool_name_str(Some(pool));
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT source.txid, n.action_index, n.value
         FROM transactions tx
         JOIN {table}_received_note_spends s ON s.transaction_id = tx.id_tx
         JOIN {table}_received_notes n ON n.id = s.{table}_received_note_id
         JOIN transactions source ON source.id_tx = n.transaction_id
         JOIN accounts a ON a.id = n.account_id
         WHERE tx.txid = ?1 AND a.uuid = ?2 AND tx.mined_height IS NOT NULL"
    ))?;
    let rows = stmt.query_map(
        rusqlite::params![txid.as_ref(), account.expose_uuid().as_bytes()],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    rows.collect()
}
