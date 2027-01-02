//! A Vault QR owner retains the exact draft until approval.
use super::{
    message,
    transfer::{prove, Approved, Made, Transfer, What},
    WalletDatabase, MUST_SYNC,
};
use crate::wallet::{
    failure::{FailureCode, WalletFailure},
    keys::{self, parse_account_uuid},
    network::WalletNetwork,
    sync::{
        discard_proposal, open_wallet_db_for_read, stored_proposal_lock,
        vault_send::EXPIRED_RESPONSE, StoreAndBroadcastPcztsResult,
    },
    vault::{hwks, qr_transport::VaultRequestQrProfile, AccountExport},
};
use std::sync::Arc;
use vizor_vault_protocol::signing_round::SigningRoundRequest;
use zcash_client_backend::{
    data_api::{
        wallet::input_selection::{LockFilter, LockedInputPolicy},
        Account as _, InputSource, WalletRead,
    },
    pq_shielded::{Draft, ReviewedTerms, Spendable, ViewingKeys},
};
use zcash_client_sqlite::AccountUuid;
use zcash_primitives::transaction::TxId;
use zeroize::Zeroizing;

pub(crate) fn vault_new_keys_missing(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
) -> Result<bool, String> {
    if network != WalletNetwork::Test
        || keys::get_verified_vault_signing_account(path, network, uuid)?.is_none()
    {
        return Ok(false);
    }
    Ok(viewing_keys(path, parse_account_uuid(uuid)?)?.is_none())
}

fn viewing_keys(path: &str, account: AccountUuid) -> Result<Option<ViewingKeys>, String> {
    let db = open_wallet_db_for_read(path, WalletNetwork::Test)?;
    let Some(keys) = db
        .get_switched_viewing_keys(account)
        .map_err(|e| e.to_string())?
    else {
        return Ok(None);
    };
    let owner = db.get_account(account).map_err(|e| e.to_string())?;
    if owner.as_ref().and_then(|a| a.ufvk()?.orchard()) != Some(keys.legacy_viewing_key()) {
        return Err("Vault viewing keys do not match this account".into());
    }
    let switched = db.get_switched_ironwood_keys().map_err(|e| e.to_string())?;
    Ok((switched.get(&account) == Some(keys.payment_viewing_key())).then_some(keys))
}

/// The library groups each key switch by viewing key and ranks the largest
/// proof first. Vault cannot sign a one-time key. Keep only ordinary proofs
/// and bind proposal selection to the first remaining confirmed batch.
pub(super) fn ordinary_switches(
    db: &WalletDatabase,
    batches: &mut Vec<ReviewedTerms>,
    tip: zcash_protocol::consensus::BlockHeight,
) -> Result<Spendable, String> {
    let original_len = batches.len();
    let mut ordinary = Vec::new();
    for batch in batches.drain(..) {
        // Every input of a proof has the same key.
        let (id, _) = batch.inputs().first().ok_or(super::PLAN_CHANGED)?;
        let note = db
            .get_spendable_note(
                id.txid(),
                id.protocol(),
                id.output_index().into(),
                (tip + 1).into(),
                LockFilter::Policy(&LockedInputPolicy::Exclude),
            )
            .map_err(|e| e.to_string())?
            .ok_or(super::PLAN_CHANGED)?;
        if note.one_time_key_id().is_none() {
            ordinary.push(batch);
        }
    }
    *batches = ordinary;
    if batches.len() == original_len {
        return Ok(super::confirmations_policy().into());
    }
    let notes = batches
        .first()
        .into_iter()
        .flat_map(|batch| batch.inputs())
        .map(|(id, _)| *id)
        .collect();
    Ok(Spendable::Checked {
        notes,
        through: tip,
    })
}

pub(crate) struct VaultTransfer {
    transfer: Transfer,
    path: String,
    id: u64,
    source: AccountExport,
    keys: ViewingKeys,
    request: SigningRoundRequest,
    expiry: u32,
    stage: Stage,
}

enum Stage {
    Awaiting(Box<Draft<AccountUuid>>),
    Approved(Box<Approved>),
    Proven { txid: TxId, made: Arc<Made> },
    Submitting,
    Failed,
}

impl VaultTransfer {
    pub(in crate::wallet::sync) async fn prepare(
        transfer: Transfer,
        path: &str,
        url: &str,
        network: &str,
        uuid: &str,
        id: u64,
        profile: VaultRequestQrProfile,
    ) -> Result<Self, String> {
        let lock = stored_proposal_lock(id, &transfer.send_flow_id)?;
        if transfer.network != WalletNetwork::Test
            || keys::parse_network(network)? != transfer.network
            || lock.network != transfer.network
            || lock.db_path != path
            || transfer.account != parse_account_uuid(uuid)?
        {
            return Err("Expected a matching Vault Testnet transfer".into());
        }
        let What::Library(proposal) = &transfer.what else {
            return Err("Unsupported Vault shielded transfer".into());
        };
        let source = keys::get_verified_vault_signing_account(path, transfer.network, uuid)?
            .ok_or("Vault account unavailable")?
            .export;
        let keys = viewing_keys(path, transfer.account)?.ok_or("Update Vault keys")?;
        let draft = transfer
            .draft(path, url, id, proposal, Some(keys.clone()))
            .await?;
        let body = draft.keystone_request().map_err(message)?;
        let (expiry, _) = hwks::header(&body)?;
        let request = hwks::request(&source, body)?;
        profile
            .check_request(&request)
            .map_err(|_| "vault_request_too_large")?;
        Ok(Self {
            transfer,
            path: path.to_owned(),
            id,
            source,
            keys,
            request,
            expiry,
            stage: Stage::Awaiting(Box::new(draft)),
        })
    }

