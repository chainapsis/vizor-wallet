//! Strict ownership validation and signing for BIP-44 P2PKH inputs.
//!
//! The PCZT signer intentionally leaves semantic checks to its caller. This
//! module performs those checks against an explicitly paired transparent
//! account context before any private key is derived.

use std::collections::{BTreeMap, BTreeSet};

use pczt::{Pczt, roles::signer::Signer};
use serde::Deserialize;
use serde_with::{As, Same};
use thiserror::Error;
use transparent::{
    address::TransparentAddress,
    keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
};
use vizor_vault_protocol::{AccountCommitment, NetworkId};
use zcash_protocol::{
    consensus::{NetworkConstants, Parameters},
    value::MAX_MONEY,
};
use zcash_script::script::Evaluable;
use zeroize::Zeroize;

use crate::{AccountContext, network_params};

const SIGHASH_ALL: u8 = 1;
#[cfg(test)]
use crate::ACCOUNT_INDEX;
const HARDENED: u32 = 1 << 31;

fn fixed_account_pubkey_encoding(encoded: Vec<u8>) -> [u8; 65] {
    encoded.try_into().unwrap_or_else(|_| {
        // Value-free production output principle: KeystoneHQ/keystone3-firmware 3.2.0,
        // commit 3690bf1f, src/main.c:130-138; no external code reused.
        // A serializer contract failure must not format its public viewing-key bytes.
        panic!("transparent account public keys have a fixed encoding")
    })
}

/// Public transparent account material authenticated with the ordinary account.
#[derive(Clone)]
pub struct TransparentAccountContext {
    account_index: crate::VaultAccountIndex,
    network: NetworkId,
    account_commitment: AccountCommitment,
    seed_fingerprint: zip32::fingerprint::SeedFingerprint,
    account_pubkey: AccountPubKey,
    serialized_account_pubkey: [u8; 65],
}

impl TransparentAccountContext {
    /// Binds one canonical BIP-44 account public key and seed fingerprint to
    /// the already-authenticated ordinary account-zero context.
    pub fn new(
        ordinary: &AccountContext,
        account_index: u32,
        seed_fingerprint: [u8; 32],
        serialized_account_pubkey: [u8; 65],
    ) -> Result<Self, TransparentInputError> {
        if account_index != ordinary.account_index().value() {
            return Err(TransparentInputError::UnsupportedAccount(account_index));
        }
        let account_pubkey = AccountPubKey::deserialize(&serialized_account_pubkey)
            .map_err(|_| TransparentInputError::InvalidAccountPubkey)?;
        if fixed_account_pubkey_encoding(account_pubkey.serialize()) != serialized_account_pubkey {
            return Err(TransparentInputError::InvalidAccountPubkey);
        }
        if serialized_account_pubkey != ordinary.transparent_account_pubkey() {
            return Err(TransparentInputError::AccountMismatch);
        }
        Ok(Self {
            account_index: ordinary.account_index(),
            network: ordinary.network(),
            account_commitment: ordinary.account_commitment(),
            seed_fingerprint: zip32::fingerprint::SeedFingerprint::from_bytes(seed_fingerprint),
            account_pubkey,
            serialized_account_pubkey,
        })
    }

    pub fn account_index(&self) -> crate::VaultAccountIndex {
        self.account_index
    }

    pub fn network(&self) -> NetworkId {
        self.network
    }

    pub fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    pub fn seed_fingerprint(&self) -> [u8; 32] {
        self.seed_fingerprint.to_bytes()
    }

    pub fn serialized_account_pubkey(&self) -> [u8; 65] {
        self.serialized_account_pubkey
    }
}

/// Supported BIP-44 transparent address scopes.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum TransparentInputScope {
    External,
    Internal,
    Ephemeral,
}

impl TransparentInputScope {
    fn from_index(scope: u32) -> Result<Self, TransparentInputError> {
        match scope {
            0 => Ok(Self::External),
            1 => Ok(Self::Internal),
            2 => Ok(Self::Ephemeral),
            _ => Err(TransparentInputError::UnsupportedScope),
        }
    }

