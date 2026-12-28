use super::*;
use crate::MAX_PCZT_BYTES;
use pczt::{
    Pczt,
    roles::{creator::Creator, updater::Updater},
};
use std::collections::BTreeMap;
use zcash_protocol::consensus::BranchId;

#[test]
fn metadata_scratch_clears_after_success_and_partial_byte_deserialization() {
    let encoded = postcard::to_allocvec(&vec![0x53u8; 64]).unwrap();
    METADATA_SCRATCH_DROPS.with(|count| count.set(0));
    for end in 1..encoded.len() {
        let state = PreflightState::default();
        let mut decoder = postcard::Deserializer::from_bytes(&encoded[..end]);
        let result = LimitedSeed {
            inner: std::marker::PhantomData::<MetadataBytes>,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: &state,
        }
        .deserialize(&mut decoder);
        assert!(result.is_err());
    }
    let failed = METADATA_SCRATCH_DROPS.with(Cell::get);
    assert_eq!(failed, encoded.len() - 1);
    let state = PreflightState::default();
    let mut decoder = postcard::Deserializer::from_bytes(&encoded);
    let value = LimitedSeed {
        inner: std::marker::PhantomData::<MetadataBytes>,
        sequence_limit: MAX_COLLECTION_ITEMS,
        proprietary_global: None,
        state: &state,
    }
    .deserialize(&mut decoder)
    .unwrap();
    assert_eq!(value.0.as_slice(), &[0x53; 64]);
    drop(value);
    assert_eq!(METADATA_SCRATCH_DROPS.with(Cell::get), failed + 1);
}

#[derive(Debug, serde::Deserialize, serde::Serialize)]
struct Bundle {
    actions: Vec<Action>,
    flags: u8,
    value_sum: (u64, bool),
    anchor: Option<[u8; 32]>,
    note_version: u8,
    zkproof: Option<Vec<u8>>,
    bsk: Option<[u8; 32]>,
}

#[derive(Debug, serde::Deserialize, serde::Serialize)]
struct Action {
    value: u8,
}

fn empty_v2_pczt() -> Vec<u8> {
    Creator::new(BranchId::Nu6_3.into(), 1, 1, None, None)
        .expect("NU6.3 creator")
        .build()
        .expect("empty PCZT")
        .serialize()
        .expect("v2 serialization")
}

fn governance_value() -> Vec<u8> {
    use crate::governance::{GovernanceContext, PaddingOpening, RealNoteOpening};
    GovernanceContext {
        round_id: [1; 32],
        round_name: "Public parser fixture".into(),
        snapshot_height: 1,
        real_notes: vec![RealNoteOpening {
            scope: 0,
            diversifier: [0; 11],
            value_zat: 13_000_000,
            rho: [0; 32],
            rseed: [0; 32],
        }],
        padding: vec![
            PaddingOpening {
                rho: [0; 32],
                rseed: [0; 32]
            };
            4
        ],
        van_blinding: [2; 32],
    }
    .encode()
    .unwrap()
}

fn global_metadata(branch: BranchId, entries: &[(&str, Vec<u8>)]) -> Vec<u8> {
    let pczt = Creator::new(branch.into(), 1, 1, None, None)
        .unwrap()
        .build()
        .unwrap();
    Updater::new(pczt)
        .update_global_with(|mut global| {
            for (key, value) in entries {
                global.set_proprietary((*key).to_owned(), value.clone());
            }
        })
        .finish()
        .serialize()
        .unwrap()
}

#[test]
fn governance_raw_preflight_recognizes_both_encodings_but_payment_admission_stays_closed() {
    for (branch, version) in [(BranchId::Nu6, 1), (BranchId::Nu6_3, 2)] {
        let bytes = global_metadata(
            branch,
            &[(crate::governance::context_key(), governance_value())],
        );
        assert_eq!(u32::from_le_bytes(bytes[4..8].try_into().unwrap()), version);
        assert_eq!(
            inspect_purpose(&bytes, MAX_PCZT_BYTES).unwrap(),
            PcztPurpose::Governance
        );
        assert!(preflight_spend(&bytes, MAX_PCZT_BYTES).is_err());
    }
}

