//! Correspondence to an untouched voting SDK original, never signing authority.
//!
//! The shared governance codec/validator owns the context's meaning. These
//! checks only retain a producer original and identify the exact metadata-only
//! clone that a later request/response verifier must bind before application.
//! Controlled byte buffers zeroize on drop. Upstream PCZT/role temporaries do
//! not implement Zeroize; the caller still owns its SDK producer buffers.

use pczt::roles::redactor::Redactor;
use vizor_vault_core::governance::{context_key, MAX_CONTEXT_BYTES};
use vizor_vault_core::MAX_PCZT_BYTES;
use zcash_voting::delegate::KeystoneSigningRequest;
use zeroize::Zeroizing;

use super::{compact_signer_view, effect, Pczt, Signer};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum MappingError {
    Bounds,
    Producer,
    Original,
    Decoration,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct VotingSignatureTarget {
    pub(crate) action_index: u32,
    pub(crate) randomized_key: [u8; 32],
}

pub(crate) struct RetainedVotingOriginal {
    bundle_index: u32,
    bundle_count: u32,
    original: Zeroizing<Vec<u8>>,
    signer_view: Zeroizing<Vec<u8>>,
    effect: [u8; 32],
    sighash: [u8; 32],
    target: VotingSignatureTarget,
}

/// A clone-to-original mapping, not a verified request, response or signature.
pub(crate) struct MappedVotingOriginal {
    retained: RetainedVotingOriginal,
    decorated: Zeroizing<Vec<u8>>,
}

fn parse(bytes: &[u8]) -> Result<Pczt, MappingError> {
    if bytes.is_empty() || bytes.len() > MAX_PCZT_BYTES {
        return Err(MappingError::Bounds);
    }
    let pczt = Pczt::parse(bytes).map_err(|_| MappingError::Original)?;
    let canonical = Zeroizing::new(
        pczt.clone()
            .serialize()
            .map_err(|_| MappingError::Original)?,
    );
    if canonical.as_slice() != bytes {
        return Err(MappingError::Original);
    }
    Ok(pczt)
}

fn signature_target(pczt: &Pczt) -> Result<VotingSignatureTarget, MappingError> {
    // The pinned voting store persists exactly one Ironwood signature tuple.
    // This is mapping cardinality, not the closed governance shape predicate.
    if !pczt.transparent().inputs().is_empty()
        || !pczt.transparent().outputs().is_empty()
        || !pczt.sapling().spends().is_empty()
        || !pczt.sapling().outputs().is_empty()
        || !pczt.orchard().actions().is_empty()
        || pczt.ironwood().actions().len() != 1
    {
        return Err(MappingError::Producer);
    }
    let spend = pczt.ironwood().actions()[0].spend();
    if spend.spend_auth_sig().is_some() {
        return Err(MappingError::Producer);
    }
    Ok(VotingSignatureTarget {
        action_index: 0,
        randomized_key: *spend.rk(),
    })
}

fn sighash(pczt: &Pczt) -> Result<[u8; 32], MappingError> {
    let mut resolved = pczt.clone();
    resolved
        .resolve_fields()
        .map_err(|_| MappingError::Original)?;
    Signer::new(resolved)
        .map(|signer| signer.shielded_sighash())
        .map_err(|_| MappingError::Original)
}

impl RetainedVotingOriginal {
    pub(crate) fn capture(producer: &KeystoneSigningRequest) -> Result<Self, MappingError> {
        if producer.bundle_count == 0 || producer.bundle_index >= producer.bundle_count {
            return Err(MappingError::Producer);
        }
        let original = parse(&producer.pczt_bytes)?;
        // The voting producer has no global proprietary fields. In particular,
        // do not let the payment projection silently strip its owner-lock key.
        if !original.global().proprietary().is_empty() {
            return Err(MappingError::Producer);
        }
        let target = signature_target(&original)?;
        let sighash = sighash(&original)?;
        if producer.action_index != target.action_index
            || producer.rk.as_slice() != target.randomized_key
            || producer.pczt_sighash.as_slice() != sighash
        {
            return Err(MappingError::Producer);
        }
        // Voting keeps the ZIP 32 path but drops the account FVK just like
        // payments. The stored original and Keystone projection stay intact.
        let signer_view =
            Zeroizing::new(compact_signer_view(original).map_err(|_| MappingError::Original)?);
        let compact = parse(&signer_view)?;
        let effect = effect(&producer.pczt_bytes).map_err(|_| MappingError::Original)?;
        if signature_target(&compact)? != target
            || self::sighash(&compact)? != sighash
            || super::effect(&signer_view).map_err(|_| MappingError::Original)? != effect
        {
            return Err(MappingError::Original);
        }
        Ok(Self {
            bundle_index: producer.bundle_index,
            bundle_count: producer.bundle_count,
            original: Zeroizing::new(producer.pczt_bytes.clone()),
            signer_view,
            effect,
            sighash,
            target,
        })
    }

    pub(crate) fn signer_view(&self) -> &[u8] {
        &self.signer_view
    }

    fn check_decoration(&self, bytes: &[u8]) -> Result<(), MappingError> {
        let decorated = parse(bytes)?;
        let context = decorated
            .global()
            .proprietary()
            .get(context_key())
            .ok_or(MappingError::Decoration)?;
        if context.is_empty() || context.len() > MAX_CONTEXT_BYTES {
            return Err(MappingError::Bounds);
        }
        let stripped = Zeroizing::new(
            Redactor::new(decorated.clone())
                .redact_global_with(|mut global| global.redact_proprietary(context_key()))
                .finish()
                .serialize()
                .map_err(|_| MappingError::Decoration)?,
        );
        if stripped.as_slice() != self.signer_view.as_slice()
            || signature_target(&decorated)? != self.target
            || sighash(&decorated)? != self.sighash
            || effect(bytes).map_err(|_| MappingError::Original)? != self.effect
        {
            return Err(MappingError::Decoration);
        }
        Ok(())
    }

    pub(crate) fn bind_decoration(
        self,
        decorated: &[u8],
    ) -> Result<MappedVotingOriginal, MappingError> {
        self.check_decoration(decorated)?;
        Ok(MappedVotingOriginal {
            retained: self,
            decorated: Zeroizing::new(decorated.to_vec()),
        })
    }
}

impl MappedVotingOriginal {
    pub(crate) fn signer_view(&self) -> &[u8] {
        &self.decorated
    }

    pub(crate) fn original(&self) -> &[u8] {
        &self.retained.original
    }

    /// Call only alongside shared-core verification of the exact round response.
    /// This check alone permits no signature application or durable storage.
    pub(crate) fn revalidate(
        &self,
        producer: &KeystoneSigningRequest,
        decorated: &[u8],
    ) -> Result<(), MappingError> {
        if producer.bundle_index != self.retained.bundle_index
            || producer.bundle_count != self.retained.bundle_count
            || producer.pczt_bytes != self.retained.original.as_slice()
            || producer.action_index != self.retained.target.action_index
            || producer.rk.as_slice() != self.retained.target.randomized_key
            || producer.pczt_sighash.as_slice() != self.retained.sighash
            || decorated != self.decorated.as_slice()
        {
            return Err(MappingError::Original);
        }
        self.retained.check_decoration(decorated)
    }
}