    pub(crate) fn key_scope(self) -> TransparentKeyScope {
        match self {
            Self::External => TransparentKeyScope::EXTERNAL,
            Self::Internal => TransparentKeyScope::INTERNAL,
            Self::Ephemeral => TransparentKeyScope::EPHEMERAL,
        }
    }
}

/// Immutable facts derived from one owned transparent input.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReviewedTransparentInput {
    pub action_index: u32,
    pub prevout_txid: [u8; 32],
    pub prevout_index: u32,
    pub value_zat: u64,
    pub pubkey: [u8; 33],
    pub scope: TransparentInputScope,
    pub child_index: u32,
    pub sighash_type: u8,
    pub sighash: [u8; 32],
}

/// A canonical compact ECDSA signature for an exact reviewed input.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransparentInputSignature {
    pub action_index: u32,
    pub signature: [u8; 64],
}

impl Drop for TransparentInputSignature {
    fn drop(&mut self) {
        self.signature.zeroize();
        #[cfg(test)]
        tests::record_signature_drop(self.signature.iter().all(|byte| *byte == 0));
    }
}

/// Ownership classification for one transparent output.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TransparentOutputClassification {
    /// The output carries no ownership derivation and must remain recipient data.
    External,
    /// A verified account-zero external address. This can be a self-send, but is
    /// never classified as change solely because it is owned.
    OwnedExternal { pubkey: [u8; 33], child_index: u32 },
    /// A verified account-zero internal or ZIP 320 ephemeral change address.
    VerifiedChange {
        pubkey: [u8; 33],
        scope: TransparentInputScope,
        child_index: u32,
    },
}

/// Immutable facts and signer-owned classification for one transparent output.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReviewedTransparentOutput {
    pub action_index: u32,
    pub value_zat: u64,
    pub script_pubkey: Vec<u8>,
    pub classification: TransparentOutputClassification,
}

/// A parent outpoint and the facts a verified child input must reproduce.
/// Callers prove the input key against the input script before matching.
pub struct TransparentDependency<'a> {
    pub effect_hash: [u8; 32],
    pub index: u32,
    pub value_zat: u64,
    pub script_pubkey: &'a [u8],
}

impl TransparentDependency<'_> {
    pub fn spent_by(&self, txid: [u8; 32], index: u32, value_zat: u64, pubkey: &[u8; 33]) -> bool {
        self.effect_hash == txid
            && self.index == index
            && self.value_zat != 0
            && self.value_zat == value_zat
            && secp256k1::PublicKey::from_slice(pubkey).is_ok_and(|key| {
                TransparentAddress::from_pubkey(&key).script().to_bytes() == self.script_pubkey
            })
    }
}

