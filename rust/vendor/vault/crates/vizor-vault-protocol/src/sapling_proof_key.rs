//! Bounded, transient Sapling response disclosure. Never persist these bytes.

use std::fmt;
use zeroize::Zeroizing;

use crate::Error;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum SaplingProofKeyScope {
    External = 0,
    Internal = 1,
}

impl TryFrom<u8> for SaplingProofKeyScope {
    type Error = Error;

    fn try_from(value: u8) -> Result<Self, Error> {
        match value {
            0 => Ok(Self::External),
            1 => Ok(Self::Internal),
            _ => Err(Error::InvalidSigningRound("Sapling proof-key scope")),
        }
    }
}

/// Unverified `ak || nsk` bytes for one scope. Structural decoding is not
/// authority: check canonical encoding and the scoped FVK relation against the
/// retained original request before applying signatures or using this key.
///
/// The allocation is stable across moves and erased on drop. There is no Clone,
/// unrestricted serialization, or non-zeroizing owned-byte extraction API.
///
/// ```compile_fail
/// fn duplicate(key: &vizor_vault_protocol::ScopedSaplingProofKey) {
///     let _: vizor_vault_protocol::ScopedSaplingProofKey = key.clone();
/// }
/// ```
#[derive(PartialEq, Eq)]
pub struct ScopedSaplingProofKey {
    scope: SaplingProofKeyScope,
    bytes: Box<Zeroizing<[u8; 64]>>,
}

impl ScopedSaplingProofKey {
    pub fn from_parts(
        scope: SaplingProofKeyScope,
        ak: &[u8; 32],
        nsk: &[u8],
    ) -> Result<Self, Error> {
        if nsk.len() != 32 {
            return Err(Error::InvalidSigningRound("Sapling proof-key length"));
        }
        let mut owned = Box::new(Zeroizing::new([0; 64]));
        owned[..32].copy_from_slice(ak);
        owned[32..].copy_from_slice(nsk);
        Ok(Self {
            scope,
            bytes: owned,
        })
    }
    pub fn from_bytes(scope: SaplingProofKeyScope, bytes: &[u8]) -> Result<Self, Error> {
        if bytes.len() != 64 {
            return Err(Error::InvalidSigningRound("Sapling proof-key length"));
        }
        let mut owned = Box::new(Zeroizing::new([0; 64]));
        owned.copy_from_slice(bytes);
        Ok(Self {
            scope,
            bytes: owned,
        })
    }

    pub fn scope(&self) -> SaplingProofKeyScope {
        self.scope
    }

    /// Sensitive borrowed authority, for native validation/application only.
    /// Never send it through Dart, logs, clipboard, or durable storage.
    pub fn key_bytes(&self) -> &[u8; 64] {
        &self.bytes
    }
}

impl fmt::Debug for ScopedSaplingProofKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ScopedSaplingProofKey")
            .field("scope", &self.scope)
            .finish_non_exhaustive()
    }
}
