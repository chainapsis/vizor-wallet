//! Validate reserved per-spend metadata without admitting a signing operation.
use orchard::keys::{FullViewingKey, Scope};
use pczt::{
    roles::{updater::Updater, verifier::Verifier},
    Pczt,
};
use std::collections::BTreeMap;
use zakura_one_time_ivk::{KeyId, Purpose};
use zcash_client_backend::{proposal::Proposal, wallet::Note};
use zcash_client_sqlite::ReceivedNoteId;

pub(crate) fn key() -> &'static str {
    vizor_vault_protocol::one_time_ivk_key()
}
const INVALID: &str = "One-time signing note provenance could not be verified";

pub(crate) fn decode(value: &[u8]) -> Result<KeyId, String> {
    if value.len() != 9 {
        return Err(INVALID.into());
    }
    let purpose = match value[0] {
        0 => Purpose::Refund,
        1 => Purpose::Receive,
        _ => return Err(INVALID.into()),
    };
    let index = u64::from_le_bytes(value[1..].try_into().map_err(|_| INVALID)?);
    Ok(KeyId::new(purpose, index))
}

/// The proposal contains SDK-authenticated registered KeyIds. Match final actions
/// by their nullifier, never by shuffled input or padding position. No Dart tag.
pub(crate) fn decorate<FeeRule>(
    original: Pczt,
    proposal: &Proposal<FeeRule, ReceivedNoteId>,
    base: &FullViewingKey,
) -> Result<Pczt, String> {
    let mut selected = BTreeMap::new();
    for step in proposal.steps().iter() {
        if let Some(inputs) = step.shielded_inputs() {
            for received in inputs.notes().iter() {
                let Some(id) = received.one_time_key_id() else {
                    continue;
                };

                let Note::Orchard {
                    note,
                    pool: orchard::ValuePool::Ironwood,
                } = received.note()
                else {
                    return Err(INVALID.into());
                };
                let derived = id.derive(base).map_err(|_| INVALID)?;
                let recipient = derived
                    .address_at(0u32, Scope::External)
                    .to_raw_address_bytes();
                if note.recipient().to_raw_address_bytes() != recipient
                    || received.spending_key_scope() != zip32::Scope::External
                {
                    return Err(INVALID.into());
                }
                if selected
                    .insert(
                        note.nullifier(&derived).to_bytes(),
                        (encode(id)?, recipient),
                    )
                    .is_some()
                {
                    return Err(INVALID.into());
                }
            }
        }
    }
    let mut locations = Vec::new();
    let original = Verifier::new(original)
        .with_ironwood::<String, _>(|bundle| {
            for (index, action) in bundle.actions().iter().enumerate() {
                let spend = action.spend();
                if let Some((tag, recipient)) = selected.remove(&spend.nullifier().to_bytes()) {
                    if spend.value().is_none_or(|v| v.inner() == 0)
                        || spend.dummy_sk().is_some()
                        || spend.recipient().map(|r| r.to_raw_address_bytes()) != Some(recipient)
                    {
                        return Err(pczt::roles::verifier::OrchardError::Custom(INVALID.into()));
                    }
                    locations.push((index, tag));
                }
            }
            Ok(())
        })
        .map_err(|_| INVALID)?
        .finish();
    // Each caller supplies the proposal for this exact PCZT (including TEX steps).
    if !selected.is_empty() {
        return Err(INVALID.into());
    }
    Ok(Updater::new(original)
        .update_ironwood_with(|mut bundle| {
            for (index, tag) in locations {
                bundle.update_action_with(index, |mut action| {
                    action.set_spend_proprietary(key().into(), tag.to_vec());
                    Ok(())
                })?;
            }
            Ok(())
        })
        .map_err(|_| INVALID)?
        .finish())
}

/// Retains the verified native account and selected-note registry.
/// Other signer families continue through their existing SDK paths unchanged.
pub(crate) fn decorate_native<FeeRule>(
    original: Pczt,
    proposal: &Proposal<FeeRule, ReceivedNoteId>,
    db: &crate::wallet::db::WalletDatabase,
    path: &str,
    network: crate::wallet::network::WalletNetwork,
    account_id: zcash_client_sqlite::AccountUuid,
) -> Result<Pczt, String> {
    use zcash_client_backend::data_api::{Account as _, WalletRead};
    let account = db
        .get_account(account_id)
        .map_err(|_| INVALID)?
        .ok_or(INVALID)?;
    if crate::wallet::keys::hardware_signer_kind(account.source())
        != Some(crate::wallet::keys::HardwareSignerKind::Vault)
    {
        return Ok(original);
    }
    crate::wallet::keys::get_verified_vault_signing_account(
        path,
        network,
        &account_id.expose_uuid().to_string(),
    )?
    .ok_or(INVALID)?;
    let base = account.ufvk().and_then(|u| u.orchard()).ok_or(INVALID)?;
    decorate(original, proposal, base)
}

