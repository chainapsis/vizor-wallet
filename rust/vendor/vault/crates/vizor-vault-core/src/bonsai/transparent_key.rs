//! Transparent keys that the account's public key proves ours, without the seed.

use std::collections::BTreeMap;

use secp256k1::PublicKey;
use transparent::{
    address::{Script, TransparentAddress},
    keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
    pczt::Bip32Derivation,
};

use super::{PqAccount, PqError};

pub(super) struct Key {
    pub(super) scope: TransparentKeyScope,
    pub(super) child: NonHardenedChildIndex,
    pub(super) public_key: PublicKey,
}

impl Key {
    pub(super) fn unusual_index(&self) -> bool {
        self.child.index() > vizor_vault_protocol::TRANSPARENT_INDEX_WARNING_THRESHOLD
    }
}

/// Proves a coin or an output ours: the account's key at its path owns its script.
pub(super) fn prove(
    account: &PqAccount,
    derivations: &BTreeMap<[u8; 33], Bip32Derivation>,
    script: &Script,
) -> Result<Key, PqError> {
    let account_key = AccountPubKey::deserialize(&account.transparent_account)
        .map_err(|_| PqError::WrongAccount)?;
    // Preflight admits no second one.
    let (listed, derivation) = derivations.first_key_value().ok_or(PqError::KeyOrigin)?;
    let path = derivation.derivation_path().as_slice();
    let &[_, _, _, scope, child] = path else {
        return Err(PqError::KeyOrigin);
    };
    if *derivation.seed_fingerprint() != account.seed_fingerprint {
        return Err(PqError::KeyOrigin);
    }
    let scope = match u32::from(scope) {
        0 => TransparentKeyScope::EXTERNAL,
        1 => TransparentKeyScope::INTERNAL,
        2 => TransparentKeyScope::EPHEMERAL,
        _ => return Err(PqError::KeyOrigin),
    };
    let child = NonHardenedChildIndex::from_index(child.into()).ok_or(PqError::KeyOrigin)?;
    // Checks the purpose, coin type and account as well.
    let public_key = account_key
        .derive_pubkey_at_bip32_path(
            &account.params(),
            crate::zip32_account(account.account_index),
            path,
        )
        .map_err(|_| PqError::KeyOrigin)?;
    let owned = TransparentAddress::from_pubkey(&public_key).script();
    if *listed != public_key.serialize() || *script != Script::from(&owned) {
        return Err(PqError::NotOwned);
    }
    Ok(Key {
        scope,
        child,
        public_key,
    })
}
