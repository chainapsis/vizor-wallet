//! Moves Sapling funds after NU9. The wallet library's withdrawal proves that the notes come
//! from the seed, which a quantum computer cannot forge. NU9 lets it pay only a Quantum-Safe
//! transparent address, so it pays the account's own.

use std::{cmp::Reverse, thread::sleep, time::Duration};

use zcash_client_backend::{
    data_api::OutputLockStore,
    pq_shielded::{create, propose as propose_withdrawal, Request, SpendingKeys},
    pq_transparent::PqTransparentReceiver,
    recovery::zakura_recovery_tree::Pool,
    wallet::OutputRef,
};
use zcash_protocol::{PoolType, TxId};

use super::{
    transfer::{Trees, What, TREE_ATTEMPTS},
    *,
};
use crate::wallet::{
    confirmations_policy, sync::send::send_proposal_lock_expiry, sync_engine::open_lwd_transport,
};

/// What one withdrawal pays, for one note or two.
const FEE: u64 = 56_000;

/// The Sapling notes that one transaction moves.
#[derive(Clone)]
pub(super) struct Withdrawal {
    pub(super) inputs: Vec<OutputRef>,
    input: u64,
}

impl From<&Withdrawal> for PoolMigrationBatch {
    fn from(withdrawal: &Withdrawal) -> Self {
        Self {
            input_zatoshi: withdrawal.input,
            fee_zatoshi: FEE,
            note_count: withdrawal.inputs.len() as u32,
            public_zatoshi: withdrawal.input - FEE,
            needs_note_recovery: true,
        }
    }
}

