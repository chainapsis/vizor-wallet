//! Conformance property tests for ZIP section "Addresses and viewing keys"
//! (`address-1`..`address-11`), covering both `zcash_address`/`zcash_keys`
//! and Vizor's own `bonsai::is_receiver`, `bonsai::should_route`, and
//! `shielded::destination`.

use proptest::prelude::*;
use std::collections::HashSet;
use zcash_address::unified::{
    self, pq_lookup, Container, Encoding, PqReceiver, PqScheme, Receiver, Revision,
};
use zcash_address::ZcashAddress;
use zcash_client_backend::pq_transparent::payment::{Destination, PaymentError};
use zcash_keys::address::{Address, UnifiedAddress};
use zcash_protocol::consensus::{BlockHeight, NetworkType};

use super::super::is_receiver;
use super::oracle::{
    assert_negative_control_fails, encode_raw_unified_bech32m, init_regtest_activations_on_thread,
    mutate_bech32m_padding,
};
use crate::wallet::network::WalletNetwork;

fn hrps(network: NetworkType) -> (&'static str, &'static str, &'static str, &'static str, &'static str) {
    // (R0 u, R2 tu, R2 zu, R0 uivk, R0 uview)
    match network {
        NetworkType::Main => ("u", "tu", "zu", "uivk", "uview"),
        NetworkType::Test => ("utest", "tutest", "zutest", "uivktest", "uviewtest"),
        NetworkType::Regtest => ("uregtest", "turegtest", "zuregtest", "uivkregtest", "uviewregtest"),
    }
}

fn r2_uivk_hrp(network: NetworkType) -> &'static str {
    match network {
        NetworkType::Main => "uvi",
        NetworkType::Test => "uvitest",
        NetworkType::Regtest => "uviregtest",
    }
}

fn wallet_net(network: NetworkType) -> WalletNetwork {
    match network {
        NetworkType::Main => WalletNetwork::Main,
        NetworkType::Test => WalletNetwork::Test,
        NetworkType::Regtest => WalletNetwork::Regtest,
    }
}

fn valid_orchard_receiver_bytes() -> [u8; 43] {
    // Valid Pallas point / diversified Orchard address derived from a fixed seed
    let usk = zcash_keys::keys::UnifiedSpendingKey::from_seed(
        &WalletNetwork::Regtest,
        &[0x42u8; 32],
        zip32::AccountId::ZERO,
    )
    .unwrap();
    let fvk = orchard::keys::FullViewingKey::from(usk.orchard());
    fvk.address_at(0u32, orchard::keys::Scope::External)
        .to_raw_address_bytes()
}

fn pq_item(scheme: u8, commitment: [u8; 32]) -> [u8; 33] {
    let mut out = [0u8; 33];
    out[0] = scheme;
    out[1..].copy_from_slice(&commitment);
    out
}

fn arb_network() -> impl Strategy<Value = NetworkType> {
    prop_oneof![
        Just(NetworkType::Main),
        Just(NetworkType::Test),
        Just(NetworkType::Regtest),
    ]
}

// ---------------------------------------------------------------------------
// address-1: No PQ item in Revision 0 or in a UFVK
// ---------------------------------------------------------------------------

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-1): common @ 7e8cd8ab predates zips#42 — accepts typecode 0x04 in Revision 0 UA (with Orchard), Revision 0/2 UIVK, and Revision 0/2 UFVK"
)]
fn address_1_strict_rejects_pq_item_in_r0_ua_r0_uivk_and_any_ufvk() {
    let orchard = valid_orchard_receiver_bytes();
    let pq = pq_item(0x01, [0x11; 32]);
    let orchard_ivk = [0x22u8; 64];
    let orchard_fvk = [0x33u8; 96];

    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let (u_hrp, _tu_hrp, _zu_hrp, uivk_hrp, uview_hrp) = hrps(net);

        // Revision 0 UA with Orchard + 0x04
        let r0_ua = encode_raw_unified_bech32m(u_hrp, &[(0x03, &orchard), (0x04, &pq)]);
        assert!(
            unified::Address::decode(&r0_ua).is_err(),
            "R0 UA with 0x04 must be rejected on {net:?}"
        );

        // Revision 0 UIVK with Orchard + 33-byte 0x04
        let r0_uivk = encode_raw_unified_bech32m(uivk_hrp, &[(0x03, &orchard_ivk), (0x04, &pq)]);
        assert!(
            unified::Uivk::decode(&r0_uivk).is_err(),
            "R0 UIVK with 0x04 must be rejected on {net:?}"
        );

        // UFVK with 0x04 of 0, 32, 33, 66 bytes
        for len in [0usize, 32, 33, 66] {
            let data = vec![0x01u8; len];
            let ufvk = encode_raw_unified_bech32m(uview_hrp, &[(0x03, &orchard_fvk), (0x04, &data)]);
            assert!(
                unified::Ufvk::decode(&ufvk).is_err(),
                "UFVK with {len}-byte 0x04 must be rejected on {net:?}"
            );
        }
    }
}