/// Validates every transparent input as an owned, unsigned BIP-44 P2PKH coin.
///
/// Empty transparent bundles are valid and return an empty vector. A non-empty
/// bundle is rejected unless every input is supported; there is no partial or
/// foreign-input signing mode.
pub fn validate_transparent_inputs(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    max_inputs: usize,
) -> Result<Vec<ReviewedTransparentInput>, TransparentInputError> {
    if context.network() != network {
        return Err(TransparentInputError::NetworkMismatch);
    }
    if pczt.transparent().inputs().is_empty() {
        return Ok(Vec::new());
    }
    let wire = transparent_wire(pczt)?;
    let inputs = &wire.inputs;
    if inputs.len() > max_inputs {
        return Err(TransparentInputError::InputLimit {
            actual: inputs.len(),
            maximum: max_inputs,
        });
    }

    let mut resolved = pczt.clone();
    resolved
        .resolve_fields()
        .map_err(|error| TransparentInputError::Pczt(format!("field resolution: {error}")))?;
    let signer = Signer::new(resolved)
        .map_err(|error| TransparentInputError::Pczt(format!("signer: {error:?}")))?;
    let params = network_params(network);
    let expected_coin_type = params.network_type().coin_type();
    let mut outpoints = BTreeSet::new();
    let mut reviewed = Vec::with_capacity(inputs.len());

    for (index, input) in inputs.iter().enumerate() {
        if input.script_sig.is_some()
            || input.sequence.is_some_and(|sequence| sequence != u32::MAX)
            || input.required_time_lock_time.is_some()
            || input.required_height_lock_time.is_some()
            || input.redeem_script.is_some()
            || !input.partial_signatures.is_empty()
            || !input.ripemd160_preimages.is_empty()
            || !input.sha256_preimages.is_empty()
            || !input.hash160_preimages.is_empty()
            || !input.hash256_preimages.is_empty()
        {
            return Err(TransparentInputError::UnexpectedInputMetadata(index));
        }
        let sighash_type = input.sighash_type;
        if sighash_type != SIGHASH_ALL {
            return Err(TransparentInputError::UnsupportedSighash {
                index,
                sighash_type,
            });
        }
        if input.bip32_derivation.len() != 1 {
            return Err(TransparentInputError::DerivationCount(index));
        }
        let (pubkey, derivation) = input
            .bip32_derivation
            .iter()
            .next()
            .expect("length checked above");
        let (scope, child_index, derived_bytes) = validate_owned_path(
            index,
            pubkey,
            derivation,
            &input.script_pubkey,
            context,
            expected_coin_type,
            false,
        )?;
        let value_zat = input.value;
        if value_zat == 0 || value_zat > MAX_MONEY {
            return Err(TransparentInputError::InvalidValue(index));
        }
        let prevout_txid = input.prevout_txid;
        let prevout_index = input.prevout_index;
        if !outpoints.insert((prevout_txid, prevout_index)) {
            return Err(TransparentInputError::DuplicateOutpoint);
        }
        reviewed.push(ReviewedTransparentInput {
            action_index: index
                .try_into()
                .map_err(|_| TransparentInputError::InputLimit {
                    actual: inputs.len(),
                    maximum: u32::MAX as usize,
                })?,
            prevout_txid,
            prevout_index,
            value_zat,
            pubkey: derived_bytes,
            scope,
            child_index,
            sighash_type,
            sighash: signer
                .transparent_sighash(index)
                .map_err(|error| TransparentInputError::Pczt(format!("sighash: {error:?}")))?,
        });
    }
    Ok(reviewed)
}

/// Classifies transparent outputs without trusting host-provided change labels.
///
/// An output without a derivation remains external. If ownership metadata is
/// present, it must be the one exact canonical account-zero BIP-44 derivation
/// and its derived key must reproduce the P2PKH script. Only internal and
/// ephemeral scopes are classified as change.
pub fn classify_transparent_outputs(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    max_outputs: usize,
) -> Result<Vec<ReviewedTransparentOutput>, TransparentInputError> {
    if context.network() != network {
        return Err(TransparentInputError::NetworkMismatch);
    }
    let wire = transparent_wire(pczt)?;
    if wire._outputs.len() > max_outputs {
        return Err(TransparentInputError::OutputLimit {
            actual: wire._outputs.len(),
            maximum: max_outputs,
        });
    }
    let expected_coin_type = network_params(network).network_type().coin_type();
    wire._outputs
        .iter()
        .enumerate()
        .map(|(index, output)| {
            if output.value > MAX_MONEY {
                return Err(TransparentInputError::InvalidOutputValue(index));
            }
            let classification = if output.bip32_derivation.is_empty() {
                TransparentOutputClassification::External
            } else {
                if output.bip32_derivation.len() != 1 {
                    return Err(TransparentInputError::OutputDerivationCount(index));
                }
                let (pubkey, derivation) = output
                    .bip32_derivation
                    .iter()
                    .next()
                    .expect("length checked above");
                let (scope, child_index, derived) = validate_owned_path(
                    index,
                    pubkey,
                    derivation,
                    &output.script_pubkey,
                    context,
                    expected_coin_type,
                    true,
                )?;
                if output.redeem_script.is_some() {
                    return Err(TransparentInputError::OutputScriptMismatch(index));
                }
                match scope {
                    TransparentInputScope::External => {
                        TransparentOutputClassification::OwnedExternal {
                            pubkey: derived,
                            child_index,
                        }
                    }
                    TransparentInputScope::Internal | TransparentInputScope::Ephemeral => {
                        TransparentOutputClassification::VerifiedChange {
                            pubkey: derived,
                            scope,
                            child_index,
                        }
                    }
                }
            };
            Ok(ReviewedTransparentOutput {
                action_index: index
                    .try_into()
                    .map_err(|_| TransparentInputError::OutputLimit {
                        actual: wire._outputs.len(),
                        maximum: u32::MAX as usize,
                    })?,
                value_zat: output.value,
                script_pubkey: output.script_pubkey.clone(),
                classification,
            })
        })
        .collect()
}

