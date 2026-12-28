#[cfg(test)]
use crate::network_params;
use crate::{coin_type, inline_key_slot::InlineKeySlot};
#[cfg(test)]
use orchard::keys::FullViewingKey;
use orchard::keys::SpendingKey;
#[cfg(test)]
use vizor_vault_core::AccountContext;
use vizor_vault_core::{Error, NetworkId};
use vizor_vault_core::{VaultAccountIndex, zip32_account};
use zip32::{ChildIndex, hardened_only::HardenedOnlyKey};

pub(crate) fn derive_sapling_dfvk(
    network: NetworkId,
    index: VaultAccountIndex,
    seed: &[u8],
) -> Result<sapling::zip32::DiversifiableFullViewingKey, Error> {
    validate_seed(seed)?;
    let key = InlineKeySlot::new(zcash_keys::keys::sapling::spending_key(
        seed,
        coin_type(network),
        zip32_account(index),
    ));
    Ok(key.as_ref().to_diversifiable_full_viewing_key())
}

pub(crate) fn derive_spending_key(
    network: NetworkId,
    index: VaultAccountIndex,
    seed: &[u8],
) -> Result<InlineKeySlot<SpendingKey>, Error> {
    validate_seed(seed)?;
    // Match zakura-orchard 7's m/32'/coin_type'/account'. Each node
    // must be a valid SpendingKey (including both IVKs). Extended key
    // parent tags are serialization metadata and never enter child derivation.
    type Node = HardenedOnlyKey<vizor_vault_core::OrchardZip32>;
    let checked = |node: &Node| {
        SpendingKey::from_bytes(*node.parts().0)
            .into_option()
            .map(InlineKeySlot::new)
            .ok_or_else(|| Error::KeyDerivation("InvalidSpendingKey".into()))
    };
    let mut node = InlineKeySlot::new(Node::master(&[seed]));
    for child in [32, coin_type(network), index.value()] {
        drop(checked(node.as_ref())?);
        node = InlineKeySlot::new(node.as_ref().derive_child(ChildIndex::hardened(child)));
    }
    checked(node.as_ref())
}

pub(crate) fn validate_seed(seed: &[u8]) -> Result<(), Error> {
    if !(32..=252).contains(&seed.len()) {
        return Err(Error::InvalidSeedLength);
    }
    Ok(())
}

#[cfg(test)]
pub(crate) fn derive_matching_spending_key(
    account: &AccountContext,
    seed: &[u8],
) -> Result<InlineKeySlot<SpendingKey>, Error> {
    let sk = derive_spending_key(account.network(), account.account_index(), seed)?;
    if FullViewingKey::from(sk.as_ref()).to_bytes() != account.orchard_fvk_bytes() {
        return Err(Error::SeedDoesNotMatchAccount);
    }
    verify_matching_transparent_account_key(account, seed)?;
    Ok(sk)
}

#[cfg(test)]
pub(crate) fn verify_matching_transparent_account_key(
    account: &AccountContext,
    seed: &[u8],
) -> Result<(), Error> {
    let expected = account.transparent_account_pubkey();
    let actual: [u8; 65] = transparent::keys::AccountPrivKey::from_seed(
        &network_params(account.network()),
        seed,
        zip32_account(account.account_index()),
    )
    .map(crate::inline_key_slot::InlineKeySlot::new)
    .map_err(|_| Error::SeedDoesNotMatchAccount)?
    .as_ref()
    .to_account_pubkey()
    .serialize()
    .try_into()
    .map_err(|_| Error::SeedDoesNotMatchAccount)?;
    if actual != expected {
        return Err(Error::SeedDoesNotMatchAccount);
    }
    Ok(())
}

/// Produces the canonical Orchard-only account-0 address for test fixtures.
#[cfg(test)]
mod receive_issuance_tests {
    use super::*;
    use orchard::{
        keys::PreparedIncomingViewingKey,
        keys::Scope,
        note::{ExtractedNoteCommitment, NoteVersion, Nullifier, RandomSeed, Rho},
        note_encryption::{CompactAction, OrchardDomain, OrchardNoteEncryption},
        value::NoteValue,
    };
    use zcash_note_encryption::{Domain, try_compact_note_decryption};

