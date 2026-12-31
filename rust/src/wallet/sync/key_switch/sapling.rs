//! Moves Sapling funds after NU9. The wallet library's withdrawal proves that the notes come
//! from the seed, which a quantum computer cannot forge. NU9 lets it pay only a Quantum-Safe
//! transparent address, so it pays the account's own.

use std::{thread::sleep, time::Duration};

use zcash_client_backend::{
    pq_shielded::{create, plan_sapling_withdrawals, SaplingWithdrawal, SpendingKeys},
    recovery::zakura_recovery_tree::Pool,
};
use zcash_protocol::TxId;

use super::{
    super::stored_proposal_lock,
    transfer::{Trees, What, TREE_ATTEMPTS},
    *,
};
use crate::wallet::sync_engine::open_lwd_transport;

impl From<&SaplingWithdrawal<AccountUuid>> for PoolMigrationBatch {
    fn from(withdrawal: &SaplingWithdrawal<AccountUuid>) -> Self {
        Self {
            input_zatoshi: withdrawal.value(),
            fee_zatoshi: withdrawal.fee(),
            note_count: withdrawal.inputs().len() as u32,
            public_zatoshi: withdrawal.value(),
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
) -> Result<Option<(BlockHeight, Vec<SaplingWithdrawal<AccountUuid>>)>, String> {
    let Some(target) = target_height(db, network)? else {
        return Ok(None);
    };
    let owner = db.get_account(account).map_err(|e| e.to_string())?;
    if owner.as_ref().and_then(signer).is_some() {
        return Ok(Some((target, Vec::new())));
    }
    let plan = match plan_sapling_withdrawals(db, &network, account, confirmations_policy()) {
        Err(Error::NothingToMove | Error::NotesWaiting) => vec![],
        plan => plan.map_err(message)?,
    };
    Ok(Some((target, plan)))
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
        .filter(|withdrawal| (withdrawal.value(), withdrawal.fee()) == approved)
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
    /// Makes the withdrawal of `proposal`, whose notes `id` reserves, with the account's `keys`,
    /// and stores it. The library builds only on the wallet's newest block, so this starts again
    /// if another one arrives before it proves.
    pub(super) async fn withdraw(
        &self,
        db_path: &str,
        lightwalletd_url: &str,
        id: u64,
        proposal: Proposal<AccountUuid>,
        keys: SpendingKeys,
    ) -> Result<TxId, String> {
        let channel = open_lwd_transport(lightwalletd_url)
            .await
            .map_err(|e| format!("Connect to the note tree server: {e}"))?;
        let (network, flow) = (self.network, self.send_flow_id.clone());
        let db_path = db_path.to_owned();
        let made = tokio::task::spawn_blocking(move || {
            let mut db = open_wallet_db(&db_path, network)?;
            let trees = Trees::new(network, channel);
            let mut attempt = 1;
            loop {
                let made = trees.newest(&mut db, Pool::Sapling, None).and_then(|tree| {
                    with_wallet_db_write_lock("key_switch.withdraw", || {
                        // Fails if the user cancelled.
                        let owner = stored_proposal_lock(id, &flow)?.owner;
                        let proposal = proposal.clone().locked_by(owner);
                        create(&mut db, &network, &keys, &proposal, None, Some(&tree))
                            .map_err(message)
                    })
                });
                if made.is_ok() || attempt == TREE_ATTEMPTS {
                    return made;
                }
                attempt += 1;
                sleep(Duration::from_secs(1));
            }
        });
        made.await.map_err(|e| format!("Make the proofs: {e}"))?
    }
}
