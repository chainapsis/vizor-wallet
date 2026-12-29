//! Each request is independently verified. Only the wallet owns the ordered plan.
use super::round_application::{
    prepare_original_round, OriginalMemberSnapshot, RoundApplicationError, StagedMember,
};
use crate::wallet::vault::{
    qr_transport::{is_capacity_error, VaultRequestQrProfile},
    AccountExport,
};
use rand::{rngs::OsRng, RngCore};
use sha2::{Digest, Sha256};
use std::ops::Range;
use vizor_vault_protocol::{
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse},
    RequestId, ScopedSaplingProofKey, SigningRequest,
};
use zeroize::Zeroizing;
pub(crate) mod partition;
use partition::minimum_partition;
pub use partition::RoundPlanError;

struct Request {
    range: Range<usize>,
    bytes: Zeroizing<Vec<u8>>,
}
pub struct OrdinaryRoundPlan {
    account: [u8; 32],
    originals: Vec<[u8; 32]>,
    requests: Vec<Request>,
    accepted: Vec<StagedRoundCheckpoint>,
}

pub struct StagedRoundCheckpoint {
    request: [u8; 32],
    response: Zeroizing<Vec<u8>>,
    members: Vec<StagedMember>,
}

fn digest(bytes: &[u8]) -> [u8; 32] {
    Sha256::digest(bytes).into()
}
pub(crate) fn random_id() -> [u8; 32] {
    let mut bytes = [0; 32];
    OsRng.fill_bytes(&mut bytes);
    bytes
}

fn snapshots<'a>(originals: &[&'a [u8]]) -> Vec<OriginalMemberSnapshot<'a>> {
    originals
        .iter()
        .enumerate()
        .map(|(ordinal, bytes)| OriginalMemberSnapshot::new(ordinal as u32, bytes))
        .collect()
}

/// The fewest independent round requests carrying `children`, in order, each
/// within `profile`'s QR capacity. Payments and voting both plan through this.
/// `sized` is what the state budget counts per member, and `admit` is the
/// caller's own check of one encoded request; it refuses a request that is too
/// large with `TransportCapacity`, so a shorter range is tried.
pub(crate) fn plan_requests(
    source: &AccountExport,
    children: &[SigningRequest],
    sized: &[&[u8]],
    max_round_members: usize,
    profile: VaultRequestQrProfile,
    admit: impl Fn(Range<usize>, SigningRoundRequest, &[u8]) -> Result<(), RoundPlanError>,
) -> Result<Vec<(Range<usize>, Zeroizing<Vec<u8>>)>, RoundPlanError> {
    let network = source.protocol_network();
    let commitment = source.as_protocol_export().account_commitment;
    // Reuse an ID only for trials starting at the same position. No two
    // published requests can start there, and the final trial is identical.
    let ids: Vec<_> = children
        .iter()
        .map(|_| LogicalOperationId::new(random_id()))
        .collect();
    let trial = |range: Range<usize>| {
        let local = children[range.clone()]
            .iter()
            .enumerate()
            .map(|(i, c)| SigningRoundRequestChild::new(i as u32, c.clone()))
            .collect();
        let request = SigningRoundRequest::new(ids[range.start], network, commitment, local)
            .map_err(|e| match e {
                vizor_vault_protocol::Error::EnvelopeTooLarge(_)
                | vizor_vault_protocol::Error::ResourceLimit => RoundPlanError::TransportCapacity,
                _ => RoundPlanError::Request,
            })?;
        profile.check_request(&request).map_err(|e| {
            if is_capacity_error(&e) {
                RoundPlanError::TransportCapacity
            } else {
                RoundPlanError::Request
            }
        })?;
        let bytes = request
            .encode_sensitive()
            .map_err(|_| RoundPlanError::Request)?;
        admit(range.clone(), request, &bytes)?;
        Ok::<_, RoundPlanError>((range, bytes))
    };
    let ranges = minimum_partition(sized, max_round_members, |range| match trial(range) {
        Ok(_) => Ok(true),
        Err(RoundPlanError::TransportCapacity) => Ok(false),
        Err(error) => Err(error),
    })?;
    ranges.into_iter().map(trial).collect()
}

