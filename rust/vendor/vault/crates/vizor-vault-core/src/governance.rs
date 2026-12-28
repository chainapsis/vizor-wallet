//! Bounded shared metadata codec for voting delegation.
//!
//! This codec does not admit a transaction or authenticate election metadata.
//! Note openings stay inside the native boundary; they are not a UI projection.

mod derivation;
pub(crate) mod prefix;
mod validation;
pub use derivation::{BALLOT_DIVISOR, GovernanceBindings};
pub use validation::{
    GovernanceReview, GovernanceValidationError, ValidatedVotingDelegation, validate_delegation,
};

use orchard::note::{RandomSeed, Rho};
use pasta_curves::{group::ff::PrimeField, pallas};
use thiserror::Error;
use vizor_vault_protocol::protobuf::{self, Reader};
use zeroize::{Zeroize, Zeroizing};

pub fn context_key() -> &'static str {
    vizor_vault_protocol::governance_key()
}
pub const MAX_CONTEXT_BYTES: usize = 1024;
pub use vizor_vault_protocol::signing_limits::{MAX_MONEY, MAX_ROUND_NAME_BYTES};
pub const NOTE_SLOTS: usize = 5;

/// The two TX1 profiles share a signature domain. The payment path reserves
/// each amount pair even when other actions change the aggregate balance.
pub(crate) fn tx1_balance(input: u64, output: u64) -> Option<u64> {
    match (input, output) {
        (1, 0) => Some(1), // effects v1
        (1, 1) => Some(0), // effects v2
        _ => None,
    }
}

/// An original V3 note opening. Values are never trusted ownership assertions.
#[derive(Clone, PartialEq, Eq)]
pub struct RealNoteOpening {
    pub scope: u8,
    pub diversifier: [u8; 11],
    pub value_zat: u64,
    pub rho: [u8; 32],
    pub rseed: [u8; 32],
}

/// An original persisted padding opening; its array position determines its slot.
#[derive(Clone, PartialEq, Eq)]
pub struct PaddingOpening {
    pub rho: [u8; 32],
    pub rseed: [u8; 32],
}

/// Version-one witness context. Encoding always validates these public fields.
/// Deliberately has no Debug implementation that could disclose note openings.
#[derive(Clone, PartialEq, Eq)]
pub struct GovernanceContext {
    pub round_id: [u8; 32],
    pub round_name: String,
    pub snapshot_height: u32,
    pub real_notes: Vec<RealNoteOpening>,
    pub padding: Vec<PaddingOpening>,
    pub van_blinding: [u8; 32],
}

impl Zeroize for RealNoteOpening {
    fn zeroize(&mut self) {
        self.scope.zeroize();
        self.diversifier.zeroize();
        self.value_zat.zeroize();
        self.rho.zeroize();
        self.rseed.zeroize();
    }
}
impl Drop for RealNoteOpening {
    fn drop(&mut self) {
        self.zeroize();
        #[cfg(test)]
        cleanup_tests::record(
            0,
            self.scope == 0
                && self.diversifier == [0; 11]
                && self.value_zat == 0
                && self.rho == [0; 32]
                && self.rseed == [0; 32],
        );
    }
}
impl Zeroize for PaddingOpening {
    fn zeroize(&mut self) {
        self.rho.zeroize();
        self.rseed.zeroize();
    }
}
impl Drop for PaddingOpening {
    fn drop(&mut self) {
        self.zeroize();
        #[cfg(test)]
        cleanup_tests::record(1, self.rho == [0; 32] && self.rseed == [0; 32]);
    }
}
impl Zeroize for GovernanceContext {
    fn zeroize(&mut self) {
        self.round_id.zeroize();
        self.round_name.zeroize();
        self.snapshot_height.zeroize();
        self.real_notes.zeroize();
        self.padding.zeroize();
        self.van_blinding.zeroize();
    }
}
impl Drop for GovernanceContext {
    fn drop(&mut self) {
        self.zeroize();
        #[cfg(test)]
        cleanup_tests::record(
            2,
            self.round_id == [0; 32]
                && self.round_name.is_empty()
                && self.snapshot_height == 0
                && self.real_notes.is_empty()
                && self.padding.is_empty()
                && self.van_blinding == [0; 32],
        );
    }
}

