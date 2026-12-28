//! Independent Vault voting requests. A response is never a payment or broadcast permit.
use super::{
    qr_transport::VaultRequestQrProfile,
    signing::{
        governance_original::MappedVotingOriginal,
        policy,
        round_application::append_signature,
        round_limits,
        round_plan::{partition::MAX_MEMBERS, plan_requests, random_id, RoundPlanError},
    },
    AccountExport,
};
use vizor_vault_core::signing_round_verification::{
    prepare_request, PreparedCustodyFreeRound, SigningPurpose, SigningRoundLimits,
    SigningRoundPrepareError,
};
use vizor_vault_protocol::{signing_round::SigningRoundRequest, PoolId, RequestId, SigningRequest};
use zcash_voting::{delegate::KeystoneSigningRequest, storage::KeystoneSignatureInput};
use zeroize::{Zeroize, Zeroizing};

use crate::wallet::{
    keys::{get_verified_vault_signing_account, HardwareSignerKind},
    signer_capability::{require, SignerCapability},
    voting::{
        delegation::{RoundInputs, VizorDelegationPipeline},
        network::wallet_network,
    },
};
use std::sync::Arc;
use zcash_voting::{storage::VotingDb, ChainSubmissionControl, NoopProgressReporter, VotingError};

struct Member {
    producer: KeystoneSigningRequest,
    mapping: MappedVotingOriginal,
}

impl Drop for Member {
    fn drop(&mut self) {
        self.producer.pczt_bytes.zeroize();
        self.producer.redacted_pczt_bytes.zeroize();
        self.producer.display_memo.zeroize();
        self.producer.pczt_sighash.zeroize();
        self.producer.rk.zeroize();
    }
}

struct Request {
    range: std::ops::Range<usize>,
    bytes: Zeroizing<Vec<u8>>,
}

fn build_plan(
    source: &AccountExport,
    members: &[Member],
    profile: VaultRequestQrProfile,
    limit: usize,
) -> Result<Vec<Request>, RoundPlanError> {
    use RoundPlanError::*;
    let account = source.signing_account_context().map_err(|_| Source)?;
    let commitment = source.as_protocol_export().account_commitment;
    let views: Vec<_> = members.iter().map(|m| m.mapping.signer_view()).collect();
    let children = views
        .iter()
        .map(|v| {
            SigningRequest::new(
                RequestId::new(random_id()),
                source.protocol_network(),
                commitment,
                v.to_vec(),
            )
            .map_err(|_| Original)
        })
        .collect::<Result<Vec<_>, _>>()?;
    plan_requests(source, &children, &views, limit, profile, |_, req, _| {
        let policy = policy::round(&req).map_err(|_| Original)?;
        let prepared = prepare_request(
            &account,
            policy,
            req,
            SigningRoundLimits::for_signing_request().map_err(|_| Bounds)?,
        )
        .map_err(|e| {
            if e == SigningRoundPrepareError::ResourceLimit {
                TransportCapacity
            } else {
                Original
            }
        })?;
        if prepared.review().purpose() != SigningPurpose::VotingDelegation {
            return Err(Original);
        }
        let projection = prepared
            .response_projection(round_limits::RESPONSE_FRAGMENT_BYTES)
            .map_err(|error| match error {
                vizor_vault_core::signing_round_verification::SigningRoundProjectionError::ResourceLimit => TransportCapacity,
                _ => RoundPlanError::Request,
            })?;
        round_limits::check_response_capacity(
            projection.canonical_bytes(),
            projection.fragment_count(),
        )
        .map_err(|_| TransportCapacity)
    })
    .map(|requests| {
        requests
            .into_iter()
            .map(|(range, bytes)| self::Request { range, bytes })
            .collect()
    })
}