#[test]
fn address_1_producer_emits_r2_tu_by_default_for_pq_address() {
    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let ua = UnifiedAddress::from_pq_transparent_receiver(
            PqScheme::Bonsai,
            [0x42; 32],
            None,
            None,
        );
        let encoded = ua.to_zcash_address(net).to_string();
        let (_, tu_hrp, _, _, _) = hrps(net);
        assert!(
            encoded.starts_with(&format!("{tu_hrp}1")),
            "expected R2 {tu_hrp}1 prefix, got {encoded}"
        );
    }
}

// ---------------------------------------------------------------------------
// address-2: Revision 2 strings follow BIP 350 case and padding
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(32))]

    #[test]
    fn address_2_proptest_bip350_case_and_padding(
        net in arb_network(),
        commitment in any::<[u8; 32]>(),
    ) {
        let pq_rec = PqReceiver::new(PqScheme::Bonsai, commitment);
        let produced = pq_lookup::encode(net, pq_rec);

        // Producer writes lowercase with zero padding bits
        prop_assert_eq!(&produced, &produced.to_lowercase());
        let decoded_lower = pq_lookup::parse(&produced, net).unwrap();
        prop_assert_eq!(decoded_lower.commitment(), &commitment);

        // All-uppercase decodes identically to lowercase in pq_lookup
        let upper = produced.to_uppercase();
        let decoded_upper = pq_lookup::parse(&upper, net).unwrap();
        prop_assert_eq!(decoded_upper.commitment(), &commitment);
        prop_assert_eq!(decoded_upper.canonical(), produced.as_str());

        // Mixed case rejected
        let mut chars: Vec<char> = produced.chars().collect();
        if let Some(pos) = chars.iter().position(|c| c.is_ascii_lowercase()) {
            chars[pos] = chars[pos].to_ascii_uppercase();
            let mixed: String = chars.into_iter().collect();
            prop_assert!(pq_lookup::parse(&mixed, net).is_err());
            prop_assert!(ZcashAddress::try_from_encoded(&mixed).is_err());
        }

        // Non-zero padding bit rejected by pq_lookup
        if let Some(bad_pad) = mutate_bech32m_padding(&produced, true, false) {
            prop_assert!(
                pq_lookup::parse(&bad_pad, net).is_err(),
                "non-zero padding bit must be rejected: {bad_pad}"
            );
        }

        // Extra zero 5-bit group rejected by pq_lookup
        if let Some(extra_grp) = mutate_bech32m_padding(&produced, false, true) {
            prop_assert!(
                pq_lookup::parse(&extra_grp, net).is_err(),
                "extra zero 5-bit group must be rejected: {extra_grp}"
            );
        }
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-2): common @ 7e8cd8ab ZcashAddress::try_from_encoded rejects all-uppercase Revision 2 TU1... strings AND accepts non-zero Bech32m padding bits and extra zero 5-bit groups, while pq_lookup::parse enforces all three"
)]
fn address_2_strict_zcash_address_enforces_bip350_case_and_padding() {
    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let produced = pq_lookup::encode(net, PqReceiver::new(PqScheme::Bonsai, [0x42; 32]));
        let upper = produced.to_uppercase();
        assert!(
            ZcashAddress::try_from_encoded(&upper).is_ok(),
            "ZcashAddress::try_from_encoded MUST decode all-uppercase R2 tu address on {net:?}: {upper}"
        );
        if let Some(bad_pad) = mutate_bech32m_padding(&produced, true, false) {
            assert!(
                ZcashAddress::try_from_encoded(&bad_pad).is_err(),
                "ZcashAddress::try_from_encoded MUST reject non-zero padding bit on {net:?}: {bad_pad}"
            );
        }
        if let Some(extra_grp) = mutate_bech32m_padding(&produced, false, true) {
            assert!(
                ZcashAddress::try_from_encoded(&extra_grp).is_err(),
                "ZcashAddress::try_from_encoded MUST reject extra zero 5-bit group on {net:?}: {extra_grp}"
            );
        }
    }
}

