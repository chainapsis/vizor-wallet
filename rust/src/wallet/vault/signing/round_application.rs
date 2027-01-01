//! Custody-free correspondence and disposable application for one signing round.
//!
//! These values are data, never producer leases or completion permits. The
//! native parent retains originals, its accepted requests and adoption fences.

use pczt::roles::updater::Updater;
use vizor_vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{
        prepare_request, PreparedCustodyFreeRound, SigningRoundLimits, SigningRoundPrepareError,
    },
    spend::{InputAuthorization, ReviewPool, SpendReview},
    transparent_inputs::{
        validate_transparent_inputs, ReviewedTransparentInput, TransparentAccountContext,
    },
};
use vizor_vault_protocol::{
    signing_round::SigningRoundRequest, ActionSignature, MAX_SIGNING_ENVELOPE_BYTES,
};

use super::{
    effect, payment_signer_view, Pczt, PoolId, Redactor, Sha256, Signer, SpendAuthSignature,
};
use sha2::Digest;
use zeroize::Zeroizing;

use crate::wallet::vault::AccountExport;

/// Error categories never contain account, request or transaction bytes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RoundApplicationError {
    Bounds,
    Canonical,
    Account,
    Original,
    Metadata,
    Preparation,
    Response,
    Application,
    #[cfg(test)]
    Injected,
}

pub struct OriginalMemberSnapshot<'a> {
    ordinal: u32,
    original: &'a [u8],
}

impl<'a> OriginalMemberSnapshot<'a> {
    pub fn new(local_ordinal: u32, original_pczt: &'a [u8]) -> Self {
        Self {
            ordinal: local_ordinal,
            original: original_pczt,
        }
    }
}

struct Contexts {
    operation: SigningAccountContext,
    transparent: TransparentAccountContext,
}

fn contexts(source: &AccountExport) -> Result<Contexts, RoundApplicationError> {
    source
        .validate_identity(source.network())
        .map_err(|_| RoundApplicationError::Account)?;

    let operation = source
        .signing_account_context()
        .map_err(|_| RoundApplicationError::Account)?;
    let transparent = operation.transparent_context().clone();
    Ok(Contexts {
        operation,
        transparent,
    })
}

#[derive(Clone, PartialEq, Eq)]
struct OriginalBinding {
    ordinal: u32,
    digest: [u8; 32],
    review: SpendReview,
    transparent: Vec<ReviewedTransparentInput>,
}

#[cfg(test)]
#[derive(Clone, Copy, PartialEq, Eq)]
enum StageFault {
    AfterAppend(usize, usize),
    AfterMember(usize),
}

pub struct PreparedOriginalRound {
    source: Zeroizing<Vec<u8>>,
    request: Zeroizing<Vec<u8>>,
    bindings: Vec<OriginalBinding>,
    prepared: PreparedCustodyFreeRound,
}

pub struct StagedMember {
    ordinal: u32,
    source_digest: [u8; 32],
    account_digest: [u8; 32],
    request_id: [u8; 32],
    request_digest: [u8; 32],
    review: SpendReview,
    pczt: Zeroizing<Vec<u8>>,
}

impl StagedMember {
    pub fn local_ordinal(&self) -> u32 {
        self.ordinal
    }
    pub fn source_digest(&self) -> [u8; 32] {
        self.source_digest
    }
    pub fn pczt(&self) -> &[u8] {
        &self.pczt
    }

    /// Facts sealed by the same full original/signature verification as pczt.
    pub fn review(&self) -> &SpendReview {
        &self.review
    }

    /// Immutable identity sealed by the complete C2a verification, not caller
    /// metadata. This data still grants no producer lease or completion permit.
    pub fn matches_account_request(
        &self,
        canonical_account: &[u8],
        request_id: [u8; 32],
        request_digest: [u8; 32],
    ) -> bool {
        self.account_digest == <[u8; 32]>::from(Sha256::digest(canonical_account))
            && self.request_id == request_id
            && self.request_digest == request_digest
    }
}

pub struct RoundApplicationCandidates {
    members: Vec<StagedMember>,
}

impl RoundApplicationCandidates {
    pub fn members(&self) -> &[StagedMember] {
        &self.members
    }
    pub fn into_members(self) -> Vec<StagedMember> {
        self.members
    }
}

fn decode_request(bytes: &[u8]) -> Result<SigningRoundRequest, RoundApplicationError> {
    if bytes.is_empty() || bytes.len() > MAX_SIGNING_ENVELOPE_BYTES {
        return Err(RoundApplicationError::Bounds);
    }
    // Verify the complete canonical Protobuf request before retaining its bytes.
    SigningRoundRequest::decode(bytes).map_err(|_| RoundApplicationError::Canonical)
}

