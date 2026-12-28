//! Experimental post-quantum public keys that an account QR may carry.
//!
//! A wallet cannot derive these keys from viewing data, so the account QR carries
//! the first ones for it to receive at.

use sha2::{Digest, Sha256};
use zeroize::{Zeroize, Zeroizing};

use crate::{Error, protobuf};

/// Most public keys an account QR may carry. An upstream wallet stores at most
/// this many at once.
pub const MAX_PQ_KEYS: usize = 10;
/// Exact length of one Bonsai public key.
pub const PQ_PUBLIC_KEY_BYTES: usize = 40;
/// The Bonsai signature scheme, as the key derivation numbers it.
pub const PQ_SCHEME_BONSAI: u8 = 1;
/// The regular key profile, as the key derivation numbers it.
pub const PQ_PROFILE_REGULAR: u8 = 0;
/// The key an account QR carries when it carries any: index 0 only, per the
/// ZIP 333 initial `[0, 1)` single-key restriction.
///
/// [`MAX_PQ_KEYS`] remains `10` for decoder schema extensibility; enabling
/// additional indices or scope 1 requires a future `vv-account` version bump.
pub const ACCOUNT_QR_PQ_KEYS: u8 = 1;

fn check_count(count: usize) -> Result<(), Error> {
    if count == 0 || count > MAX_PQ_KEYS {
        return Err(Error::InvalidProtobuf);
    }
    Ok(())
}

/// Public keys `0..count` of the account, which an account QR may carry as its
/// information key 23 so that a wallet can receive at them. The keys are not part
/// of the account ID.
///
/// The Protobuf PqKeys field carries the Bonsai scheme and repeated 40-byte
/// public keys. The regular profile and starting index are both zero and omitted.
#[derive(Clone, PartialEq, Eq)]
pub struct AccountPqKeys {
    public_keys: Vec<[u8; PQ_PUBLIC_KEY_BYTES]>,
    binding_signature: Option<Box<Zeroizing<[u8; 64]>>>,
}

// Keys identify receiving addresses, so they stay out of diagnostic output.
impl std::fmt::Debug for AccountPqKeys {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AccountPqKeys")
            .field("count", &self.public_keys.len())
            .finish_non_exhaustive()
    }
}

impl Drop for AccountPqKeys {
    fn drop(&mut self) {
        self.public_keys.zeroize();
    }
}

impl AccountPqKeys {
    /// Keys `0..public_keys.len()` in index order, 1 to [`MAX_PQ_KEYS`] of them.
    pub fn new(public_keys: Vec<[u8; PQ_PUBLIC_KEY_BYTES]>) -> Result<Self, Error> {
        let mut keys = Self {
            public_keys,
            binding_signature: None,
        };
        if let Err(error) = check_count(keys.public_keys.len()) {
            keys.public_keys.zeroize();
            return Err(error);
        }
        Ok(keys)
    }

    /// Digest of this exact ordered key list and the selected account. The
    /// canonical PqKeys value excludes the surrounding account field tag.
    pub fn binding_digest(&self, commitment: &crate::AccountCommitment) -> Result<[u8; 32], Error> {
        let encoded = protobuf::encode(crate::MAX_ACCOUNT_BODY_BYTES, |w| {
            protobuf::pq_keys(w, self)
        })?;
        let mut hash = Sha256::new();
        hash.update(b"VizorVault/PQKeys/v1");
        hash.update(commitment.as_bytes());
        hash.update(&encoded);
        Ok(hash.finalize().into())
    }
    /// Attaches the compact signature for transport. This does not verify it.
    pub fn with_binding_signature(mut self, signature: [u8; 64]) -> Self {
        self.binding_signature = Some(Box::new(Zeroizing::new(signature)));
        self
    }

    /// The signature as received. It is not verified here: before using a key,
    /// call `SigningAccountContext::verified_quantum_safe_key` in `vizor-vault-core`.
    /// It is low-S ECDSA over binding_digest by the account's transparent
    /// external child 0/0.
    pub fn binding_signature(&self) -> Option<&[u8; 64]> {
        self.binding_signature
            .as_deref()
            .map(std::ops::Deref::deref)
    }

    pub const fn scheme(&self) -> u8 {
        PQ_SCHEME_BONSAI
    }

    pub const fn profile(&self) -> u8 {
        PQ_PROFILE_REGULAR
    }

    pub const fn start_index(&self) -> u32 {
        0
    }

    pub fn public_keys(&self) -> &[[u8; PQ_PUBLIC_KEY_BYTES]] {
        &self.public_keys
    }
}