impl Request {
    fn prepare(&self, source: &AccountExport) -> Result<PreparedCustodyFreeRound, RoundPlanError> {
        let req = SigningRoundRequest::decode(&self.bytes).map_err(|_| RoundPlanError::Original)?;
        prepare_request(
            &source
                .signing_account_context()
                .map_err(|_| RoundPlanError::Source)?,
            policy::round(&req).map_err(|_| RoundPlanError::Original)?,
            req,
            SigningRoundLimits::for_signing_request().map_err(|_| RoundPlanError::Bounds)?,
        )
        .map_err(|_| RoundPlanError::Original)
    }
    fn extract(
        &self,
        source: &AccountExport,
        members: &[Member],
        response: &[u8],
    ) -> Result<Vec<KeystoneSignatureInput>, RoundPlanError> {
        use RoundPlanError::{Original, Response};
        let req = SigningRoundRequest::decode(&self.bytes).map_err(|_| Original)?;
        let verified = self
            .prepare(source)?
            .verify_response(response)
            .map_err(|_| Response)?;
        let signed = verified.response().children();
        let local = &members[self.range.clone()];
        if signed.len() != local.len() || req.children().len() != local.len() {
            return Err(Response);
        }
        local
            .iter()
            .zip(req.children())
            .zip(signed)
            .map(|((member, child), item)| {
                let producer = &member.producer;
                member
                    .mapping
                    .revalidate(producer, child.request().pczt())
                    .map_err(|_| Original)?;
                let [sig] = item.signatures() else {
                    return Err(Response);
                };
                if sig.pool != PoolId::Ironwood || sig.action_index != 0 {
                    return Err(Response);
                }
                let mut original =
                    pczt::Pczt::parse(member.mapping.original()).map_err(|_| Original)?;
                original.resolve_fields().map_err(|_| Original)?;
                let mut signer =
                    pczt::roles::signer::Signer::new(original).map_err(|_| Original)?;
                append_signature(&mut signer, sig).map_err(|_| Response)?;
                let signed = signer.finish();
                let sig = signed.ironwood().actions()[0]
                    .spend()
                    .spend_auth_sig()
                    .as_ref()
                    .ok_or(Response)?;
                Ok(KeystoneSignatureInput {
                    bundle_index: producer.bundle_index,
                    sig: sig.to_vec(),
                    sighash: producer.pczt_sighash.clone(),
                    rk: producer.rk.clone(),
                })
            })
            .collect()
    }
}