#[cfg(test)]
#[path = "governance/cleanup_tests.rs"]
mod cleanup_tests;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Error)]
pub enum GovernanceError {
    #[error("governance context exceeds its byte limit")]
    TooLarge,
    #[error("invalid governance context encoding")]
    Encoding,
    #[error("noncanonical governance context")]
    Noncanonical,
    #[error("invalid governance round name")]
    RoundName,
    #[error("invalid governance note layout")]
    NoteLayout,
    #[error("invalid governance note value")]
    Value,
    #[error("invalid governance field encoding")]
    Field,
    #[error("invalid governance note randomness")]
    Randomness,
    #[error("invalid governance account or point")]
    Point,
    #[error("governance commitment or nullifier is undefined")]
    Commitment,
}

// Unicode 16 format, default-ignorable, private-use, separator and
// noncharacter ranges. Voting labels are plain text, including no ZWJ.
fn hidden_round_scalar(c: char) -> bool {
    let v = u32::from(c);
    c.is_control()
        || v & 0xfffe == 0xfffe
        || matches!(v,
        0xad | 0x34f | 0x600..=0x605 | 0x61c | 0x6dd | 0x70f | 0x890..=0x891 |
        0x8e2 | 0x115f..=0x1160 | 0x17b4..=0x17b5 | 0x180b..=0x180f |
        0x200b..=0x200f | 0x2028..=0x202e | 0x2060..=0x206f | 0x3164 |
        0xe000..=0xf8ff | 0xfdd0..=0xfdef | 0xfe00..=0xfe0f | 0xfeff |
        0xffa0 | 0xfff0..=0xfffb | 0x110bd | 0x110cd | 0x13430..=0x1343f |
        0x1bca0..=0x1bca3 | 0x1d173..=0x1d17a | 0xe0000..=0xe0fff | 0xf0000..=0x10ffff)
}

impl GovernanceContext {
    /// Reconstructs local V3 openings and protocol hashes without admitting a
    /// signing request or proving membership, unspentness or round eligibility.
    pub fn derive_bindings(
        &self,
        fvk: &orchard::keys::FullViewingKey,
        hotkey: &[u8; 43],
    ) -> Result<GovernanceBindings, GovernanceError> {
        derivation::derive(self, fvk, hotkey)
    }

    pub fn validate(&self) -> Result<(), GovernanceError> {
        if self.round_name.is_empty()
            || self.round_name.len() > MAX_ROUND_NAME_BYTES
            || !unicode_normalization::is_nfc(&self.round_name)
            || self.round_name.chars().any(hidden_round_scalar)
        {
            return Err(GovernanceError::RoundName);
        }
        if !(1..=NOTE_SLOTS).contains(&self.real_notes.len())
            || self.padding.len() != NOTE_SLOTS - self.real_notes.len()
        {
            return Err(GovernanceError::NoteLayout);
        }
        field(self.round_id)?;
        field(self.van_blinding)?;
        let mut total = 0u64;
        for note in &self.real_notes {
            if note.scope > 1 {
                return Err(GovernanceError::NoteLayout);
            }
            if note.value_zat == 0 || note.value_zat > MAX_MONEY {
                return Err(GovernanceError::Value);
            }
            total = total
                .checked_add(note.value_zat)
                .filter(|v| *v <= MAX_MONEY)
                .ok_or(GovernanceError::Value)?;
            randomness(note.rho, note.rseed)?;
        }
        for note in &self.padding {
            randomness(note.rho, note.rseed)?;
        }
        Ok(())
    }

