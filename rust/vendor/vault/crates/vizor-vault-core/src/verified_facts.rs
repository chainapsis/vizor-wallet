//! Native-only facts captured by the complete spend validator.
//!
//! These values do not grant graph, signing, persistence, or transport authority.
//! They preserve associations that were established while validating the exact
//! PCZT so a later native graph validator does not need to reparse or correlate
//! review arrays supplied by a host.

use crate::spend::{OutputRole, ReviewPool};
use crate::transparent_inputs::{ReviewedTransparentInput, ReviewedTransparentOutput};

/// One owned shielded input that requires this signer.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedShieldedInputFact {
    pub(crate) pool: ReviewPool,
    pub(crate) action_index: u32,
    pub(crate) value_zat: u64,
    pub(crate) recipient: [u8; 43],
    pub(crate) nullifier: [u8; 32],
    pub(crate) note_commitment: [u8; 32],
}

impl VerifiedShieldedInputFact {
    pub fn pool(&self) -> ReviewPool {
        self.pool
    }

    pub fn action_index(&self) -> u32 {
        self.action_index
    }

    pub fn value_zat(&self) -> u64 {
        self.value_zat
    }

    pub fn recipient(&self) -> &[u8; 43] {
        &self.recipient
    }

    pub fn nullifier(&self) -> &[u8; 32] {
        &self.nullifier
    }

    pub fn note_commitment(&self) -> &[u8; 32] {
        &self.note_commitment
    }
}

/// One commitment-verified shielded output.
///
/// Positive outputs always carry the receiver and ownership role established by
/// the validator. A verified zero-value padding output remains a dependency
/// candidate but has no value-bearing receiver or role association.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedShieldedOutputFact {
    pub(crate) pool: ReviewPool,
    pub(crate) action_index: u32,
    pub(crate) value_zat: u64,
    pub(crate) receiver: Option<[u8; 43]>,
    pub(crate) role: Option<OutputRole>,
    pub(crate) note_commitment: [u8; 32],
}

impl VerifiedShieldedOutputFact {
    pub fn pool(&self) -> ReviewPool {
        self.pool
    }

    pub fn action_index(&self) -> u32 {
        self.action_index
    }

    pub fn value_zat(&self) -> u64 {
        self.value_zat
    }

    pub fn receiver(&self) -> Option<&[u8; 43]> {
        self.receiver.as_ref()
    }

    pub fn role(&self) -> Option<OutputRole> {
        self.role
    }

    pub fn note_commitment(&self) -> &[u8; 32] {
        &self.note_commitment
    }
}

/// Immutable transaction facts emitted by the existing complete validator.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedSpendFacts {
    pub(crate) effect_hash: [u8; 32],
    pub(crate) shielded_sighash: [u8; 32],
    pub(crate) shielded_inputs: Vec<VerifiedShieldedInputFact>,
    pub(crate) shielded_outputs: Vec<VerifiedShieldedOutputFact>,
    pub(crate) transparent_inputs: Vec<ReviewedTransparentInput>,
    pub(crate) transparent_outputs: Vec<ReviewedTransparentOutput>,
}

impl VerifiedSpendFacts {
    pub fn effect_hash(&self) -> &[u8; 32] {
        &self.effect_hash
    }

    pub fn shielded_sighash(&self) -> &[u8; 32] {
        &self.shielded_sighash
    }

    pub fn shielded_inputs(&self) -> &[VerifiedShieldedInputFact] {
        &self.shielded_inputs
    }

    pub fn shielded_outputs(&self) -> &[VerifiedShieldedOutputFact] {
        &self.shielded_outputs
    }

    pub fn transparent_inputs(&self) -> &[ReviewedTransparentInput] {
        &self.transparent_inputs
    }

    pub fn transparent_outputs(&self) -> &[ReviewedTransparentOutput] {
        &self.transparent_outputs
    }
}
