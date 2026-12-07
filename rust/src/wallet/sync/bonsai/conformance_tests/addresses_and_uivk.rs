//! Conformance property tests for ZIP section "Addresses and viewing keys"
//! (`address-1`..`address-8`, `address-11`), covering `zcash_address`/`zcash_keys`,
//! `zcash_client_backend::pq_transparent::payment::Destination`, and Vizor's
//! `bonsai::is_receiver`.

use proptest::prelude::*;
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
    ignore = "CONFORMANCE GAP (address-1): common @ f5805b7c predates zips#42 — accepts typecode 0x04 in Revision 0 UA (with Orchard)"
)]
fn address_1_strict_rejects_pq_item_in_r0_ua() {
    let orchard = valid_orchard_receiver_bytes();
    let pq = pq_item(0x01, [0x11; 32]);
    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let (u_hrp, _, _, _, _) = hrps(net);
        let r0_ua = encode_raw_unified_bech32m(u_hrp, &[(0x03, &orchard), (0x04, &pq)]);
        assert!(
            unified::Address::decode(&r0_ua).is_err(),
            "R0 UA with 0x04 must be rejected on {net:?}"
        );
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-1): common @ f5805b7c predates zips#42 — accepts typecode 0x04 in Revision 0 UIVK"
)]
fn address_1_strict_rejects_pq_item_in_r0_uivk() {
    let pq = pq_item(0x01, [0x11; 32]);
    let orchard_ivk = [0x22u8; 64];
    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let (_, _, _, uivk_hrp, _) = hrps(net);
        let r0_uivk = encode_raw_unified_bech32m(uivk_hrp, &[(0x03, &orchard_ivk), (0x04, &pq)]);
        assert!(
            unified::Uivk::decode(&r0_uivk).is_err(),
            "R0 UIVK with 0x04 must be rejected on {net:?}"
        );
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-1): common @ f5805b7c predates zips#42 — accepts typecode 0x04 in UFVK"
)]
fn address_1_strict_rejects_pq_item_in_ufvk() {
    let orchard_fvk = [0x33u8; 96];
    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let (_, _, _, _, uview_hrp) = hrps(net);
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
    ignore = "CONFORMANCE GAP (address-2): common @ f5805b7c ZcashAddress::try_from_encoded rejects all-uppercase Revision 2 TU1... strings"
)]
fn address_2_strict_zcash_address_accepts_uppercase_r2_tu() {
    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let produced = pq_lookup::encode(net, PqReceiver::new(PqScheme::Bonsai, [0x42; 32]));
        let upper = produced.to_uppercase();
        assert!(
            ZcashAddress::try_from_encoded(&upper).is_ok(),
            "ZcashAddress::try_from_encoded MUST decode all-uppercase R2 tu address on {net:?}: {upper}"
        );
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-2): common @ f5805b7c ZcashAddress::try_from_encoded accepts non-zero Bech32m padding bits"
)]
fn address_2_strict_zcash_address_rejects_nonzero_bech32m_padding() {
    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let produced = pq_lookup::encode(net, PqReceiver::new(PqScheme::Bonsai, [0x42; 32]));
        let bad_pad = mutate_bech32m_padding(&produced, true, false)
            .expect("R2 tu address has leftover padding bits");
        assert!(
            ZcashAddress::try_from_encoded(&bad_pad).is_err(),
            "ZcashAddress::try_from_encoded MUST reject non-zero padding bit on {net:?}: {bad_pad}"
        );
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-2): common @ f5805b7c ZcashAddress::try_from_encoded accepts extra zero 5-bit Bech32m groups"
)]
fn address_2_strict_zcash_address_rejects_extra_zero_group() {
    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let produced = pq_lookup::encode(net, PqReceiver::new(PqScheme::Bonsai, [0x42; 32]));
        let extra_grp = mutate_bech32m_padding(&produced, false, true)
            .expect("R2 tu address allows extra zero 5-bit group");
        assert!(
            ZcashAddress::try_from_encoded(&extra_grp).is_err(),
            "ZcashAddress::try_from_encoded MUST reject extra zero 5-bit group on {net:?}: {extra_grp}"
        );
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-2): Vizor bonsai::is_receiver delegates to ZcashAddress/Address::decode which accepts non-zero Bech32m padding and extra zero groups"
)]
fn address_2_strict_vizor_is_receiver_rejects_noncanonical_bech32m_padding() {
    init_regtest_activations_on_thread();
    let produced = pq_lookup::encode(NetworkType::Regtest, PqReceiver::new(PqScheme::Bonsai, [0x42; 32]));
    assert!(is_receiver(&produced, WalletNetwork::Regtest));
    let bad_pad = mutate_bech32m_padding(&produced, true, false).unwrap();
    let extra_grp = mutate_bech32m_padding(&produced, false, true).unwrap();
    assert!(
        !is_receiver(&bad_pad, WalletNetwork::Regtest),
        "Vizor is_receiver MUST reject non-zero Bech32m padding bit"
    );
    assert!(
        !is_receiver(&extra_grp, WalletNetwork::Regtest),
        "Vizor is_receiver MUST reject extra zero 5-bit group"
    );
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
    ignore = "CONFORMANCE GAP (address-4): common @ f5805b7c predates zips#42 and rejects unknown typecode 0x05 beside 0x04 with InvalidPqCompanion"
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

fn assert_valid_r2_uivk_control(uivk_hrp: &str, orchard_ivk: &[u8; 64], entry: &[u8; 33]) {
    let valid_r2_uivk =
        encode_raw_unified_bech32m(uivk_hrp, &[(0x03, orchard_ivk), (0x04, entry)]);
    let (net, rev, decoded) = unified::Uivk::decode(&valid_r2_uivk)
        .expect("valid R2 UIVK with Orchard + 33-byte 0x04 entry must decode");
    assert_eq!(net, NetworkType::Main);
    assert_eq!(rev, Revision::R2);
    assert_eq!(decoded.items().len(), 2);
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-6): common @ f5805b7c predates zips#42 — treats R2 UIVK typecode 0x04 as Ivk::Unknown with no empty or 33-byte framing validation"
)]
fn address_6_strict_r2_uivk_rejects_empty_and_non_multiple_of_33_pq_item() {
    let uivk_hrp = r2_uivk_hrp(NetworkType::Main);
    let orchard_ivk = [0x22u8; 64];
    let entry_a = pq_item(0x01, [0xAA; 32]);
    assert_valid_r2_uivk_control(uivk_hrp, &orchard_ivk, &entry_a);

    let empty_uivk = encode_raw_unified_bech32m(uivk_hrp, &[(0x03, &orchard_ivk), (0x04, &[])]);
    assert!(unified::Uivk::decode(&empty_uivk).is_err(), "empty 0x04 UIVK item must be rejected");

    for bad_len in [32usize, 34] {
        let bad = vec![0x01u8; bad_len];
        let s = encode_raw_unified_bech32m(uivk_hrp, &[(0x03, &orchard_ivk), (0x04, &bad)]);
        assert!(unified::Uivk::decode(&s).is_err(), "{bad_len}-byte 0x04 UIVK item must be rejected");
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-7): common @ f5805b7c predates zips#42 — accepts R2 UIVK combining 0x04 with legacy P2PKH IVK"
)]
fn address_7_strict_r2_uivk_rejects_p2pkh_companion() {
    let uivk_hrp = r2_uivk_hrp(NetworkType::Main);
    let orchard_ivk = [0x22u8; 64];
    let p2pkh_ivk = [0x33u8; 65];
    let entry_a = pq_item(0x01, [0xAA; 32]);
    assert_valid_r2_uivk_control(uivk_hrp, &orchard_ivk, &entry_a);

    let legacy_comp =
        encode_raw_unified_bech32m(uivk_hrp, &[(0x00, &p2pkh_ivk), (0x04, &entry_a)]);
    assert!(
        unified::Uivk::decode(&legacy_comp).is_err(),
        "UIVK with 0x04 + P2PKH must be rejected"
    );
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (address-8): common @ f5805b7c predates zips#42 — accepts duplicate 33-byte entries inside R2 UIVK typecode 0x04"
)]
fn address_8_strict_r2_uivk_rejects_duplicate_pq_entries() {
    let uivk_hrp = r2_uivk_hrp(NetworkType::Main);
    let orchard_ivk = [0x22u8; 64];
    let entry_a = pq_item(0x01, [0xAA; 32]);
    assert_valid_r2_uivk_control(uivk_hrp, &orchard_ivk, &entry_a);

    let mut dup = Vec::with_capacity(66);
    dup.extend_from_slice(&entry_a);
    dup.extend_from_slice(&entry_a);
    let dup_uivk = encode_raw_unified_bech32m(uivk_hrp, &[(0x03, &orchard_ivk), (0x04, &dup)]);
    assert!(unified::Uivk::decode(&dup_uivk).is_err(), "duplicate UIVK entries must be rejected");
}

