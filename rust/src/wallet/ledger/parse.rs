//! Converts Vizor's canonical PCZT bytes into the compact fields consumed by
//! the Ledger Zcash app's PCZT APDUs.

use std::collections::BTreeMap;

use orchard::{
    bundle::BundleVersion,
    keys::{FullViewingKey, PreparedIncomingViewingKey, Scope},
    note::{NoteVersion, Rho},
    note_encryption::{IronwoodDomain, OrchardDomain},
    Note, ValuePool,
};
use pczt::{
    roles::verifier::{OrchardError, TransparentError, Verifier},
    Pczt,
};
use zcash_address::unified::Receiver;
use zcash_note_encryption::{
    try_note_decryption, try_output_recovery_with_ovk, try_output_recovery_with_pkd_esk, Domain,
};
use zcash_primitives::transaction::components::orchard::bundle_version_for_branch;
use zcash_protocol::consensus::BranchId;
#[cfg(any(feature = "bonsai-hardware", test))]
use zcash_protocol::consensus::NetworkType;
use zcash_script::script::Evaluable;

const V6_TX_VERSION: u32 = 6;

#[cfg(feature = "bonsai-hardware")]
use super::user_address::checked_user_address_for_network;
use super::user_address::{checked_user_address, network_for_coin_type, UserAddress};

#[derive(Debug, Clone)]
pub(super) struct Bip32Derivation {
    pub signing_path: Vec<u32>,
    pub pubkey: [u8; 33],
    pub seed_fingerprint: [u8; 32],
}

#[derive(Debug, Clone)]
pub(super) struct Global {
    pub tx_version: u32,
    pub version_group_id: u32,
    pub consensus_branch_id: u32,
    pub fallback_lock_time: Option<u32>,
    pub expiry_height: u32,
    pub coin_type: u32,
    pub tx_modifiable: u8,
}

#[derive(Debug, Clone)]
pub(super) struct TransparentOutput {
    pub value: u64,
    pub script_pubkey: Vec<u8>,
    pub derivation: Option<Bip32Derivation>,
    pub user_address: Option<UserAddress>,
}

#[derive(Debug, Clone)]
pub(super) struct TransparentInput {
    pub prevout_txid: [u8; 32],
    pub prevout_index: u32,
    pub sequence: Option<u32>,
    pub value: u64,
    pub script_pubkey: Vec<u8>,
    pub sighash_type: u8,
    pub derivation: Bip32Derivation,
}

