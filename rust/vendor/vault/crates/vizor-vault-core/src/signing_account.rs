//! Public account identity used by every protocol-v1 signing path.

use sha2::{Digest, Sha256};
use transparent::keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope};
use vizor_vault_protocol::protobuf;
use vizor_vault_protocol::{
    AccountCommitment, AccountExport, NetworkId, pq_keys::PQ_PUBLIC_KEY_BYTES,
};

use crate::{
    AccountContext, Error, VaultAccountIndex,
    spend::{
        SpendError, SpendPolicy, SpendScope, ValidatedSpend,
        validate_spend_with_transparent_context,
    },
    transparent_inputs::TransparentAccountContext,
};

/// Computes the retained semantic TEX account hash from authoritative account
/// fields. This value is not a wire message or an admission credential.
pub fn compute_tex_context_commitment(
    network: NetworkId,
    account_index: u32,
    account_commitment: AccountCommitment,
    transparent_account_pubkey: &[u8; 65],
) -> Result<[u8; 32], Error> {
    if VaultAccountIndex::try_from(account_index).is_err() {
        return Err(Error::InvalidAccountContext(
            "TEX context is not for account zero".to_owned(),
        ));
    }
    let key = AccountPubKey::deserialize(transparent_account_pubkey)
        .map_err(|_| Error::InvalidAccountContext("invalid transparent account key".to_owned()))?;
    if key.serialize().as_slice() != transparent_account_pubkey {
        return Err(Error::InvalidAccountContext(
            "non-canonical transparent account key".to_owned(),
        ));
    }
    // Four required fields, including account zero. Both byte fields
    // have fixed widths and the network discriminator fits a single byte.
    let encoded = protobuf::encode(2 + 2 + 34 + 67, |w| {
        w.uint(1, network as u64)?;
        w.uint(2, account_index.into())?;
        w.bytes(3, account_commitment.as_bytes())?;
        w.bytes(4, transparent_account_pubkey)
    })
    .map_err(|_| Error::Internal("TEX context encoding".to_owned()))?;
    let mut hash = Sha256::new();
    hash.update(vizor_vault_protocol::hash_domains::TEX_ACCOUNT);
    hash.update(encoded.as_slice());
    Ok(hash.finalize().into())
}

/// Semantic, non-secret account state shared by signing-round validators.
///
/// The transparent context is derived from the canonical UFVK. Optional
/// account-export metadata is retained for display only and is never signing
/// authority.
#[derive(Clone)]
pub struct SigningAccountContext {
    account_export: AccountExport,
    account: AccountContext,
    transparent: TransparentAccountContext,
}

impl SigningAccountContext {
    pub fn from_account_export(export: &AccountExport) -> Result<Self, Error> {
        let account = AccountContext::from_account_export(export)?;
        let transparent_account_pubkey = account.transparent_account_pubkey();
        let transparent = TransparentAccountContext::new(
            &account,
            account.account_index().value(),
            *export.seed_fingerprint.as_bytes(),
            transparent_account_pubkey,
        )
        .map_err(|error| Error::InvalidAccountContext(error.to_string()))?;
        Ok(Self {
            account_export: export.clone(),
            account,
            transparent,
        })
    }

    pub fn account_context(&self) -> &AccountContext {
        &self.account
    }

    pub fn transparent_context(&self) -> &TransparentAccountContext {
        &self.transparent
    }

    pub fn account_export(&self) -> &AccountExport {
        &self.account_export
    }

    /// The account's Quantum-Safe key, after checking that this account signed
    /// it. `None` means the account QR carried no key.
    ///
    /// Uses public account data only. Importing an account does not run this
    /// check, so call it before deriving an address from the key.
    pub fn verified_quantum_safe_key(&self) -> Result<Option<[u8; PQ_PUBLIC_KEY_BYTES]>, Error> {
        let Some(keys) = &self.account_export.pq_keys else {
            return Ok(None);
        };
        // The wire format allows more keys. Vault exports ACCOUNT_QR_PQ_KEYS, one.
        let &[key] = keys.public_keys() else {
            return Err(Error::InvalidQuantumSafeKey);
        };
        let signer = AccountPubKey::deserialize(&self.account.transparent_account_pubkey())
            .and_then(|account| {
                account.derive_address_pubkey(
                    TransparentKeyScope::EXTERNAL,
                    NonHardenedChildIndex::ZERO,
                )
            })
            .map_err(|_| Error::InvalidAccountContext("transparent key 0/0".to_owned()))?;
        let digest = keys
            .binding_digest(&self.account_export.account_commitment)
            .map_err(|error| Error::Protocol(error.to_string()))?;
        let signature = keys
            .binding_signature()
            .and_then(|bytes| secp256k1::ecdsa::Signature::from_compact(bytes).ok())
            .ok_or(Error::InvalidQuantumSafeKey)?;
        // Verification also refuses a high-S signature.
        secp256k1::ecdsa::verify(&signature, secp256k1::Message::from_digest(digest), &signer)
            .map_err(|_| Error::InvalidQuantumSafeKey)?;
        Ok(Some(key))
    }

    /// Validates one immutable payment member with the complete canonical
    /// account viewing context. This grants no approval or signing authority.
    pub fn validate_member(
        &self,
        policy: SpendPolicy,
        request: &vizor_vault_protocol::SigningRequest,
        scope: SpendScope,
    ) -> Result<ValidatedSpend, SpendError> {
        validate_spend_with_transparent_context(
            policy,
            request,
            &self.account,
            &self.transparent,
            scope,
            crate::spend::ValidationTarget::Review,
            None,
        )
    }
}