    fn ensure_not_submitting(&self) -> Result<(), String> {
        if matches!(self.stage, Stage::Submitting) {
            return Err("Vault submission already started".into());
        }
        Ok(())
    }

    fn check(&self) -> Result<(), String> {
        self.ensure_not_submitting()?;
        if matches!(self.stage, Stage::Failed) {
            return Err("Vault transfer failed".into());
        }
        let transfer = &self.transfer;
        let lock = stored_proposal_lock(self.id, &transfer.send_flow_id)?;
        let uuid = transfer.account.expose_uuid().to_string();
        let current =
            keys::get_verified_vault_signing_account(&self.path, transfer.network, &uuid)?
                .ok_or("Vault account unavailable")?
                .export;
        if lock.db_path != self.path
            || lock.network != transfer.network
            || current != self.source
            || current.seed_fingerprint() != self.source.seed_fingerprint()
            || !viewing_keys(&self.path, transfer.account)?.is_some_and(|keys| {
                Zeroizing::new(keys.to_bytes()) == Zeroizing::new(self.keys.to_bytes())
            })
        {
            return Err("Vault signing account changed".into());
        }
        let tip = open_wallet_db_for_read(&self.path, transfer.network)?
            .chain_height()
            .map_err(|e| e.to_string())?
            .ok_or("Sync before signing with Vault")?;
        if u32::from(tip) >= self.expiry {
            return Err(EXPIRED_RESPONSE.into());
        }
        Ok(())
    }

    pub(in crate::wallet::sync) fn request(&self) -> Result<Vec<u8>, String> {
        self.check()?;
        self.request
            .encode()
            .map_err(|_| "Vault request unavailable".into())
    }

    pub(in crate::wallet::sync) fn prepared_transactions(
        &self,
    ) -> Result<Vec<(TxId, u32)>, String> {
        self.check()?;
        // HWKS v16 only produces a transaction ID after the draft is approved.
        let txid = match &self.stage {
            Stage::Approved(approved) => approved.0.effects().txid(),
            Stage::Proven { txid, .. } => *txid,
            _ => return Err("Missing Vault approval".into()),
        };
        Ok(vec![(txid, self.expiry)])
    }

    pub(in crate::wallet::sync) fn accept(&mut self, response: &[u8]) -> Result<(), String> {
        self.check()?;
        let Stage::Awaiting(draft) = &self.stage else {
            return Err("Vault transfer already signed".into());
        };
        let reply = hwks::reply(&self.request, &self.keys, response)?;
        let approved = draft
            .read_keystone_approval(&reply)
            .map_err(|_| "Vault approval does not match this transaction")?;
        self.stage = Stage::Approved(Box::new(approved));
        Ok(())
    }

    pub(in crate::wallet::sync) fn cancel(&self) -> Result<(), String> {
        self.ensure_not_submitting()?;
        discard_proposal(self.id, &self.transfer.send_flow_id)
    }

    pub(in crate::wallet::sync) async fn broadcast(
        &mut self,
        url: &str,
    ) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
        self.check()?;
        // Mark the payment before yielding. Dropping broadcast_slot unlocks
        // this same owner while a detached store can still commit for sync.
        let (txid, made) = match std::mem::replace(&mut self.stage, Stage::Submitting) {
            Stage::Approved(approved) => {
                let txid = approved.0.effects().txid();
                (txid, prove(false, move || Ok(*approved)).await)
            }
            Stage::Proven { txid, made } => (txid, Ok(made)),
            stage => {
                self.stage = stage;
                return Err("Missing Vault approval".into());
            }
        };
        let stored = match made {
            Ok(made) => match self.transfer.store(&self.path, self.id, made.clone()).await {
                Err(error) if error == MUST_SYNC => {
                    self.stage = Stage::Proven { txid, made };
                    return Err(WalletFailure::coded(FailureCode::RetryAfterRecovery, error));
                }
                stored => stored,
            },
            Err(error) => Err(error),
        };
        if stored.is_err() {
            // A definite failure permits retrying reservation cleanup.
            self.stage = Stage::Failed;
        }
        let sent = self
            .transfer
            .settle(&self.path, url, self.id, stored)
            .await?;
        Ok(StoreAndBroadcastPcztsResult {
            txids: sent.txids,
            status: sent.status,
            broadcasted_count: sent.broadcasted_count,
            total_count: sent.total_count,
            message: sent.message,
            notices: sent.notices,
            broadcast_failure_kind: sent.broadcast_failure_kind,
            frozen_pool: sent.frozen_pool,
        })
    }
}
