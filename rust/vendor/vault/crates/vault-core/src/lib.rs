//! Vault's database-free transaction validation and signing boundary.
//!
//! Account-bound validators derive immutable member and round reviews.
//! Viewing-only contexts grant no approval or signing authority.
//! The crate has no database, network, proving, finalization, or broadcast dependency.

#![cfg_attr(not(test), deny(unsafe_code))]

#[cfg(test)]
#[path = "../../test-support/current_account.rs"]
mod current_account;

#[cfg(test)]
#[path = "../../test-support/wire_binding_vectors.rs"]
mod wire_binding_vectors;

#[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
#[path = "../../test-support/secret_memory.rs"]
mod secret_memory;

pub mod address_check;
#[forbid(unsafe_code)]
pub mod bonsai;
mod bounded;
mod consensus_branch;
pub mod consensus_parameters;
mod inline_key_slot;
mod one_time_spend;
pub use consensus_branch::SupportedConsensusBranch;
pub mod governance;
pub mod signing_account;
pub mod spend;
pub mod transparent_inputs;
pub mod verified_facts;

mod verified_graph;

pub mod round_validation;
mod signing_member;
pub mod signing_round_verification;

use orchard::{
    keys::{FullViewingKey, Scope},
    pczt::VerifyError,
};
use pczt::Pczt;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use thiserror::Error;
use zcash_address::unified::{
    Address as RawUnifiedAddress, Encoding, Fvk, Receiver, Revision, Ufvk, Uitem,
};
use zcash_keys::{address::Address as ZcashAddress, keys::UnifiedFullViewingKey};
use zcash_primitives::transaction::txid::{TxIdDigester, to_txid};
use zcash_protocol::{
    consensus::Parameters as _,
    memo::{Memo, MemoBytes},
};
use zeroize::Zeroizing;

pub use vault_protocol::{
    AccountCommitment, ActionSignature, NetworkId, PoolId, RequestDigest, RequestId, ReviewHash,
    SigningRequest, SigningResponse, VaultAccountIndex,
};

pub const MAX_PCZT_BYTES: usize = 64 * 1024;
pub const ACCOUNT_INDEX: u32 = VaultAccountIndex::SELECTED.value();

pub fn zip32_account(index: VaultAccountIndex) -> zip32::AccountId {
    match index {
        VaultAccountIndex::Zero => zip32::AccountId::ZERO,
    }
}
/// Maximum encoded printable-ASCII address retained in a transaction review.
pub const MAX_REVIEW_ADDRESS_BYTES: usize =
    vault_protocol::signing_limits::MAX_REVIEW_ADDRESS_BYTES;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ReviewAddressInputError {
    ResourceLimit,
    InvalidInput,
}

impl From<ReviewAddressInputError> for Error {
    fn from(error: ReviewAddressInputError) -> Self {
        match error {
            ReviewAddressInputError::ResourceLimit => Self::ResourceLimit,
            ReviewAddressInputError::InvalidInput => Self::InvalidAddress,
        }
    }
}

pub(crate) fn validate_review_address_input(encoded: &str) -> Result<(), ReviewAddressInputError> {
    if encoded.len() > MAX_REVIEW_ADDRESS_BYTES {
        return Err(ReviewAddressInputError::ResourceLimit);
    }
    if encoded.is_empty() || !encoded.bytes().all(|byte| (0x21..=0x7e).contains(&byte)) {
        return Err(ReviewAddressInputError::InvalidInput);
    }
    Ok(())
}

use consensus_parameters::network_parameters as network_params;

