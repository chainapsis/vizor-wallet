//! Compare an approved Ledger export with a stored account without losing keys.

use zcash_address::unified::{Container, Encoding, Fvk, Ufvk};
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_protocol::consensus::NetworkType;

/// Zcash Test emits Testnet UFVKs even when the wallet runs Regtest.
/// Both use coin type 1. Preserve the original ZIP 316 container and change
/// only its network encoding, never the stored account or a mainnet export.
pub(crate) fn wallet_export(
    network: crate::wallet::network::WalletNetwork,
    encoded: String,
) -> Result<String, String> {
    use crate::wallet::network::WalletNetwork;
    if network != WalletNetwork::Regtest {
        return Ok(encoded);
    }
    let invalid = || "Invalid Ledger testnet viewing key".to_owned();
    let (source, revision, key) = Ufvk::decode(&encoded).map_err(|_| invalid())?;
    if source != NetworkType::Test || revision != zcash_address::unified::Revision::R0 {
        return Err(invalid());
    }
    UnifiedFullViewingKey::parse(&key).map_err(|_| invalid())?;
    Ok(key.encode(&NetworkType::Regtest))
}

/// Ledger exports Orchard and transparent keys. A stored account can additionally
/// hold Sapling material that the device cannot export. Permit only that omission;
/// every other item (including unknown items) must match in full. Both keys must
/// be encoded for `network`.
pub(crate) fn viewing_keys_match(
    expected: &str,
    exported: &str,
    network: NetworkType,
) -> Result<bool, String> {
    let decode = |encoded: &str| {
        // Decoder errors can contain key bytes. Return no key material to callers.
        let invalid = || "Invalid Ledger account viewing key".to_owned();
        let (encoded_for, revision, key) = Ufvk::decode(encoded).map_err(|_| invalid())?;
        if encoded_for != network || revision != zcash_address::unified::Revision::R0 {
            return Err(invalid());
        }
        UnifiedFullViewingKey::parse(&key).map_err(|_| invalid())?;
        Ok(key.items())
    };
    let mut expected = decode(expected)?;
    let exported = decode(exported)?;
    for items in [&expected, &exported] {
        if !items.iter().any(|item| matches!(item, Fvk::Orchard(_)))
            || !items.iter().any(|item| matches!(item, Fvk::P2pkh(_)))
        {
            return Ok(false);
        }
    }
    if !exported.iter().any(|item| matches!(item, Fvk::Sapling(_))) {
        expected.retain(|item| !matches!(item, Fvk::Sapling(_)));
    }
    Ok(expected == exported)
}

#[cfg(test)]
mod tests {
    use super::*;
    use zcash_keys::keys::UnifiedSpendingKey;
    use zcash_protocol::consensus::MAIN_NETWORK;

    fn full(seed: u8, index: u32) -> Vec<Fvk> {
        let key = UnifiedSpendingKey::from_seed(
            &MAIN_NETWORK,
            &[seed; 32],
            zip32::AccountId::try_from(index).unwrap(),
        )
        .unwrap()
        .to_unified_full_viewing_key()
        .encode(&MAIN_NETWORK)
        .unwrap();
        Ufvk::decode(&key).unwrap().2.items()
    }

    fn ledger(items: &[Fvk]) -> Vec<Fvk> {
        items
            .iter()
            .filter(|item| !matches!(item, Fvk::Sapling(_)))
            .cloned()
            .collect()
    }

    fn encode(items: Vec<Fvk>) -> String {
        crate::wallet::keys::test_legacy_ufvk(items)
            .unwrap()
            .encode(&NetworkType::Main)
    }

    /// Compares on mainnet, which every other case here encodes for.
    fn viewing_keys_match(expected: &str, exported: &str) -> Result<bool, String> {
        super::viewing_keys_match(expected, exported, NetworkType::Main)
    }

    #[test]
    fn regtest_import_preserves_testnet_ledger_items_and_rejects_mainnet() {
        use crate::wallet::network::WalletNetwork;
        let key = crate::wallet::keys::test_legacy_ufvk(ledger(&full(1, 0))).unwrap();
        let wire = key.encode(&NetworkType::Test);
        assert!(UnifiedFullViewingKey::decode(&WalletNetwork::Regtest, &wire).is_err());
        let local = wallet_export(WalletNetwork::Regtest, wire.clone()).unwrap();
        assert_eq!(local, key.encode(&NetworkType::Regtest));
        assert!(UnifiedFullViewingKey::decode(&WalletNetwork::Regtest, &local).is_ok());
        assert_eq!(
            wallet_export(WalletNetwork::Test, wire.clone()).unwrap(),
            wire
        );
        assert!(wallet_export(WalletNetwork::Regtest, key.encode(&NetworkType::Main)).is_err());
        assert!(wallet_export(WalletNetwork::Regtest, "invalid".into()).is_err());
    }

