//! A Vault QR owner retains the exact draft until approval.
use super::{
    keystone, message,
    transfer::{prove, Transfer, What},
};
use crate::wallet::{
    failure::WalletFailure,
    keys::{self, parse_account_uuid},
    network::WalletNetwork,
    sync::{
        discard_proposal, open_wallet_db_for_read, stored_proposal_lock,
        vault_send::EXPIRED_RESPONSE, StoreAndBroadcastPcztsResult,
    },
    vault::{hwks, qr_transport::VaultRequestQrProfile, AccountExport},
};
use vizor_vault_protocol::signing_round::SigningRoundRequest;
use zcash_client_backend::{
    data_api::{Account as _, WalletRead},
    pq_shielded::{draft, Approval, Draft, Unsigned, ViewingKeys},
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
    let Some(keys) = keystone::profile(path, account, keys::KEY_SOURCE_VAULT)? else {
        return Ok(None);
    };
    let db = open_wallet_db_for_read(path, WalletNetwork::Test)?;
    let owner = db.get_account(account).map_err(|e| e.to_string())?;
    if owner.as_ref().and_then(|a| a.ufvk()?.orchard()) != Some(keys.legacy_viewing_key()) {
        return Err("Vault viewing keys do not match this account".into());
    }
    let switched = db.get_switched_ironwood_keys().map_err(|e| e.to_string())?;
    Ok((switched.get(&account) == Some(keys.payment_viewing_key())).then_some(keys))
}

pub(crate) struct VaultTransfer {
    transfer: Transfer,
    path: String,
    id: u64,
    source: AccountExport,
    keys: ViewingKeys,
    request: SigningRoundRequest,
    expiry: u32,
    draft: Draft<AccountUuid>,
    approved: Option<(Unsigned<AccountUuid>, Approval)>,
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
        let network = transfer.network;
        let viewing = keys.clone();
        let draft = transfer
            .build(
                path,
                url,
                id,
                proposal,
                move |db, proposal, ironwood, frozen| {
                    draft(db, &network, Some(&viewing), proposal, ironwood, frozen)
                },
            )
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
            draft,
            approved: None,
        })
    }

    fn check(&self) -> Result<(), String> {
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
        // HWKS v15 only produces a transaction ID after the draft is approved.
        let (unsigned, _) = self.approved.as_ref().ok_or("Missing Vault approval")?;
        Ok(vec![(unsigned.effects().txid(), self.expiry)])
    }

    pub(in crate::wallet::sync) fn accept(&mut self, response: &[u8]) -> Result<(), String> {
        self.check()?;
        if self.approved.is_some() {
            return Err("Vault transfer already signed".into());
        }
        let reply = hwks::reply(&self.request, &self.keys, response)?;
        self.approved = Some(
            self.draft
                .read_keystone_approval(&reply)
                .map_err(|_| "Vault approval does not match this transaction")?,
        );
        Ok(())
    }

    pub(in crate::wallet::sync) fn cancel(&self) -> Result<(), String> {
        discard_proposal(self.id, &self.transfer.send_flow_id)
    }

    pub(in crate::wallet::sync) async fn broadcast(
        &mut self,
        url: &str,
    ) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
        self.check()?;
        let approved = self.approved.take().ok_or("Missing Vault approval")?;
        let made = match prove(false, move || Ok(approved)).await {
            Ok(made) => self.transfer.store(&self.path, self.id, made).await,
            Err(error) => Err(error),
        };
        let sent = self.transfer.settle(&self.path, url, self.id, made).await?;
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