fn validate_owned_path(
    index: usize,
    pubkey: &[u8; 33],
    derivation: &Zip32Wire,
    script_pubkey: &[u8],
    context: &TransparentAccountContext,
    expected_coin_type: u32,
    output: bool,
) -> Result<(TransparentInputScope, u32, [u8; 33]), TransparentInputError> {
    let invalid_derivation = || {
        if output {
            TransparentInputError::InvalidOutputDerivation(index)
        } else {
            TransparentInputError::InvalidDerivation(index)
        }
    };
    if derivation.seed_fingerprint != context.seed_fingerprint.to_bytes() {
        return Err(invalid_derivation());
    }
    let [purpose, coin_type, account, scope, child_index] = derivation.derivation_path[..] else {
        return Err(invalid_derivation());
    };
    if purpose != (44 | HARDENED)
        || coin_type != (expected_coin_type | HARDENED)
        || account != (context.account_index().value() | HARDENED)
        || scope & HARDENED != 0
        || child_index & HARDENED != 0
    {
        return Err(invalid_derivation());
    }
    let scope = TransparentInputScope::from_index(scope)?;
    let child = NonHardenedChildIndex::from_index(child_index).ok_or_else(invalid_derivation)?;
    let derived = context
        .account_pubkey
        .derive_address_pubkey(scope.key_scope(), child)
        .map_err(|_| invalid_derivation())?;
    let derived_bytes = derived.serialize();
    if &derived_bytes != pubkey {
        return Err(if output {
            TransparentInputError::OutputPubkeyMismatch(index)
        } else {
            TransparentInputError::PubkeyMismatch(index)
        });
    }
    let expected_script = TransparentAddress::from_pubkey(&derived)
        .script()
        .to_bytes();
    if script_pubkey != expected_script {
        return Err(if output {
            TransparentInputError::OutputScriptMismatch(index)
        } else {
            TransparentInputError::ScriptMismatch(index)
        });
    }
    Ok((scope, child_index, derived_bytes))
}

