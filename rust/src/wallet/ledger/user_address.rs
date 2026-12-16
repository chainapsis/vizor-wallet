//! ZIP 374 user-address checks and app-zcash's display-only output extension.
//!
//! Wire contract: LedgerHQ/app-zcash `c2d4ac3`, docs/PCZT_APDU.md.

use std::convert::Infallible;

use zcash_address::{
    unified::{self, Container, Encoding, Receiver, Revision, Uitem},
    ConversionError, TryFromAddress, ZcashAddress,
};
use zcash_protocol::consensus::NetworkType;
use zeroize::Zeroizing;

#[derive(Clone)]
pub(super) struct UserAddress(Zeroizing<Vec<u8>>);

impl std::fmt::Debug for UserAddress {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("UserAddress([redacted])")
    }
}

impl UserAddress {
    pub(super) fn encoded_len(&self) -> usize {
        2 + self.0.len()
    }

    pub(super) fn append_to(&self, packet: &mut Vec<u8>) {
        packet.push(0x02);
        // Construction admits only the firmware's known receiver combinations (<= 88 bytes).
        packet.push(u8::try_from(self.0.len()).expect("bounded user address receivers"));
        packet.extend_from_slice(&self.0);
    }
}

enum AddressKind {
    Unified(unified::Address),
    Transparent(Receiver),
}

impl TryFromAddress for AddressKind {
    type Error = Infallible;

    fn try_from_unified(
        _: NetworkType,
        address: unified::Address,
    ) -> Result<Self, ConversionError<Self::Error>> {
        Ok(Self::Unified(address))
    }

    fn try_from_transparent_p2pkh(
        _: NetworkType,
        hash: [u8; 20],
    ) -> Result<Self, ConversionError<Self::Error>> {
        Ok(Self::Transparent(Receiver::P2pkh(hash)))
    }

    fn try_from_transparent_p2sh(
        _: NetworkType,
        hash: [u8; 20],
    ) -> Result<Self, ConversionError<Self::Error>> {
        Ok(Self::Transparent(Receiver::P2sh(hash)))
    }

    fn try_from_tex(_: NetworkType, hash: [u8; 20]) -> Result<Self, ConversionError<Self::Error>> {
        // TEX pays this P2PKH hash, but cannot be reproduced by a UA extension.
        Ok(Self::Transparent(Receiver::P2pkh(hash)))
    }
}

/// Validate every supplied address, even for an app that cannot display the extension.
/// A valid address that the firmware cannot reproduce retains its existing display.
pub(super) fn checked_user_address(
    original: Option<&String>,
    paid: Receiver,
    coin_type: u32,
) -> Result<Option<UserAddress>, String> {
    let Some(original) = original else {
        return Ok(None);
    };
    let network = match coin_type {
        // Regtest shares coin type 1 with Testnet but encodes addresses differently.
        1 if ZcashAddress::try_from_encoded(original).is_ok_and(|a| {
            a.convert_if_network::<AddressKind>(NetworkType::Regtest)
                .is_ok()
        }) =>
        {
            NetworkType::Regtest
        }
        _ => network_for_coin_type(coin_type)?,
    };
    checked_user_address_for_network(original, paid, network)
}

pub(super) fn network_for_coin_type(coin_type: u32) -> Result<NetworkType, String> {
    match coin_type {
        133 => Ok(NetworkType::Main),
        1 => Ok(NetworkType::Test),
        _ => Err("ledger_user_address: Ledger user address has an unsupported network".into()),
    }
}