    pub fn encode(&self) -> Result<Vec<u8>, GovernanceError> {
        self.validate()?;
        let mut bytes = protobuf::encode(MAX_CONTEXT_BYTES, |w| {
            w.bytes(1, &self.round_id)?;
            w.bytes(2, self.round_name.as_bytes())?;
            w.uint(3, self.snapshot_height.into())?;
            for n in &self.real_notes {
                w.nested(4, |w| {
                    w.uint(1, n.scope.into())?;
                    w.bytes(2, &n.diversifier)?;
                    w.uint(3, n.value_zat)?;
                    w.bytes(4, &n.rho)?;
                    w.bytes(5, &n.rseed)
                })?;
            }
            for n in &self.padding {
                w.nested(5, |w| {
                    w.bytes(1, &n.rho)?;
                    w.bytes(2, &n.rseed)
                })?;
            }
            w.bytes(6, &self.van_blinding)
        })
        .map_err(|_| GovernanceError::TooLarge)?;
        Ok(std::mem::take(&mut *bytes))
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, GovernanceError> {
        if bytes.len() > MAX_CONTEXT_BYTES {
            return Err(GovernanceError::TooLarge);
        }
        // Construct the clearing owner before the first potentially failing
        // field read, including partially initialized note entries.
        let mut result = Self {
            round_id: [0; 32],
            round_name: String::new(),
            snapshot_height: 0,
            real_notes: Vec::new(),
            padding: Vec::new(),
            van_blinding: [0; 32],
        };
        let mut d = Reader::new(bytes);
        result.round_id = d.fixed(1)?;
        let round_name = d.string(2)?;
        if round_name.len() > MAX_ROUND_NAME_BYTES {
            return Err(GovernanceError::RoundName);
        }
        result.round_name = round_name.to_owned();
        result.snapshot_height = d
            .uint(3)?
            .try_into()
            .map_err(|_| GovernanceError::Encoding)?;
        // Collection counts come exclusively from the bounded slice of nested
        // messages. No length supplied by the host becomes an allocation size.
        let real = d.repeated(4, NOTE_SLOTS)?;
        if real.is_empty() {
            return Err(GovernanceError::NoteLayout);
        }
        result.real_notes.reserve_exact(real.len());
        for raw in real {
            let mut n = Reader::new(raw);
            let mut note = RealNoteOpening {
                scope: 0,
                diversifier: [0; 11],
                value_zat: 0,
                rho: [0; 32],
                rseed: [0; 32],
            };
            note.scope = n
                .uint(1)?
                .try_into()
                .map_err(|_| GovernanceError::NoteLayout)?;
            note.diversifier = n.fixed(2)?;
            note.value_zat = n.uint(3)?;
            note.rho = n.fixed(4)?;
            note.rseed = n.fixed(5)?;
            n.finish()?;
            result.real_notes.push(note);
        }
        let padding = d.repeated(5, NOTE_SLOTS - result.real_notes.len())?;
        result.padding.reserve_exact(padding.len());
        for raw in padding {
            let mut n = Reader::new(raw);
            let mut note = PaddingOpening {
                rho: [0; 32],
                rseed: [0; 32],
            };
            note.rho = n.fixed(1)?;
            note.rseed = n.fixed(2)?;
            n.finish()?;
            result.padding.push(note);
        }
        result.van_blinding = d.fixed(6)?;
        d.finish()?;
        let canonical = Zeroizing::new(result.encode()?);
        if canonical.as_slice() != bytes {
            return Err(GovernanceError::Noncanonical);
        }

        Ok(result)
    }
}

impl From<vizor_vault_protocol::Error> for GovernanceError {
    fn from(_: vizor_vault_protocol::Error) -> Self {
        Self::Encoding
    }
}

fn field(bytes: [u8; 32]) -> Result<pallas::Base, GovernanceError> {
    Option::from(pallas::Base::from_repr(bytes)).ok_or(GovernanceError::Field)
}
fn randomness(rho: [u8; 32], rseed: [u8; 32]) -> Result<(Rho, RandomSeed), GovernanceError> {
    let rho = Option::<Rho>::from(Rho::from_bytes(&rho)).ok_or(GovernanceError::Field)?;
    let seed =
        Option::from(RandomSeed::from_bytes(rseed, &rho)).ok_or(GovernanceError::Randomness)?;
    Ok((rho, seed))
}
