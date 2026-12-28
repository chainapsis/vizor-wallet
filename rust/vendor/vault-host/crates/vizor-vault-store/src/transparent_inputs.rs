#[cfg(test)]
use crate::{derive_matching_spending_key, network_params};
use pczt::{Pczt, roles::signer::Signer};
use serde::Deserialize;
use serde_with::{As, Same};
use std::collections::BTreeMap;
#[cfg(test)]
use transparent::keys::{AccountPrivKey, NonHardenedChildIndex};
use vizor_vault_core::{
    AccountContext,
    transparent_inputs::{
        ReviewedTransparentInput, TransparentAccountContext, TransparentInputError,
        TransparentInputScope, TransparentInputSignature, validate_transparent_inputs,
    },
};
use vizor_vault_protocol::NetworkId;
use zeroize::Zeroizing;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct TransparentChildId {
    pub(crate) scope: TransparentInputScope,
    pub(crate) child_index: u32,
    pub(crate) pubkey: [u8; 33],
}

/// Verifies that this retained public context belongs to the freshly
/// selected O+T account before any member in a group is signed.
#[cfg(test)]
pub(crate) fn verify_selected_seed(
    context: &TransparentAccountContext,
    ordinary: &AccountContext,
    seed: &[u8],
) -> Result<(), TransparentInputError> {
    if ordinary.network() != context.network()
        || ordinary.account_index() != context.account_index()
        || ordinary.account_commitment() != context.account_commitment()
    {
        return Err(TransparentInputError::AccountMismatch);
    }
    derive_matching_spending_key(ordinary, seed)
        .map_err(|_| TransparentInputError::SeedMismatch)?;
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
        .ok_or(TransparentInputError::SeedMismatch)?;
    if fingerprint.to_bytes() != context.seed_fingerprint() {
        return Err(TransparentInputError::SeedMismatch);
    }
    let account_privkey = AccountPrivKey::from_seed(
        &network_params(context.network()),
        seed,
        vizor_vault_core::zip32_account(context.account_index()),
    )
    .map(crate::inline_key_slot::InlineKeySlot::new)
    .map_err(|_| TransparentInputError::SeedMismatch)?;
    if account_privkey
        .as_ref()
        .to_account_pubkey()
        .serialize()
        .as_slice()
        != context.serialized_account_pubkey()
    {
        return Err(TransparentInputError::SeedMismatch);
    }
    Ok(())
}

/// Revalidates and signs the exact reviewed transparent input set.
#[cfg(test)]
pub(crate) fn sign_transparent_inputs(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    ordinary: &AccountContext,
    reviewed: &[ReviewedTransparentInput],
    seed: &[u8],
) -> Result<Vec<TransparentInputSignature>, TransparentInputError> {
    if ordinary.network() != context.network()
        || ordinary.account_index() != context.account_index()
        || ordinary.account_commitment() != context.account_commitment()
    {
        return Err(TransparentInputError::AccountMismatch);
    }
    let fresh = validate_transparent_inputs(network, pczt, context, reviewed.len())?;
    if fresh != reviewed {
        return Err(TransparentInputError::ReviewBinding);
    }
    verify_selected_seed(context, ordinary, seed)?;
    if reviewed.is_empty() {
        return Ok(Vec::new());
    }
    let account_privkey = AccountPrivKey::from_seed(
        &network_params(network),
        seed,
        vizor_vault_core::zip32_account(context.account_index()),
    )
    .map(crate::inline_key_slot::InlineKeySlot::new)
    .map_err(|_| TransparentInputError::SeedMismatch)?;

    let mut resolved = pczt.clone();
    resolved
        .resolve_fields()
        .map_err(|error| TransparentInputError::Pczt(format!("field resolution: {error}")))?;
    let mut signer = Signer::new(resolved)
        .map_err(|error| TransparentInputError::Pczt(format!("signer: {error:?}")))?;
    for input in reviewed {
        let child_index = NonHardenedChildIndex::from_index(input.child_index).ok_or(
            TransparentInputError::InvalidDerivation(input.action_index as usize),
        )?;
        let mut key = account_privkey
            .as_ref()
            .derive_secret_key(key_scope(input.scope), child_index)
            .map_err(|_| TransparentInputError::SeedMismatch)?;
        let signed = signer.sign_transparent(input.action_index as usize, &key);
        // SecretKey is Copy without Drop, so erase this copy explicitly.
        key.non_secure_erase();
        signed.map_err(|error| TransparentInputError::Signing(format!("{error:?}")))?;
    }
    let signed = transparent_wire(&signer.finish())?;
    let mut signatures = Vec::with_capacity(reviewed.len());
    for input in reviewed {
        let encoded = signed
            .inputs
            .get(input.action_index as usize)
            .and_then(|value| value.partial_signatures.get(&input.pubkey))
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        let (&sighash_type, der) = encoded
            .split_last()
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        if sighash_type != input.sighash_type {
            return Err(TransparentInputError::SignatureSighash(input.action_index));
        }
        let signature = secp256k1::ecdsa::Signature::from_der(der)
            .map_err(|_| TransparentInputError::InvalidSignature(input.action_index))?
            .serialize_compact();
        signatures.push(TransparentInputSignature {
            action_index: input.action_index,
            signature,
        });
    }
    Ok(signatures)
}