pub(super) fn checked_user_address_for_network(
    original: &str,
    paid: Receiver,
    network: NetworkType,
) -> Result<Option<UserAddress>, String> {
    let address = ZcashAddress::try_from_encoded(original)
        .map_err(|_| "ledger_user_address: Ledger user address is invalid".to_string())?
        .convert_if_network::<AddressKind>(network)
        .map_err(|_| {
            "ledger_user_address: Ledger user address has the wrong network or address type"
                .to_string()
        })?;
    let ua = match address {
        AddressKind::Transparent(receiver) if receiver == paid => return Ok(None),
        AddressKind::Transparent(_) => {
            return Err(
                "ledger_user_address: Ledger user address does not contain the paid receiver"
                    .into(),
            )
        }
        AddressKind::Unified(ua) => ua,
    };
    if !ua.items().contains(&paid) {
        return Err(
            "ledger_user_address: Ledger user address does not contain the paid receiver".into(),
        );
    }
    let mut receivers = ua.items();
    // The Ledger extension can only reconstruct R0 addresses with known receivers.
    if ua.revision() != Revision::R0 {
        return Ok(None);
    }
    if receivers.iter().any(|r| {
        !matches!(
            r,
            Receiver::P2pkh(_) | Receiver::P2sh(_) | Receiver::Sapling(_) | Receiver::Orchard(_)
        )
    }) {
        return Ok(None);
    }
    // Check the exact reconstruction, including metadata, before claiming to display this UA.
    let rebuilt = unified::Address::try_from_items(
        Revision::R0,
        receivers.iter().cloned().map(Uitem::Data).collect(),
    )
    .map_err(|_| "ledger_user_address: Ledger user address cannot be reconstructed".to_string())?;
    if rebuilt.encode(&network) != original {
        return Ok(None);
    }
    receivers.retain(|r| *r != paid);
    receivers.sort_by_key(|r| match r {
        Receiver::P2pkh(_) => 0,
        Receiver::P2sh(_) => 1,
        Receiver::Sapling(_) => 2,
        Receiver::Orchard(_) => 3,
        _ => unreachable!("known receivers checked above"),
    });
    let mut bytes = Zeroizing::new(Vec::with_capacity(88));
    for receiver in receivers {
        match receiver {
            Receiver::P2pkh(data) => {
                bytes.push(0);
                bytes.extend_from_slice(&data);
            }
            Receiver::P2sh(data) => {
                bytes.push(1);
                bytes.extend_from_slice(&data);
            }
            Receiver::Sapling(data) => {
                bytes.push(2);
                bytes.extend_from_slice(&data);
            }
            Receiver::Orchard(data) => {
                bytes.push(3);
                bytes.extend_from_slice(&data);
            }
            _ => unreachable!("known receivers checked above"),
        }
    }
    Ok(Some(UserAddress(bytes)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use zcash_address::ToAddress;

    fn encoded(receivers: Vec<Receiver>, network: NetworkType) -> String {
        unified::Address::try_from_items(
            Revision::R0,
            receivers.into_iter().map(Uitem::Data).collect(),
        )
        .unwrap()
        .encode(&network)
    }

    fn extension(original: &String, paid: Receiver) -> Vec<u8> {
        let address = checked_user_address(Some(original), paid, 133)
            .unwrap()
            .unwrap();
        let mut bytes = Vec::new();
        address.append_to(&mut bytes);
        bytes
    }

    #[test]
    fn orchard_only_address_has_a_present_but_empty_extension() {
        let paid = Receiver::Orchard([7; 43]);
        let original = encoded(vec![paid.clone()], NetworkType::Main);
        assert_eq!(extension(&original, paid), [2, 0]);
    }

    #[test]
    fn known_receivers_are_sorted_and_the_paid_one_is_not_transmitted() {
        let paid = Receiver::Orchard([7; 43]);
        let original = encoded(
            vec![
                paid.clone(),
                Receiver::Sapling([8; 43]),
                Receiver::P2pkh([9; 20]),
            ],
            NetworkType::Main,
        );
        let mut expected = vec![2, 65, 0];
        expected.extend_from_slice(&[9; 20]);
        expected.push(2);
        expected.extend_from_slice(&[8; 43]);
        assert_eq!(extension(&original, paid), expected);
        // The same UA, paying its transparent receiver, carries only the shielded receivers.
        let bytes = extension(&original, Receiver::P2pkh([9; 20]));
        assert_eq!(&bytes[..3], &[2, 88, 2]);
        assert_eq!(bytes.len(), 90);
        assert_eq!(&bytes[46..], &[vec![3], vec![7; 43]].concat());
    }

    #[test]
    fn invalid_network_and_receiver_are_refused_without_echoing_addresses() {
        let paid = Receiver::Orchard([7; 43]);
        for original in [
            "not-an-address-private-marker".into(),
            encoded(vec![paid.clone()], NetworkType::Test),
            encoded(vec![Receiver::Orchard([8; 43])], NetworkType::Main),
        ] {
            let error = checked_user_address(Some(&original), paid.clone(), 133).unwrap_err();
            assert!(!error.contains(&original));
        }
    }

    #[test]
    fn revision_two_keeps_the_existing_display_and_checks_the_paid_receiver() {
        let paid = Receiver::Orchard([7; 43]);
        let original =
            unified::Address::try_from_items(Revision::R2, vec![Uitem::Data(paid.clone())])
                .unwrap()
                .encode(&NetworkType::Main);
        assert!(checked_user_address(Some(&original), paid, 133)
            .unwrap()
            .is_none());
        assert!(checked_user_address(Some(&original), Receiver::Orchard([8; 43]), 133).is_err());
    }

    #[test]
    fn unknown_items_keep_the_existing_display_instead_of_changing_the_ua() {
        let paid = Receiver::Orchard([7; 43]);
        let original = encoded(
            vec![
                paid.clone(),
                Receiver::Unknown {
                    typecode: 0xffff,
                    data: vec![1, 2, 3],
                },
            ],
            NetworkType::Main,
        );
        assert!(checked_user_address(Some(&original), paid, 133)
            .unwrap()
            .is_none());
    }

    #[test]
    fn legacy_transparent_and_tex_addresses_are_checked_but_not_extended() {
        let paid = Receiver::P2pkh([9; 20]);
        for original in [
            ZcashAddress::from_transparent_p2pkh(NetworkType::Main, [9; 20]).encode(),
            ZcashAddress::from_tex(NetworkType::Main, [9; 20]).encode(),
        ] {
            assert!(checked_user_address(Some(&original), paid.clone(), 133)
                .unwrap()
                .is_none());
            assert!(checked_user_address(Some(&original), Receiver::P2pkh([8; 20]), 133).is_err());
        }
    }

    #[test]
    fn debug_redacts_receivers() {
        let paid = Receiver::Orchard([7; 43]);
        let original = encoded(vec![paid.clone()], NetworkType::Main);
        let address = checked_user_address(Some(&original), paid, 133)
            .unwrap()
            .unwrap();
        assert_eq!(format!("{address:?}"), "UserAddress([redacted])");
    }
}