/// Validate the reserved per-spend metadata. Non-protocol fields are non-authority.
pub(crate) fn validate_compact(pczt: &Pczt) -> Result<(), String> {
    let reserved = vizor_vault_protocol::reserved_pczt_prefix();
    let expected = key();
    for action in pczt.ironwood().actions() {
        if action
            .output()
            .proprietary()
            .keys()
            .any(|key| key.starts_with(reserved))
        {
            return Err(INVALID.into());
        }
        for (key, value) in action.spend().proprietary() {
            if key.starts_with(reserved) {
                if key.as_str() != expected {
                    return Err(INVALID.into());
                }
                decode(value)?;
            }
        }
    }
    Verifier::new(pczt.clone())
        .with_ironwood::<String, _>(|bundle| {
            for (index, action) in bundle.actions().iter().enumerate() {
                if pczt.ironwood().actions()[index]
                    .spend()
                    .proprietary()
                    .contains_key(expected)
                    && (action.spend().dummy_sk().is_some()
                        || action.spend().value().is_none_or(|v| v.inner() == 0))
                {
                    return Err(pczt::roles::verifier::OrchardError::Custom(INVALID.into()));
                }
            }
            Ok(())
        })
        .map_err(|_| INVALID)?;
    Ok(())
}

pub(crate) fn encode(id: KeyId) -> Result<[u8; 9], String> {
    let purpose = match id.purpose() {
        Purpose::Refund => 0,
        Purpose::Receive => 1,
        _ => return Err(INVALID.into()),
    };
    let mut value = [0; 9];
    value[0] = purpose;
    value[1..].copy_from_slice(&id.index().to_le_bytes());
    Ok(value)
}

#[cfg(test)]
mod tests {
    use super::*;
    use pczt::roles::updater::Updater;
    #[test]
    fn descriptor_exact_closed_schema_and_full_u64() {
        for purpose in [Purpose::Refund, Purpose::Receive] {
            for index in [0, 1, u64::MAX] {
                let id = KeyId::new(purpose, index);
                let bytes = encode(id).unwrap();
                assert_eq!(bytes.len(), 9);
                assert_eq!(bytes[0], if purpose == Purpose::Refund { 0 } else { 1 });
                assert_eq!(&bytes[1..], &index.to_le_bytes());
                assert_eq!(decode(&bytes).unwrap(), id);
                assert!(decode(&bytes[..8]).is_err());
                let mut extra = bytes.to_vec();
                extra.push(0);
                assert!(decode(&extra).is_err());
                let mut legacy = vec![1];
                legacy.extend_from_slice(&bytes);
                assert!(decode(&legacy).is_err());
                for (offset, value) in [(0, 2), (0, 255)] {
                    let mut bad = bytes;
                    bad[offset] = value;
                    assert!(decode(&bad).is_err());
                }
            }
        }
    }
    #[test]
    fn compact_allowlist_keeps_real_spend_descriptor_and_rejects_other_locations_and_schema() {
        let original = Pczt::parse(include_bytes!("../vault/fixtures/signing-round-v1/mainnet/base-ordinary-ironwood/members/000-signer.pczt")).unwrap();
        validate_compact(&original).unwrap();
        let mut real = None;
        let mut dummy = None;
        Verifier::new(original.clone())
            .with_ironwood::<String, _>(|bundle| {
                for (index, action) in bundle.actions().iter().enumerate() {
                    if action.spend().value().is_some_and(|v| v.inner() > 0) {
                        real = Some(index);
                    } else {
                        dummy = Some(index);
                    }
                }
                Ok(())
            })
            .unwrap();
        let real = real.unwrap();
        let tag = encode(KeyId::new(Purpose::Receive, 1)).unwrap().to_vec();
        let insert = |index, key: &str, value: Vec<u8>, output| {
            Updater::new(original.clone())
                .update_ironwood_with(|mut bundle| {
                    bundle.update_action_with(index, |mut action| {
                        if output {
                            action.set_output_proprietary(key.into(), value);
                        } else {
                            action.set_spend_proprietary(key.into(), value);
                        }
                        Ok(())
                    })
                })
                .unwrap()
                .finish()
        };
        let tagged = insert(real, key(), tag.clone(), false);
        validate_compact(&tagged).unwrap();
        let roundtrip = Pczt::parse(&tagged.serialize().unwrap()).unwrap();
        assert_eq!(
            roundtrip.ironwood().actions()[real]
                .spend()
                .proprietary()
                .get(key()),
            Some(&tag)
        );
        validate_compact(&insert(real, "unknown:key", tag.clone(), false)).unwrap();
        let unknown_reserved = format!("{}unknown", vizor_vault_protocol::reserved_pczt_prefix());
        assert!(validate_compact(&insert(real, &unknown_reserved, tag.clone(), false)).is_err());
        assert!(validate_compact(&insert(real, key(), tag.clone(), true)).is_err());
        assert!(validate_compact(&insert(dummy.unwrap(), key(), tag.clone(), false)).is_err());
        for bad in [
            vec![],
            tag[..8].to_vec(),
            [tag.clone(), vec![0]].concat(),
            vec![2; 9],
        ] {
            assert!(validate_compact(&insert(real, key(), bad, false)).is_err());
        }
    }
}
