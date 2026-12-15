//! Byte-driven replay entrypoints for coverage-guided fuzzing (`qa/fuzz/bonsai/`)
//! of Vizor's Bonsai layer: receiver routing (`bonsai::is_receiver`) and
//! hardware-device PCZT v3 omission gates (`keystone` / `ledger` / `sync::pczt`).
//!
//! Both targets combine raw-byte no-panic probing with structure-aware encoding
//! so fuzz inputs penetrate Bech32m/F4Jumble checksums and postcard PCZT v3
//! framing to exercise Vizor's post-parse invariants.
//!
//! Gated strictly behind `#[cfg(feature = "bonsai-fuzz")]` so production builds
//! contain zero fuzz harness code.

use std::collections::BTreeMap;
use transparent::pq::{single_key, ParameterSet};
use zcash_address::{
    unified::{self, pq_lookup, Encoding, PqReceiver, PqScheme as AddrPqScheme},
    ZcashAddress,
};
use zcash_client_backend::pq_transparent::payment::Destination;
use zcash_keys::address::{Address, UnifiedAddress};
use zcash_primitives::transaction::{builder::PcztParts, pq::pczt as pq_pczt, TxVersion};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkType},
    value::Zatoshis,
};
use zip32::AccountId;

use super::is_receiver;
use crate::wallet::{
    keystone, ledger,
    network::{
        configure_bonsai, configure_regtest_nu6_3_activation_height,
        configure_regtest_nu7_activation_height, WalletNetwork,
    },
    sync::pczt as sync_pczt,
};

fn ensure_fuzz_activations() {
    let _ = configure_regtest_nu6_3_activation_height(2);
    let _ = configure_regtest_nu7_activation_height(2);
    let _ = configure_bonsai(2, 5);
}

fn check_address_candidate(s: &str, net: NetworkType, wnet: WalletNetwork) {
    let _ = unified::Address::decode(s);
    let _ = ZcashAddress::try_from_encoded(s);
    let decoded_keys = Address::decode(&wnet, s);

    if let Ok(parsed) = pq_lookup::parse(s, net) {
        let canon = parsed.canonical();
        let re_lower = pq_lookup::parse(canon, net).expect("canonical form must re-parse");
        let re_upper =
            pq_lookup::parse(&canon.to_uppercase(), net).expect("uppercase canonical must parse");
        assert_eq!(parsed.commitment(), re_lower.commitment());
        assert_eq!(parsed.commitment(), re_upper.commitment());
        assert_eq!(re_lower.canonical(), re_upper.canonical());
    }

    // Vizor's `is_receiver` must NEVER return true for an address with Orchard or Sapling
    if is_receiver(s, wnet) {
        let Some(Address::Unified(ua)) = decoded_keys else {
            panic!("is_receiver returned true for non-unified address");
        };
        assert!(!ua.has_orchard(), "is_receiver must defer to Orchard when present");
        assert!(!ua.has_sapling(), "is_receiver must never match Sapling");
        assert!(ua.pq_transparent().is_some());
    }

    if let Ok(Some(Destination::PqTransparent(r))) =
        Destination::from_payment_address(&WalletNetwork::Regtest, BlockHeight::from_u32(20), s)
    {
        if let Some(Address::Unified(ua)) = Address::decode(&WalletNetwork::Regtest, s) {
            let (scheme, comm) = ua
                .pq_transparent()
                .expect("PqTransparent destination must have 0x04");
            assert_eq!(r.scheme(), scheme);
            assert_eq!(r.commitment(), comm);
            if r.scheme() == AddrPqScheme::Bonsai {
                assert!(r.address().starts_with("turegtest1"));
            }
        }
    }
}