    #[test]
    fn stored_sapling_is_optional_only_in_the_device_export() {
        let stored = full(1, 0);
        let device = ledger(&stored);
        for (expected, exported) in [
            (stored.clone(), stored.clone()),
            (device.clone(), device.clone()),
            (stored.clone(), device.clone()),
        ] {
            assert!(viewing_keys_match(&encode(expected), &encode(exported)).unwrap());
        }
        assert!(!viewing_keys_match(&encode(device), &encode(stored)).unwrap());
    }

    #[test]
    fn another_seed_or_account_is_rejected() {
        let stored = encode(full(1, 0));
        for other in [full(2, 0), full(1, 1)] {
            assert!(!viewing_keys_match(&stored, &encode(ledger(&other))).unwrap());
        }
    }

    #[test]
    fn each_required_component_must_match_independently() {
        let stored = full(1, 0);
        let other = ledger(&full(2, 0));
        for replace_orchard in [true, false] {
            let mut device = ledger(&stored);
            for item in &mut device {
                if matches!(item, Fvk::Orchard(_)) && replace_orchard
                    || matches!(item, Fvk::P2pkh(_)) && !replace_orchard
                {
                    *item = other
                        .iter()
                        .find(|candidate| {
                            std::mem::discriminant(*candidate) == std::mem::discriminant(item)
                        })
                        .unwrap()
                        .clone();
                }
            }
            assert!(!viewing_keys_match(&encode(stored.clone()), &encode(device)).unwrap());
        }
    }

    #[test]
    fn missing_required_components_never_match_even_identical_keys() {
        let full = full(1, 0);
        for items in [
            full.iter()
                .filter(|i| !matches!(i, Fvk::P2pkh(_)))
                .cloned()
                .collect(),
            full.iter()
                .filter(|i| !matches!(i, Fvk::Orchard(_)))
                .cloned()
                .collect(),
        ] {
            let incomplete = encode(items);
            assert!(!viewing_keys_match(&incomplete, &incomplete).unwrap());
        }
    }

    #[test]
    fn sapling_must_match_when_both_keys_include_it() {
        let stored = full(1, 0);
        let mut device = ledger(&stored);
        device.extend(
            full(2, 0)
                .into_iter()
                .filter(|i| matches!(i, Fvk::Sapling(_))),
        );
        assert!(!viewing_keys_match(&encode(stored), &encode(device)).unwrap());
    }

    #[test]
    fn unknown_components_are_preserved_and_compared() {
        let mut stored = full(1, 0);
        stored.push(Fvk::Unknown {
            typecode: 0xff,
            data: vec![42; 32],
        });
        let device = ledger(&stored);
        assert!(viewing_keys_match(&encode(stored.clone()), &encode(device.clone())).unwrap());
        let mut changed = device.clone();
        changed.retain(|i| !matches!(i, Fvk::Unknown { .. }));
        assert!(!viewing_keys_match(&encode(stored.clone()), &encode(changed.clone())).unwrap());
        assert!(!viewing_keys_match(&encode(changed), &encode(device.clone())).unwrap());
        *stored.last_mut().unwrap() = Fvk::Unknown {
            typecode: 0xff,
            data: vec![43; 32],
        };
        assert!(!viewing_keys_match(&encode(stored), &encode(device)).unwrap());
    }

    #[test]
    fn keys_match_only_on_the_network_they_are_encoded_for() {
        let items = ledger(&full(1, 0));
        let testnet = crate::wallet::keys::test_legacy_ufvk(items.clone())
            .unwrap()
            .encode(&NetworkType::Test);
        assert!(super::viewing_keys_match(&testnet, &testnet, NetworkType::Test).unwrap());
        assert!(super::viewing_keys_match(&encode(items), &testnet, NetworkType::Test).is_err());
    }

    #[test]
    fn malformed_wrong_network_and_invalid_key_material_fail_without_key_disclosure() {
        let items = ledger(&full(1, 0));
        let valid = encode(items.clone());
        let testnet = crate::wallet::keys::test_legacy_ufvk(items.clone())
            .unwrap()
            .encode(&NetworkType::Test);
        let mut corrupt = items.clone();
        for item in &mut corrupt {
            if matches!(item, Fvk::P2pkh(_)) {
                *item = Fvk::P2pkh([0; 65]);
            }
        }
        let mut invalid_orchard = items;
        for item in &mut invalid_orchard {
            if matches!(item, Fvk::Orchard(_)) {
                *item = Fvk::Orchard([0xff; 96]);
            }
        }
        let mut bad_checksum = valid.clone();
        bad_checksum.pop();
        bad_checksum.push(if valid.ends_with('q') { 'p' } else { 'q' });
        for invalid in [
            String::new(),
            "uview-broken".into(),
            testnet,
            encode(corrupt),
            encode(invalid_orchard),
            bad_checksum,
        ] {
            for (a, b) in [(&valid, &invalid), (&invalid, &valid), (&invalid, &invalid)] {
                assert_eq!(
                    viewing_keys_match(a, b).unwrap_err(),
                    "Invalid Ledger account viewing key"
                );
            }
        }
    }
}
