//! Derivation of the public keys and the address a wallet receives at.
//!
//! A wallet cannot derive these keys from viewing data. They come from the same
//! signer and policy as [`crate::bonsai::sign`], so a coin paid to one can be spent.

use std::ops::Range;

use secp256k1::{Message, ecdsa};
use secrecy::{ExposeSecret as _, SecretVec};
use transparent::keys::{NonHardenedChildIndex, TransparentKeyScope};

use vizor_vault_protocol::VaultAccountIndex;
use vizor_vault_protocol::pq_keys::{
    ACCOUNT_QR_PQ_KEYS, AccountPqKeys, PQ_PROFILE_REGULAR, PQ_PUBLIC_KEY_BYTES, PQ_SCHEME_BONSAI,
};
use zakura_pq_keys::{PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqKeyScope, PqSigner as _};
use zcash_address::unified::{PqReceiver, PqScheme, pq_lookup};
use zcash_protocol::consensus::{Network, NetworkType, Parameters};
use zip32::fingerprint::SeedFingerprint;

use super::{PqAccount, PqError, commitment, signer};

/// The origin of the account's post-quantum key `index`: account 0, the first
/// key policy and the external scope. Every key the module exports, claims or proves is
/// one of these.
pub(super) fn origin(
    network: NetworkType,
    account_index: VaultAccountIndex,
    index: PqKeyIndex,
) -> PqKeyOrigin {
    PqKeyOrigin {
        network,
        account: crate::zip32_account(account_index),
        policy: PqKeyPolicy::first_slice(),
        scope: PqKeyScope::External,
        index,
    }
}

/// A seed whose fingerprint is the one the account names. Every key of the account is
/// derived through it.
pub(super) struct OwnSeed<'a> {
    seed: &'a SecretVec<u8>,
    params: Network,
    account_index: VaultAccountIndex,
}

impl<'a> OwnSeed<'a> {
    pub(super) fn new(seed: &'a SecretVec<u8>, account: &PqAccount) -> Result<Self, PqError> {
        let fingerprint =
            SeedFingerprint::from_seed(seed.expose_secret()).ok_or(PqError::Signing)?;
        if fingerprint.to_bytes() != account.seed_fingerprint {
            return Err(PqError::KeyOrigin);
        }
        Ok(Self {
            seed,
            params: account.params(),
            account_index: account.account_index,
        })
    }

    /// The public keys of the account's keys in `range`.
    pub(super) fn public_keys(
        &self,
        range: Range<PqKeyIndex>,
    ) -> Result<Vec<[u8; PQ_PUBLIC_KEY_BYTES]>, PqError> {
        let first = origin(self.params.network_type(), self.account_index, range.start);
        let keys = signer(self.seed, self.params)?
            .keygen_public(first.account, first.policy, range)
            .map_err(|_| PqError::Signing)?;
        Ok(keys.iter().map(|key| key.public_key).collect())
    }

    /// What a coin paid to the account's key `index` commits to.
    pub(super) fn commitment(&self, index: PqKeyIndex) -> Result<[u8; 32], PqError> {
        let keys = self.public_keys(index..index.saturating_add(1))?;
        commitment(keys.first().ok_or(PqError::Signing)?)
    }
}

/// Unpublished receive data. Only the matching completed identity can adopt it.
pub struct PreparedReceiveAddress {
    network: vizor_vault_protocol::NetworkId,
    index: VaultAccountIndex,
    fingerprint: [u8; 32],
    address: zeroize::Zeroizing<String>,
}

impl PreparedReceiveAddress {
    pub fn bind(self, account: &PqAccount) -> Result<zeroize::Zeroizing<String>, PqError> {
        if self.network != account.network
            || self.index != account.account_index
            || self.fingerprint != account.seed_fingerprint
        {
            return Err(PqError::KeyOrigin);
        }
        Ok(self.address)
    }
}

/// Prepare key zero alongside viewing-key derivation. The upstream signer
/// requires the same single SecretVec owner as the ordinary address path.
pub fn prepare_receive_address(
    seed: &[u8],
    network: vizor_vault_protocol::NetworkId,
    index: VaultAccountIndex,
) -> Result<PreparedReceiveAddress, PqError> {
    let fingerprint = SeedFingerprint::from_seed(seed)
        .ok_or(PqError::Signing)?
        .to_bytes();
    let seed = SecretVec::new(seed.to_vec());
    let params = super::network_parameters(network);
    let commitment = OwnSeed {
        seed: &seed,
        params,
        account_index: index,
    }
    .commitment(PqKeyIndex::ZERO)?;
    let address = zeroize::Zeroizing::new(pq_lookup::encode(
        params.network_type(),
        PqReceiver::new(PqScheme::Bonsai, commitment),
    ));
    Ok(PreparedReceiveAddress {
        network,
        index,
        fingerprint,
        address,
    })
}

/// The address of the account's first post-quantum key, the only key that
/// upstream issues to an account. Signing re-derives the key in the same way, so a
/// coin paid to this address can be spent.
pub fn receive_address(seed: &[u8], account: &PqAccount) -> Result<String, PqError> {
    let seed = SecretVec::new(seed.to_vec());
    let commitment = OwnSeed::new(&seed, account)?.commitment(PqKeyIndex::ZERO)?;
    Ok(pq_lookup::encode(
        account.params().network_type(),
        PqReceiver::new(PqScheme::Bonsai, commitment),
    ))
}

/// Key 0 of the account (ZIP 333 initial `[0, 1)` restriction), for an account QR to carry.
pub fn account_keys(seed: &[u8], account: &PqAccount) -> Result<AccountPqKeys, PqError> {
    let policy = PqKeyPolicy::first_slice();
    if (policy.scheme.code(), policy.profile.code()) != (PQ_SCHEME_BONSAI, PQ_PROFILE_REGULAR) {
        return Err(PqError::Signing);
    }
    let end = PqKeyIndex::new(u32::from(ACCOUNT_QR_PQ_KEYS)).ok_or(PqError::Malformed)?;
    let seed = SecretVec::new(seed.to_vec());
    let keys =
        AccountPqKeys::new(OwnSeed::new(&seed, account)?.public_keys(PqKeyIndex::ZERO..end)?)
            .map_err(|_| PqError::Signing)?;

    // Only sign locally derived keys, never a caller-supplied list or digest.
    let mut slot = super::move_in::AccountKeySlot::new();
    let private = slot.derive(seed.expose_secret(), account)?;
    let public = private.to_account_pubkey();
    if public.serialize() != account.transparent_account {
        return Err(PqError::WrongAccount);
    }
    let child = NonHardenedChildIndex::ZERO;
    let verifier = public
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, child)
        .map_err(|_| PqError::Signing)?;
    let message = Message::from_digest(
        keys.binding_digest(&account.commitment)
            .map_err(|_| PqError::Signing)?,
    );
    let mut secret = private
        .derive_external_secret_key(child)
        .map_err(|_| PqError::Signing)?;
    let signature = ecdsa::sign(message, &secret);
    secret.non_secure_erase();
    ecdsa::verify(&signature, message, &verifier).map_err(|_| PqError::Signing)?;
    Ok(keys.with_binding_signature(signature.serialize_compact()))
}