#[test]
fn proprietary_preflight_rejects_nonadjacent_extension_duplicates() {
    for branch in [BranchId::Nu6, BranchId::Nu6_3] {
        for last in [1, 3] {
            let mut bytes = global_metadata(
                branch,
                &[
                    ("ext:a", vec![1]),
                    ("ext:b", vec![2]),
                    ("ext:c", vec![last]),
                ],
            );
            preflight_spend(&bytes, MAX_PCZT_BYTES).unwrap();
            let offset = bytes.windows(5).position(|part| part == b"ext:c").unwrap();
            bytes[offset..offset + 5].copy_from_slice(b"ext:a");
            assert!(matches!(
                preflight_spend(&bytes, MAX_PCZT_BYTES),
                Err(Error::Preflight(_))
            ));
        }
    }
}

#[test]
fn extension_keys_are_local_to_each_proprietary_map() {
    let source = include_bytes!(
        "../../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt"
    );
    let mut bytes = Updater::new(Pczt::parse(source).unwrap())
        .update_ironwood_with(|mut bundle| {
            bundle.update_action_with(0, |mut action| {
                action.set_spend_proprietary("ext:a".into(), vec![1]);
                action.set_output_proprietary("ext:a".into(), vec![2]);
                action.set_output_proprietary("ext:b".into(), vec![3]);
                Ok(())
            })
        })
        .unwrap()
        .finish()
        .serialize()
        .unwrap();
    preflight_spend(&bytes, MAX_PCZT_BYTES).unwrap();
    let offset = bytes.windows(5).position(|part| part == b"ext:b").unwrap();
    bytes[offset..offset + 5].copy_from_slice(b"ext:a");
    assert!(matches!(
        preflight_spend(&bytes, MAX_PCZT_BYTES),
        Err(Error::Preflight(_))
    ));
}

#[test]
fn governance_raw_preflight_rejects_duplicates_before_upstream_map_collapse() {
    let key = crate::governance::context_key();
    let mut alternate = key.to_owned();
    let last = alternate.len() - 1;
    alternate.replace_range(last.., if key.ends_with('x') { "y" } else { "x" });
    for branch in [BranchId::Nu6, BranchId::Nu6_3] {
        let mut bytes = global_metadata(
            branch,
            &[(key, governance_value()), (&alternate, governance_value())],
        );
        let offset = bytes
            .windows(alternate.len())
            .position(|part| part == alternate.as_bytes())
            .unwrap();
        bytes[offset..offset + key.len()].copy_from_slice(key.as_bytes());
        let upstream = Pczt::parse(&bytes).unwrap();
        assert_eq!(
            upstream.global().proprietary().len(),
            1,
            "upstream already lost the duplicate identity"
        );
        assert!(inspect_purpose(&bytes, MAX_PCZT_BYTES).is_err());
    }
}

#[test]
fn governance_raw_preflight_rejects_wrong_spend_and_output_maps() {
    let source = include_bytes!(
        "../../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt"
    );
    for output in [false, true] {
        let bytes = Updater::new(Pczt::parse(source).unwrap())
            .update_ironwood_with(|mut bundle| {
                bundle.update_action_with(0, |mut action| {
                    if output {
                        action.set_output_proprietary(
                            crate::governance::context_key().into(),
                            governance_value(),
                        );
                    } else {
                        action.set_spend_proprietary(
                            crate::governance::context_key().into(),
                            governance_value(),
                        );
                    }
                    Ok(())
                })
            })
            .unwrap()
            .finish()
            .serialize()
            .unwrap();
        assert!(Pczt::parse(&bytes).is_ok());
        assert!(inspect_purpose(&bytes, MAX_PCZT_BYTES).is_err());
    }
}

#[test]
fn governance_raw_preflight_rejects_unknown_namespace_and_malformed_context() {
    let unknown = format!("{}unknown", vizor_vault_protocol::reserved_pczt_prefix());
    for (key, value) in [
        (unknown.as_str(), governance_value()),
        (crate::governance::context_key(), vec![0x87, 1]),
        (crate::governance::context_key(), vec![0; 1025]),
    ] {
        let bytes = global_metadata(BranchId::Nu6_3, &[(key, value)]);
        assert!(inspect_purpose(&bytes, MAX_PCZT_BYTES).is_err());
    }
}