/// Use Vault's exact Unicode, length and hidden-scalar checks. The SDK validates
/// the name before checking layout, so an empty layout must fail at that step.
pub(crate) fn valid_round_name(name: &str) -> bool {
    use vizor_vault_core::governance::{GovernanceContext, GovernanceError};
    matches!(
        GovernanceContext {
            round_name: name.to_owned(),
            round_id: [0; 32],
            snapshot_height: 0,
            real_notes: vec![],
            padding: vec![],
            van_blinding: [0; 32]
        }
        .validate(),
        Err(GovernanceError::NoteLayout)
    )
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VotingFailure {
    Account,
    Preparation,
    Capacity,
    Response,
    Conflict,
    Storage,
    Closed,
}

fn identity(inputs: &RoundInputs) -> Result<AccountExport, VotingFailure> {
    let account = get_verified_vault_signing_account(
        &inputs.db_path,
        wallet_network(inputs.network),
        &inputs.account_uuid,
    )
    .map_err(|_| VotingFailure::Account)?
    .ok_or(VotingFailure::Account)?;
    require(Some(HardwareSignerKind::Vault), SignerCapability::Voting)
        .map_err(|_| VotingFailure::Account)?;
    if account.export.account_index() != 0 {
        return Err(VotingFailure::Account);
    }
    Ok(account.export)
}

/// The bundles one plan signs: the first `MAX_MEMBERS` of the sorted pending
/// bundles. The rest wait for the next plan, after these are stored.
fn next_plan(mut indices: Vec<u32>) -> Option<Vec<u32>> {
    if indices.is_empty() || indices.windows(2).any(|pair| pair[0] >= pair[1]) {
        return None;
    }
    indices.truncate(MAX_MEMBERS);
    Some(indices)
}

pub(crate) struct VotingRoundPlan {
    inputs: RoundInputs,
    control: ChainSubmissionControl,
    epoch: u64,
    db: Arc<VotingDb>,
    source: AccountExport,
    members: Vec<Member>,
    requests: Vec<Request>,
    current: usize,
}

impl VotingRoundPlan {
    pub(crate) fn new(
        inputs: RoundInputs,
        pipeline: &VizorDelegationPipeline,
        hotkey: [u8; 43],
        indices: Vec<u32>,
        profile: VaultRequestQrProfile,
        control: ChainSubmissionControl,
        epoch: u64,
    ) -> Result<Self, VotingFailure> {
        use VotingFailure::Preparation;
        let indices = next_plan(indices).ok_or(Preparation)?;
        if !valid_round_name(&inputs.round_name)
            || pipeline.wallet_id() != inputs.account_uuid
            || pipeline.round_id() != inputs.round_params.vote_round_id
            || pipeline.network() != inputs.network
        {
            return Err(Preparation);
        }
        let source = identity(&inputs)?;
        let full = zcash_voting::backend::zcash_keys::keys::UnifiedFullViewingKey::decode(
            &inputs.network,
            &source
                .effective_watch_ufvk()
                .map_err(|_| VotingFailure::Account)?,
        )
        .map_err(|_| VotingFailure::Account)?;
        let fvk = full.orchard().ok_or(VotingFailure::Account)?;
        let db = pipeline.voting_db();
        let mut members = Vec::with_capacity(indices.len());
        for index in indices {
            if control.is_cancelled() || control.operation_epoch() != epoch {
                return Err(VotingFailure::Closed);
            }
            let prepared = pipeline.prepare(index).map_err(|_| Preparation)?;
            if prepared.round_name != inputs.round_name
                || prepared.round_id != pipeline.round_id()
                || prepared.bundle_index != index
            {
                return Err(Preparation);
            }
            let producer = prepared
                .keystone_request(&db, &NoopProgressReporter)
                .map_err(|_| Preparation)?;
            let mapping = super::signing::governance_context::capture_and_decorate(
                &db,
                &inputs.account_uuid,
                &prepared,
                &producer,
                fvk,
                &hotkey,
            )
            .map_err(|_| Preparation)?;
            members.push(Member { producer, mapping });
        }
        let requests =
            build_plan(&source, &members, profile, round_limits::MEMBERS).map_err(|e| match e {
                RoundPlanError::Bounds | RoundPlanError::TransportCapacity => {
                    VotingFailure::Capacity
                }
                _ => Preparation,
            })?;
        Ok(Self {
            inputs,
            db,
            source,
            members,
            requests,
            current: 0,
            control,
            epoch,
        })
    }

    fn check(&self) -> Result<(), VotingFailure> {
        if self.control.is_cancelled() || self.control.operation_epoch() != self.epoch {
            return Err(VotingFailure::Closed);
        }
        if identity(&self.inputs)?.encode_native_identity() != self.source.encode_native_identity()
            || self.db.wallet_id() != self.inputs.account_uuid
        {
            return Err(VotingFailure::Account);
        }
        Ok(())
    }

    /// The request carries note openings: lend it from its zeroizing buffer, never copy it.
    pub(crate) fn request(&self) -> Result<(&[u8], u32, u32, u32), VotingFailure> {
        self.check()?;
        let req = self
            .requests
            .get(self.current)
            .ok_or(VotingFailure::Closed)?;
        Ok((
            req.bytes.as_slice(),
            self.current as u32 + 1,
            self.requests.len() as u32,
            self.members.len() as u32,
        ))
    }

    pub(crate) fn accept(&mut self, response: &[u8]) -> Result<bool, VotingFailure> {
        let req = self
            .requests
            .get(self.current)
            .ok_or(VotingFailure::Closed)?;
        let signatures = req
            .extract(&self.source, &self.members, response)
            .map_err(|_| VotingFailure::Response)?;
        self.check()?;
        // The SDK rechecks every persisted (sighash, rk) in the write transaction.
        // No cursor advances on conflict, stale response or a failed write.
        store(
            &self.db,
            &self.inputs.round_params.vote_round_id,
            &signatures,
        )?;
        self.current += 1;
        Ok(self.current == self.requests.len())
    }
}

fn store(
    db: &VotingDb,
    id: &str,
    signatures: &[KeystoneSignatureInput],
) -> Result<(), VotingFailure> {
    db.store_keystone_signatures_batch(id, signatures)
        .map(|_| ())
        .map_err(|e| match e {
            VotingError::KeystoneSignatureConflict { .. } => VotingFailure::Conflict,
            _ => VotingFailure::Storage,
        })
}

#[cfg(test)]
pub(crate) mod tests;