impl OrdinaryRoundPlan {
    pub fn new(
        source: &AccountExport,
        originals: &[&[u8]],
        profile: VaultRequestQrProfile,
    ) -> Result<Self, RoundPlanError> {
        let mut children = Vec::new();
        let account = source.as_protocol_export();
        for original in originals {
            let pczt = pczt::Pczt::parse(original).map_err(|_| RoundPlanError::Original)?;
            let compact = super::payment_signer_view(pczt).map_err(|_| RoundPlanError::Original)?;
            children.push(
                SigningRequest::new(
                    RequestId::new(random_id()),
                    account.network,
                    account.account_commitment,
                    compact,
                )
                .map_err(|_| RoundPlanError::Request)?,
            );
        }
        let requests = plan_requests(
            source,
            &children,
            originals,
            super::round_limits::MEMBERS,
            profile,
            |range, _, bytes| {
                prepare_original_round(source, &snapshots(&originals[range]), bytes)
                    .map(|_| ())
                    .map_err(|e| match e {
                        RoundApplicationError::Bounds => RoundPlanError::TransportCapacity,
                        _ => RoundPlanError::Original,
                    })
            },
        )?
        .into_iter()
        .map(|(range, bytes)| Request { range, bytes })
        .collect();
        Ok(Self {
            account: digest(&source.encode_native_identity()),
            originals: originals.iter().map(|bytes| digest(bytes)).collect(),
            requests,
            accepted: Vec::new(),
        })
    }
    /// Re-verify the signed member against the retained source before proving.
    /// Scoped proof keys exist only inside this native proving step.
    pub(crate) fn prove_payment(
        &self,
        source: &AccountExport,
        originals: &[&[u8]],
        spend: Option<&str>,
        output: Option<&str>,
    ) -> Result<(Vec<Vec<u8>>, Vec<Vec<u8>>), String> {
        use pczt::Pczt;
        let (members, keys) = self
            .revalidate_accepted_with_sapling_keys(source, originals)
            .map_err(|_| "Vault payment is not fully signed")?;
        if members.len() != originals.len() {
            return Err("Incomplete Vault payment".into());
        }
        let mut proofs = Vec::with_capacity(members.len());
        let mut signatures = Vec::with_capacity(members.len());
        for (&original, member) in originals.iter().zip(members) {
            let pczt = Pczt::parse(original).map_err(|_| "Invalid original transaction")?;
            let scopes = super::sapling::scoped_spends(source, &pczt, member.review())
                .map_err(|e| e.to_string())?;
            let proof = if scopes.is_empty() {
                crate::wallet::sync::add_proofs_to_pczt(original, spend, output)?
            } else {
                super::sapling::prove(source, pczt, &scopes, &keys, spend, output)?
            };
            proofs.push(proof);
            signatures.push(member.pczt().to_vec());
        }
        Ok((proofs, signatures))
    }
    pub fn round_count(&self) -> usize {
        self.requests.len()
    }
    pub fn round_index(&self) -> usize {
        self.accepted.len()
    }
    pub fn is_accepted(&self) -> bool {
        self.round_index() == self.requests.len()
    }
    pub fn request_bytes(&self) -> Result<&[u8], RoundPlanError> {
        self.requests
            .get(self.round_index())
            .map(|r| r.bytes.as_slice())
            .ok_or(RoundPlanError::State)
    }

