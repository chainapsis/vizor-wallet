//! Immediate Ironwood migration signed by Vizor Vault.
//!
//! The existing Immediate request store builds, proves and broadcasts the one
//! migration transaction. Vault only replaces the Keystone signature batch: its
//! round signs the wallet-owned original, and the signatures it adds go to the
//! same completion path Keystone's do.
use super::{identity, views};
use crate::wallet::keys::HardwareSignerKind;
use crate::wallet::{
    network::WalletNetwork,
    signer_capability::{require, SignerCapability},
    sync::{self as wallet_sync, IronwoodMigrationResult, OrchardMigrationImmediatePlan},
    vault::{qr_transport::VaultRequestQrProfile, signing::round_plan::OrdinaryRoundPlan},
};
use pczt::{roles::signer::SpendAuthSignature, Pczt};
use zeroize::Zeroizing;

pub(crate) struct Migration {
    path: String,
    network: WalletNetwork,
    uuid: String,
    request_id: String,
    message_id: String,
    originals: Zeroizing<Vec<Vec<u8>>>,
    pub(super) plan: OrdinaryRoundPlan,
}

impl Migration {
    pub(crate) fn prepare_immediate(
        path: String,
        network: WalletNetwork,
        uuid: String,
        approved: OrchardMigrationImmediatePlan,
        profile: VaultRequestQrProfile,
    ) -> Result<Self, String> {
        let source = identity(&path, network, &uuid)?;
        require(
            Some(HardwareSignerKind::Vault),
            SignerCapability::IronwoodMigrationImmediate,
        )?;
        let request = wallet_sync::prepare_orchard_migration_immediate_pczt(
            &path, network, &uuid, approved, false,
        )?;
        let request_id = request.request_id;
        let prepared = (|| {
            let (message_id, original) =
                wallet_sync::immediate_migration_original(&request_id, &uuid, network)?;
            let originals = Zeroizing::new(vec![original]);
            let plan = OrdinaryRoundPlan::new(&source, &views(&originals), profile)
                .map_err(|e| format!("Vault request refused: {e:?}"))?;
            Ok(Self {
                path,
                network,
                uuid,
                request_id: request_id.clone(),
                message_id,
                originals,
                plan,
            })
        })();
        if prepared.is_err() {
            wallet_sync::discard_keystone_migration_request(&request_id)?;
        }
        prepared
    }

    fn check(&self) -> Result<crate::wallet::vault::AccountExport, String> {
        let source = identity(&self.path, self.network, &self.uuid)?;
        self.plan
            .check(&source, &views(&self.originals))
            .map_err(|_| "Vault signing account changed")?;
        Ok(source)
    }

    pub(crate) fn request(&self) -> Result<Vec<u8>, String> {
        self.check()?;
        self.plan
            .request_bytes()
            .map(|b| b.to_vec())
            .map_err(|_| "Vault request unavailable".into())
    }

    pub(crate) fn progress(&self) -> (u32, u32, u32) {
        (
            (self.plan.round_index() + 1) as u32,
            self.plan.round_count() as u32,
            self.originals.len() as u32,
        )
    }

    pub(crate) fn accept(&mut self, response: &[u8]) -> Result<bool, String> {
        let source = self.check()?;
        let stage = self
            .plan
            .stage_response(&source, &views(&self.originals), response)
            .map_err(|_| "Vault response does not match this migration")?;
        super::check_response_expiry(&self.path, self.network, &self.originals)?;
        self.plan
            .publish(stage)
            .map_err(|_| "Vault migration already signed")?;
        Ok(self.plan.is_accepted())
    }

    /// Releases the request and its input lock. Idempotent.
    pub(crate) fn cancel(&self) -> Result<(), String> {
        wallet_sync::discard_keystone_migration_request(&self.request_id)
    }

    /// The signatures Vault added, as the Keystone completion path takes them.
    fn signatures(&self) -> Result<Vec<SpendAuthSignature>, String> {
        let source = self.check()?;
        let (members, _) = self
            .plan
            .revalidate_accepted_with_sapling_keys(&source, &views(&self.originals))
            .map_err(|_| "Vault migration is not fully signed")?;
        let [member] = members.as_slice() else {
            return Err("Vault migration is not fully signed".into());
        };
        added_signatures(&self.originals[0], member.pczt())
    }