#[derive(Debug, Clone)]
pub(super) struct ShieldedAction {
    pub cv_net: [u8; 32],
    pub nullifier: [u8; 32],
    pub rk: [u8; 32],
    pub spend_recipient: [u8; 43],
    pub spend_value: u64,
    pub spend_rho: [u8; 32],
    pub spend_rseed: [u8; 32],
    pub alpha: [u8; 32],
    pub signing_path: Vec<u32>,
    pub seed_fingerprint: [u8; 32],
    pub cmx: [u8; 32],
    pub ephemeral_key: [u8; 32],
    pub enc_ciphertext: Vec<u8>,
    pub out_ciphertext: Vec<u8>,
    pub recipient: [u8; 43],
    pub value: u64,
    pub rseed: [u8; 32],
    pub rcv: [u8; 32],
    pub user_address: Option<UserAddress>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct ShieldedDerivation {
    signing_path: Vec<u32>,
    seed_fingerprint: [u8; 32],
}

#[derive(Debug, Clone)]
pub(super) struct ShieldedBundle {
    pub actions: Vec<ShieldedAction>,
    pub flags: u8,
    pub value_balance: i128,
    pub anchor: [u8; 32],
}

#[derive(Debug, Clone)]
pub(super) struct IronwoodAction {
    pub action: ShieldedAction,
    pub note_plaintext_version: u8,
}

#[derive(Debug, Clone)]
pub(super) struct IronwoodBundle {
    pub actions: Vec<IronwoodAction>,
    pub flags: u8,
    pub value_balance: i128,
    pub anchor: [u8; 32],
}

#[derive(Debug, Clone)]
pub(super) struct ParsedPczt {
    pub global: Global,
    pub transparent_inputs: Vec<TransparentInput>,
    pub transparent_outputs: Vec<TransparentOutput>,
    pub orchard_bundle: Option<ShieldedBundle>,
    pub ironwood_bundle: Option<IronwoodBundle>,
    /// Whether any output memo would take the device's memo-hash render path.
    /// Recorded here rather than rejected during parsing so the policy decision
    /// stays with the caller that knows the connected app version.
    pub memo_reaches_hash_path: bool,
}

pub(super) fn parse_pczt(bytes: &[u8]) -> Result<ParsedPczt, String> {
    parse_pczt_with_viewing_key(bytes, None)
}

pub(super) fn parse_pczt_with_viewing_key(
    bytes: &[u8],
    viewing_key: Option<&FullViewingKey>,
) -> Result<ParsedPczt, String> {
    // The Ledger app cannot yet derive the registered ZIP 32 keys needed to
    // recover Bonsai receivers from the seed.
    if crate::wallet::sync::is_bonsai_pczt(bytes) {
        return Err("Ledger Bonsai signing is unavailable for this wallet derivation".into());
    }
    let pczt = crate::wallet::sync::parse_payment_pczt(bytes)?;

    if !pczt.sapling().spends().is_empty() || !pczt.sapling().outputs().is_empty() {
        return Err("Ledger PoC does not support Sapling spends or outputs".into());
    }

    let global = parse_global(&pczt)?;
    network_for_coin_type(global.coin_type)?;
    let network = AddressNetwork::CoinType(global.coin_type);
    let branch = pczt
        .global()
        .transaction_branch()
        .ok_or("Missing Ledger branch rules")?
        .rules();
    let shielded_derivation =
        fallback_shielded_derivation(&pczt, global.coin_type, global.tx_version >= V6_TX_VERSION)?;

    let mut transparent_inputs = Vec::new();
    let mut transparent_outputs = Vec::new();
    let mut orchard_bundle = None;
    let mut ironwood_bundle = None;
    let mut memo_reaches_hash_path = false;

    let verifier = Verifier::new(pczt)
        .with_transparent::<String, _>(|bundle| {
            for input in bundle.inputs() {
                transparent_inputs
                    .push(convert_transparent_input(input).map_err(TransparentError::Custom)?);
            }
            for output in bundle.outputs() {
                transparent_outputs.push(
                    convert_transparent_output(output, global.coin_type)
                        .map_err(TransparentError::Custom)?,
                );
            }
            Ok(())
        })
        .map_err(map_transparent_error)?;

    let verifier = verifier
        .with_orchard::<String, _>(|bundle| {
            memo_reaches_hash_path |=
                bundle_memo_reaches_hash_path(bundle).map_err(OrchardError::Custom)?;
            orchard_bundle = convert_shielded_bundle(
                bundle,
                branch,
                ValuePool::Orchard,
                shielded_derivation.as_ref(),
                network,
                viewing_key,
            )
            .map_err(OrchardError::Custom)?;
            Ok(())
        })
        .map_err(|e| map_orchard_error("Orchard", e))?;

    if global.tx_version >= V6_TX_VERSION {
        verifier
            .with_ironwood::<String, _>(|bundle| {
                memo_reaches_hash_path |=
                    bundle_memo_reaches_hash_path(bundle).map_err(OrchardError::Custom)?;
                ironwood_bundle = convert_ironwood_bundle(
                    bundle,
                    branch,
                    shielded_derivation.as_ref(),
                    network,
                    viewing_key,
                )
                .map_err(OrchardError::Custom)?;
                Ok(())
            })
            .map_err(|e| map_orchard_error("Ironwood", e))?;
    }

    Ok(ParsedPczt {
        global,
        transparent_inputs,
        transparent_outputs,
        orchard_bundle,
        ironwood_bundle,
        memo_reaches_hash_path,
    })
}

fn convert_transparent_input(input: &transparent::pczt::Input) -> Result<TransparentInput, String> {
    let prevout_txid = (*input.prevout_txid()).into();
    let sighash_type = input.sighash_type().encode();
    if sighash_type != 0x01 {
        return Err(format!(
            "Ledger supports only SIGHASH_ALL (0x01) for transparent inputs; found {sighash_type:#04x}"
        ));
    }

    Ok(TransparentInput {
        prevout_txid,
        prevout_index: *input.prevout_index(),
        sequence: *input.sequence(),
        value: input.value().into_u64(),
        script_pubkey: input.script_pubkey().to_bytes(),
        sighash_type,
        derivation: required_single_derivation(input.bip32_derivation())?,
    })
}

fn parse_global(pczt: &Pczt) -> Result<Global, String> {
    let global = pczt.global();
    let json =
        serde_json::to_value(global).map_err(|e| format!("Serialize PCZT global fields: {e}"))?;

    let read_u32 = |name: &str| {
        json.get(name)
            .and_then(serde_json::Value::as_u64)
            .and_then(|value| u32::try_from(value).ok())
            .ok_or_else(|| format!("PCZT global.{name} is missing or invalid"))
    };

    let fallback_lock_time = match json.get("fallback_lock_time") {
        None | Some(serde_json::Value::Null) => None,
        Some(value) => Some(
            value
                .as_u64()
                .and_then(|value| u32::try_from(value).ok())
                .ok_or("PCZT global.fallback_lock_time is invalid")?,
        ),
    };

    let tx_modifiable = json
        .get("tx_modifiable")
        .and_then(serde_json::Value::as_u64)
        .and_then(|value| u8::try_from(value).ok())
        .ok_or("PCZT global.tx_modifiable is missing or invalid")?;

    Ok(Global {
        tx_version: *global.tx_version(),
        version_group_id: *global.version_group_id(),
        consensus_branch_id: *global.consensus_branch_id(),
        fallback_lock_time,
        expiry_height: *global.expiry_height(),
        coin_type: read_u32("coin_type")?,
        tx_modifiable,
    })
}

pub(super) fn convert_transparent_output(
    output: &transparent::pczt::Output,
    coin_type: u32,
) -> Result<TransparentOutput, String> {
    let paid = transparent::address::TransparentAddress::from_script_pubkey(output.script_pubkey())
        .ok_or("Ledger transparent output has an unsupported script")?;
    let paid = match paid {
        transparent::address::TransparentAddress::PublicKeyHash(hash) => Receiver::P2pkh(hash),
        transparent::address::TransparentAddress::ScriptHash(hash) => Receiver::P2sh(hash),
    };
    let user_address = checked_user_address(output.user_address().as_ref(), paid, coin_type)?;
    let derivation = single_derivation(output.bip32_derivation())?;
    Ok(TransparentOutput {
        value: output.value().into_u64(),
        script_pubkey: output.script_pubkey().to_bytes(),
        user_address: user_address
            .filter(|_| derivation.is_none() && output.value().into_u64() != 0),
        derivation,
    })
}

fn single_derivation(
    map: &BTreeMap<[u8; 33], transparent::pczt::Bip32Derivation>,
) -> Result<Option<Bip32Derivation>, String> {
    match map.len() {
        0 => Ok(None),
        1 => {
            let (pubkey, derivation) = map.iter().next().expect("one derivation");
            convert_derivation(pubkey, derivation).map(Some)
        }
        count => Err(format!(
            "Ledger supports at most one BIP-32 derivation per transparent output; found {count}"
        )),
    }
}

fn required_single_derivation(
    map: &BTreeMap<[u8; 33], transparent::pczt::Bip32Derivation>,
) -> Result<Bip32Derivation, String> {
    if map.len() != 1 {
        return Err(format!(
            "Ledger requires exactly one BIP-32 derivation per transparent input; found {}",
            map.len()
        ));
    }
    let (pubkey, derivation) = map.iter().next().expect("one derivation");
    convert_derivation(pubkey, derivation)
}

fn convert_derivation(
    pubkey: &[u8; 33],
    derivation: &transparent::pczt::Bip32Derivation,
) -> Result<Bip32Derivation, String> {
    secp256k1::PublicKey::from_slice(pubkey)
        .map_err(|_| "Ledger BIP-32 derivation contains an invalid secp256k1 pubkey")?;
    Ok(Bip32Derivation {
        signing_path: derivation
            .derivation_path()
            .iter()
            .copied()
            .map(u32::from)
            .collect(),
        pubkey: *pubkey,
        seed_fingerprint: *derivation.seed_fingerprint(),
    })
}

fn bundle_version_for(branch: BranchId, pool: ValuePool) -> Result<BundleVersion, String> {
    bundle_version_for_branch(branch, pool)
        .ok_or_else(|| format!("No {pool:?} bundle version for branch {branch:?}"))
}

fn fallback_shielded_derivation(
    pczt: &Pczt,
    coin_type: u32,
    include_ironwood: bool,
) -> Result<Option<ShieldedDerivation>, String> {
    let mut shielded = None;
    let mut transparent = None;

    let verifier = Verifier::new(pczt.clone())
        .with_transparent::<String, _>(|bundle| {
            transparent = bundle
                .inputs()
                .iter()
                .find_map(|input| shielded_derivation_from_transparent(input, coin_type));
            Ok(())
        })
        .map_err(map_transparent_error)?;
    let verifier = verifier
        .with_orchard::<String, _>(|bundle| {
            shielded = bundle.actions().iter().find_map(|action| {
                action
                    .spend()
                    .zip32_derivation()
                    .as_ref()
                    .or_else(|| action.output().zip32_derivation().as_ref())
                    .map(convert_shielded_derivation)
            });
            Ok(())
        })
        .map_err(|e| map_orchard_error("Orchard", e))?;

    if include_ironwood && shielded.is_none() {
        verifier
            .with_ironwood::<String, _>(|bundle| {
                shielded = bundle.actions().iter().find_map(|action| {
                    action
                        .spend()
                        .zip32_derivation()
                        .as_ref()
                        .or_else(|| action.output().zip32_derivation().as_ref())
                        .map(convert_shielded_derivation)
                });
                Ok(())
            })
            .map_err(|e| map_orchard_error("Ironwood", e))?;
    }

    Ok(shielded.or(transparent))
}

fn shielded_derivation_from_transparent(
    input: &transparent::pczt::Input,
    coin_type: u32,
) -> Option<ShieldedDerivation> {
    if input.bip32_derivation().len() != 1 {
        return None;
    }
    let derivation = input
        .bip32_derivation()
        .values()
        .next()
        .expect("one transparent derivation");
    let path = derivation
        .derivation_path()
        .iter()
        .copied()
        .map(u32::from)
        .collect::<Vec<_>>();
    let expected_coin_type = 0x8000_0000 | coin_type;
    let account = path
        .get(2)
        .copied()
        .filter(|account| account & 0x8000_0000 != 0)?;
    if path.get(1).copied() != Some(expected_coin_type) {
        return None;
    }

    Some(ShieldedDerivation {
        signing_path: vec![0x8000_0020, expected_coin_type, account],
        seed_fingerprint: *derivation.seed_fingerprint(),
    })
}

fn convert_shielded_derivation(derivation: &orchard::pczt::Zip32Derivation) -> ShieldedDerivation {
    ShieldedDerivation {
        signing_path: derivation
            .derivation_path()
            .iter()
            .map(|component| component.index())
            .collect(),
        seed_fingerprint: *derivation.seed_fingerprint(),
    }
}

fn required_shielded_derivation(
    spend_value: u64,
    derivation: Option<&orchard::pczt::Zip32Derivation>,
    fallback: Option<&ShieldedDerivation>,
) -> Result<ShieldedDerivation, String> {
    match derivation {
        Some(derivation) => Ok(convert_shielded_derivation(derivation)),
        None if spend_value == 0 => fallback.cloned().ok_or_else(|| {
            "Shielded padding spend has no account derivation available for Ledger".into()
        }),
        None => Err("Shielded real spend is missing ZIP-32 derivation".into()),
    }
}

/// A zero-valued spend still awaiting its signature. Since NU6.3 the builder
/// pairs Orchard change with one under the account key; padding dummies arrive
/// already signed.
fn needs_zero_value_signature(action: &orchard::pczt::Action) -> bool {
    let spend = action.spend();
    spend.value().map(|value| value.inner()) == Some(0) && spend.spend_auth_sig().is_none()
}

// Ordinary PCZTs carry only a coin type, which Testnet and Regtest share.
// Vault requests also know which wallet supplied the address.
#[derive(Clone, Copy)]
enum AddressNetwork {
    CoinType(u32),
    #[cfg(feature = "bonsai-hardware")]
    Wallet(NetworkType),
}

fn convert_shielded_bundle(
    bundle: &orchard::pczt::Bundle,
    branch: BranchId,
    pool: ValuePool,
    fallback_derivation: Option<&ShieldedDerivation>,
    network: AddressNetwork,
    viewing_key: Option<&FullViewingKey>,
) -> Result<Option<ShieldedBundle>, String> {
    if bundle.actions().is_empty() {
        return Ok(None);
    }

    let bundle_version = bundle_version_for(branch, pool)?;
    if pool == ValuePool::Orchard && bundle.actions().iter().any(needs_zero_value_signature) {
        return Err(LEDGER_ORCHARD_CHANGE_UNSUPPORTED.into());
    }
    let address_keys = viewing_key.map(|key| {
        (
            PreparedIncomingViewingKey::new(&key.to_ivk(Scope::Internal)),
            key.to_ovk(Scope::External),
        )
    });
    let actions = bundle
        .actions()
        .iter()
        .map(|action| -> Result<ShieldedAction, String> {
            let mut parsed = convert_shielded_action(action, fallback_derivation)?;
            let original = action.output().user_address().as_ref();
            let paid = Receiver::Orchard(parsed.recipient);
            let address = match network {
                AddressNetwork::CoinType(coin) => checked_user_address(original, paid, coin)?,
                #[cfg(feature = "bonsai-hardware")]
                AddressNetwork::Wallet(wallet) => match original {
                    Some(address) => checked_user_address_for_network(address, paid, wallet)?,
                    None => None,
                },
            };
            if parsed.value != 0 && address.is_some() {
                if let Some((internal, ovk)) = &address_keys {
                    let ciphertext = &action.output().encrypted_note().out_ciphertext;
                    let (change, recovered) = match pool {
                        ValuePool::Orchard => {
                            let domain = OrchardDomain::for_pczt_action(action);
                            (try_note_decryption(&domain, internal, action).is_some(), try_output_recovery_with_ovk(&domain, ovk, action, action.cv_net(), ciphertext))
                        }
                        ValuePool::Ironwood => {
                            let domain = IronwoodDomain::for_pczt_action(action);
                            (try_note_decryption(&domain, internal, action).is_some(), try_output_recovery_with_ovk(&domain, ovk, action, action.cv_net(), ciphertext))
                        }
                    };
                    if !change {
                        if let Some((note, recipient, _memo)) = recovered {
                            if note.value().inner() != parsed.value || recipient.to_raw_address_bytes() != parsed.recipient {
                                return Err("ledger_user_address: Ledger recovered output does not match its recipient and value".into());
                            }
                            parsed.user_address = address;
                        }
                    }
                }
            }
            Ok(parsed)
        })
        .collect::<Result<Vec<_>, _>>()?;
    let (magnitude, sign) = bundle.value_sum().magnitude_sign();
    let value_balance = if matches!(sign, orchard::value::Sign::Negative) {
        -(magnitude as i128)
    } else {
        magnitude as i128
    };

    Ok(Some(ShieldedBundle {
        actions,
        flags: bundle
            .flags()
            .to_byte(bundle_version)
            .ok_or_else(|| format!("Bundle flags are invalid for {bundle_version:?}"))?,
        value_balance,
        anchor: bundle.anchor().to_bytes(),
    }))
}

#[cfg(feature = "bonsai-hardware")]
fn vault_network(coin_type: u32) -> Result<NetworkType, String> {
    use zcash_protocol::consensus::{NetworkConstants, Parameters};
    // Regtest and Testnet share coin type 1 but encode different addresses.
    let network = crate::wallet::network::bonsai_network();
    if network.coin_type() != coin_type {
        return Err(
            "ledger_user_address: Ledger coin type does not match the wallet network".into(),
        );
    }
    Ok(network.network_type())
}

#[cfg(feature = "bonsai-hardware")]
pub(super) fn shielding_bundle(
    bundle: &orchard::pczt::Bundle,
    global: &Global,
    account: u32,
    address: &str,
) -> Result<IronwoodBundle, String> {
    // Every spend is padding signed by the IO finalizer. The device still
    // needs the paired account path to review the recipient.
    if bundle.actions().iter().any(|a| {
        a.spend().value().map(|v| v.inner()) != Some(0)
            || a.spend().spend_auth_sig().is_none()
            || a.spend().zip32_derivation().is_some()
    }) {
        return Err("Expected signed padding spends for Ledger shielding".into());
    }
    let path = ShieldedDerivation {
        signing_path: vec![
            0x8000_0020,
            global.coin_type | 0x8000_0000,
            account | 0x8000_0000,
        ],
        seed_fingerprint: [0; 32],
    };
    let branch = BranchId::try_from(global.consensus_branch_id).unwrap_or(BranchId::Nu8);
    let network = vault_network(global.coin_type)?;
    let mut review = convert_ironwood_bundle(
        bundle,
        branch,
        Some(&path),
        AddressNetwork::Wallet(network),
        None,
    )?
    .ok_or("Empty Ironwood bundle")?;
    for item in &mut review.actions {
        if item.action.value > 0 {
            item.action.user_address = checked_user_address_for_network(
                address,
                Receiver::Orchard(item.action.recipient),
                network,
            )?;
        }
    }
    Ok(review)
}

#[cfg(feature = "bonsai-hardware")]
pub(super) fn ironwood_funding(
    mut bundle: orchard::pczt::Bundle,
    global: &Global,
    account: u32,
) -> Result<IronwoodBundle, String> {
    let path = ShieldedDerivation {
        signing_path: vec![
            0x80000020,
            global.coin_type | 0x80000000,
            account | 0x80000000,
        ],
        seed_fingerprint: [0; 32],
    };
    let count = bundle.actions().len();
    super::limits::ensure_count(
        "Ironwood actions",
        count,
        super::limits::MAX_SHIELDED_ACTIONS_PER_POOL,
    )?;
    // Wallet-generated V7 requests can omit paths. Use the verified paired account
    // only for this device stream, leaving the original proposal untouched.
    for action in bundle.actions() {
        if let Some(d) = action.spend().zip32_derivation() {
            if convert_shielded_derivation(d).signing_path != path.signing_path {
                return Err("Unexpected Ironwood account".into());
            }
        }
    }
    let paths = (0..count)
        .map(|_| orchard::pczt::Zip32Derivation::parse([0; 32], path.signing_path.clone()))
        .collect::<Result<Vec<_>, _>>()
        .map_err(|_| "Invalid Ledger account")?;
    bundle
        .update_with(|mut u| {
            for (i, derivation) in paths.into_iter().enumerate() {
                u.update_action_with(i, |mut a| {
                    a.set_spend_zip32_derivation(derivation);
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|_| "Cannot set Ironwood signing path")?;
    let branch = BranchId::try_from(global.consensus_branch_id).unwrap_or(BranchId::Nu8);
    convert_ironwood_bundle(
        &bundle,
        branch,
        Some(&path),
        AddressNetwork::Wallet(vault_network(global.coin_type)?),
        None,
    )?
    .ok_or_else(|| "Empty Ironwood bundle".into())
}

fn convert_ironwood_bundle(
    bundle: &orchard::pczt::Bundle,
    branch: BranchId,
    fallback_derivation: Option<&ShieldedDerivation>,
    network: AddressNetwork,
    viewing_key: Option<&FullViewingKey>,
) -> Result<Option<IronwoodBundle>, String> {
    let Some(shared) = convert_shielded_bundle(
        bundle,
        branch,
        ValuePool::Ironwood,
        fallback_derivation,
        network,
        viewing_key,
    )?
    else {
        return Ok(None);
    };
    let note_plaintext_version =
        match bundle_version_for(branch, ValuePool::Ironwood)?.note_version() {
            NoteVersion::V2 => 0x02,
            NoteVersion::V3 => 0x03,
        };

    Ok(Some(IronwoodBundle {
        actions: shared
            .actions
            .into_iter()
            .map(|action| IronwoodAction {
                action,
                note_plaintext_version,
            })
            .collect(),
        flags: shared.flags,
        value_balance: shared.value_balance,
        anchor: shared.anchor,
    }))
}

fn convert_shielded_action(
    action: &orchard::pczt::Action,
    fallback_derivation: Option<&ShieldedDerivation>,
) -> Result<ShieldedAction, String> {
    let spend = action.spend();
    let output = action.output();
    let spend_value = spend
        .value()
        .map(|value| value.inner())
        .ok_or("Shielded spend is missing its value")?;
    let derivation = required_shielded_derivation(
        spend_value,
        spend.zip32_derivation().as_ref(),
        fallback_derivation,
    )?;
    let encrypted_note = output.encrypted_note();

    Ok(ShieldedAction {
        cv_net: action.cv_net().to_bytes(),
        nullifier: spend.nullifier().to_bytes(),
        rk: spend.rk().into(),
        spend_recipient: spend
            .recipient()
            .map(|recipient| recipient.to_raw_address_bytes())
            .ok_or("Shielded spend is missing its recipient")?,
        spend_value,
        spend_rho: spend
            .rho()
            .map(|rho| rho.to_bytes())
            .ok_or("Shielded spend is missing rho")?,
        spend_rseed: spend
            .rseed()
            .map(|rseed| *rseed.as_bytes())
            .ok_or("Shielded spend is missing rseed")?,
        alpha: spend
            .alpha()
            .map(|alpha| alpha.to_bytes())
            .ok_or("Shielded spend is missing alpha")?,
        signing_path: derivation.signing_path,
        seed_fingerprint: derivation.seed_fingerprint,
        cmx: output.cmx().to_bytes(),
        ephemeral_key: encrypted_note.epk_bytes,
        enc_ciphertext: encrypted_note.enc_ciphertext.to_vec(),
        out_ciphertext: encrypted_note.out_ciphertext.to_vec(),
        recipient: output
            .recipient()
            .map(|recipient| recipient.to_raw_address_bytes())
            .ok_or("Shielded output is missing its recipient")?,
        value: output
            .value()
            .map(|value| value.inner())
            .ok_or("Shielded output is missing its value")?,
        rseed: output
            .rseed()
            .map(|rseed| *rseed.as_bytes())
            .ok_or("Shielded output is missing rseed")?,
        rcv: action
            .rcv()
            .as_ref()
            .map(|rcv| rcv.to_bytes())
            .ok_or("Shielded action is missing rcv")?,
        user_address: None,
    })
}

fn bundle_memo_reaches_hash_path(bundle: &orchard::pczt::Bundle) -> Result<bool, String> {
    for action in bundle.actions() {
        if output_memo_reaches_hash_path(action)? {
            return Ok(true);
        }
    }
    Ok(false)
}

fn output_memo_reaches_hash_path(action: &orchard::pczt::Action) -> Result<bool, String> {
    let output = action.output();
    let note = Note::from_parts(
        output
            .recipient()
            .ok_or("Shielded output is missing its recipient")?,
        output
            .value()
            .ok_or("Shielded output is missing its value")?,
        // An output note's rho is the nullifier its action reveals.
        Rho::from_bytes(&action.spend().nullifier().to_bytes())
            .into_option()
            .ok_or("Shielded spend nullifier is not a valid rho")?,
        output.rseed().ok_or("Shielded output is missing rseed")?,
        *output.note_version(),
    )
    .into_option()
    .ok_or("Shielded output note is invalid")?;
    let pk_d = OrchardDomain::get_pk_d(&note);
    let esk = OrchardDomain::derive_esk(&note).ok_or("Shielded output is missing esk")?;
    let recovered = if *output.note_version() == NoteVersion::V3 {
        try_output_recovery_with_pkd_esk(
            &IronwoodDomain::for_pczt_action(action),
            pk_d,
            esk,
            action,
        )
    } else {
        try_output_recovery_with_pkd_esk(&OrchardDomain::for_pczt_action(action), pk_d, esk, action)
    };
    let Some((_, _, memo)) = recovered else {
        // Restricted zero-value outputs can have deliberately random ciphertext.
        return if note.value().inner() == 0 {
            Ok(false)
        } else {
            Err("Could not verify the memo before Ledger signing".into())
        };
    };
    Ok(memo_reaches_ledger_hash_path(&memo))
}

/// Keep this string identical to `ledgerMemoHashUnsupportedError` in
/// `lib/src/features/ledger/ledger_capability.dart`: the Dart failure guidance
/// recognises this error by matching on it.
pub(super) const LEDGER_MEMO_HASH_UNSUPPORTED: &str =
    "Update the Ledger Zcash app to sign non-English memos";

/// The app treats every zero-valued spend as padding and refuses to sign it, so
/// it cannot sign the one paired with Orchard change. Keep this identical to
/// `ledgerOrchardChangeUnsupportedError` in
/// `lib/src/features/ledger/ledger_capability.dart`.
pub(super) const LEDGER_ORCHARD_CHANGE_UNSUPPORTED: &str =
    "Ledger can't sign a transaction that keeps change in Orchard. Migrate your Orchard balance to Ironwood first.";

/// Apps before 3.10.0 reject the NU7 branch and an Orchard spend into Ironwood.
/// Keep this identical to `ledgerAppUpdateRequiredError` in
/// `lib/src/features/ledger/ledger_capability.dart`.
pub(super) const LEDGER_APP_UPDATE_REQUIRED: &str =
    "Update your Ledger and its Zcash app to 3.10.0 or newer in Ledger Wallet.";

/// Apps before 3.12.0 reject the NU8 branch. Keep this identical to
/// `ledgerNu8AppUpdateRequiredError` in
/// `lib/src/features/ledger/ledger_capability.dart`.
pub(super) const LEDGER_NU8_APP_UPDATE_REQUIRED: &str =
    "Update your Ledger and its Zcash app to 3.12.0 or newer in Ledger Wallet.";

/// Whether the Ledger Zcash app would render `memo` as a hash rather than as
/// text. Apps before 3.9.4 reset the device on that path, so `serialize_pczt`
/// refuses such a memo for them. Mirrors `memo_display` and
/// `is_displayable_memo_text` in the device app.
///
/// The device also falls back to hashing once a transaction's retained memo
/// text passes its budget, which takes three maximum-length memos. Our
/// proposals carry at most one memo-bearing output, so that case is not
/// modelled here.
fn memo_reaches_ledger_hash_path(memo: &[u8; 512]) -> bool {
    // ZIP-302 "no memo": 0xF6 followed by zeros. The device shows no field.
    if memo[0] == 0xf6 && memo[1..].iter().all(|byte| *byte == 0) {
        return false;
    }
    let Some(len) = memo.iter().rposition(|byte| *byte != 0).map(|i| i + 1) else {
        return false;
    };
    // Any other lead byte above the text range is hashed without inspection.
    if memo[0] > 0xf4 {
        return true;
    }
    match std::str::from_utf8(&memo[..len]) {
        Ok(text) => !text.bytes().all(|byte| (0x20..=0x7e).contains(&byte)),
        Err(_) => true,
    }
}

fn map_transparent_error(error: TransparentError<String>) -> String {
    match error {
        TransparentError::Custom(message) => message,
        other => format!("Transparent bundle is invalid: {other:?}"),
    }
}

fn map_orchard_error(pool: &str, error: OrchardError<String>) -> String {
    match error {
        OrchardError::Custom(message) => message,
        other => format!("{pool} bundle is invalid: {other:?}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::ledger::LedgerAppSupport;

    #[cfg(feature = "bonsai-hardware")]
    #[test]
    fn vault_checks_the_embedded_address_on_the_wallet_network() {
        use crate::wallet::network::{enter_pq_network, WalletNetwork};
        use zcash_address::unified::{Address, Encoding};

        let bytes = memo_pczt(BundleVersion::ironwood_v3(), b"", 90_000, true);
        let (_, _, address) = Address::decode(&fixture_address(Scope::External)).unwrap();
        for (wallet, expected) in [
            (WalletNetwork::Regtest, NetworkType::Regtest),
            (WalletNetwork::Test, NetworkType::Test),
        ] {
            let _scope = enter_pq_network(wallet);
            assert!(vault_network(133).is_err());
            for encoded_network in [NetworkType::Regtest, NetworkType::Test] {
                let encoded = addressed_pczt(&bytes, &address.encode(&encoded_network));
                let pczt = Pczt::parse(&encoded).unwrap();
                let result = Verifier::new(pczt).with_ironwood::<String, _>(|bundle| {
                    convert_ironwood_bundle(
                        bundle,
                        BranchId::Nu6_3,
                        None,
                        AddressNetwork::Wallet(vault_network(1).unwrap()),
                        None,
                    )
                    .map(|_| ())
                    .map_err(OrchardError::Custom)
                });
                if encoded_network == expected {
                    result.unwrap();
                } else {
                    assert!(
                        matches!(result, Err(OrchardError::Custom(e)) if e.contains("wrong network"))
                    );
                }
            }
        }
    }

    #[cfg(feature = "bonsai-hardware")]
    #[test]
    fn ledger_reconstructs_the_entered_address_from_only_the_other_receivers() {
        use zcash_address::unified::{Address, Encoding, Receiver, Revision, Uitem};
        use zcash_protocol::consensus::NetworkType;
        let encode = |items| {
            Address::try_from_items(Revision::R0, items)
                .unwrap()
                .encode(&NetworkType::Test)
        };
        let user_address_extension = |address: &str, paid| -> Result<Vec<u8>, String> {
            let mut packet = vec![];
            if let Some(address) =
                crate::wallet::ledger::user_address::checked_user_address_for_network(
                    address,
                    Receiver::Orchard(paid),
                    NetworkType::Test,
                )?
            {
                address.append_to(&mut packet);
            }
            Ok(packet)
        };
        let paid = [3; 43];
        let simple = encode(vec![Uitem::Data(Receiver::Orchard(paid))]);
        assert_eq!(user_address_extension(&simple, paid).unwrap(), [2, 0]);
        assert!(user_address_extension(&simple, [4; 43]).is_err());
        let mixed = encode(vec![
            Uitem::Data(Receiver::P2pkh([1; 20])),
            Uitem::Data(Receiver::Sapling([2; 43])),
            Uitem::Data(Receiver::Orchard(paid)),
        ]);
        let mut expected = vec![2, 65, 0];
        expected.extend([1; 20]);
        expected.push(2);
        expected.extend([2; 43]);
        assert_eq!(user_address_extension(&mixed, paid).unwrap(), expected);
    }

    fn memo_pczt(version: BundleVersion, memo: &[u8], value: u64, with_ovk: bool) -> Vec<u8> {
        pczt_with_bundle_type(
            version,
            memo,
            value,
            with_ovk,
            orchard::builder::BundleType::UNPADDED,
        )
    }

    fn pczt_with_bundle_type(
        version: BundleVersion,
        memo: &[u8],
        value: u64,
        with_ovk: bool,
        bundle_type: orchard::builder::BundleType,
    ) -> Vec<u8> {
        pczt_with_output_scope(
            version,
            memo,
            value,
            with_ovk,
            bundle_type,
            Scope::External,
            crate::wallet::network::WalletNetwork::Main,
        )
    }

    fn pczt_with_output_scope(
        version: BundleVersion,
        memo: &[u8],
        value: u64,
        with_ovk: bool,
        bundle_type: orchard::builder::BundleType,
        output_scope: Scope,
        network: crate::wallet::network::WalletNetwork,
    ) -> Vec<u8> {
        use orchard::{
            builder::Builder,
            keys::{FullViewingKey, Scope, SpendingKey},
            note::RandomSeed,
            tree::{MerkleHashOrchard, MerklePath},
            value::NoteValue,
        };
        use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer};
        use voting_crypto_deps::rand::rngs::OsRng;
        use zcash_primitives::transaction::{builder::PcztParts, TxVersion};
        use zcash_protocol::consensus::{BlockHeight, NetworkConstants};

        let fvk = FullViewingKey::from(&SpendingKey::from_bytes([0x43; 32]).unwrap());
        let rho = Rho::from_bytes(&[1; 32]).into_option().unwrap();
        let rseed = (0u8..=255)
            .find_map(|byte| RandomSeed::from_bytes([byte; 32], &rho).into_option())
            .unwrap();
        let note = Note::from_parts(
            fvk.address_at(0u32, Scope::External),
            NoteValue::from_raw(100_000),
            rho,
            rseed,
            version.note_version(),
        )
        .into_option()
        .unwrap();
        let ironwood = version.value_pool() == ValuePool::Ironwood;
        let branch = if version == BundleVersion::orchard_v2() {
            BranchId::Nu6_2
        } else {
            BranchId::Nu6_3
        };
        let path =
            MerklePath::from_parts(0, [MerkleHashOrchard::from_bytes(&[0; 32]).unwrap(); 32]);
        let mut builder = Builder::new(
            bundle_type,
            version,
            version.default_flags(),
            path.root(note.commitment().into()),
        )
        .unwrap();
        builder.add_spend(fvk.clone(), note, path).unwrap();
        let mut memo_bytes = [0; 512];
        memo_bytes[..memo.len()].copy_from_slice(memo);
        if version.default_flags().cross_address_enabled() {
            builder
                .add_output(
                    with_ovk.then(|| fvk.to_ovk(Scope::External)),
                    fvk.address_at(1u32, output_scope),
                    NoteValue::from_raw(value),
                    memo_bytes,
                )
                .unwrap();
        } else {
            builder
                .add_change_output(
                    fvk.clone(),
                    with_ovk.then(|| fvk.to_ovk(Scope::External)),
                    fvk.address_at(1u32, output_scope),
                    NoteValue::from_raw(value),
                    memo_bytes,
                )
                .unwrap();
        }
        let (mut bundle, metadata) = builder.build_for_pczt(&mut OsRng).unwrap();
        let derivation = orchard::pczt::Zip32Derivation::parse(
            [0x22; 32],
            vec![0x8000_0020, network.coin_type() | 0x8000_0000, 0x8000_0000],
        )
        .unwrap();
        bundle
            .update_with(|mut bundle| {
                bundle.update_action_with(metadata.spend_action_index(0).unwrap(), |mut action| {
                    action.set_spend_zip32_derivation(derivation);
                    Ok(())
                })
            })
            .unwrap();
        let (orchard, ironwood) = if ironwood {
            (None, Some(bundle))
        } else {
            (Some(bundle), None)
        };
        let pczt = Creator::build_from_parts(PcztParts {
            params: network,
            version: TxVersion::suggested_for_branch(branch),
            consensus_branch_id: branch,
            lock_time: 0,
            expiry_height: BlockHeight::from_u32(0),
            fee: zcash_protocol::value::Zatoshis::ZERO,
            zip233_amount: zcash_protocol::value::Zatoshis::ZERO,
            transparent: None,
            pq_transparent: None,
            sapling: None,
            orchard,
            ironwood,
        })
        .unwrap();
        IoFinalizer::new(pczt)
            .finalize_io()
            .unwrap()
            .serialize()
            .unwrap()
    }

    fn addressed_pczt(bytes: &[u8], original: &str) -> Vec<u8> {
        use pczt::roles::updater::Updater;
        let pczt = Pczt::parse(bytes).unwrap();
        let ironwood = !pczt.ironwood().actions().is_empty();
        let update = |mut bundle: orchard::pczt::Updater<'_>| {
            // These unpadded fixtures have a single output.
            bundle.update_action_with(0, |mut action| {
                action.set_output_user_address(original.to_string());
                Ok(())
            })?;
            Ok::<_, orchard::pczt::UpdaterError>(())
        };
        let updater = Updater::new(pczt);
        let pczt = if ironwood {
            updater.update_ironwood_with(update).unwrap().finish()
        } else {
            updater.update_orchard_with(update).unwrap().finish()
        };
        pczt.serialize().unwrap()
    }

    fn fixture_key() -> FullViewingKey {
        FullViewingKey::from(&orchard::keys::SpendingKey::from_bytes([0x43; 32]).unwrap())
    }

    fn fixture_address(scope: Scope) -> String {
        use zcash_address::unified::{Address, Encoding, Revision, Uitem};
        Address::try_from_items(
            Revision::R0,
            vec![Uitem::Data(Receiver::Orchard(
                fixture_key().address_at(1u32, scope).to_raw_address_bytes(),
            ))],
        )
        .unwrap()
        .encode(&zcash_protocol::consensus::NetworkType::Main)
    }

    #[test]
    fn ordinary_ledger_recognizes_regtest_shielded_addresses() {
        use crate::wallet::network::WalletNetwork;
        use zcash_address::unified::{Address, Encoding};

        let (_, _, address) = Address::decode(&fixture_address(Scope::External)).unwrap();
        let bytes = pczt_with_output_scope(
            BundleVersion::ironwood_v3(),
            b"",
            90_000,
            true,
            orchard::builder::BundleType::UNPADDED,
            Scope::External,
            WalletNetwork::Regtest,
        );
        for network in [NetworkType::Regtest, NetworkType::Test, NetworkType::Main] {
            let encoded = addressed_pczt(&bytes, &address.encode(&network));
            let parsed = parse_pczt_with_viewing_key(&encoded, Some(&fixture_key()));
            if network == NetworkType::Main {
                assert!(parsed.unwrap_err().contains("wrong network"));
            } else {
                let bundle = parsed.unwrap().ironwood_bundle.unwrap();
                assert!(bundle.actions[0].action.user_address.is_some());
            }
        }
    }

    #[test]
    fn entered_address_survives_redaction_and_only_a_verified_payment_is_extended() {
        let version = BundleVersion::ironwood_v3();
        let original = fixture_address(Scope::External);
        let bytes = addressed_pczt(&memo_pczt(version, b"", 90_000, true), &original);
        let signer = crate::wallet::sync::redact_pczt_for_signer(&bytes).unwrap();
        for input in [&bytes, &signer] {
            let parsed = parse_pczt_with_viewing_key(input, Some(&fixture_key())).unwrap();
            let action = if version.value_pool() == ValuePool::Ironwood {
                &parsed.ironwood_bundle.as_ref().unwrap().actions[0].action
            } else {
                &parsed.orchard_bundle.as_ref().unwrap().actions[0]
            };
            assert!(action.user_address.is_some());
            // The keyless parser validates the address but cannot rule out change.
            let without_key = parse_pczt(input).unwrap();
            assert!(without_key
                .orchard_bundle
                .iter()
                .flat_map(|b| &b.actions)
                .all(|a| a.user_address.is_none()));
            assert!(without_key
                .ironwood_bundle
                .iter()
                .flat_map(|b| &b.actions)
                .all(|a| a.action.user_address.is_none()));
        }
    }

    #[test]
    fn change_and_zero_valued_outputs_never_get_a_user_address_extension() {
        for (scope, value) in [(Scope::Internal, 90_000), (Scope::External, 0)] {
            let bytes = pczt_with_output_scope(
                BundleVersion::ironwood_v3(),
                b"memo",
                value,
                true,
                orchard::builder::BundleType::UNPADDED,
                scope,
                crate::wallet::network::WalletNetwork::Main,
            );
            let bytes = addressed_pczt(&bytes, &fixture_address(scope));
            let parsed = parse_pczt_with_viewing_key(&bytes, Some(&fixture_key())).unwrap();
            assert!(parsed
                .ironwood_bundle
                .unwrap()
                .actions
                .iter()
                .all(|a| a.action.user_address.is_none()));
        }
    }

    #[test]
    fn a_payment_without_sender_recovery_or_with_another_key_is_not_extended() {
        let original = fixture_address(Scope::External);
        let missing_ovk = addressed_pczt(
            &memo_pczt(BundleVersion::ironwood_v3(), b"", 90_000, false),
            &original,
        );
        let parsed = parse_pczt_with_viewing_key(&missing_ovk, Some(&fixture_key())).unwrap();
        assert!(parsed.ironwood_bundle.unwrap().actions[0]
            .action
            .user_address
            .is_none());
        let bytes = addressed_pczt(
            &memo_pczt(BundleVersion::ironwood_v3(), b"", 90_000, true),
            &original,
        );
        let other =
            FullViewingKey::from(&orchard::keys::SpendingKey::from_bytes([0x44; 32]).unwrap());
        let parsed = parse_pczt_with_viewing_key(&bytes, Some(&other)).unwrap();
        assert!(parsed.ironwood_bundle.unwrap().actions[0]
            .action
            .user_address
            .is_none());
    }

    #[test]
    fn mismatched_user_address_is_refused_even_without_a_key_or_on_an_old_app() {
        let bytes = addressed_pczt(
            &memo_pczt(BundleVersion::ironwood_v3(), b"", 90_000, true),
            &fixture_address(Scope::Internal),
        );
        assert!(parse_pczt(&bytes).unwrap_err().contains("paid receiver"));
        assert!(
            crate::wallet::ledger::build_pczt_signing_plan(&bytes, LedgerAppSupport::OLDEST)
                .unwrap_err()
                .contains("paid receiver")
        );
    }

    #[test]
    fn ledger_needs_the_signer_view_not_the_keystone_batch_view() {
        // The padding dummy is preauthorized; Keystone's batch view drops its
        // alpha, which every action Ledger parses must carry.
        let base = pczt_with_bundle_type(
            BundleVersion::ironwood_v3(),
            b"",
            90_000,
            true,
            orchard::builder::BundleType::DEFAULT,
        );
        let signer_view = crate::wallet::sync::redact_pczt_for_signer(&base).unwrap();
        assert!(parse_pczt(&signer_view).is_ok());
        let batch_view = crate::wallet::sync::prepare_pczt_for_keystone_batch(&base)
            .unwrap()
            .redacted_pczt;
        assert_eq!(
            parse_pczt(&batch_view).err().as_deref(),
            Some("Shielded spend is missing alpha")
        );
    }

    #[test]
    fn orchard_change_is_refused_before_the_device_sees_it() {
        // Orchard change brings a zero-valued spend the app will not sign.
        let pczt = pczt_with_bundle_type(
            BundleVersion::orchard_v3(),
            b"",
            90_000,
            true,
            orchard::builder::BundleType::UNPADDED,
        );
        assert_eq!(
            parse_pczt(&pczt).err().as_deref(),
            Some(LEDGER_ORCHARD_CHANGE_UNSUPPORTED)
        );
    }

    #[test]
    fn memos_the_device_would_hash_are_refused_for_apps_without_memo_hash() {
        for memo in [
            b"first\nsecond".as_slice(),
            b"first\rsecond",
            b"first\r\nsecond",
            b"\n",
            b"first\tsecond",
            "\u{c548}\u{b155}\u{d558}\u{c138}\u{c694}".as_bytes(),
            "gg \u{1F389}".as_bytes(),
            b"caf\xc3\xa9",
            // A non-text lead byte the device hashes without inspecting.
            b"\xffabc",
            // Valid text tag, but not valid UTF-8 after it.
            b"a\xff",
            b"nul\0inside",
        ] {
            for value in [0, 90_000] {
                let pczt = memo_pczt(BundleVersion::ironwood_v3(), memo, value, true);
                assert!(super::super::build_pczt_full_signing_plan(
                    &pczt,
                    LedgerAppSupport::OLDEST
                )
                .unwrap_err()
                .contains(LEDGER_MEMO_HASH_UNSUPPORTED));
                assert!(
                    super::super::build_pczt_signing_plan(&pczt, LedgerAppSupport::OLDEST)
                        .unwrap_err()
                        .contains(LEDGER_MEMO_HASH_UNSUPPORTED)
                );
                // An app that can show the memo hash signs the same PCZT.
                assert!(super::super::build_pczt_full_signing_plan(
                    &pczt,
                    LedgerAppSupport::NEWEST
                )
                .is_ok());
                assert!(
                    super::super::build_pczt_signing_plan(&pczt, LedgerAppSupport::NEWEST).is_ok()
                );
            }
        }
    }

    #[test]
    fn memo_judgement_uses_ciphertext_even_without_an_ock() {
        let pczt = memo_pczt(
            BundleVersion::ironwood_v3(),
            "\u{c548}\u{b155}\u{d558}\u{c138}\u{c694}".as_bytes(),
            90_000,
            false,
        );
        let pczt = crate::wallet::sync::redact_pczt_for_signer(&pczt).unwrap();
        assert!(parse_pczt(&pczt).unwrap().memo_reaches_hash_path);
    }

    #[test]
    fn printable_ascii_memos_still_build_signing_plans() {
        for memo in [
            b"".as_slice(),
            b"single line",
            br"literal\n",
            // ZIP-302 "no memo": the device shows no field at all.
            b"\xf6",
            b" leading and trailing ",
            br#"~!@#$%^&*()_+-=[]{};':\",.<>/?`|"#,
            &[b'x'; 512],
        ] {
            let pczt = memo_pczt(BundleVersion::ironwood_v3(), memo, 90_000, true);
            assert!(
                super::super::build_pczt_full_signing_plan(&pczt, LedgerAppSupport::OLDEST).is_ok()
            );
        }
    }

    fn derivation() -> transparent::pczt::Bip32Derivation {
        transparent::pczt::Bip32Derivation::parse(
            [0x11; 32],
            vec![0x8000_002c, 0x8000_0085, 0x8000_0000, 0, 0],
        )
        .unwrap()
    }

    fn valid_pubkey() -> [u8; 33] {
        hex::decode("0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798")
            .unwrap()
            .try_into()
            .unwrap()
    }

    fn shielded_derivation() -> ShieldedDerivation {
        ShieldedDerivation {
            signing_path: vec![0x8000_0020, 0x8000_0085, 0x8000_0000],
            seed_fingerprint: [0x22; 32],
        }
    }

    #[test]
    fn bundle_version_tracks_pool_and_branch() {
        assert_eq!(
            bundle_version_for(BranchId::Nu6_2, ValuePool::Orchard).unwrap(),
            BundleVersion::orchard_v2()
        );
        assert_eq!(
            bundle_version_for(BranchId::Nu6_3, ValuePool::Orchard).unwrap(),
            BundleVersion::orchard_v3()
        );
        assert_eq!(
            bundle_version_for(BranchId::Nu6_3, ValuePool::Ironwood).unwrap(),
            BundleVersion::ironwood_v3()
        );
    }

    #[test]
    fn refuses_bonsai_before_building_device_commands() {
        assert_eq!(
            parse_pczt(b"PCZT\x04\x00\x00\x00").unwrap_err(),
            "Ledger Bonsai signing is unavailable for this wallet derivation"
        );
    }

    #[test]
    fn rejects_invalid_pczt() {
        assert!(parse_pczt(b"PCZT").is_err());
    }

    #[test]
    fn transparent_input_requires_exactly_one_derivation() {
        let missing = BTreeMap::new();
        assert!(required_single_derivation(&missing)
            .unwrap_err()
            .contains("exactly one"));

        let mut multiple = BTreeMap::new();
        multiple.insert(valid_pubkey(), derivation());
        let mut second = valid_pubkey();
        second[0] = 3;
        multiple.insert(second, derivation());
        assert!(required_single_derivation(&multiple)
            .unwrap_err()
            .contains("exactly one"));
    }

    #[test]
    fn transparent_derivation_rejects_malformed_pubkey() {
        let mut malformed = BTreeMap::new();
        malformed.insert([0x04; 33], derivation());
        assert!(required_single_derivation(&malformed)
            .unwrap_err()
            .contains("invalid secp256k1 pubkey"));
    }

    #[test]
    fn shielded_padding_spend_reuses_account_derivation() {
        let fallback = shielded_derivation();

        assert_eq!(
            required_shielded_derivation(0, None, Some(&fallback)).unwrap(),
            fallback
        );
    }

    #[test]
    fn shielded_real_spend_still_requires_its_own_derivation() {
        let error =
            required_shielded_derivation(1, None, Some(&shielded_derivation())).unwrap_err();

        assert!(error.contains("real spend is missing ZIP-32 derivation"));
    }
}