    pub(crate) fn check(
        &self,
        source: &AccountExport,
        originals: &[&[u8]],
    ) -> Result<(), RoundPlanError> {
        if digest(&source.encode_native_identity()) != self.account {
            return Err(RoundPlanError::Source);
        }
        if originals.len() != self.originals.len()
            || originals
                .iter()
                .zip(&self.originals)
                .any(|(b, d)| digest(b) != *d)
        {
            return Err(RoundPlanError::Original);
        }
        Ok(())
    }
    fn verify(
        request: &Request,
        source: &AccountExport,
        originals: &[&[u8]],
        response: &[u8],
    ) -> Result<Vec<StagedMember>, RoundPlanError> {
        let local = snapshots(&originals[request.range.clone()]);
        prepare_original_round(source, &local, &request.bytes)
            .map_err(|_| RoundPlanError::Original)?
            .verify_and_stage(source, &local, response)
            .map(|r| r.into_members())
            .map_err(|_| RoundPlanError::Response)
    }
    pub fn stage_response(
        &self,
        source: &AccountExport,
        originals: &[&[u8]],
        response: &[u8],
    ) -> Result<StagedRoundCheckpoint, RoundPlanError> {
        self.check(source, originals)?;
        let request = self
            .requests
            .get(self.round_index())
            .ok_or(RoundPlanError::State)?;
        let members = Self::verify(request, source, originals, response)?;
        Ok(StagedRoundCheckpoint {
            request: digest(&request.bytes),
            response: Zeroizing::new(response.to_vec()),
            members,
        })
    }
    pub fn publish(&mut self, stage: StagedRoundCheckpoint) -> Result<(), RoundPlanError> {
        if digest(self.request_bytes()?) != stage.request {
            return Err(RoundPlanError::State);
        }
        self.accepted.push(stage);
        Ok(())
    }
    pub fn revalidate_accepted_with_sapling_keys<'a>(
        &'a self,
        source: &AccountExport,
        originals: &[&[u8]],
    ) -> Result<(Vec<&'a StagedMember>, Vec<ScopedSaplingProofKey>), RoundPlanError> {
        self.check(source, originals)?;
        if !self.is_accepted() {
            return Err(RoundPlanError::State);
        }
        let mut members = Vec::new();
        let mut keys: Vec<ScopedSaplingProofKey> = Vec::new();
        for (request, accepted) in self.requests.iter().zip(&self.accepted) {
            let fresh = Self::verify(request, source, originals, &accepted.response)?;
            if fresh.len() != accepted.members.len()
                || fresh
                    .iter()
                    .zip(&accepted.members)
                    .any(|(a, b)| a.pczt() != b.pczt() || a.source_digest() != b.source_digest())
            {
                return Err(RoundPlanError::State);
            }
            let response = SigningRoundResponse::decode(&accepted.response)
                .map_err(|_| RoundPlanError::Response)?;
            for key in response.sapling_proof_keys() {
                if let Some(previous) = keys.iter().find(|old| old.scope() == key.scope()) {
                    if previous != key {
                        return Err(RoundPlanError::Response);
                    }
                } else {
                    keys.push(
                        ScopedSaplingProofKey::from_bytes(key.scope(), key.key_bytes())
                            .map_err(|_| RoundPlanError::Response)?,
                    );
                }
            }
            members.extend(&accepted.members);
        }
        keys.sort_by_key(ScopedSaplingProofKey::scope);
        Ok((members, keys))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const ORIGINAL: &[u8] = include_bytes!("../fixtures/independent/original.pczt");
    const REQUEST: &[u8] = include_bytes!("../fixtures/independent/request.pb");
    const RESPONSE: &[u8] = include_bytes!("../fixtures/independent/response.pb");

    fn account() -> AccountExport {
        AccountExport::decode(include_bytes!(
            "../fixtures/sapling-viewing-account/testnet-account.pb"
        ))
        .unwrap()
    }

    fn captured_plan(source: &AccountExport) -> OrdinaryRoundPlan {
        let mut plan =
            OrdinaryRoundPlan::new(source, &[ORIGINAL], VaultRequestQrProfile::Mobile).unwrap();
        // Restore the synthetic producer IDs for the captured response.
        plan.requests[0].bytes = Zeroizing::new(REQUEST.to_vec());
        plan
    }

    #[test]
    fn independent_vault_vector_requires_the_retained_original_and_exact_response() {
        let source = account();
        let originals = [ORIGINAL];
        let local = snapshots(&originals);
        let prepare = || prepare_original_round(&source, &local, REQUEST).unwrap();
        let mut changed = RESPONSE.to_vec();
        *changed.last_mut().unwrap() ^= 1;
        assert!(prepare()
            .verify_and_stage(&source, &local, &changed)
            .is_err());
        let staged = prepare()
            .verify_and_stage(&source, &local, RESPONSE)
            .unwrap();
        assert_eq!(staged.members().len(), 1);
        assert_eq!(staged.members()[0].source_digest(), digest(ORIGINAL));
        let mut plan = captured_plan(&source);
        let stage = plan.stage_response(&source, &originals, RESPONSE).unwrap();
        let mut replacement =
            OrdinaryRoundPlan::new(&source, &originals, VaultRequestQrProfile::Mobile).unwrap();
        let stale = plan.stage_response(&source, &originals, RESPONSE).unwrap();
        assert_eq!(replacement.publish(stale), Err(RoundPlanError::State));
        assert_eq!(replacement.round_index(), 0);
        let replay = plan.stage_response(&source, &originals, RESPONSE).unwrap();
        plan.publish(stage).unwrap();
        assert_eq!(plan.publish(replay), Err(RoundPlanError::State));
        assert!(plan.is_accepted());
        let (verified, keys) = plan
            .revalidate_accepted_with_sapling_keys(&source, &originals)
            .unwrap();
        assert_eq!(verified.len(), 1);
        assert!(keys.is_empty());
    }

    #[test]
    fn qr_equality_does_not_authorize_a_changed_signing_derivation() {
        let source = account();
        let mut fingerprint = *source.seed_fingerprint();
        fingerprint[0] ^= 1;
        let changed = AccountExport::from_native(
            source.network(),
            source.account_index(),
            fingerprint,
            source.ufvk(),
        )
        .unwrap();
        assert_eq!(source, changed);
        let original_export = source.as_protocol_export();
        let changed_export = changed.as_protocol_export();
        assert_eq!(original_export, changed_export);
        assert!(!original_export.same_account_and_fingerprint(&changed_export));

        let originals = [ORIGINAL];
        let local = snapshots(&originals);
        let prepared = prepare_original_round(&source, &local, REQUEST).unwrap();
        assert!(matches!(
            prepared.verify_and_stage(&changed, &local, RESPONSE),
            Err(RoundApplicationError::Account)
        ));

        let mut plan = captured_plan(&source);
        assert!(matches!(
            plan.stage_response(&changed, &originals, RESPONSE),
            Err(RoundPlanError::Source)
        ));
        let stage = plan.stage_response(&source, &originals, RESPONSE).unwrap();
        plan.publish(stage).unwrap();
        assert!(matches!(
            plan.revalidate_accepted_with_sapling_keys(&changed, &originals),
            Err(RoundPlanError::Source)
        ));
        assert!(plan
            .revalidate_accepted_with_sapling_keys(&source, &originals)
            .is_ok());
    }

    #[test]
    fn valid_signatures_cannot_authorize_a_different_aggregate_review() {
        use vizor_vault_protocol::{signing_round::SigningRoundResponseItem, ReviewHash};

        let source = account();
        let request = SigningRoundRequest::decode(REQUEST).unwrap();
        let response = SigningRoundResponse::decode(RESPONSE).unwrap();
        let mut hash = *response.aggregate_review_hash().as_bytes();
        hash[0] ^= 1;
        let changed = SigningRoundResponse::new(
            &request,
            ReviewHash::new(hash),
            response
                .children()
                .iter()
                .map(|item| SigningRoundResponseItem::new(item.signatures().to_vec()))
                .collect(),
        )
        .unwrap()
        .encode()
        .unwrap();
        let mut plan = captured_plan(&source);
        assert!(matches!(
            plan.stage_response(&source, &[ORIGINAL], &changed),
            Err(RoundPlanError::Response)
        ));
        assert_eq!(plan.request_bytes().unwrap(), REQUEST);
        let stage = plan.stage_response(&source, &[ORIGINAL], RESPONSE).unwrap();
        plan.publish(stage).unwrap();
        assert!(plan.is_accepted());
    }

    #[test]
    fn bound_response_must_cover_the_reviewed_signature_coordinates() {
        use vizor_vault_protocol::{signing_round::SigningRoundResponseItem, PoolId};

        let source = account();
        let originals = [ORIGINAL];
        let request = SigningRoundRequest::decode(REQUEST).unwrap();
        let response = SigningRoundResponse::decode(RESPONSE).unwrap();
        let expected = &response.children()[0].signatures()[0];
        assert_eq!(expected.pool, PoolId::Ironwood);
        assert_eq!(expected.action_index, 1);
        let mut other_pool = expected.clone();
        other_pool.pool = PoolId::Orchard;
        let mut other_index = expected.clone();
        other_index.action_index = 0;

        let mut plan = captured_plan(&source);
        for signatures in [
            vec![other_pool],
            vec![other_index.clone()],
            vec![other_index, expected.clone()],
        ] {
            let body = SigningRoundResponse::new(
                &request,
                response.aggregate_review_hash(),
                vec![SigningRoundResponseItem::new(signatures)],
            )
            .unwrap()
            .encode()
            .unwrap();
            assert!(matches!(
                plan.stage_response(&source, &originals, &body),
                Err(RoundPlanError::Response)
            ));
            assert_eq!(plan.request_bytes().unwrap(), REQUEST);
        }
        let stage = plan.stage_response(&source, &originals, RESPONSE).unwrap();
        plan.publish(stage).unwrap();
        assert!(plan.is_accepted());
    }

    #[test]
    fn fresh_plans_refuse_other_responses_and_changed_originals() {
        let source = account();
        let originals = [ORIGINAL];
        for profile in [
            VaultRequestQrProfile::Desktop,
            VaultRequestQrProfile::Mobile,
        ] {
            let plan = OrdinaryRoundPlan::new(&source, &originals, profile).unwrap();
            assert!(!plan.is_accepted());
            let request = SigningRoundRequest::decode(plan.request_bytes().unwrap()).unwrap();
            let replacement = OrdinaryRoundPlan::new(&source, &originals, profile).unwrap();
            assert_ne!(
                request.operation_id(),
                SigningRoundRequest::decode(replacement.request_bytes().unwrap())
                    .unwrap()
                    .operation_id()
            );
            assert_eq!(request.children().len(), 1);
            assert_eq!(request.children()[0].ordinal(), 0);
            assert_ne!(
                request.operation_id(),
                SigningRoundRequest::decode(REQUEST).unwrap().operation_id()
            );
            assert!(matches!(
                plan.stage_response(&source, &originals, RESPONSE),
                Err(RoundPlanError::Response)
            ));
            assert!(matches!(
                plan.stage_response(&source, &[&ORIGINAL[1..]], RESPONSE),
                Err(RoundPlanError::Original)
            ));
            assert_eq!(plan.round_index(), 0);
            assert!(plan
                .revalidate_accepted_with_sapling_keys(&source, &originals)
                .is_err());
        }
    }

    #[test]
    fn host_signs_minimal_mobile_split_and_refuses_replacement_or_replay() {
        let source = account();
        // Two different public inputs. Retained non-reserved metadata pushes
        // the combined request past the 256-part narrow-mobile limit while
        // each member and the combined wide request remain admissible.
        let padded = |original: &[u8]| {
            pczt::roles::updater::Updater::new(pczt::Pczt::parse(original).unwrap())
                .update_global_with(|mut global| {
                    for i in 0..53 {
                        global.set_proprietary(format!("test:padding:{i}"), vec![0; 1000]);
                    }
                })
                .finish()
                .serialize()
                .unwrap()
        };
        let first = padded(include_bytes!("../fixtures/signing-round-v1/testnet/base-independent-two-round/members/000-original.pczt"));
        let second = padded(include_bytes!("../fixtures/signing-round-v1/testnet/base-independent-two-round/members/001-original.pczt"));
        let originals = [first.as_slice(), second.as_slice()];
        let mut plan =
            OrdinaryRoundPlan::new(&source, &originals, VaultRequestQrProfile::Mobile).unwrap();
        assert_eq!(plan.requests.len(), 2);
        let desktop =
            OrdinaryRoundPlan::new(&source, &originals, VaultRequestQrProfile::Desktop).unwrap();
        assert_eq!(desktop.requests.len(), 1);
        let combined = SigningRoundRequest::decode(desktop.request_bytes().unwrap()).unwrap();
        assert!(VaultRequestQrProfile::Mobile
            .round_cycle(&combined)
            .is_err());
        let mut previous_id = None;
        while !plan.is_accepted() {
            let request = plan.request_bytes().unwrap().to_vec();
            let decoded = SigningRoundRequest::decode(&request).unwrap();
            assert_ne!(previous_id, Some(decoded.operation_id()));
            previous_id = Some(decoded.operation_id());
            let response = crate::wallet::vault::sign_host_request(&request);
            assert!(plan
                .stage_response(&source, &[&second, &first], &response)
                .is_err());
            assert_eq!(plan.request_bytes().unwrap(), request);
            let stage = plan.stage_response(&source, &originals, &response).unwrap();
            plan.publish(stage).unwrap();
            assert!(plan.stage_response(&source, &originals, &response).is_err());
        }
        let (applied, _) = plan
            .revalidate_accepted_with_sapling_keys(&source, &originals)
            .unwrap();
        assert_eq!(applied.len(), originals.len());
        for (member, original) in applied.iter().zip(originals) {
            assert_eq!(member.source_digest(), digest(original));
            assert_ne!(member.pczt(), original);
        }
    }

    #[test]
    fn response_byte_and_frame_limits_are_independent() {
        use crate::wallet::vault::signing::round_limits::check_response_capacity;
        let limit = vizor_vault_protocol::signing_limits::ORDINARY_RESPONSE;
        assert!(check_response_capacity(limit.bytes, limit.frames).is_ok());
        assert!(check_response_capacity(limit.bytes + 1, limit.frames).is_err());
        assert!(check_response_capacity(limit.bytes, limit.frames + 1).is_err());
    }

    #[test]
    fn sapling_prove_payment_clears_keyed_pczts_across_missing_and_invalid_prover_paths() {
        use crate::wallet::vault::{
            sign_host_request,
            signing::sapling::{
                keyed_pczt_lifecycle, reset_keyed_pczt_lifecycle, sapling_spends_lack_proof_keys,
                KeyedPcztLifecycle,
            },
            synthetic_account_qr,
        };
        use incrementalmerkletree::{Hashable, MerklePath};
        use orchard::keys::Scope;
        use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer};
        use sapling_crypto::{value::NoteValue, Node, Note, Rseed};
        use vizor_vault_protocol::NetworkId;
        use zcash_client_backend::fees::StandardFeeRule;
        use zcash_keys::keys::UnifiedFullViewingKey;
        use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding};
        use zcash_protocol::{
            consensus::{Network, NetworkUpgrade, Parameters},
            memo::MemoBytes,
            value::Zatoshis,
        };

        let source =
            AccountExport::decode(&synthetic_account_qr(NetworkId::Testnet, false)).unwrap();
        let network = Network::TestNetwork;
        let target = network.activation_height(NetworkUpgrade::Nu8).unwrap();
        let keys = UnifiedFullViewingKey::decode(&network, source.ufvk()).unwrap();
        let sapling = keys.sapling().unwrap();
        let ironwood = keys.orchard().unwrap();
        let note = Note::from_parts(
            sapling.default_address().1,
            NoteValue::from_raw(1_000_000),
            Rseed::AfterZip212([0x77; 32]),
        );
        let path = MerklePath::<Node, 32>::from_parts(
            (0..32).map(|i| Node::empty_root(i.into())).collect(),
            0.into(),
        )
        .unwrap();
        let mut builder = Builder::new(
            network,
            target,
            BuildConfig::Standard {
                sapling_anchor: Some(path.root(Node::from_cmu(&note.cmu())).into()),
                orchard_anchor: None,
                ironwood_anchor: Some(orchard::Anchor::empty_tree()),
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        builder
            .add_sapling_spend::<StandardFeeRule>(sapling.fvk().clone(), note, path)
            .unwrap();
        for (i, address) in [sapling.default_address().1, sapling.change_address().1]
            .into_iter()
            .enumerate()
        {
            builder
                .add_sapling_output::<StandardFeeRule>(
                    None,
                    address,
                    Zatoshis::from_u64(if i == 0 { 400_000 } else { 0 }).unwrap(),
                    MemoBytes::empty(),
                )
                .unwrap();
            builder
                .add_ironwood_output::<StandardFeeRule>(
                    None,
                    ironwood.address_at(i as u32, Scope::Internal),
                    Zatoshis::from_u64(if i == 0 { 580_000 } else { 0 }).unwrap(),
                    MemoBytes::empty(),
                )
                .unwrap();
        }
        let built = builder
            .build_for_pczt(
                voting_crypto_deps::rand::rngs::OsRng,
                &StandardFeeRule::Zip317,
            )
            .unwrap();
        let original = IoFinalizer::new(Creator::build_from_parts(built.pczt_parts).unwrap())
            .finalize_io()
            .unwrap()
            .serialize()
            .unwrap();
        let originals = [original.as_slice()];

        let mut plan =
            OrdinaryRoundPlan::new(&source, &originals, VaultRequestQrProfile::Mobile).unwrap();
        let request = plan.request_bytes().unwrap().to_vec();
        let response = sign_host_request(&request);

        reset_keyed_pczt_lifecycle();
        let stage = plan.stage_response(&source, &originals, &response).unwrap();
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 2,
                cleared: 2,
                active: 0,
            }
        );
        assert!(sapling_spends_lack_proof_keys(
            &pczt::Pczt::parse(stage.members[0].pczt()).unwrap()
        ));
        plan.publish(stage).unwrap();

        // Missing or empty Sapling params drops the attached KeyedPczt cleanly.
        for (spend, output) in [(None, None), (Some(""), Some(""))] {
            reset_keyed_pczt_lifecycle();
            let err = plan
                .prove_payment(&source, &originals, spend, output)
                .unwrap_err();
            assert!(err.contains("Sapling params"));
            // 2 keyed PCZTs during revalidation staging + 1 attached for proving.
            assert_eq!(
                keyed_pczt_lifecycle(),
                KeyedPcztLifecycle {
                    created: 3,
                    cleared: 3,
                    active: 0,
                }
            );
        }

        // Corrupt/missing Sapling parameter files panic inside LocalTxProver::new
        // while KeyedPczt is on the stack; Drop clears proof_generation_key on unwind.
        let bad_spend = tempfile::NamedTempFile::new().unwrap();
        let bad_output = tempfile::NamedTempFile::new().unwrap();
        reset_keyed_pczt_lifecycle();
        let unwind = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let _ = plan.prove_payment(
                &source,
                &originals,
                bad_spend.path().to_str(),
                bad_output.path().to_str(),
            );
        }));
        assert!(unwind.is_err());
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 3,
                cleared: 3,
                active: 0,
            }
        );
    }
}

#[cfg(test)]
#[path = "round_plan/tests/external_peer/mod.rs"]
mod external_peer;

// Outside the strict peer's test filter: only the simulator lane launches vault-sim.
#[cfg(test)]
mod simulator {
    use super::external_peer::simulator;
    #[test]
    #[ignore = "external Vault simulator: scripts/vault-e2e/simulator.sh"]
    fn accounts_and_fixed() {
        simulator::accounts_and_fixed()
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    #[ignore = "external Vault simulator: scripts/vault-e2e/simulator.sh"]
    async fn dynamic_payments() {
        simulator::dynamic_payments().await
    }
}

// This process only funds the disposable Flutter DB and checks the broadcast.
// Keep it out of both standalone external-peer test filters.
#[cfg(test)]
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "private Flutter fixture pipes: scripts/vault-e2e/run.sh --vault-mode cli"]
async fn flutter_vault_fixture() {
    external_peer::flutter_fixture().await
}