/// The withdrawals that move the account's Sapling funds now, in the order they are sent.
/// `None` before NU9. A hardware account can't make them.
fn withdrawals(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<Option<(BlockHeight, Vec<Withdrawal>)>, String> {
    let Some(target) = target_height(db, network)? else {
        return Ok(None);
    };
    let owner = db.get_account(account).map_err(|e| e.to_string())?;
    if owner.as_ref().and_then(signer).is_some() {
        return Ok(Some((target, Vec::new())));
    }
    let notes = db
        .select_spendable_notes(
            account,
            TargetValue::AllFunds(MaxSpendMode::MaxSpendable),
            &[ShieldedPool::Sapling],
            target.into(),
            confirmations_policy(),
            &[],
            LockFilter::Policy(&LockedInputPolicy::Exclude),
        )
        .map_err(|e| format!("Select Sapling notes to move: {e}"))?;
    let mut notes = notes.sapling().to_vec();
    notes.sort_by_key(|note| note.note_commitment_tree_position());
    let values: Vec<u64> = notes.iter().map(|n| n.note().value().inner()).collect();
    let batches = pairs(&values).into_iter().map(|pair| Withdrawal {
        input: pair.iter().map(|&index| values[index]).sum(),
        inputs: (pair.iter().map(|&index| &notes[index]))
            .map(|note| OutputRef::new(*note.txid(), PoolType::SAPLING, note.output_index().into()))
            .collect(),
    });
    Ok(Some((target, batches.collect())))
}

/// The notes that each withdrawal takes from notes with these values, oldest first. This is
/// how the library picks them: the two oldest, or the two largest if those don't
/// cover the fee.
fn pairs(values: &[u64]) -> Vec<Vec<usize>> {
    let mut left: Vec<usize> = (0..values.len()).collect();
    let covers_fee = |notes: &[usize]| notes.iter().map(|&i| values[i]).sum::<u64>() > FEE;
    let mut pairs = Vec::new();
    while !left.is_empty() {
        let mut pair = left[..left.len().min(2)].to_vec();
        if !covers_fee(&pair) {
            let mut largest = left.clone();
            largest.sort_by_key(|&index| Reverse(values[index]));
            pair = largest[..pair.len()].to_vec();
        }
        if !covers_fee(&pair) {
            break;
        }
        left.retain(|index| !pair.contains(index));
        pairs.push(pair);
    }
    pairs
}

/// The plan of the move, see [`withdrawals`]. `None` before NU9.
pub(in super::super) fn plan(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<Option<Vec<PoolMigrationBatch>>, String> {
    let batches = withdrawals(db, network, account)?;
    Ok(batches.map(|(_, batches)| batches.iter().map(Into::into).collect()))
}

/// Reserves the notes of the first withdrawal for `execute_proposal`. Fails with
/// [`PLAN_CHANGED`] unless it still spends and pays what the user `approved`. The caller holds
/// the wallet write lock.
pub(in super::super) fn propose(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    send_flow_id: &str,
    approved: (u64, u64),
) -> Result<PoolMigrationBatchProposal, String> {
    let (target_height, batches) = withdrawals(db, network, account)?.ok_or(PLAN_CHANGED)?;
    let withdrawal = (batches.first())
        .filter(|withdrawal| (withdrawal.input, FEE) == approved)
        .ok_or(PLAN_CHANGED)?;
    let what = What::Withdraw(withdrawal.clone());
    let transfer = Transfer::new(account, network, send_flow_id, target_height, what);
    Ok(PoolMigrationBatchProposal {
        proposal_id: transfer.reserve(db, db_path)?,
        batch: withdrawal.into(),
        remaining_batches: batches.len() as u32 - 1,
        needs_sapling_params: false,
    })
}

impl Transfer {
    /// Makes the reserved `withdrawal` with the account's `keys`, which pays its `receiver`,
    /// and stores it. The library builds only on the wallet's newest block, so this starts
    /// again if another one arrives before it proves.
    pub(super) async fn withdraw(
        &self,
        db_path: &str,
        lightwalletd_url: &str,
        id: u64,
        withdrawal: &Withdrawal,
        keys: SpendingKeys,
        receiver: PqTransparentReceiver,
    ) -> Result<TxId, String> {
        let channel = open_lwd_transport(lightwalletd_url)
            .await
            .map_err(|e| format!("Connect to the note tree server: {e}"))?;
        let (transfer, withdrawal) = (self.clone(), withdrawal.clone());
        let db_path = db_path.to_owned();
        let made = tokio::task::spawn_blocking(move || {
            let mut db = open_wallet_db(&db_path, transfer.network)?;
            let trees = Trees::new(transfer.network, channel);
            let mut attempt = 1;
            loop {
                let made = transfer.withdraw_now(
                    &mut db,
                    &db_path,
                    id,
                    &withdrawal,
                    &trees,
                    &keys,
                    receiver,
                );
                let changed = (made.as_ref()).is_err_and(|e| e.starts_with(PLAN_CHANGED));
                if made.is_ok() || changed || attempt == TREE_ATTEMPTS {
                    return made;
                }
                attempt += 1;
                sleep(Duration::from_secs(1));
            }
        });
        made.await.map_err(|e| format!("Make the proofs: {e}"))?
    }

    /// Makes the `withdrawal` on the wallet's newest block. The library picks the notes itself,
    /// so they are free to take while this holds the wallet write lock.
    #[allow(clippy::too_many_arguments)]
    fn withdraw_now(
        &self,
        db: &mut WalletDatabase,
        db_path: &str,
        id: u64,
        withdrawal: &Withdrawal,
        trees: &Trees<'_>,
        keys: &SpendingKeys,
        receiver: PqTransparentReceiver,
    ) -> Result<TxId, String> {
        let network = self.network;
        let sapling = trees.newest(db, Pool::Sapling, None)?;
        with_wallet_db_write_lock("key_switch.withdraw", || {
            let expiry = send_proposal_lock_expiry(&network, self.target_height);
            let owner = self.keep_reserved(db, db_path, id, expiry)?;
            for input in &withdrawal.inputs {
                db.unlock_output(input, owner)
                    .map_err(|e| format!("Free the Sapling notes: {e}"))?;
            }
            let request = Request::SaplingWithdrawal(receiver);
            let policy = confirmations_policy();
            let made = propose_withdrawal(&*db, &network, self.account, request, policy).and_then(
                |proposal| {
                    let terms = proposal.terms();
                    if (terms.value(), terms.fee()) != (withdrawal.input, FEE) {
                        return Ok(None);
                    }
                    create(db, &network, keys, &proposal, None, Some(&sapling)).map(Some)
                },
            );
            match made {
                Ok(Some(txid)) => Ok(txid),
                failed => {
                    self.keep_reserved(db, db_path, id, expiry)?;
                    Err(failed.err().map_or(PLAN_CHANGED.into(), message))
                }
            }
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn withdrawals_take_the_oldest_notes_that_cover_the_fee() {
        let zec = 100_000_000;
        assert_eq!(pairs(&[zec; 3]), [vec![0, 1], vec![2]]);
        assert_eq!(pairs(&[1, 2, zec, 3, zec]), [vec![2, 4]]);
        assert_eq!(pairs(&[1, zec, zec, 3]), [vec![0, 1], vec![2, 3]]);
        assert_eq!(pairs(&[FEE]), Vec::<Vec<usize>>::new());
    }
}
