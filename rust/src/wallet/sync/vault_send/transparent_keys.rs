//! BIP 44 paths for hardware-owned P2PKH keys: Vault transparent inputs and
//! payments, and every hardware signer's TEX ephemeral change.
use super::super::{open_wallet_db_for_read, AccountUuid, WalletDatabase, WalletNetwork};
use transparent::{
    address::TransparentAddress,
    keys::{NonHardenedChildIndex, TransparentKeyScope},
    pczt::Bip32Derivation,
};
use zcash_client_backend::data_api::{Account, WalletRead};
use zcash_protocol::consensus::NetworkConstants;

pub(crate) type OwnKey = ([u8; 33], Bip32Derivation);

pub(crate) fn derive(
    db: &WalletDatabase,
    network: WalletNetwork,
    id: AccountUuid,
    scope: TransparentKeyScope,
    child: NonHardenedChildIndex,
) -> Result<OwnKey, String> {
    let account = db
        .get_account(id)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    let origin = account
        .source()
        .key_derivation()
        .ok_or("Missing hardware key derivation")?;
    let key = account
        .ufvk()
        .and_then(|k| k.p2pkh())
        .ok_or("Missing transparent viewing key")?
        .derive_address_pubkey(scope, child)
        .map_err(|e| e.to_string())?;
    let scope = (0..3)
        .find(|s| TransparentKeyScope::custom(*s) == Some(scope))
        .ok_or("Invalid transparent key scope")?;
    const HARDENED: u32 = 1 << 31;
    let derivation = Bip32Derivation::parse(
        origin.seed_fingerprint().to_bytes(),
        vec![
            44 | HARDENED,
            network.coin_type() | HARDENED,
            u32::from(origin.account_index()) | HARDENED,
            scope,
            child.index(),
        ],
    )
    .map_err(|e| format!("Invalid BIP 44 path: {e:?}"))?;
    Ok((key.serialize(), derivation))
}

pub(crate) fn own_key(
    db: &WalletDatabase,
    network: WalletNetwork,
    id: AccountUuid,
    address: &TransparentAddress,
) -> Result<Option<OwnKey>, String> {
    let Some(metadata) = db
        .get_transparent_address_metadata(id, address)
        .map_err(|e| e.to_string())?
    else {
        return Ok(None);
    };
    let source = metadata.source();
    let (Some(scope), Some(index)) = (source.scope(), source.address_index()) else {
        return Ok(None);
    };
    let key = derive(db, network, id, scope, index)?;
    if TransparentAddress::from_pubkey(
        &secp256k1::PublicKey::from_slice(&key.0).map_err(|e| e.to_string())?,
    ) != *address
    {
        return Err("Vault output does not match the wallet key".into());
    }
    Ok(Some(key))
}

pub(super) fn describe_payment(
    path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    bytes: Vec<u8>,
) -> Result<Vec<u8>, String> {
    let pczt = pczt::Pczt::parse(&bytes).map_err(|e| format!("Invalid payment: {e:?}"))?;
    if pczt.transparent().outputs().is_empty() {
        return Ok(bytes);
    }
    let db = open_wallet_db_for_read(path, network)?;
    let mut keys = vec![];
    for (index, output) in pczt.transparent().outputs().iter().enumerate() {
        let script = zcash_script::script::PubKey::parse(&zcash_script::script::Code(
            output.script_pubkey().clone(),
        ))
        .map_err(|_| "Invalid transparent payment script")?;
        if let Some(address) = TransparentAddress::from_script_pubkey(&script) {
            if let Some(key) = own_key(&db, network, account, &address)? {
                keys.push((index, key));
            }
        }
    }
    if keys.is_empty() {
        return Ok(bytes);
    }
    pczt::roles::updater::Updater::new(pczt)
        .update_transparent_with(|mut updater| {
            for (index, (key, path)) in keys {
                updater.update_output_with(index, |mut output| {
                    output.set_bip32_derivation(key, path);
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|e| format!("Describe Vault payment: {e:?}"))?
        .finish()
        .serialize()
        .map_err(|e| format!("Serialize Vault payment: {e:?}"))
}