    #[test]
    fn restored_viewing_key_discovers_notes_at_both_previously_issued_receivers() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let original = crate::synthetic_account::account_context(network, &[11; 64]).unwrap();
            let restored = crate::synthetic_account::account_context(network, &[11; 64]).unwrap();
            let foreign = crate::synthetic_account::account_context(network, &[12; 64]).unwrap();
            let ivk = PreparedIncomingViewingKey::new(
                &FullViewingKey::from_bytes(&restored.orchard_fvk_bytes())
                    .unwrap()
                    .to_ivk(Scope::External),
            );
            let foreign_ivk = PreparedIncomingViewingKey::new(
                &FullViewingKey::from_bytes(&foreign.orchard_fvk_bytes())
                    .unwrap()
                    .to_ivk(Scope::External),
            );
            let indices = [[0x37; 11], [0xa2; 11]];
            let addresses = indices.map(|index| original.orchard_receive_address(index));
            assert_ne!(addresses[0], addresses[1]);
            for (address, index) in addresses.iter().zip(indices) {
                let result =
                    vizor_vault_core::address_check::verify_address(&restored, address, |_| true)
                        .unwrap();
                assert_eq!(
                    result.verdict(),
                    vizor_vault_core::address_check::AddressVerdict::OwnedReceive
                );
                let recipient = FullViewingKey::from_bytes(&original.orchard_fvk_bytes())
                    .unwrap()
                    .address_at(zip32::DiversifierIndex::from(index), Scope::External);
                use zcash_address::unified::{Address, Encoding, Receiver};
                use zcash_protocol::consensus::Parameters as _;
                assert_eq!(
                    Address::try_from_items(
                        zcash_address::unified::Revision::R0,
                        vec![zcash_address::unified::Uitem::Data(Receiver::Orchard(
                            recipient.to_raw_address_bytes()
                        ))]
                    )
                    .unwrap()
                    .encode(&network_params(network).network_type()),
                    *address
                );
                let nullifier = Nullifier::from_bytes(&[1; 32]).unwrap();
                let rho = Rho::from_bytes(&nullifier.to_bytes()).unwrap();
                let rseed = (1u8..25)
                    .find_map(|byte| Option::from(RandomSeed::from_bytes([byte; 32], &rho)))
                    .unwrap();
                let note = orchard::Note::from_parts(
                    recipient,
                    NoteValue::from_raw(42),
                    rho,
                    rseed,
                    NoteVersion::V2,
                )
                .unwrap();
                let encryption = OrchardNoteEncryption::new(None, note, [0u8; 512]);
                let action = CompactAction::from_parts(
                    nullifier,
                    ExtractedNoteCommitment::from(note.commitment()),
                    OrchardDomain::epk_bytes(encryption.epk()),
                    encryption.encrypt_note_plaintext()[..52]
                        .try_into()
                        .unwrap(),
                );
                let domain = OrchardDomain::for_compact_action(&action);
                assert_eq!(
                    try_compact_note_decryption(&domain, &ivk, &action),
                    Some((note, recipient)),
                );
                assert!(try_compact_note_decryption(&domain, &foreign_ivk, &action).is_none());
            }
        }
    }
}

#[cfg(test)]
mod account_path_tests {
    use super::*;

    #[test]
    fn fixed_hardened_path_matches_orchard_extended_derivation() {
        let index = VaultAccountIndex::SELECTED;
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for seed in [&[0u8; 32][..], &[0x85; 64], &[0xff; 252]] {
                let reference = InlineKeySlot::new(
                    SpendingKey::from_zip32_seed(seed, coin_type(network), zip32_account(index))
                        .unwrap(),
                );
                let actual = derive_spending_key(network, index, seed).unwrap();
                assert!(actual.as_ref().to_bytes() == reference.as_ref().to_bytes());
            }
        }
    }
}