/// Fuzz replay target 1: Vizor receiver routing (`bonsai::is_receiver`),
/// `pq_lookup` canonicalization, and `Destination` classification.
pub fn replay_pq_address_and_uivk(data: &[u8]) {
    ensure_fuzz_activations();
    if data.is_empty() {
        return;
    }
    let (net, wnet) = match data[0] % 3 {
        0 => (NetworkType::Main, WalletNetwork::Main),
        1 => (NetworkType::Test, WalletNetwork::Test),
        _ => (NetworkType::Regtest, WalletNetwork::Regtest),
    };

    let raw_s = String::from_utf8_lossy(&data[1..]);
    check_address_candidate(&raw_s, net, wnet);

    if data.len() >= 36 {
        let scheme = match (data[1] % 4, data[2]) {
            (0, b) if b != 1 => AddrPqScheme::Unknown(b),
            _ => AddrPqScheme::Bonsai,
        };
        let commitment: [u8; 32] = data[3..35].try_into().unwrap();
        let flags = data[35];

        let solo_str = if scheme == AddrPqScheme::Bonsai && (flags & 2 != 0) {
            pq_lookup::encode(net, PqReceiver::new(scheme, commitment))
        } else {
            UnifiedAddress::from_pq_transparent_receiver(scheme, commitment, None, None)
                .to_zcash_address(net)
                .to_string()
        };
        let candidate = if flags & 1 != 0 && scheme == AddrPqScheme::Bonsai {
            solo_str.to_uppercase()
        } else {
            solo_str.clone()
        };
        check_address_candidate(&candidate, net, wnet);

        if let Some(Address::Unified(ua)) = Address::decode(&wnet, &solo_str) {
            assert_eq!(ua.pq_transparent(), Some((scheme, &commitment)));
            if net == NetworkType::Regtest && scheme == AddrPqScheme::Bonsai {
                assert!(is_receiver(&solo_str, WalletNetwork::Regtest));
            }
        } else {
            panic!("freshly encoded R2 PQ UnifiedAddress must decode");
        }

        if flags & 4 != 0 {
            let usk = zcash_keys::keys::UnifiedSpendingKey::from_seed(
                &WalletNetwork::Regtest,
                &[0x42u8; 32],
                AccountId::ZERO,
            )
            .unwrap();
            let orchard_addr = orchard::keys::FullViewingKey::from(usk.orchard())
                .address_at(u32::from(data[2]), orchard::keys::Scope::External);
            let with_orchard = UnifiedAddress::from_receivers(
                Some(orchard_addr),
                None,
                None,
                None,
                None,
            )
            .unwrap()
            .with_pq_transparent_receiver(scheme, commitment)
            .unwrap()
            .to_zcash_address(net)
            .to_string();
            assert!(!is_receiver(&with_orchard, wnet));
            check_address_candidate(&with_orchard, net, wnet);
        }
    }
}

fn check_pczt_v3_candidate(
    candidate: &[u8],
    target: BlockHeight,
    must_parse: bool,
    expected_fee: Option<u64>,
) {
    if candidate.starts_with(b"PCZT\x03\x00\x00\x00") {
        assert!(keystone::ensure_supported_pczt(candidate).is_err());
        assert!(keystone::encode_pczt_to_ur(candidate).is_err());
        assert!(sync_pczt::prepare_pczt_for_keystone_batch(candidate).is_err());
        assert!(ledger::finalize_pczt_signing(candidate, &[]).is_err());
    }

    match ::pczt::v3::Pczt::parse(candidate, &WalletNetwork::Regtest, target) {
        Ok(pczt) => {
            let reserialized = pczt.serialize();
            let reparsed = ::pczt::v3::Pczt::parse(&reserialized, &WalletNetwork::Regtest, target)
                .expect("parsed PCZT v3 must round-trip serialize/parse");
            let fee = reparsed.fee().expect("validated PCZT v3 must compute fee");
            if let Some(exp) = expected_fee {
                assert_eq!(fee.into_u64(), exp);
            }
            let _ = reparsed.ironwood_outputs();
            let combined = pczt
                .combine(reparsed)
                .expect("self-combining an identical parsed PCZT v3 must succeed");
            assert_eq!(combined.serialize(), reserialized);
        }
        Err(e) if must_parse => panic!("structured valid PCZT v3 failed to parse: {e:?}"),
        Err(_) => {}
    }
}