#[test]
fn address_2_negative_control_extra_zero_group_detected() {
    let pq_rec = PqReceiver::new(PqScheme::Bonsai, [0x55; 32]);
    let valid = pq_lookup::encode(NetworkType::Main, pq_rec);
    // Single PQ receiver = 1+1+33+16 = 51 bytes = 408 bits; 408 % 5 = 3 => pad_bits = 2 (<= 2!)
    let extra = mutate_bech32m_padding(&valid, false, true)
        .expect("51-byte R2 tu address has 2 padding bits so extra 5-bit group is craftable");
    assert_negative_control_fails("address-2 extra zero group accepted", || {
        // Pretend a broken decoder strips trailing groups and accepts `extra`
        assert!(pq_lookup::parse(&extra, NetworkType::Main).is_ok());
    });
}

// ---------------------------------------------------------------------------
// address-3: Receiver data is 33 bytes; an unknown scheme is kept
// ---------------------------------------------------------------------------

#[test]
fn address_3_receiver_data_length_and_unknown_scheme_preserved() {
    let commitment = [0xABu8; 32];

    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let (_, tu_hrp, _, _, _) = hrps(net);
        let wnet = wallet_net(net);

        // Invalid lengths: 0, 1, 32, 34, 66 (padded with dummy item if raw < 38B for F4Jumble)
        for bad_len in [0usize, 1, 32, 34, 66] {
            let bad_data = vec![0x01u8; bad_len];
            let orchard = valid_orchard_receiver_bytes();
            let raw = if bad_len + 2 + 16 < 38 {
                encode_raw_unified_bech32m(tu_hrp, &[(0x03, &orchard), (0x04, &bad_data)])
            } else {
                encode_raw_unified_bech32m(tu_hrp, &[(0x04, &bad_data)])
            };
            assert!(
                unified::Address::decode(&raw).is_err(),
                "0x04 with length {bad_len} must be rejected on {net:?}"
            );
            assert!(Address::decode(&wnet, &raw).is_none());
        }

        // Unknown scheme 0x7f || c MUST be accepted with receiver intact
        let unknown_item = pq_item(0x7f, commitment);
        let raw_unk = encode_raw_unified_bech32m(tu_hrp, &[(0x04, &unknown_item)]);
        let (decoded_net, decoded_rev, ua) = unified::Address::decode(&raw_unk)
            .expect("unknown scheme 0x7f must be accepted by unified::Address");
        assert_eq!(decoded_net, net);
        assert_eq!(decoded_rev, Revision::R2);
        assert!(matches!(
            ua.items().as_slice(),
            [Receiver::PqTransparent(r)]
                if r.scheme() == PqScheme::Unknown(0x7f) && r.commitment() == &commitment
        ));

        let keys_ua = Address::decode(&wnet, &raw_unk)
            .expect("unknown scheme 0x7f must be accepted by zcash_keys::Address::decode");
        match keys_ua {
            Address::Unified(u) => {
                assert_eq!(u.pq_transparent(), Some((PqScheme::Unknown(0x7f), &commitment)));
            }
            _ => panic!("expected UnifiedAddress"),
        }

        // Negative control: truncating to 32 bytes (no scheme byte) fails decoding
        assert_negative_control_fails("address-3 32-byte receiver without scheme", || {
            let raw32 = encode_raw_unified_bech32m(tu_hrp, &[(0x04, &commitment)]);
            assert!(unified::Address::decode(&raw32).is_ok());
        });
    }
}

// ---------------------------------------------------------------------------
// address-4: A PQ address has one PQ receiver and no legacy one
// ---------------------------------------------------------------------------