pub(crate) fn sign_transparent_inputs_prepared(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    ordinary: &AccountContext,
    reviewed: &[ReviewedTransparentInput],
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<Vec<TransparentInputSignature>, TransparentInputError> {
    if ordinary.network() != context.network()
        || ordinary.account_index() != context.account_index()
        || ordinary.account_commitment() != context.account_commitment()
    {
        return Err(TransparentInputError::AccountMismatch);
    }
    let fresh = validate_transparent_inputs(network, pczt, context, reviewed.len())?;
    if fresh != reviewed {
        return Err(TransparentInputError::ReviewBinding);
    }
    if reviewed.is_empty() {
        return Ok(Vec::new());
    }
    let mut resolved = pczt.clone();
    resolved
        .resolve_fields()
        .map_err(|error| TransparentInputError::Pczt(format!("field resolution: {error}")))?;
    let mut signer = Signer::new(resolved)
        .map_err(|error| TransparentInputError::Pczt(format!("signer: {error:?}")))?;
    for input in reviewed {
        let mut key = keys
            .transparent_secret_key(&TransparentChildId {
                scope: input.scope,
                child_index: input.child_index,
                pubkey: input.pubkey,
            })
            .map_err(|_| TransparentInputError::SeedMismatch)?;
        let signed = signer.sign_transparent(input.action_index as usize, &key);
        // SecretKey is Copy without Drop, so erase this copy explicitly.
        key.non_secure_erase();
        signed.map_err(|error| TransparentInputError::Signing(format!("{error:?}")))?;
    }
    let signed = transparent_wire(&signer.finish())?;
    let mut signatures = Vec::with_capacity(reviewed.len());
    for input in reviewed {
        let encoded = signed
            .inputs
            .get(input.action_index as usize)
            .and_then(|value| value.partial_signatures.get(&input.pubkey))
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        let (&sighash_type, der) = encoded
            .split_last()
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        if sighash_type != input.sighash_type {
            return Err(TransparentInputError::SignatureSighash(input.action_index));
        }
        let signature = secp256k1::ecdsa::Signature::from_der(der)
            .map_err(|_| TransparentInputError::InvalidSignature(input.action_index))?
            .serialize_compact();
        signatures.push(TransparentInputSignature {
            action_index: input.action_index,
            signature,
        });
    }
    Ok(signatures)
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
    #[serde(rename = "prevout_txid")]
    _prevout_txid: [u8; 32],
    #[serde(rename = "prevout_index")]
    _prevout_index: u32,
    #[serde(rename = "sequence")]
    _sequence: Option<u32>,
    #[serde(rename = "required_time_lock_time")]
    _required_time_lock_time: Option<u32>,
    #[serde(rename = "required_height_lock_time")]
    _required_height_lock_time: Option<u32>,
    #[serde(rename = "script_sig")]
    _script_sig: Option<Vec<u8>>,
    #[serde(rename = "value")]
    _value: u64,
    #[serde(rename = "script_pubkey")]
    _script_pubkey: Vec<u8>,
    #[serde(rename = "redeem_script")]
    _redeem_script: Option<Vec<u8>>,
    #[cfg_attr(not(test), serde(with = "As::<BTreeMap<[Same; 33], Same>>"))]
    #[cfg_attr(
        test,
        serde(with = "As::<BTreeMap<[Same; 33], crate::zeroize_probe::SignatureOwner>>")
    )]
    partial_signatures: BTreeMap<[u8; 33], Zeroizing<Vec<u8>>>,
    #[serde(rename = "sighash_type")]
    _sighash_type: u8,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    #[serde(rename = "bip32_derivation")]
    _bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    #[serde(rename = "ripemd160_preimages")]
    _ripemd160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    #[serde(rename = "sha256_preimages")]
    _sha256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    #[serde(rename = "hash160_preimages")]
    _hash160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    #[serde(rename = "hash256_preimages")]
    _hash256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    #[serde(rename = "proprietary")]
    _proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct TransparentOutputWire {
    #[serde(rename = "value")]
    _value: u64,
    #[serde(rename = "script_pubkey")]
    _script_pubkey: Vec<u8>,
    #[serde(rename = "redeem_script")]
    _redeem_script: Option<Vec<u8>>,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    #[serde(rename = "bip32_derivation")]
    _bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    #[serde(rename = "user_address")]
    _user_address: Option<String>,
    #[serde(rename = "proprietary")]
    _proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct Zip32Wire {
    #[serde(rename = "seed_fingerprint")]
    _seed_fingerprint: [u8; 32],
    #[serde(rename = "derivation_path")]
    _derivation_path: Vec<u32>,
}

fn transparent_wire(pczt: &Pczt) -> Result<TransparentBundleWire, TransparentInputError> {
    let bytes = postcard::to_allocvec(pczt.transparent())
        .map_err(|error| TransparentInputError::Pczt(format!("transparent encoding: {error}")))?;
    decode_transparent_wire(bytes)
}

fn decode_transparent_wire(bytes: Vec<u8>) -> Result<TransparentBundleWire, TransparentInputError> {
    let bytes = Zeroizing::new(bytes);
    #[cfg(test)]
    crate::zeroize_probe::watch(crate::zeroize_probe::Kind::Postcard, &bytes);
    postcard::from_bytes(&bytes)
        .map_err(|error| TransparentInputError::Pczt(format!("transparent decoding: {error}")))
}

pub(crate) fn key_scope(scope: TransparentInputScope) -> transparent::keys::TransparentKeyScope {
    use transparent::keys::TransparentKeyScope;
    match scope {
        TransparentInputScope::External => TransparentKeyScope::EXTERNAL,
        TransparentInputScope::Internal => TransparentKeyScope::INTERNAL,
        TransparentInputScope::Ephemeral => TransparentKeyScope::EPHEMERAL,
    }
}

#[cfg(test)]
mod tests;

#[cfg(test)]
pub(crate) fn with_public_fixture_internal_change_output(
    pczt: &pczt::Pczt,
    context: &vizor_vault_core::transparent_inputs::TransparentAccountContext,
    child_index: u32,
) -> Vec<u8> {
    use transparent::{
        address::TransparentAddress,
        keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
    };
    use zcash_protocol::consensus::{NetworkConstants as _, Parameters as _};
    use zcash_script::script::Evaluable;
    let child = NonHardenedChildIndex::from_index(child_index).unwrap();
    let pubkey = AccountPubKey::deserialize(&context.serialized_account_pubkey())
        .unwrap()
        .derive_address_pubkey(TransparentKeyScope::INTERNAL, child)
        .unwrap()
        .serialize();
    let script =
        TransparentAddress::from_pubkey(&secp256k1::PublicKey::from_slice(&pubkey).unwrap())
            .script()
            .to_bytes();
    let mut bundle = transparent_wire(pczt).unwrap();
    let output_wire = &mut bundle._outputs[0];
    output_wire._script_pubkey = script;
    output_wire._bip32_derivation.clear();
    output_wire._bip32_derivation.insert(
        pubkey,
        Zip32Wire {
            _seed_fingerprint: context.seed_fingerprint(),
            _derivation_path: vec![
                44 | (1 << 31),
                crate::network_params(context.network())
                    .network_type()
                    .coin_type()
                    | (1 << 31),
                1 << 31,
                1,
                child_index,
            ],
        },
    );
    let replacement = postcard::to_allocvec(&bundle).unwrap();
    let mut bytes = pczt.clone().serialize().unwrap();
    let start = 9 + postcard::to_allocvec(pczt.global()).unwrap().len();
    let original = postcard::to_allocvec(pczt.transparent()).unwrap();
    assert_eq!(bytes[start - 1], 1);
    bytes.splice(start..start + original.len(), replacement);
    bytes
}

#[cfg(test)]
pub(crate) fn with_public_fixture_transparent_input(
    pczt: &Pczt,
    template: &Pczt,
    value_zat: u64,
) -> Vec<u8> {
    let mut bundle = transparent_wire(template).unwrap();
    bundle.inputs.truncate(1);
    bundle._outputs.clear();
    bundle.inputs[0]._value = value_zat;
    let bundle = postcard::to_allocvec(&bundle).unwrap();
    let mut bytes = pczt.clone().serialize().unwrap();
    let start = 8 + postcard::to_allocvec(pczt.global()).unwrap().len();
    assert_eq!(bytes[start], 0);
    bytes.splice(start..start + 1, std::iter::once(1).chain(bundle));
    bytes
}