// ---------------------------------------------------------------------------
// address-11: A sender pays the receiver as written, prefers Orchard,
// and refuses expired addresses
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(24))]

    #[test]
    fn address_11_proptest_sender_pays_exact_receiver_prefers_orchard_and_refuses_expiry_metadata(
        commitment in any::<[u8; 32]>(),
        height_u32 in 20u32..500_000u32,
    ) {
        init_regtest_activations_on_thread();
        let height = BlockHeight::from_u32(height_u32);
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

        // 3. Past expiry height, equal height, future expiry height, and expiry_time:
        //    wallet-libraries @ 3a4f48cc refuses ALL expiry metadata conservatively via
        //    `PaymentError::UnsupportedAddressExpiry` (so expired addresses are never paid).
        for exp_height in [height_u32 - 1, height_u32, height_u32 + 100] {
            let exp_h = UnifiedAddress::from_pq_transparent_receiver(
                PqScheme::Bonsai,
                commitment,
                Some(BlockHeight::from_u32(exp_height)),
                None,
            )
            .to_zcash_address(NetworkType::Regtest)
            .to_string();
            prop_assert!(matches!(
                Destination::from_payment_address(&WalletNetwork::Regtest, height, &exp_h),
                Err(PaymentError::UnsupportedAddressExpiry)
            ));
        }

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