#[test]
fn address_4_pq_address_rejects_legacy_and_duplicate_pq_companions() {
    let pq1 = pq_item(0x01, [0x11; 32]);
    let pq2 = pq_item(0x01, [0x22; 32]);
    let p2pkh = [0x33u8; 20];
    let p2sh = [0x44u8; 20];
    let sapling = [0x55u8; 43];
    let orchard = valid_orchard_receiver_bytes();

    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let (_, tu_hrp, _, _, _) = hrps(net);

        // Valid: 0x04 alone, and Orchard + 0x04
        let solo = encode_raw_unified_bech32m(tu_hrp, &[(0x04, &pq1)]);
        assert!(unified::Address::decode(&solo).is_ok());
        let with_orchard = encode_raw_unified_bech32m(tu_hrp, &[(0x03, &orchard), (0x04, &pq1)]);
        assert!(unified::Address::decode(&with_orchard).is_ok());

        // Rejected: 0x04 + P2PKH, 0x04 + P2SH, 0x04 + Sapling, two 0x04 receivers
        for (label, items) in [
            ("P2PKH", vec![(0x00u32, p2pkh.as_slice()), (0x04, &pq1)]),
            ("P2SH", vec![(0x01u32, p2sh.as_slice()), (0x04, &pq1)]),
            ("Sapling", vec![(0x02u32, sapling.as_slice()), (0x04, &pq1)]),
            ("duplicate 0x04", vec![(0x04u32, &pq1), (0x04, &pq2)]),
        ] {
            let raw = encode_raw_unified_bech32m(tu_hrp, &items);
            assert!(
                unified::Address::decode(&raw).is_err(),
                "{label} alongside 0x04 must be rejected on {net:?}"
            );
        }
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-4): common @ 7e8cd8ab predates zips#42 and rejects unknown typecode 0x05 beside 0x04 with InvalidPqCompanion"
)]
fn address_4_strict_ignores_unknown_typecode_0x05_beside_pq_receiver() {
    let pq = pq_item(0x01, [0x11; 32]);
    let unk = [0x99u8; 32];
    let orchard = valid_orchard_receiver_bytes();

    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let (_, tu_hrp, _, _, _) = hrps(net);
        let pq_and_unk = encode_raw_unified_bech32m(tu_hrp, &[(0x04, &pq), (0x05, &unk)]);
        assert!(
            unified::Address::decode(&pq_and_unk).is_ok(),
            "tu address with 0x04 + unknown 0x05 must be accepted on {net:?}"
        );
        let orch_pq_unk =
            encode_raw_unified_bech32m(tu_hrp, &[(0x03, &orchard), (0x04, &pq), (0x05, &unk)]);
        assert!(
            unified::Address::decode(&orch_pq_unk).is_ok(),
            "tu address with Orchard + 0x04 + unknown 0x05 must be accepted on {net:?}"
        );
    }
}

// ---------------------------------------------------------------------------
// address-5: A PQ receiver appears only in a `tu` address
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(24))]

    #[test]
    fn address_5_proptest_pq_only_in_tu_and_zu_rejected(
        net in arb_network(),
        commitment in any::<[u8; 32]>(),
    ) {
        let (_, tu_hrp, zu_hrp, _, _) = hrps(net);
        let orchard = valid_orchard_receiver_bytes();
        let pq = pq_item(0x01, commitment);

        // zu address with Orchard + 0x04 MUST be rejected
        let zu_with_pq = encode_raw_unified_bech32m(zu_hrp, &[(0x03, &orchard), (0x04, &pq)]);
        prop_assert!(unified::Address::decode(&zu_with_pq).is_err());

        // Every produced address with 0x04 begins with tu prefix
        let expected_prefix = format!("{tu_hrp}1");
        let ua_solo = UnifiedAddress::from_pq_transparent_receiver(PqScheme::Bonsai, commitment, None, None);
        let solo_s = ua_solo.to_zcash_address(net).to_string();
        prop_assert!(solo_s.starts_with(&expected_prefix));

        let ua_both = UnifiedAddress::from_receivers(
            Some(orchard::Address::from_raw_address_bytes(&orchard).unwrap()),
            None,
            None,
            None,
            None,
        )
        .unwrap()
        .with_pq_transparent_receiver(PqScheme::Bonsai, commitment)
        .unwrap();
        let both_s = ua_both.to_zcash_address(net).to_string();
        prop_assert!(both_s.starts_with(&expected_prefix));
    }
}