#[test]
fn governance_raw_preflight_preserves_bounded_unrelated_metadata() {
    let bytes = global_metadata(
        BranchId::Nu6_3,
        &[
            ("vendor:opaque", vec![0x9f; 1024]),
            (
                "vendor:text",
                crate::governance::context_key().as_bytes().to_vec(),
            ),
        ],
    );
    assert_eq!(
        inspect_purpose(&bytes, MAX_PCZT_BYTES).unwrap(),
        PcztPurpose::Payment
    );
    preflight_spend(&bytes, MAX_PCZT_BYTES).unwrap();
}

#[test]
fn rejects_actions_length_above_allocation_ceiling_before_elements() {
    // `actions` is the first Orchard-v2 Bundle field. A postcard Vec
    // starts with its declared length, so this deliberately omits every
    // element: the field-aware wrapper must reject 65 from the length
    // prefix itself, before the Vec can reserve or read an action.
    let mut bytes = vec![u8::try_from(MAX_PREFLIGHT_ACTIONS + 1).expect("small limit")];
    bytes.resize(MAX_PREFLIGHT_ACTIONS + 2, 0);
    let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
    let state = PreflightState::default();
    let error = Bundle::deserialize(Limited::new(&mut deserializer, &state))
        .expect_err("65 actions must exceed the allocation ceiling");
    assert_eq!(error, postcard::Error::SerdeDeCustom);
    assert!(state.exceeded.get());
}

#[test]
fn sapling_spend_and_output_lengths_are_bounded_before_allocation() {
    for (prefix, count, exceeds) in [
        (vec![], 64, false),
        (vec![], 65, true),
        (vec![0], 64, false),
        (vec![0], 65, true),
    ] {
        // Sapling Bundle begins with spends then outputs. An empty first
        // vector permits testing the second length without any elements.
        let mut bytes = prefix;
        bytes.push(count);
        // postcard caps its sequence hint at remaining input bytes.
        // Supply that many inert bytes so the claimed length is visible.
        bytes.resize(bytes.len() + usize::from(count), 0);
        let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
        let state = PreflightState::default();
        let error = <pczt::sapling::Bundle>::deserialize(Limited::new(&mut deserializer, &state))
            .expect_err("elements are deliberately absent");
        assert_eq!(state.exceeded.get(), exceeds);
        if exceeds {
            assert_eq!(error, postcard::Error::SerdeDeCustom);
        }
    }
}

#[test]
fn allows_actions_length_at_allocation_ceiling() {
    // With no encoded elements, the parse must fail as input exhaustion,
    // rather than as a collection-limit violation at the inclusive ceiling.
    let mut bytes = vec![u8::try_from(MAX_PREFLIGHT_ACTIONS).expect("small limit")];
    bytes.resize(MAX_PREFLIGHT_ACTIONS + 1, 0);
    let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
    let state = PreflightState::default();
    let error = Bundle::deserialize(Limited::new(&mut deserializer, &state))
        .expect_err("elements are intentionally omitted");
    assert!(!error.to_string().contains("Vault collection limit"));
    assert!(!state.exceeded.get());
}

#[test]
fn rejects_trailing_pczt_bytes() {
    let mut bytes = empty_v2_pczt();
    assert!(preflight_spend(&bytes, MAX_PCZT_BYTES).is_ok());

    bytes.push(0);
    assert!(matches!(
        preflight_spend(&bytes, MAX_PCZT_BYTES),
        Err(Error::Preflight(message)) if message == "trailing PCZT bytes"
    ));
}

#[test]
fn allows_map_at_generic_collection_limit() {
    let expected = (0..MAX_COLLECTION_ITEMS)
        .map(|key| (u16::try_from(key).expect("small key"), 0u8))
        .collect::<BTreeMap<_, _>>();
    let bytes = postcard::to_allocvec(&expected).expect("serialize map");
    let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
    let state = PreflightState::default();
    let actual = BTreeMap::<u16, u8>::deserialize(Limited::new(&mut deserializer, &state))
        .expect("the inclusive map limit must parse");
    assert_eq!(actual, expected);
    assert!(!state.exceeded.get());
}