/// Verifies one compact response signature against validator-retained input
/// facts. The facts remain descriptive outside the owning validated member;
/// callers cannot use this helper to authorize a different request.
pub(crate) fn verify_transparent_input_signature(
    reviewed: &ReviewedTransparentInput,
    signature: &[u8; 64],
) -> Result<(), TransparentInputError> {
    if reviewed.sighash_type != SIGHASH_ALL {
        return Err(TransparentInputError::SignatureSighash(
            reviewed.action_index,
        ));
    }
    let signature = secp256k1::ecdsa::Signature::from_compact(signature)
        .map_err(|_| TransparentInputError::InvalidSignature(reviewed.action_index))?;
    let mut normalized = signature;
    normalized.normalize_s();
    if normalized != signature {
        return Err(TransparentInputError::InvalidSignature(
            reviewed.action_index,
        ));
    }
    let pubkey = secp256k1::PublicKey::from_slice(&reviewed.pubkey)
        .map_err(|_| TransparentInputError::InvalidSignature(reviewed.action_index))?;
    let message = secp256k1::Message::from_digest(reviewed.sighash);
    secp256k1::ecdsa::verify(&signature, message, &pubkey)
        .map_err(|_| TransparentInputError::InvalidSignature(reviewed.action_index))
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct TransparentBundleWire {
    inputs: Vec<TransparentInputWire>,
    #[serde(rename = "outputs")]
    _outputs: Vec<TransparentOutputWire>,
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct TransparentInputWire {
    prevout_txid: [u8; 32],
    prevout_index: u32,
    sequence: Option<u32>,
    required_time_lock_time: Option<u32>,
    required_height_lock_time: Option<u32>,
    script_sig: Option<Vec<u8>>,
    value: u64,
    script_pubkey: Vec<u8>,
    redeem_script: Option<Vec<u8>>,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    partial_signatures: BTreeMap<[u8; 33], Vec<u8>>,
    sighash_type: u8,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    ripemd160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    sha256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    hash160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    hash256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    #[serde(rename = "proprietary")]
    _proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct TransparentOutputWire {
    value: u64,
    script_pubkey: Vec<u8>,
    redeem_script: Option<Vec<u8>>,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    #[serde(rename = "user_address")]
    _user_address: Option<String>,
    #[serde(rename = "proprietary")]
    _proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct Zip32Wire {
    seed_fingerprint: [u8; 32],
    derivation_path: Vec<u32>,
}

fn transparent_wire(pczt: &Pczt) -> Result<TransparentBundleWire, TransparentInputError> {
    let mut scratch = zeroize::Zeroizing::new([0u8; 1024]);
    let owned;
    let bytes = if let Ok(slice) = postcard::to_slice(pczt.transparent(), &mut *scratch) {
        &*slice
    } else {
        owned = zeroize::Zeroizing::new(postcard::to_allocvec(pczt.transparent()).map_err(
            |error| TransparentInputError::Pczt(format!("transparent encoding: {error}")),
        )?);
        owned.as_slice()
    };
    postcard::from_bytes(bytes)
        .map_err(|error| TransparentInputError::Pczt(format!("transparent decoding: {error}")))
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum TransparentInputError {
    #[error("transparent account index {0} is unsupported")]
    UnsupportedAccount(u32),
    #[error("transparent account public key is invalid")]
    InvalidAccountPubkey,
    #[error("transparent account network does not match the request")]
    NetworkMismatch,
    #[error("ordinary and transparent account contexts do not match")]
    AccountMismatch,
    #[error("transparent input count {actual} exceeds {maximum}")]
    InputLimit { actual: usize, maximum: usize },
    #[error("transparent input {0} has an unsupported script")]
    UnsupportedScript(usize),
    #[error("transparent input {0} contains signing or unsupported metadata")]
    UnexpectedInputMetadata(usize),
    #[error("transparent input {index} uses unsupported sighash type {sighash_type:#04x}")]
    UnsupportedSighash { index: usize, sighash_type: u8 },
    #[error("transparent input {0} must contain exactly one BIP-44 derivation")]
    DerivationCount(usize),
    #[error("transparent input {0} has an invalid BIP-44 derivation")]
    InvalidDerivation(usize),
    #[error("transparent input uses an unsupported BIP-44 scope")]
    UnsupportedScope,
    #[error("transparent input {0} public key does not match its derivation")]
    PubkeyMismatch(usize),
    #[error("transparent input {0} script does not match its derived public key")]
    ScriptMismatch(usize),
    #[error("transparent input {0} value is invalid")]
    InvalidValue(usize),
    #[error("transparent inputs contain a duplicate outpoint")]
    DuplicateOutpoint,
    #[error("transparent output count {actual} exceeds {maximum}")]
    OutputLimit { actual: usize, maximum: usize },
    #[error("transparent output {0} must contain at most one BIP-44 derivation")]
    OutputDerivationCount(usize),
    #[error("transparent output {0} has an invalid BIP-44 derivation")]
    InvalidOutputDerivation(usize),
    #[error("transparent output {0} public key does not match its derivation")]
    OutputPubkeyMismatch(usize),
    #[error("transparent output {0} script does not match its derived public key")]
    OutputScriptMismatch(usize),
    #[error("transparent output {0} value is invalid")]
    InvalidOutputValue(usize),
    #[error("transparent PCZT validation failed: {0}")]
    Pczt(String),
    #[error("transparent review binding changed")]
    ReviewBinding,
    #[error("protected seed does not match the transparent account")]
    SeedMismatch,
    #[error("transparent signing failed: {0}")]
    Signing(String),
    #[error("transparent signature is missing at input {0}")]
    MissingSignature(u32),
    #[error("transparent signature sighash changed at input {0}")]
    SignatureSighash(u32),
    #[error("transparent signature is invalid at input {0}")]
    InvalidSignature(u32),
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_public_key_encoding_never_enters_a_panic_payload() {
        let result = std::panic::catch_unwind(|| fixed_account_pubkey_encoding(vec![0x5a; 64]));
        let payload = result.expect_err("the serializer length contract must remain strict");
        let message = payload
            .downcast_ref::<String>()
            .map(String::as_str)
            .or_else(|| payload.downcast_ref::<&str>().copied());
        assert_eq!(
            message,
            Some("transparent account public keys have a fixed encoding")
        );
        assert_eq!(fixed_account_pubkey_encoding(vec![0x5a; 65]), [0x5a; 65]);
    }

    use pczt::roles::redactor::Redactor;

    thread_local! {
        static SIGNATURE_DROPS: std::cell::Cell<(usize, usize)> = const {
            std::cell::Cell::new((0, 0))
        };
    }

    pub(super) fn record_signature_drop(cleared: bool) {
        SIGNATURE_DROPS.with(|counts| {
            let (drops, uncleared) = counts.get();
            counts.set((drops + 1, uncleared + usize::from(!cleared)));
        });
    }

    const PAYMENT: &[u8] = include_bytes!("../../../fixtures/pczt-validation/tex-payment.pczt");
    const FUNDING: &[u8] = include_bytes!("../../../fixtures/pczt-validation/tex-funding.pczt");

    fn fixture() -> (NetworkId, Pczt, AccountContext, TransparentAccountContext) {
        let export = crate::public_test_contexts::export(NetworkId::Testnet, "native-payment");
        let signing =
            crate::signing_account::SigningAccountContext::from_account_export(&export).unwrap();
        (
            export.network,
            Pczt::parse(PAYMENT).unwrap(),
            signing.account_context().clone(),
            signing.transparent_context().clone(),
        )
    }

    #[test]
    fn transparent_signature_clones_are_erased_on_drop() {
        let signature = TransparentInputSignature {
            action_index: 3,
            signature: [0x53; 64],
        };
        let cloned = signature.clone();
        assert_eq!(signature, cloned);
        SIGNATURE_DROPS.with(|counts| counts.set((0, 0)));
        drop((signature, cloned));
        SIGNATURE_DROPS.with(|counts| assert_eq!(counts.get(), (2, 0)));
    }

    #[test]
    fn validates_owned_ephemeral_payment_input() {
        let (network, pczt, _, context) = fixture();
        let reviewed = validate_transparent_inputs(network, &pczt, &context, 1).unwrap();

        assert_eq!(reviewed.len(), 1);
        assert_eq!(reviewed[0].action_index, 0);
        assert_eq!(reviewed[0].scope, TransparentInputScope::Ephemeral);
        assert_eq!(reviewed[0].sighash_type, SIGHASH_ALL);
        assert!(reviewed[0].value_zat > 0);
        assert_ne!(reviewed[0].sighash, [0; 32]);
    }

    #[test]
    fn binds_selected_account_to_signing_and_transparent_contexts() {
        let mut export = crate::public_test_contexts::export(NetworkId::Testnet, "native-payment");
        let signing =
            crate::signing_account::SigningAccountContext::from_account_export(&export).unwrap();
        let account = signing.account_context();
        assert_eq!(account.account_index().value(), 0);
        assert_eq!(
            account.account_index(),
            signing.transparent_context().account_index()
        );
        assert!(matches!(
            TransparentAccountContext::new(
                account,
                1,
                *export.seed_fingerprint.as_bytes(),
                account.transparent_account_pubkey()
            ),
            Err(TransparentInputError::UnsupportedAccount(1))
        ));
        export.account_index = 1;
        export.account_commitment = vizor_vault_protocol::compute_account_commitment(
            export.network,
            1,
            &export.canonical_ufvk,
        )
        .unwrap();
        assert!(
            crate::signing_account::SigningAccountContext::from_account_export(&export).is_err()
        );
    }

    #[test]
    fn rejects_unpaired_seed_fingerprint_and_missing_derivation() {
        let (network, pczt, ordinary, context) = fixture();
        let wrong = TransparentAccountContext::new(
            &ordinary,
            ACCOUNT_INDEX,
            [0x55; 32],
            context.serialized_account_pubkey(),
        )
        .unwrap();
        assert!(matches!(
            validate_transparent_inputs(network, &pczt, &wrong, 1),
            Err(TransparentInputError::InvalidDerivation(0))
        ));

        let redacted = Redactor::new(pczt)
            .redact_transparent_with(|mut bundle| {
                bundle.redact_input(0, |mut input| input.clear_bip32_derivation());
            })
            .finish();
        assert!(matches!(
            validate_transparent_inputs(network, &redacted, &context, 1),
            Err(TransparentInputError::DerivationCount(0))
        ));
    }

    #[test]
    fn enforces_input_resource_limit() {
        let (network, pczt, _, context) = fixture();
        assert!(matches!(
            validate_transparent_inputs(network, &pczt, &context, 0),
            Err(TransparentInputError::InputLimit {
                actual: 1,
                maximum: 0
            })
        ));
    }

    #[test]
    fn rejects_input_lock_requirements_absent_from_the_product_review() {
        let (network, pczt, _, context) = fixture();
        for field in 0..3 {
            let mut wire = transparent_wire(&pczt).unwrap();
            match field {
                0 => wire.inputs[0].sequence = Some(0),
                1 => wire.inputs[0].required_time_lock_time = Some(500_000_001),
                _ => wire.inputs[0].required_height_lock_time = Some(100_000),
            }
            let original = pczt.clone().serialize().unwrap();
            // V2 stores this nonempty bundle as Some(bundle) after the global.
            let start = 9 + postcard::to_allocvec(pczt.global()).unwrap().len();
            assert_eq!(original[start - 1], 1);
            let before = postcard::to_allocvec(pczt.transparent()).unwrap();
            assert_eq!(&original[start..start + before.len()], before);
            let after = postcard::to_allocvec(&wire).unwrap();
            let mut modified = original[..start].to_vec();
            modified.extend(after);
            modified.extend_from_slice(&original[start + before.len()..]);
            let modified = Pczt::parse(&modified).unwrap();
            assert!(matches!(
                validate_transparent_inputs(network, &modified, &context, 1),
                Err(TransparentInputError::UnexpectedInputMetadata(0))
            ));
        }
    }

    #[test]
    fn marks_only_verified_internal_or_ephemeral_outputs_as_change() {
        let (network, payment, _, context) = fixture();
        let payment_outputs = classify_transparent_outputs(network, &payment, &context, 1).unwrap();
        assert_eq!(payment_outputs.len(), 1);
        assert_eq!(
            payment_outputs[0].classification,
            TransparentOutputClassification::External
        );

        let funding = Pczt::parse(FUNDING).unwrap();
        let funding_outputs = classify_transparent_outputs(network, &funding, &context, 1).unwrap();
        assert_eq!(
            funding_outputs[0].classification,
            TransparentOutputClassification::External
        );

        let child_index = 7;
        let child = NonHardenedChildIndex::from_index(child_index).unwrap();
        let pubkey = context
            .account_pubkey
            .derive_address_pubkey(TransparentKeyScope::EPHEMERAL, child)
            .unwrap()
            .serialize();
        let script =
            TransparentAddress::from_pubkey(&secp256k1::PublicKey::from_slice(&pubkey).unwrap())
                .script()
                .to_bytes();
        let derivation = Zip32Wire {
            seed_fingerprint: context.seed_fingerprint(),
            derivation_path: vec![
                44 | HARDENED,
                network_params(network).network_type().coin_type() | HARDENED,
                ACCOUNT_INDEX | HARDENED,
                2,
                child_index,
            ],
        };
        let (scope, derived_index, derived_pubkey) = validate_owned_path(
            0,
            &pubkey,
            &derivation,
            &script,
            &context,
            network_params(network).network_type().coin_type(),
            true,
        )
        .unwrap();
        assert_eq!(scope, TransparentInputScope::Ephemeral);
        assert_eq!(derived_index, child_index);
        assert_eq!(derived_pubkey, pubkey);
    }
}