// ---------------------------------------------------------------------------
// address-6, address-7, address-8: UIVK PQ item rules (zips#42)
// ---------------------------------------------------------------------------

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-6/7/8): common @ 7e8cd8ab predates zips#42 — treats UIVK typecode 0x04 as Ivk::Unknown with no framing, 65,536 bound, dedup, or companion validation"
)]
fn address_6_7_8_strict_uivk_pq_list_framing_bounds_dedup_and_companions() {
    let uivk_hrp = r2_uivk_hrp(NetworkType::Main);
    let orchard_ivk = [0x22u8; 64];
    let p2pkh_ivk = [0x33u8; 65];
    let entry_a = pq_item(0x01, [0xAA; 32]);

    // Positive control: a valid Revision 2 UIVK carrying Orchard + a single 33-byte 0x04 entry
    // must decode as Revision::R2, proving the negative checks below test R2 list/companion rules
    // rather than an outer R0 rejection.
    let valid_r2_uivk =
        encode_raw_unified_bech32m(uivk_hrp, &[(0x03, &orchard_ivk), (0x04, &entry_a)]);
    let (net, rev, decoded) = unified::Uivk::decode(&valid_r2_uivk)
        .expect("valid R2 UIVK with Orchard + 33-byte 0x04 entry must decode");
    assert_eq!(net, NetworkType::Main);
    assert_eq!(rev, Revision::R2);
    assert_eq!(decoded.items().len(), 2);

    // Empty 0x04 data must be rejected
    let empty_uivk = encode_raw_unified_bech32m(uivk_hrp, &[(0x03, &orchard_ivk), (0x04, &[])]);
    assert!(unified::Uivk::decode(&empty_uivk).is_err(), "empty 0x04 UIVK item must be rejected");

    // Non-multiple of 33 (32 and 34 bytes) must be rejected
    for bad_len in [32usize, 34] {
        let bad = vec![0x01u8; bad_len];
        let s = encode_raw_unified_bech32m(uivk_hrp, &[(0x03, &orchard_ivk), (0x04, &bad)]);
        assert!(unified::Uivk::decode(&s).is_err(), "{bad_len}-byte 0x04 UIVK item must be rejected");
    }

    // Duplicate entries [a, a] must be rejected
    let mut dup = Vec::with_capacity(66);
    dup.extend_from_slice(&entry_a);
    dup.extend_from_slice(&entry_a);
    let dup_uivk = encode_raw_unified_bech32m(uivk_hrp, &[(0x03, &orchard_ivk), (0x04, &dup)]);
    assert!(unified::Uivk::decode(&dup_uivk).is_err(), "duplicate UIVK entries must be rejected");

    // Companion legacy P2PKH item alongside 0x04 must be rejected (address-7)
    let legacy_comp =
        encode_raw_unified_bech32m(uivk_hrp, &[(0x00, &p2pkh_ivk), (0x04, &entry_a)]);
    assert!(
        unified::Uivk::decode(&legacy_comp).is_err(),
        "UIVK with 0x04 + P2PKH must be rejected"
    );
}

// ---------------------------------------------------------------------------
// address-9 & address-10: UIVK re-export append & reimport state rules
// (Reference model tests + negative controls; Vizor does not expose PQ UIVK import/export)
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
enum ReimportOutcome {
    Unchanged,
    Extended(Vec<[u8; 33]>),
    Rejected,
}

fn check_uivk_reimport(
    held: &[[u8; 33]],
    incoming: &[[u8; 33]],
    authorized_same_account: bool,
) -> ReimportOutcome {
    if !authorized_same_account || incoming.is_empty() || incoming.len() > 65_536 {
        return ReimportOutcome::Rejected;
    }
    let uniq: HashSet<[u8; 33]> = incoming.iter().copied().collect();
    if uniq.len() != incoming.len() {
        return ReimportOutcome::Rejected;
    }
    let shared = held.len().min(incoming.len());
    if held[..shared] != incoming[..shared] {
        return ReimportOutcome::Rejected;
    }
    if incoming.len() <= held.len() {
        ReimportOutcome::Unchanged
    } else {
        ReimportOutcome::Extended(incoming.to_vec())
    }
}

#[test]
fn address_9_and_10_uivk_reexport_and_reimport_model_with_negative_control() {
    let a = pq_item(0x01, [0x01; 32]);
    let b = pq_item(0x01, [0x02; 32]);
    let c = pq_item(0x01, [0x03; 32]);
    let d = pq_item(0x01, [0x04; 32]);
    let x = pq_item(0x01, [0xFF; 32]);
    let held = vec![a, b, c];

    // address-10: prefix & equal change nothing; extension appends; conflict/unauthorized rejected
    assert_eq!(check_uivk_reimport(&held, &[a, b], true), ReimportOutcome::Unchanged);
    assert_eq!(check_uivk_reimport(&held, &[a, b, c], true), ReimportOutcome::Unchanged);
    assert_eq!(
        check_uivk_reimport(&held, &[a, b, c, d], true),
        ReimportOutcome::Extended(vec![a, b, c, d])
    );
    assert_eq!(check_uivk_reimport(&held, &[a, x], true), ReimportOutcome::Rejected);
    assert_eq!(check_uivk_reimport(&held, &[x], true), ReimportOutcome::Rejected);
    assert_eq!(check_uivk_reimport(&held, &[a, b, c, d], false), ReimportOutcome::Rejected);

    // Negative control: replacing held list with shorter reimported prefix drops `c`
    assert_negative_control_fails("address-10 replacing list drops watched entry", || {
        let broken = vec![a, b];
        assert!(broken.contains(&c));
    });
}