pub fn prepare_original_round(
    source: &AccountExport,
    originals: &[OriginalMemberSnapshot<'_>],
    canonical_request: &[u8],
) -> Result<PreparedOriginalRound, RoundApplicationError> {
    let context = contexts(source)?;
    let request = decode_request(canonical_request)?;
    let policy = super::policy::round(&request).map_err(|_| RoundApplicationError::Preparation)?;
    let limits =
        SigningRoundLimits::for_signing_request().map_err(|_| RoundApplicationError::Bounds)?;
    let prepared =
        prepare_request(&context.operation, policy, request.clone(), limits).map_err(|error| {
            if error == SigningRoundPrepareError::ResourceLimit {
                RoundApplicationError::Bounds
            } else {
                RoundApplicationError::Preparation
            }
        })?;
    let projection = prepared
        .response_projection(super::round_limits::RESPONSE_FRAGMENT_BYTES)
        .map_err(|e| match e {
            vizor_vault_core::signing_round_verification::SigningRoundProjectionError::ResourceLimit => {
                RoundApplicationError::Bounds
            }
            vizor_vault_core::signing_round_verification::SigningRoundProjectionError::Protocol => {
                RoundApplicationError::Preparation
            }
        })?;
    super::round_limits::check_response_capacity(
        projection.canonical_bytes(),
        projection.fragment_count(),
    )
    .map_err(|_| RoundApplicationError::Bounds)?;
    let reviews: Vec<_> = prepared
        .member_reviews()
        .map(|(ordinal, review)| {
            review
                .payment()
                .map(|payment| (ordinal, payment.clone()))
                .ok_or(RoundApplicationError::Preparation)
        })
        .collect::<Result<_, _>>()?;
    let bindings = bind_originals(originals, &request, &reviews, &context.transparent)?;
    Ok(PreparedOriginalRound {
        source: source.encode_native_identity(),
        request: Zeroizing::new(canonical_request.to_vec()),
        bindings,
        prepared,
    })
}

/// Verify the original inputs under the same account as the request.
fn transparent_facts(
    bytes: &[u8],
    context: &TransparentAccountContext,
) -> Result<Vec<ReviewedTransparentInput>, RoundApplicationError> {
    // Vault's crates and the voting SDK share a release of Common older than the wallet's.
    let pczt = zcash_voting::backend::pczt::Pczt::parse(bytes)
        .map_err(|_| RoundApplicationError::Original)?;
    validate_transparent_inputs(
        context.network(),
        &pczt,
        context,
        vizor_vault_protocol::MAX_ACTION_SIGNATURES,
    )
    .map_err(|_| RoundApplicationError::Original)
}

fn bind_originals(
    originals: &[OriginalMemberSnapshot<'_>],
    request: &SigningRoundRequest,
    reviews: &[(u32, SpendReview)],
    context: &TransparentAccountContext,
) -> Result<Vec<OriginalBinding>, RoundApplicationError> {
    if originals.len() != request.children().len() || originals.len() != reviews.len() {
        return Err(RoundApplicationError::Original);
    }
    let mut bindings = Vec::with_capacity(originals.len());
    for ((snapshot, child), (ordinal, review)) in
        originals.iter().zip(request.children()).zip(reviews)
    {
        if snapshot.ordinal != child.ordinal() || snapshot.ordinal != *ordinal {
            return Err(RoundApplicationError::Original);
        }
        let original =
            Pczt::parse(snapshot.original).map_err(|_| RoundApplicationError::Original)?;
        let compact =
            payment_signer_view(original.clone()).map_err(|_| RoundApplicationError::Metadata)?;
        if compact != child.request().pczt() {
            return Err(RoundApplicationError::Original);
        }
        let transparent = transparent_facts(snapshot.original, context)?;
        let compact_facts = transparent_facts(&compact, context)?;
        if transparent != compact_facts || transparent != review.transparent_inputs {
            return Err(RoundApplicationError::Original);
        }
        let resolved = unsigned_baseline(&original)?;
        let signer = Signer::new(resolved.clone()).map_err(|_| RoundApplicationError::Original)?;
        if signer.shielded_sighash() != review.shielded_sighash
            || effect(snapshot.original).map_err(|_| RoundApplicationError::Original)?
                != review.effect_hash
        {
            return Err(RoundApplicationError::Original);
        }
        let mut coordinates = Vec::new();
        for fact in &transparent {
            coordinates.push((ReviewPool::Transparent, fact.action_index));
        }
        for (index, spend) in resolved.sapling().spends().iter().enumerate() {
            let reviewed = review
                .inputs
                .iter()
                .find(|input| {
                    input.pool == ReviewPool::Sapling
                        && input.action_index == index as u32
                        && input.authorization == InputAuthorization::Required
                })
                .ok_or(RoundApplicationError::Original)?;
            if spend.rk() != &reviewed.randomized_key || spend.nullifier() != &reviewed.nullifier {
                return Err(RoundApplicationError::Original);
            }
            coordinates.push((ReviewPool::Sapling, index as u32));
        }
        for (pool, bundle) in [
            (ReviewPool::Orchard, resolved.orchard()),
            (ReviewPool::Ironwood, resolved.ironwood()),
        ] {
            for (index, action) in bundle.actions().iter().enumerate() {
                if action.spend().spend_auth_sig().is_none() {
                    let index = u32::try_from(index).map_err(|_| RoundApplicationError::Bounds)?;
                    let reviewed = review
                        .inputs
                        .iter()
                        .find(|input| {
                            input.pool == pool
                                && input.action_index == index
                                && input.authorization == InputAuthorization::Required
                        })
                        .ok_or(RoundApplicationError::Original)?;
                    if action.spend().rk() != &reviewed.randomized_key
                        || action.spend().nullifier() != &reviewed.nullifier
                    {
                        return Err(RoundApplicationError::Original);
                    }
                    coordinates.push((pool, index));
                }
            }
        }
        if coordinates.iter().copied().ne(review
            .required_signatures
            .iter()
            .map(|s| (s.pool, s.action_index)))
        {
            return Err(RoundApplicationError::Original);
        }
        bindings.push(OriginalBinding {
            ordinal: *ordinal,
            digest: Sha256::digest(snapshot.original).into(),
            review: review.clone(),
            transparent,
        });
    }
    Ok(bindings)
}

/// Typed reconstruction is not permission to erase source metadata.
fn unsigned_baseline(original: &Pczt) -> Result<Pczt, RoundApplicationError> {
    let mut resolved = original.clone();
    resolved
        .resolve_fields()
        .map_err(|_| RoundApplicationError::Original)?;
    metadata_equal(original, &resolved, false)?;
    let baseline = Signer::new(resolved)
        .map_err(|_| RoundApplicationError::Original)?
        .finish();
    metadata_equal(original, &baseline, false)?;
    Ok(baseline)
}

fn metadata_equal(before: &Pczt, after: &Pczt, signed: bool) -> Result<(), RoundApplicationError> {
    if before.transparent() != after.transparent()
        || before.sapling() != after.sapling()
        || before.orchard() != after.orchard()
        || before.ironwood() != after.ironwood()
    {
        return Err(RoundApplicationError::Metadata);
    }
    let mut left =
        serde_json::to_value(before.global()).map_err(|_| RoundApplicationError::Metadata)?;
    let mut right =
        serde_json::to_value(after.global()).map_err(|_| RoundApplicationError::Metadata)?;
    let old = left
        .as_object_mut()
        .and_then(|map| map.remove("tx_modifiable"))
        .and_then(|value| value.as_u64())
        .ok_or(RoundApplicationError::Metadata)?;
    let new = right
        .as_object_mut()
        .and_then(|map| map.remove("tx_modifiable"))
        .and_then(|value| value.as_u64())
        .ok_or(RoundApplicationError::Metadata)?;
    let expected = if signed { old & !0x83 } else { old };
    if left != right
        || new != expected
        || after.global().inputs_modifiable() != (!signed && before.global().inputs_modifiable())
        || after.global().outputs_modifiable() != (!signed && before.global().outputs_modifiable())
        || after.global().shielded_modifiable()
            != (!signed && before.global().shielded_modifiable())
        || after.global().has_sighash_single() != before.global().has_sighash_single()
    {
        return Err(RoundApplicationError::Metadata);
    }
    Ok(())
}

impl PreparedOriginalRound {
    pub fn verify_and_stage(
        self,
        source: &AccountExport,
        originals: &[OriginalMemberSnapshot<'_>],
        canonical_response: &[u8],
    ) -> Result<RoundApplicationCandidates, RoundApplicationError> {
        self.stage(
            source,
            originals,
            canonical_response,
            #[cfg(test)]
            None,
        )
    }

    fn stage(
        self,
        source: &AccountExport,
        originals: &[OriginalMemberSnapshot<'_>],
        canonical_response: &[u8],
        #[cfg(test)] fault: Option<StageFault>,
    ) -> Result<RoundApplicationCandidates, RoundApplicationError> {
        let retained = AccountExport::decode_native_identity(&self.source)
            .map_err(|_| RoundApplicationError::Account)?;
        if retained != *source || self.source != source.encode_native_identity() {
            return Err(RoundApplicationError::Account);
        }
        if canonical_response.is_empty()
            || canonical_response.len() > super::round_limits::RESPONSE_BYTES
        {
            return Err(RoundApplicationError::Bounds);
        }
        contexts(source)?;
        let request = decode_request(&self.request)?;
        // prepare_original_round bound these exact bytes; only check identity.
        if originals.len() != self.bindings.len()
            || originals
                .iter()
                .zip(&self.bindings)
                .any(|(snapshot, binding)| {
                    snapshot.ordinal != binding.ordinal
                        || <[u8; 32]>::from(Sha256::digest(snapshot.original)) != binding.digest
                })
        {
            return Err(RoundApplicationError::Original);
        }
        let verified = self
            .prepared
            .verify_response(canonical_response)
            .map_err(|_| RoundApplicationError::Response)?;
        let response = verified.into_response();
        // Every member was preflighted above; no S is returned until the entire
        // local vector passes.
        let mut members = Vec::with_capacity(originals.len());
        if response.children().len() != originals.len()
            || response.children().len() != request.children().len()
        {
            return Err(RoundApplicationError::Response);
        }
        let originals = originals
            .iter()
            .zip(&self.bindings)
            .zip(response.children())
            .zip(request.children());
        #[cfg(test)]
        let originals = originals.enumerate();
        #[cfg(not(test))]
        let originals = originals.map(|item| ((), item));
        for (_member_index, (((snapshot, binding), item), child)) in originals {
            if child.ordinal() != binding.ordinal {
                return Err(RoundApplicationError::Response);
            }
            let original =
                Pczt::parse(snapshot.original).map_err(|_| RoundApplicationError::Original)?;
            let baseline = unsigned_baseline(&original)?;
            let scopes = super::sapling::scoped_spends(source, &original, &binding.review)
                .map_err(|_| RoundApplicationError::Original)?;
            // Run transparent updates and preflight Signer extraction before
            // attaching Sapling proof keys so dependency builders never drop
            // an un-cleared keyed PCZT on early builder failure.
            let baseline = Updater::new(baseline)
                .update_transparent_with(|mut bundle| {
                    for input in &binding.transparent {
                        bundle.update_input_with(
                            input.action_index as usize,
                            |mut input_updater| {
                                input_updater.set_hash160_preimage(input.pubkey.to_vec());
                                Ok(())
                            },
                        )?;
                    }
                    Ok(())
                })
                .map_err(|_| RoundApplicationError::Application)?
                .finish();
            let baseline = Signer::new(baseline)
                .map_err(|_| RoundApplicationError::Application)?
                .finish();
            let baseline = if scopes.is_empty() {
                super::sapling::KeyedPczt::unkeyed(baseline)
            } else {
                // SDK verification above has checked the complete response and
                // scoped FVKs. The Signer also needs those keys for its own
                // nullifier checks. KeyedPczt / KeyedSigner clear them on every
                // normal, error or panic path before any PCZT escapes.
                super::sapling::attach(source, baseline, &scopes, response.sapling_proof_keys())
                    .map_err(|_| RoundApplicationError::Response)?
            };
            let mut signer = baseline
                .into_signer()
                .map_err(|_| RoundApplicationError::Application)?;
            let signatures = item.signatures();
            if signatures.len() != binding.review.required_signatures.len() {
                return Err(RoundApplicationError::Response);
            }
            let locations = signatures.iter().zip(&binding.review.required_signatures);
            #[cfg(test)]
            let locations = locations.enumerate();
            #[cfg(not(test))]
            let locations = locations.map(|item| ((), item));
            for (_index, (signature, location)) in locations {
                if signature.pool != signature_pool(location.pool)?
                    || signature.action_index != location.action_index
                {
                    return Err(RoundApplicationError::Response);
                }
                append_signature(signer.as_mut(), signature)?;
                #[cfg(test)]
                {
                    if fault == Some(StageFault::AfterAppend(_member_index, _index)) {
                        return Err(RoundApplicationError::Injected);
                    }
                }
            }
            let staged = signer.finish();
            confirm_staged_signatures(&staged, signatures)?;
            let staged = staged.into_cleared();
            check_staged_delta(&original, &staged, binding, signatures)?;
            let bytes = Zeroizing::new(
                staged
                    .clone()
                    .serialize()
                    .map_err(|_| RoundApplicationError::Application)?,
            );
            if effect(&bytes).map_err(|_| RoundApplicationError::Original)?
                != binding.review.effect_hash
            {
                return Err(RoundApplicationError::Original);
            }
            let signer = Signer::new(staged).map_err(|_| RoundApplicationError::Application)?;
            if signer.shielded_sighash() != binding.review.shielded_sighash {
                return Err(RoundApplicationError::Original);
            }
            for fact in &binding.transparent {
                if signer
                    .transparent_sighash(fact.action_index as usize)
                    .map_err(|_| RoundApplicationError::Application)?
                    != fact.sighash
                {
                    return Err(RoundApplicationError::Original);
                }
            }
            members.push(StagedMember {
                ordinal: binding.ordinal,
                source_digest: binding.digest,
                account_digest: Sha256::digest(&*self.source).into(),
                request_id: binding.review.request_id,
                request_digest: binding.review.request_digest,
                review: binding.review.clone(),
                pczt: bytes,
            });
            #[cfg(test)]
            {
                if fault == Some(StageFault::AfterMember(_member_index)) {
                    return Err(RoundApplicationError::Injected);
                }
            }
        }
        Ok(RoundApplicationCandidates { members })
    }
}

fn signature_pool(pool: ReviewPool) -> Result<PoolId, RoundApplicationError> {
    match pool {
        ReviewPool::QuantumSafe => Err(RoundApplicationError::Application),
        ReviewPool::Transparent => Ok(PoolId::Transparent),
        ReviewPool::Orchard => Ok(PoolId::Orchard),
        ReviewPool::Ironwood => Ok(PoolId::Ironwood),
        ReviewPool::Sapling => Ok(PoolId::Sapling),
    }
}

pub(crate) fn append_signature(
    signer: &mut Signer,
    signature: &ActionSignature,
) -> Result<(), RoundApplicationError> {
    match signature.pool {
        PoolId::QuantumSafe => Err(RoundApplicationError::Application),
        PoolId::Transparent => {
            let value = secp256k1::ecdsa::Signature::from_compact(&signature.signature)
                .map_err(|_| RoundApplicationError::Application)?;
            let mut low_s = value;
            low_s.normalize_s();
            if low_s != value {
                return Err(RoundApplicationError::Application);
            }
            signer
                .append_transparent_signature(signature.action_index as usize, value)
                .map_err(|_| RoundApplicationError::Application)
        }
        PoolId::Orchard | PoolId::Ironwood => {
            let pool = if signature.pool == PoolId::Orchard {
                orchard::ValuePool::Orchard
            } else {
                orchard::ValuePool::Ironwood
            };
            signer
                .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                    pool,
                    signature.action_index as usize,
                    signature
                        .compact()
                        .map_err(|_| RoundApplicationError::Application)?,
                ))
                .map_err(|_| RoundApplicationError::Application)
        }
        PoolId::Sapling => signer
            .apply_sapling_signature(
                signature.action_index as usize,
                signature
                    .compact()
                    .map_err(|_| RoundApplicationError::Application)?
                    .into(),
            )
            .map_err(|_| RoundApplicationError::Application),
    }
}

fn confirm_staged_signatures(
    staged: &super::sapling::KeyedPczt,
    signatures: &[ActionSignature],
) -> Result<(), RoundApplicationError> {
    // Re-appending the exact verified signatures must be an identity on S.
    // This also checks presence/canonical encoding of private T signature
    // fields and their required preimages before the whitelist comparison.
    let mut confirmation = staged
        .clone_keyed()
        .into_signer()
        .map_err(|_| RoundApplicationError::Application)?;
    for signature in signatures {
        append_signature(confirmation.as_mut(), signature)?;
    }
    let confirmed = confirmation.finish();
    metadata_equal(staged.as_ref(), confirmed.as_ref(), false)
}

fn check_staged_delta(
    original: &Pczt,
    staged: &Pczt,
    binding: &OriginalBinding,
    signatures: &[ActionSignature],
) -> Result<(), RoundApplicationError> {
    let mut redactor = Redactor::new(staged.clone());
    for signature in signatures {
        match signature.pool {
            PoolId::QuantumSafe => return Err(RoundApplicationError::Application),
            PoolId::Transparent => {
                let fact = binding
                    .transparent
                    .iter()
                    .find(|fact| fact.action_index == signature.action_index)
                    .ok_or(RoundApplicationError::Metadata)?;
                // The fresh validator established the exact 25-byte P2PKH
                // script. Its hash is the typed updater's preimage-map key.
                let script =
                    original.transparent().inputs()[fact.action_index as usize].script_pubkey();
                let hash: [u8; 20] = script
                    .get(3..23)
                    .ok_or(RoundApplicationError::Metadata)?
                    .try_into()
                    .map_err(|_| RoundApplicationError::Metadata)?;
                redactor = redactor.redact_transparent_with(|mut bundle| {
                    bundle.redact_input(fact.action_index as usize, |mut input| {
                        input.redact_partial_signature(fact.pubkey);
                        input.redact_hash160_preimage(hash);
                    });
                });
            }
            PoolId::Orchard => {
                redactor = redactor.redact_orchard_with(|mut bundle| {
                    bundle.redact_action(signature.action_index as usize, |mut action| {
                        action.clear_spend_auth_sig()
                    });
                })
            }
            PoolId::Ironwood => {
                redactor = redactor.redact_ironwood_with(|mut bundle| {
                    bundle.redact_action(signature.action_index as usize, |mut action| {
                        action.clear_spend_auth_sig()
                    });
                })
            }
            PoolId::Sapling => {
                redactor = redactor.redact_sapling_with(|mut bundle| {
                    bundle.redact_spend(signature.action_index as usize, |mut spend| {
                        spend.clear_spend_auth_sig();
                    });
                });
            }
        }
    }
    metadata_equal(original, &redactor.finish(), !signatures.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::vault::{
        sign_host_request,
        signing::{
            payment_signer_view,
            sapling::{
                keyed_pczt_lifecycle, reset_keyed_pczt_lifecycle, sapling_spends_lack_proof_keys,
                KeyedPcztLifecycle,
            },
        },
        synthetic_account_qr,
    };
    use incrementalmerkletree::{Hashable, MerklePath};
    use orchard::keys::Scope;
    use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer};
    use sapling_crypto::{value::NoteValue, Node, Note, Rseed};
    use vizor_vault_core::spend::SignatureLocation;
    use vizor_vault_protocol::{
        logical_manifest::LogicalOperationId,
        signing_round::{SigningRoundRequestChild, SigningRoundResponse},
        NetworkId, RequestId, SigningRequest,
    };
    use zcash_client_backend::fees::StandardFeeRule;
    use zcash_keys::keys::UnifiedFullViewingKey;
    use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding};
    use zcash_protocol::{
        consensus::{Network, NetworkUpgrade, Parameters},
        memo::MemoBytes,
        value::Zatoshis,
    };

    fn sapling_fixture() -> (AccountExport, Vec<u8>, Vec<u8>, Vec<u8>) {
        let source =
            AccountExport::decode(&synthetic_account_qr(NetworkId::Testnet, false)).unwrap();
        let network = Network::TestNetwork;
        let target = network.activation_height(NetworkUpgrade::Nu8).unwrap();
        let keys = UnifiedFullViewingKey::decode(&network, source.ufvk()).unwrap();
        let sapling = keys.sapling().unwrap();
        let ironwood = keys.orchard().unwrap();
        let external_note = Note::from_parts(
            sapling.default_address().1,
            NoteValue::from_raw(600_000),
            Rseed::AfterZip212([0x41; 32]),
        );
        let internal_note = Note::from_parts(
            sapling.change_address().1,
            NoteValue::from_raw(600_000),
            Rseed::AfterZip212([0x42; 32]),
        );
        // Spend two real Sapling notes (external + internal) rooted under one
        // synthetic tree so multiple spends & signatures are exercised.
        let mut path_1_elems: Vec<Node> = (0..32).map(|i| Node::empty_root(i.into())).collect();
        path_1_elems[0] = Node::from_cmu(&external_note.cmu());
        let path_1 = MerklePath::<Node, 32>::from_parts(path_1_elems, 1.into()).unwrap();
        let mut path_0_elems: Vec<Node> = (0..32).map(|i| Node::empty_root(i.into())).collect();
        path_0_elems[0] = Node::from_cmu(&internal_note.cmu());
        let path_0 = MerklePath::<Node, 32>::from_parts(path_0_elems, 0.into()).unwrap();
        let shared_anchor = path_0.root(Node::from_cmu(&external_note.cmu()));
        assert_eq!(
            shared_anchor,
            path_1.root(Node::from_cmu(&internal_note.cmu()))
        );
        let mut builder = Builder::new(
            network,
            target,
            BuildConfig::Standard {
                sapling_anchor: Some(shared_anchor.into()),
                orchard_anchor: None,
                ironwood_anchor: Some(orchard::Anchor::empty_tree()),
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        builder
            .add_sapling_spend::<StandardFeeRule>(sapling.fvk().clone(), external_note, path_0)
            .unwrap();
        builder
            .add_sapling_spend::<StandardFeeRule>(sapling.to_internal_fvk(), internal_note, path_1)
            .unwrap();
        for (i, address) in [sapling.default_address().1, sapling.change_address().1]
            .into_iter()
            .enumerate()
        {
            builder
                .add_sapling_output::<StandardFeeRule>(
                    None,
                    address,
                    Zatoshis::from_u64(if i == 0 { 500_000 } else { 0 }).unwrap(),
                    MemoBytes::empty(),
                )
                .unwrap();
            builder
                .add_ironwood_output::<StandardFeeRule>(
                    None,
                    ironwood.address_at(i as u32, Scope::Internal),
                    Zatoshis::from_u64(if i == 0 { 680_000 } else { 0 }).unwrap(),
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
        let pczt = IoFinalizer::new(Creator::build_from_parts(built.pczt_parts).unwrap())
            .finalize_io()
            .unwrap();
        let original = pczt.clone().serialize().unwrap();
        let account = source.as_protocol_export().account_commitment;
        let child = SigningRequest::new(
            RequestId::new([0x11; 32]),
            NetworkId::Testnet,
            account,
            payment_signer_view(pczt).unwrap(),
        )
        .unwrap();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([0x22; 32]),
            NetworkId::Testnet,
            account,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap()
        .encode_sensitive()
        .unwrap()
        .to_vec();
        let response = sign_host_request(&request);
        let decoded = SigningRoundResponse::decode(&response).unwrap();
        assert_eq!(decoded.sapling_proof_keys().len(), 2);
        (source, original, request, response)
    }

    #[test]
    fn staging_rechecks_the_reviewed_sighash_against_the_original_pczt() {
        let source = AccountExport::decode(include_bytes!(
            "../fixtures/sapling-viewing-account/testnet-account.pb"
        ))
        .unwrap();
        let originals = [OriginalMemberSnapshot::new(
            0,
            include_bytes!("../fixtures/independent/original.pczt"),
        )];
        let mut prepared = prepare_original_round(
            &source,
            &originals,
            include_bytes!("../fixtures/independent/request.pb"),
        )
        .unwrap();
        // Keep the request, original, effect hash and valid response intact.
        prepared.bindings[0].review.shielded_sighash[0] ^= 1;
        assert!(matches!(
            prepared.verify_and_stage(
                &source,
                &originals,
                include_bytes!("../fixtures/independent/response.pb"),
            ),
            Err(RoundApplicationError::Original)
        ));
    }

    #[test]
    fn sapling_staging_clears_proof_keys_on_success_and_all_post_attach_fault_and_error_paths() {
        let (source, original, request, response) = sapling_fixture();
        let originals = [OriginalMemberSnapshot::new(0, &original)];
        let decoded_response = SigningRoundResponse::decode(&response).unwrap();

        // 1. Happy path: staged output and confirmation clone both clear proof keys.
        reset_keyed_pczt_lifecycle();
        let staged = prepare_original_round(&source, &originals, &request)
            .unwrap()
            .verify_and_stage(&source, &originals, &response)
            .unwrap();
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 2,
                cleared: 2,
                active: 0,
            }
        );
        let parsed_member = Pczt::parse(staged.members()[0].pczt()).unwrap();
        assert!(sapling_spends_lack_proof_keys(&parsed_member));
        for key in decoded_response.sapling_proof_keys() {
            assert!(!staged.members()[0]
                .pczt()
                .windows(32)
                .any(|window| window == &key.key_bytes()[32..]));
        }

        // 2. StageFault::AfterAppend after attaching both scopes and applying signature 0.
        reset_keyed_pczt_lifecycle();
        let err = prepare_original_round(&source, &originals, &request)
            .unwrap()
            .stage(
                &source,
                &originals,
                &response,
                Some(StageFault::AfterAppend(0, 0)),
            )
            .err();
        assert_eq!(err, Some(RoundApplicationError::Injected));
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 1,
                cleared: 1,
                active: 0,
            }
        );

        // 3. StageFault::AfterMember after staging completes for member 0.
        reset_keyed_pczt_lifecycle();
        let err = prepare_original_round(&source, &originals, &request)
            .unwrap()
            .stage(
                &source,
                &originals,
                &response,
                Some(StageFault::AfterMember(0)),
            )
            .err();
        assert_eq!(err, Some(RoundApplicationError::Injected));
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 2,
                cleared: 2,
                active: 0,
            }
        );

        // 4. Signature-count mismatch after Sapling proof keys are attached.
        reset_keyed_pczt_lifecycle();
        let mut prepared = prepare_original_round(&source, &originals, &request).unwrap();
        prepared.bindings[0].review.required_signatures.pop();
        assert_eq!(
            prepared
                .verify_and_stage(&source, &originals, &response)
                .err(),
            Some(RoundApplicationError::Response)
        );
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 1,
                cleared: 1,
                active: 0,
            }
        );

        // 5. Signature coordinate mismatch (wrong action_index and wrong pool) after attach.
        for mutate in [
            |sig: &mut SignatureLocation| sig.action_index = 99,
            |sig: &mut SignatureLocation| sig.pool = ReviewPool::Orchard,
            |sig: &mut SignatureLocation| sig.pool = ReviewPool::QuantumSafe,
        ] {
            reset_keyed_pczt_lifecycle();
            let mut prepared = prepare_original_round(&source, &originals, &request).unwrap();
            mutate(&mut prepared.bindings[0].review.required_signatures[0]);
            assert!(prepared
                .verify_and_stage(&source, &originals, &response)
                .is_err());
            assert_eq!(
                keyed_pczt_lifecycle(),
                KeyedPcztLifecycle {
                    created: 1,
                    cleared: 1,
                    active: 0,
                }
            );
        }

        // 6. Post-confirmation / sighash mismatch after Sapling signatures applied.
        reset_keyed_pczt_lifecycle();
        let mut prepared = prepare_original_round(&source, &originals, &request).unwrap();
        prepared.bindings[0].review.shielded_sighash[0] ^= 1;
        assert_eq!(
            prepared
                .verify_and_stage(&source, &originals, &response)
                .err(),
            Some(RoundApplicationError::Original)
        );
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 2,
                cleared: 2,
                active: 0,
            }
        );

        // 7. append_signature error on a KeyedSigner (corrupted signature bytes) and
        // confirm_staged_signatures failure both clear every keyed PCZT.
        reset_keyed_pczt_lifecycle();
        let parsed_original = Pczt::parse(&original).unwrap();
        let prepared = prepare_original_round(&source, &originals, &request).unwrap();
        let scopes = super::super::sapling::scoped_spends(
            &source,
            &parsed_original,
            &prepared.bindings[0].review,
        )
        .unwrap();
        let keyed = super::super::sapling::attach(
            &source,
            unsigned_baseline(&parsed_original).unwrap(),
            &scopes,
            decoded_response.sapling_proof_keys(),
        )
        .unwrap();
        let mut bad_sig = decoded_response.children()[0].signatures()[0].clone();
        bad_sig.signature[0] ^= 0xff;
        let mut signer = keyed.into_signer().unwrap();
        assert_eq!(
            append_signature(signer.as_mut(), &bad_sig),
            Err(RoundApplicationError::Application)
        );
        drop(signer);
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 1,
                cleared: 1,
                active: 0,
            }
        );

        // 8. confirm_staged_signatures failure on a keyed staged PCZT drops both
        // confirmation and staged via RAII guards.
        reset_keyed_pczt_lifecycle();
        let keyed = super::super::sapling::attach(
            &source,
            unsigned_baseline(&parsed_original).unwrap(),
            &scopes,
            decoded_response.sapling_proof_keys(),
        )
        .unwrap();
        assert_eq!(
            confirm_staged_signatures(&keyed, &[bad_sig]),
            Err(RoundApplicationError::Application)
        );
        drop(keyed);
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 2,
                cleared: 2,
                active: 0,
            }
        );

        // 9. check_staged_delta failure (unsupported signature pool / missing transparent input).
        let cleared_baseline = unsigned_baseline(&parsed_original).unwrap();
        let bad_pool_sig = ActionSignature {
            pool: PoolId::QuantumSafe,
            action_index: 0,
            signature: vec![0; 64].into(),
        };
        assert_eq!(
            check_staged_delta(
                &parsed_original,
                &cleared_baseline,
                &prepared.bindings[0],
                &[bad_pool_sig],
            ),
            Err(RoundApplicationError::Application)
        );

        // 10. Panic unwind while KeyedPczt and KeyedSigner are live on the stack.
        reset_keyed_pczt_lifecycle();
        let unwind = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let keyed = super::super::sapling::attach(
                &source,
                unsigned_baseline(&parsed_original).unwrap(),
                &scopes,
                decoded_response.sapling_proof_keys(),
            )
            .unwrap();
            let _clone = keyed.clone_keyed();
            let _signer = keyed.into_signer().unwrap();
            panic!("simulated panic while holding keyed PCZT and Signer");
        }));
        assert!(unwind.is_err());
        assert_eq!(
            keyed_pczt_lifecycle(),
            KeyedPcztLifecycle {
                created: 2,
                cleared: 2,
                active: 0,
            }
        );
    }
}