    /// The Immediate request whose proof status the caller polls before
    /// [`Self::complete`], as Ledger's caller does.
    pub(crate) fn request_id(&self) -> &str {
        &self.request_id
    }

    /// Sends the signed migration. The caller waits for proofs outside the
    /// account's operation queue; this refuses at once if they are not ready.
    pub(crate) async fn complete(&self, url: &str) -> Result<IronwoodMigrationResult, String> {
        let signatures = self.signatures()?;
        let status = wallet_sync::keystone_migration_proof_status(&self.request_id)?;
        if status.is_failed {
            return Err(status
                .message
                .unwrap_or_else(|| "Vizor proof generation failed".into()));
        }
        if !status.is_ready {
            return Err("Vizor is still finishing migration proofs. Try again shortly.".into());
        }
        wallet_sync::complete_orchard_migration_immediate_pczt(
            &self.path,
            url,
            self.network,
            &self.uuid,
            &self.request_id,
            vec![wallet_sync::KeystoneSignedMigrationMessage {
                id: self.message_id.clone(),
                sigs: signatures,
            }],
        )
        .await
    }
}

/// Waits, as the app's caller does, until the request's proofs are ready.
#[cfg(test)]
pub(crate) async fn proofs_ready(request_id: &str) {
    for _ in 0..2_400 {
        let status = wallet_sync::keystone_migration_proof_status(request_id).unwrap();
        assert!(!status.is_failed, "{:?}", status.message);
        if status.is_ready {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(250)).await;
    }
    panic!("migration proofs were not ready");
}

#[cfg(test)]
impl Migration {
    pub(crate) fn original(&self) -> &[u8] {
        &self.originals[0]
    }

    /// External payment, fee and the paid outputs of the one signed member,
    /// as Vault reviewed them.
    pub(crate) fn reviewed(
        &self,
    ) -> Result<
        (
            u64,
            u64,
            Vec<(
                vizor_vault_core::spend::ReviewPool,
                vizor_vault_core::spend::OutputRole,
                u64,
            )>,
        ),
        String,
    > {
        let source = self.check()?;
        let (members, _) = self
            .plan
            .revalidate_accepted_with_sapling_keys(&source, &views(&self.originals))
            .map_err(|e| format!("{e:?}"))?;
        let [member] = members.as_slice() else {
            return Err("not one member".into());
        };
        let review = member.review();
        Ok((
            review.external_payment_zat,
            review.fee_zat,
            review
                .outputs
                .iter()
                .filter(|output| output.amount_zat > 0)
                .map(|output| (output.pool, output.role, output.amount_zat))
                .collect(),
        ))
    }
}

/// Orchard and Ironwood spend authorizations present in `signed` but not in
/// `original`. The completion path checks that they are exactly the required
/// ones and valid for the original's sighash.
fn added_signatures(original: &[u8], signed: &[u8]) -> Result<Vec<SpendAuthSignature>, String> {
    let original = Pczt::parse(original).map_err(|_| "Invalid migration original")?;
    let signed = Pczt::parse(signed).map_err(|_| "Invalid signed migration")?;
    let mut signatures = Vec::new();
    for (pool, before, after) in [
        (
            orchard::ValuePool::Orchard,
            original.orchard(),
            signed.orchard(),
        ),
        (
            orchard::ValuePool::Ironwood,
            original.ironwood(),
            signed.ironwood(),
        ),
    ] {
        if before.actions().len() != after.actions().len() {
            return Err("Vault changed the migration's actions".into());
        }
        for (index, (before, after)) in before.actions().iter().zip(after.actions()).enumerate() {
            match (
                before.spend().spend_auth_sig(),
                after.spend().spend_auth_sig(),
            ) {
                (None, Some(signature)) => {
                    signatures.push(SpendAuthSignature::from_parts(pool, index, *signature))
                }
                (Some(before), Some(after)) if before == after => {}
                (None, None) => {}
                _ => return Err("Vault changed an existing signature".into()),
            }
        }
    }
    Ok(signatures)
}