/// Fuzz replay target 2: Vizor Keystone/Ledger PCZT v3 hardware refusal gates
/// plus structure-aware PCZT v3 parse/fee/self-combine round-trips.
pub fn replay_pczt_v3_and_signing_checks(data: &[u8]) {
    ensure_fuzz_activations();
    let target = BlockHeight::from_u32(21);

    check_pczt_v3_candidate(data, target, false, None);
    let mut v3_prefixed = Vec::with_capacity(8 + data.len());
    v3_prefixed.extend_from_slice(b"PCZT\x03\x00\x00\x00");
    v3_prefixed.extend_from_slice(data);
    check_pczt_v3_candidate(&v3_prefixed, target, false, None);

    if data.len() >= 56 {
        let pk_40: [u8; 40] = data[0..40].try_into().unwrap();
        let body = single_key::body(ParameterSet::Bonsai, &pk_40).unwrap();
        let in_comm = single_key::commitment(ParameterSet::Bonsai, &pk_40).unwrap();
        let txid: [u8; 32] = {
            let mut t = [0u8; 32];
            t[..8].copy_from_slice(&data[40..48]);
            t[0] |= 1;
            t
        };
        let coin_val = 200_000u64 + (u64::from(u16::from_le_bytes([data[48], data[49]])) * 100);
        let send_val = 10_000u64 + (u64::from(data[50]) * 500);
        let has_change = data[51] & 1 != 0;
        let change_val = if has_change {
            (coin_val - send_val).saturating_sub(15_000)
        } else {
            0
        };
        let out_comm = [data[52]; 32];
        let mut pq_outputs = vec![pq_pczt::Output::parse(
            send_val,
            0,
            1,
            out_comm,
            None,
            BTreeMap::new(),
            None,
            BTreeMap::new(),
        )
        .unwrap()];
        if has_change && change_val > 0 {
            pq_outputs.push(
                pq_pczt::Output::parse(
                    change_val,
                    0,
                    1,
                    in_comm,
                    None,
                    BTreeMap::new(),
                    None,
                    BTreeMap::new(),
                )
                .unwrap(),
            );
        }
        let expected_fee = coin_val - (send_val + if has_change { change_val } else { 0 });

        let pq_input = pq_pczt::Input::parse(
            txid,
            u32::from(data[53] % 4),
            None,
            None,
            None,
            None,
            coin_val,
            0,
            1,
            in_comm,
            Some(body.0),
            BTreeMap::new(),
            BTreeMap::new(),
            BTreeMap::new(),
        )
        .unwrap();
        let pq_bundle = pq_pczt::Bundle::parse(vec![pq_input], pq_outputs).unwrap();
        let parts = PcztParts {
            params: WalletNetwork::Regtest,
            version: TxVersion::V7,
            consensus_branch_id: BranchId::Nu8,
            lock_time: 0,
            expiry_height: BlockHeight::from_u32(40),
            fee: Zatoshis::from_u64(expected_fee).unwrap(),
            zip233_amount: Zatoshis::ZERO,
            transparent: None,
            sapling: None,
            orchard: None,
            ironwood: None,
            pq_transparent: Some(pq_bundle),
        };
        let valid_bytes = ::pczt::v3::Pczt::from_parts(parts, target)
            .expect("structured valid PCZT v3 must build")
            .serialize();

        check_pczt_v3_candidate(&valid_bytes, target, true, Some(expected_fee));

        if valid_bytes.len() > 8 {
            let mut mutated = valid_bytes;
            let pos = 8 + (usize::from(data[54]) % (mutated.len() - 8));
            mutated[pos] ^= data[55].max(1);
            check_pczt_v3_candidate(&mutated, target, false, None);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fuzz_targets_execute_structure_aware_paths_without_panic() {
        for flags in [0u8, 1, 2, 3, 4, 7] {
            let mut data = vec![2u8, 1, 0x7f];
            data.extend_from_slice(&[0xAB; 32]);
            data.push(flags);
            replay_pq_address_and_uivk(&data);
        }
        let mut unk_data = vec![2u8, 0, 0x7f];
        unk_data.extend_from_slice(&[0xCD; 32]);
        unk_data.push(4);
        replay_pq_address_and_uivk(&unk_data);

        for has_change in [0u8, 1] {
            let mut data = vec![0x42u8; 40];
            data.extend_from_slice(&[0x11; 8]);
            data.extend_from_slice(&100u16.to_le_bytes());
            data.push(5);
            data.push(has_change);
            data.push(0xEE);
            data.push(0);
            data.push(12);
            data.push(0x55);
            replay_pczt_v3_and_signing_checks(&data);
        }
    }
}