#[test]
fn rejects_map_above_generic_collection_limit() {
    let oversized = (0..=MAX_COLLECTION_ITEMS)
        .map(|key| (u16::try_from(key).expect("small key"), 0u8))
        .collect::<BTreeMap<_, _>>();
    let bytes = postcard::to_allocvec(&oversized).expect("serialize map");
    let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
    let state = PreflightState::default();
    let error = BTreeMap::<u16, u8>::deserialize(Limited::new(&mut deserializer, &state))
        .expect_err("a map above the generic cap must be rejected");
    assert_eq!(error, postcard::Error::SerdeDeCustom);
    assert!(state.exceeded.get());
    assert!(matches!(
        map_preflight_error(error, state.exceeded.get()),
        Error::CollectionTooLarge
    ));
}

#[test]
fn upstream_custom_deserialization_error_is_not_a_collection_limit() {
    let bytes = postcard::to_allocvec(&vec![1u8, 0]).expect("serialize malformed memo");
    let mut deserializer = postcard::Deserializer::from_bytes(&bytes);
    let state = PreflightState::default();
    let error = pczt::orchard::MemoPlaintext::deserialize(Limited::new(&mut deserializer, &state))
        .expect_err("a memo plaintext with a trailing zero is noncanonical");

    assert_eq!(error, postcard::Error::SerdeDeCustom);
    assert!(!state.exceeded.get());
    assert!(matches!(
        map_preflight_error(error, state.exceeded.get()),
        Error::Preflight(_)
    ));
}

#[test]
fn rejects_declared_huge_collection_before_pczt_parse() {
    // Header for PCZT v2 plus a body whose first Vec-like length is an
    // attacker-controlled large varint. The concrete parse error may occur
    // earlier as the schema evolves; either outcome is bounded.
    let mut bytes = b"PCZT".to_vec();
    bytes.extend_from_slice(&2u32.to_le_bytes());
    bytes.extend_from_slice(&[0xff, 0xff, 0xff, 0xff, 0x0f]);
    assert!(preflight_spend(&bytes, MAX_PCZT_BYTES).is_err());
}

#[test]
fn rejects_raw_size_before_deserialization() {
    let bytes = vec![0; MAX_PCZT_BYTES + 1];
    assert!(matches!(
        preflight_spend(&bytes, MAX_PCZT_BYTES),
        Err(Error::PcztTooLarge)
    ));
}

#[test]
fn inspection_is_bound_to_the_original_slice_and_the_callers_byte_limit() {
    for branch in [BranchId::Nu6, BranchId::Nu6_3] {
        let bytes = global_metadata(branch, &[("vendor:test", vec![7])]);
        let checked = inspect(&bytes, MAX_PCZT_BYTES).unwrap();
        assert!(checked.payment(&bytes.clone(), MAX_PCZT_BYTES).is_err());
        let checked = inspect(&bytes, MAX_PCZT_BYTES).unwrap();
        assert!(matches!(
            checked.payment(&bytes, bytes.len() - 1),
            Err(Error::PcztTooLarge)
        ));
        let parsed = preflight_spend(&bytes, bytes.len()).unwrap();
        assert_eq!(
            parsed.serialize().unwrap(),
            Pczt::parse(&bytes).unwrap().serialize().unwrap()
        );
    }
}

#[test]
fn streaming_bundle_rejects_oversize_action_counts_before_payload() {
    for skip_orchard in [false, true] {
        let mut wire = empty_v2_pczt();
        assert!(wire.ends_with(&[0, 0]));
        wire.truncate(wire.len() - if skip_orchard { 1 } else { 2 });
        wire.extend([1, (MAX_PREFLIGHT_ACTIONS + 1) as u8]);
        // Postcard limits size_hint to the remaining byte count.
        wire.resize(wire.len() + MAX_PREFLIGHT_ACTIONS + 1, 0);
        assert!(matches!(
            inspect(&wire, MAX_PCZT_BYTES),
            Err(Error::CollectionTooLarge)
        ));
    }
}
