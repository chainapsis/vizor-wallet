use crate::{derivation::validate_seed, network_params};
use vizor_vault_core::{ACCOUNT_INDEX, AccountContext, Error, NetworkId};
use vizor_vault_core::{VaultAccountIndex, zip32_account};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_protocol::consensus::Parameters as _;

#[cfg(any(test, feature = "test-authorization"))]
pub fn account_context(network: NetworkId, seed: &[u8]) -> Result<AccountContext, Error> {
    validate_seed(seed)?;
    let usk = UnifiedSpendingKey::from_seed(
        &network_params(network),
        seed,
        zip32_account(VaultAccountIndex::SELECTED),
    )
    .map_err(|e| Error::KeyDerivation(format!("{e:?}")))?;
    let full = usk.to_unified_full_viewing_key();
    let orchard = full.orchard().ok_or(Error::InvalidAccountContext(
        "derived UFVK has no Orchard key".to_owned(),
    ))?;
    let transparent: [u8; 65] = full
        .p2pkh()
        .ok_or(Error::InvalidAccountContext(
            "derived UFVK has no transparent key".to_owned(),
        ))?
        .serialize()
        .try_into()
        .map_err(|_| Error::InvalidAccountContext("invalid transparent key".to_owned()))?;
    let canonical = Ufvk::try_from_items(
        zcash_address::unified::Revision::R0,
        vec![
            Fvk::Orchard(orchard.to_bytes()),
            Fvk::Sapling(
                full.sapling()
                    .ok_or(Error::InvalidAccountContext(
                        "derived UFVK has no Sapling key".to_owned(),
                    ))?
                    .to_bytes(),
            ),
            Fvk::P2pkh(transparent),
        ]
        .into_iter()
        .map(zcash_address::unified::Uitem::Data)
        .collect(),
    )
    .map_err(|error| Error::InvalidAccountContext(error.to_string()))?
    .encode(&network_params(network).network_type());
    let commitment =
        vizor_vault_protocol::compute_account_commitment(network, ACCOUNT_INDEX, &canonical)
            .map_err(|e| Error::Protocol(format!("{e}")))?;
    let context = AccountContext::from_ufvk(network, &canonical, commitment)?;
    Ok(context)
}