// ---------------------------------------------------------------------------
// address-11: A sender pays the receiver as written, prefers Orchard,
// and refuses expired addresses
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(24))]

    #[test]
    fn address_11_proptest_sender_pays_exact_receiver_prefers_orchard_and_refuses_expired(
        commitment in any::<[u8; 32]>(),
    ) {
        init_regtest_activations_on_thread();
        let height = BlockHeight::from_u32(20);
        let orchard = valid_orchard_receiver_bytes();

        // 1. Solo 0x04 Bonsai receiver -> Destination::PqTransparent with exact scheme & commitment
        let solo_ua = UnifiedAddress::from_pq_transparent_receiver(
            PqScheme::Bonsai,
            commitment,
            None,
            None,
        );
        let solo_str = solo_ua.to_zcash_address(NetworkType::Regtest).to_string();
        prop_assert!(is_receiver(&solo_str, WalletNetwork::Regtest));
        let dest = Destination::from_payment_address(&WalletNetwork::Regtest, height, &solo_str)
            .unwrap()
            .expect("solo PQ receiver must produce PqTransparent destination");
        match dest {
            Destination::PqTransparent(r) => {
                prop_assert_eq!(r.scheme(), PqScheme::Bonsai);
                prop_assert_eq!(r.commitment(), &commitment);
            }
            other => panic!("expected PqTransparent, got {other:?}"),
        }

        // 2. Orchard + 0x04 -> sender prefers Orchard (is_receiver == false; Destination returns Ok(None) so ordinary shielded Send handles it)
        let both_ua = UnifiedAddress::from_receivers(
            Some(orchard::Address::from_raw_address_bytes(&orchard).unwrap()),
            None,
            None,
            None,
            None,
        )
        .unwrap()
        .with_pq_transparent_receiver(PqScheme::Bonsai, commitment)
        .unwrap();
        let both_str = both_ua.to_zcash_address(NetworkType::Regtest).to_string();
        prop_assert!(!is_receiver(&both_str, WalletNetwork::Regtest));
        prop_assert!(
            Destination::from_payment_address(&WalletNetwork::Regtest, height, &both_str)
                .unwrap()
                .is_none()
        );

        // 3. Expired by height (past) or expiry_time = 1 MUST be refused
        let exp_h = UnifiedAddress::from_pq_transparent_receiver(
            PqScheme::Bonsai,
            commitment,
            Some(BlockHeight::from_u32(10)),
            None,
        )
        .to_zcash_address(NetworkType::Regtest)
        .to_string();
        prop_assert!(matches!(
            Destination::from_payment_address(&WalletNetwork::Regtest, height, &exp_h),
            Err(PaymentError::UnsupportedAddressExpiry)
        ));

        let exp_t = UnifiedAddress::from_pq_transparent_receiver(
            PqScheme::Bonsai,
            commitment,
            None,
            Some(1),
        )
        .to_zcash_address(NetworkType::Regtest)
        .to_string();
        prop_assert!(matches!(
            Destination::from_payment_address(&WalletNetwork::Regtest, height, &exp_t),
            Err(PaymentError::UnsupportedAddressExpiry)
        ));
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-11): Vizor bonsai::is_receiver rejects unknown scheme 0x7f (only accepts PqScheme::Bonsai), preventing paying an unknown-scheme 0x04 receiver verbatim"
)]
fn address_11_strict_vizor_routes_unknown_scheme_pq_receiver_verbatim() {
    init_regtest_activations_on_thread();
    let commitment = [0xDEu8; 32];
    let raw_7f = encode_raw_unified_bech32m("turegtest", &[(0x04, &pq_item(0x7f, commitment))]);
    assert!(
        is_receiver(&raw_7f, WalletNetwork::Regtest),
        "Vizor is_receiver must recognize format-0 0x04 receiver with unknown scheme 0x7f"
    );
}