/// ZIP 32 coin type shared by viewing and custody derivation.
pub fn coin_type(network: NetworkId) -> u32 {
    match network {
        NetworkId::Mainnet => 133,
        NetworkId::Testnet => 1,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MemoKind {
    Empty,
    Text,
    Arbitrary,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReviewNetwork {
    Mainnet,
    Testnet,
}

impl From<NetworkId> for ReviewNetwork {
    fn from(value: NetworkId) -> Self {
        match value {
            NetworkId::Mainnet => Self::Mainnet,
            NetworkId::Testnet => Self::Testnet,
        }
    }
}

#[derive(Clone)]
pub struct AccountContext {
    account_index: VaultAccountIndex,
    network: NetworkId,
    account_commitment: AccountCommitment,
    orchard_fvk: FullViewingKey,
    sapling_dfvk: sapling::zip32::DiversifiableFullViewingKey,
    transparent_account_pubkey: [u8; 65],
    #[cfg(test)]
    fixture_seed_fingerprint: Option<[u8; 32]>,
}

impl AccountContext {
    pub fn account_index(&self) -> VaultAccountIndex {
        self.account_index
    }

    /// The immutable network bound to this canonical viewing-key context.
    pub fn network(&self) -> NetworkId {
        self.network
    }

    pub fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    /// Builds a non-secret validation context from an account's canonical UFVK.
    pub fn from_ufvk(
        network: NetworkId,
        canonical_ufvk: &str,
        expected_commitment: AccountCommitment,
    ) -> Result<Self, Error> {
        Self::from_indexed_ufvk(
            network,
            VaultAccountIndex::SELECTED,
            canonical_ufvk,
            expected_commitment,
        )
    }

    fn from_indexed_ufvk(
        network: NetworkId,
        account_index: VaultAccountIndex,
        canonical_ufvk: &str,
        expected_commitment: AccountCommitment,
    ) -> Result<Self, Error> {
        let params = network_params(network);
        // Reuse the protocol boundary's ASCII and 1024-byte UFVK limits before
        // invoking the key decoder on local adapter input.
        let actual = vault_protocol::compute_account_commitment(
            network,
            account_index.value(),
            canonical_ufvk,
        )
        .map_err(|e| Error::Protocol(format!("{e}")))?;
        if actual != expected_commitment {
            return Err(Error::AccountCommitmentMismatch);
        }
        let ufvk = UnifiedFullViewingKey::decode(&params, canonical_ufvk)
            .map_err(|_| Error::InvalidAccountContext("invalid UFVK".to_owned()))?;
        let encoded_ufvk =
            Zeroizing::new(ufvk.encode_revision(&params, Revision::R0).map_err(|_| {
                Error::InvalidAccountContext("unsupported UFVK profile".to_owned())
            })?);
        if encoded_ufvk.as_str() != canonical_ufvk {
            return Err(Error::InvalidAccountContext(
                "UFVK is not canonically encoded".to_owned(),
            ));
        }
        let orchard_fvk = ufvk.orchard().cloned().ok_or(Error::InvalidAccountContext(
            "UFVK has no Orchard key".to_owned(),
        ))?;
        let sapling_dfvk = ufvk.sapling().cloned().ok_or(Error::InvalidAccountContext(
            "UFVK has no Sapling key".to_owned(),
        ))?;
        let transparent_account_pubkey: [u8; 65] = ufvk
            .p2pkh()
            .ok_or(Error::InvalidAccountContext(
                "UFVK has no transparent key".to_owned(),
            ))?
            .serialize()
            .try_into()
            .map_err(|_| {
                Error::InvalidAccountContext(
                    "transparent account key has an invalid length".to_owned(),
                )
            })?;
        let canonical_o_s_t = Ufvk::try_from_items(
            Revision::R0,
            vec![
                Uitem::Data(Fvk::Orchard(orchard_fvk.to_bytes())),
                Uitem::Data(Fvk::Sapling(sapling_dfvk.to_bytes())),
                Uitem::Data(Fvk::P2pkh(transparent_account_pubkey)),
            ],
        )
        .is_ok_and(|key| {
            Zeroizing::new(key.encode(&params.network_type())).as_str() == canonical_ufvk
        });
        if !canonical_o_s_t {
            return Err(Error::InvalidAccountContext(
                "UFVK is not the canonical Orchard, Sapling and P2PKH profile".to_owned(),
            ));
        }
        Ok(Self {
            network,
            account_index,
            account_commitment: actual,
            orchard_fvk,
            sapling_dfvk,
            transparent_account_pubkey,
            #[cfg(test)]
            fixture_seed_fingerprint: None,
        })
    }

    /// Builds the non-secret validation context directly from one selected
    /// account export. Only semantic account fields grant authority; no QR
    /// wrapper or encoded-byte hash participates in this binding.
    pub fn from_account_export(export: &vault_protocol::AccountExport) -> Result<Self, Error> {
        let index = export.checked_index().map_err(|_| {
            Error::InvalidAccountContext("account export is not for account zero".to_owned())
        })?;
        let context = Self::from_indexed_ufvk(
            export.network,
            index,
            &export.canonical_ufvk,
            export.account_commitment,
        )?;
        #[cfg(test)]
        let context = Self {
            fixture_seed_fingerprint: Some(*export.seed_fingerprint.as_bytes()),
            ..context
        };
        Ok(context)
    }

    pub fn sapling_dfvk(&self) -> &sapling::zip32::DiversifiableFullViewingKey {
        &self.sapling_dfvk
    }

    pub fn transparent_account_pubkey(&self) -> [u8; 65] {
        self.transparent_account_pubkey
    }

    pub fn orchard_fvk_bytes(&self) -> [u8; 96] {
        self.orchard_fvk.to_bytes()
    }

    /// Derives a canonical external Orchard-only receiver from viewing data.
    pub fn orchard_receive_address(&self, index: [u8; 11]) -> String {
        let receiver = self
            .orchard_fvk
            .address_at(zip32::DiversifierIndex::from(index), Scope::External);
        orchard_only_address(self.network, &receiver)
    }
}

#[derive(Deserialize)]
struct GlobalWire {
    _tx_version: u32,
    _version_group_id: u32,
    _consensus_branch_id: u32,
    fallback_lock_time: Option<u32>,
    _expiry_height: u32,
    coin_type: u32,
    tx_modifiable: u8,
    _proprietary: BTreeMap<String, Vec<u8>>,
}

fn decode_global(global: &pczt::common::Global) -> Result<GlobalWire, Error> {
    let encoded = postcard::to_allocvec(global)
        .map_err(|e| Error::Internal(format!("global encoding: {e}")))?;
    postcard::from_bytes(&encoded).map_err(|e| Error::Internal(format!("global decoding: {e}")))
}

fn classify_memo(bytes: [u8; 512]) -> Result<MemoKind, &'static str> {
    let memo = Memo::try_from(MemoBytes::from_bytes(&bytes).map_err(|_| "invalid memo")?)
        .map_err(|_| "invalid memo encoding")?;
    Ok(match memo {
        Memo::Empty => MemoKind::Empty,
        Memo::Text(_) => MemoKind::Text,
        Memo::Future(_) | Memo::Arbitrary(_) => MemoKind::Arbitrary,
    })
}

fn verify_user_address(
    network: NetworkId,
    encoded: &str,
    recipient: &orchard::Address,
) -> Result<(), &'static str> {
    validate_review_address_input(encoded).map_err(|error| match error {
        ReviewAddressInputError::ResourceLimit => "user address exceeds review limit",
        ReviewAddressInputError::InvalidInput => "invalid user address",
    })?;
    let params = network_params(network);
    let decoded = ZcashAddress::decode(&params, encoded).ok_or("invalid user address")?;
    if decoded.encode(&params) != encoded {
        return Err("user address is not canonically encoded");
    }
    match decoded {
        ZcashAddress::Unified(ua) if ua.orchard() == Some(recipient) => Ok(()),
        ZcashAddress::Unified(_) => Err("user address does not contain output receiver"),
        _ => Err("user address is not unified"),
    }
}

fn validate_external_review_addresses(
    pczt: &Pczt,
    fvk: &FullViewingKey,
) -> Result<(), ReviewAddressInputError> {
    for bundle in [pczt.orchard(), pczt.ironwood()] {
        for action in bundle.actions() {
            let Some(value) = action.output().value() else {
                continue;
            };
            if *value == 0 {
                continue;
            }
            let Some(recipient) = action
                .output()
                .recipient()
                .and_then(|bytes| Option::from(orchard::Address::from_raw_address_bytes(&bytes)))
            else {
                continue;
            };
            if fvk.scope_for_address(&recipient).is_some() {
                continue;
            }
            let Some(address) = action.output().user_address().as_deref() else {
                continue;
            };
            validate_review_address_input(address)?;
        }
    }
    Ok(())
}

fn orchard_only_address(network: NetworkId, recipient: &orchard::Address) -> String {
    RawUnifiedAddress::try_from_items(
        Revision::R0,
        vec![Uitem::Data(Receiver::Orchard(
            recipient.to_raw_address_bytes(),
        ))],
    )
    .expect("an Orchard receiver is a valid Unified Address")
    .encode(&network_params(network).network_type())
}

fn transaction_effect_hash(pczt: Pczt) -> Result<[u8; 32], Error> {
    let effects = pczt
        .into_effects()
        .map_err(|e| Error::InvalidPczt(format!("effects: {e:?}")))?;
    let parts = effects.digest(TxIdDigester);
    let txid = to_txid(effects.version(), effects.consensus_branch_id(), &parts);
    Ok(*txid.as_ref())
}

fn custom(message: impl Into<String>) -> pczt::roles::verifier::OrchardError<String> {
    pczt::roles::verifier::OrchardError::Custom(message.into())
}

fn pczt_verify(
    what: &'static str,
    index: usize,
) -> impl FnOnce(VerifyError) -> pczt::roles::verifier::OrchardError<String> {
    move |e| custom(format!("action {index}: invalid {what}: {e}"))
}

#[derive(Debug, Error)]
pub enum Error {
    #[error("invalid address")]
    InvalidAddress,
    #[error("PCZT exceeds the byte limit")]
    PcztTooLarge,
    #[error("PCZT contains an oversized collection")]
    CollectionTooLarge,
    #[error("review address exceeds the byte limit")]
    ResourceLimit,
    #[error("invalid PCZT header")]
    InvalidHeader,
    #[error("unsupported PCZT encoding version")]
    UnsupportedPcztEncoding,
    #[error("PCZT preflight failed: {0}")]
    Preflight(String),
    #[error("PCZT parse failed: {0}")]
    Parse(String),
    #[error("invalid PCZT: {0}")]
    InvalidPczt(String),
    #[error("unsupported consensus branch")]
    UnsupportedConsensusBranch,
    #[error("transaction expires before its network upgrade can activate")]
    ConsensusBranchExpiry,
    #[error("NU8 transaction expiry height is zero or above the node maximum")]
    ExpiryOutOfRange,
    #[error("request digest mismatch")]
    RequestDigestMismatch,
    #[error("account commitment mismatch")]
    AccountCommitmentMismatch,
    #[error("invalid account context: {0}")]
    InvalidAccountContext(String),
    #[error("the account did not sign this Quantum-Safe key")]
    InvalidQuantumSafeKey,
    #[error("seed does not match the paired account")]
    SeedDoesNotMatchAccount,
    #[error("protocol error: {0}")]
    Protocol(String),
    #[error("seed length must be between 32 and 252 bytes")]
    InvalidSeedLength,
    #[error("key derivation failed: {0}")]
    KeyDerivation(String),
    #[error("internal error: {0}")]
    Internal(String),
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn request_digest_binds_exact_pczt_bytes() {
        let request_id = RequestId::new([1; 32]);
        let account = AccountCommitment::new([2; 32]);
        let first =
            SigningRequest::new(request_id, NetworkId::Testnet, account, vec![0x01]).unwrap();
        let second =
            SigningRequest::new(request_id, NetworkId::Testnet, account, vec![0x02]).unwrap();
        assert_ne!(first.request_digest, second.request_digest);
    }
}

#[cfg(test)]
extern crate self as vault_core;

#[cfg(test)]
#[path = "../../test-support/public_test_contexts.rs"]
mod public_test_contexts;
