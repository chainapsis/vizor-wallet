//! All seeds and addresses below are public synthetic fixtures, never wallet data.
use super::*;
use crate::network_params;
use transparent::keys::TransparentKeyScope;
use zcash_address::{
    ToAddress,
    unified::{Encoding, Fvk, Receiver, Ufvk},
};
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_protocol::consensus::Parameters as _;

struct Fixture {
    account: AccountContext,
    full: UnifiedFullViewingKey,
    net: NetworkType,
}
impl Fixture {
    fn new(network: NetworkId, label: &str) -> Self {
        let params = network_params(network);
        let export = crate::public_test_contexts::export(network, label);
        let full = UnifiedFullViewingKey::decode(&params, &export.canonical_ufvk).unwrap();
        let account = AccountContext::from_account_export(&export).unwrap();
        Self {
            account,
            full,
            net: params.network_type(),
        }
    }
    fn hash(&self, scope: u32, index: u32) -> [u8; 20] {
        // Independent pinned full-path API, not the checker's branch-search helper.
        let public = self
            .full
            .p2pkh()
            .unwrap()
            .derive_address_pubkey(
                TransparentKeyScope::custom(scope).unwrap(),
                NonHardenedChildIndex::from_index(index).unwrap(),
            )
            .unwrap();
        match TransparentAddress::from_pubkey(&public) {
            TransparentAddress::PublicKeyHash(h) => h,
            TransparentAddress::ScriptHash(_) => panic!("public fixture kind"),
        }
    }
    fn t(&self, scope: u32, index: u32) -> String {
        ZcashAddress::from_transparent_p2pkh(self.net, self.hash(scope, index)).encode()
    }
    fn o(&self, scope: Scope) -> Receiver {
        Receiver::Orchard(
            self.full
                .orchard()
                .unwrap()
                .address_at(4096u32, scope)
                .to_raw_address_bytes(),
        )
    }
    fn s(&self, scope: Scope) -> Receiver {
        self.s_at(scope, 0)
    }
    fn s_at(&self, scope: Scope, start: u32) -> Receiver {
        let key = self.full.sapling().unwrap();
        let (_, external) = key
            .find_address(zip32::DiversifierIndex::from(start))
            .unwrap();
        let diversifier = *external.diversifier();
        let address = match scope {
            Scope::External => external,
            Scope::Internal => key.diversified_change_address(diversifier).unwrap(),
        };
        Receiver::Sapling(address.to_bytes())
    }
    fn ua(&self, items: Vec<Receiver>) -> String {
        unified::Address::try_from_items(
            unified::Revision::R0,
            items.into_iter().map(unified::Uitem::Data).collect(),
        )
        .unwrap()
        .encode(&self.net)
    }
    fn check(&self, address: &str) -> AddressVerification {
        verify_address(&self.account, address, |_| true).unwrap()
    }
}
fn fixtures() -> impl Iterator<Item = Fixture> {
    [NetworkId::Mainnet, NetworkId::Testnet]
        .into_iter()
        .map(|net| Fixture::new(net, "address"))
}
fn other(code: u32, length: usize) -> Receiver {
    Receiver::Unknown {
        typecode: code,
        data: vec![0x42; length],
    }
}

#[test]
fn contract_discriminants_and_masks_are_fixed() {
    assert_eq!(
        [
            RecognitionCategory::Valid as u32,
            RecognitionCategory::TooLong as u32,
            RecognitionCategory::Malformed as u32,
            RecognitionCategory::NotAddress as u32
        ],
        [1, 2, 3, 4]
    );
    assert_eq!(
        [
            AddressNetwork::Mainnet as u32,
            AddressNetwork::Testnet as u32,
            AddressNetwork::Regtest as u32
        ],
        [1, 2, 3]
    );
    assert_eq!(
        [
            AddressKind::Ua as u32,
            AddressKind::P2pkh as u32,
            AddressKind::P2sh as u32,
            AddressKind::Tex as u32,
            AddressKind::Sapling as u32,
            AddressKind::Sprout as u32
        ],
        [1, 2, 3, 4, 5, 6]
    );
    assert_eq!(
        [
            ComponentState::Absent as u32,
            ComponentState::OwnedReceive as u32,
            ComponentState::OwnedChange as u32,
            ComponentState::Foreign as u32,
            ComponentState::NotFoundInWindow as u32,
            ComponentState::NotChecked as u32
        ],
        [0, 1, 2, 3, 4, 5]
    );
    assert_eq!(
        [
            AddressVerdict::OwnedReceive as u32,
            AddressVerdict::OwnedChange as u32,
            AddressVerdict::OwnedMixed as u32,
            AddressVerdict::Foreign as u32,
            AddressVerdict::Inconclusive as u32,
            AddressVerdict::Partial as u32,
            AddressVerdict::MixedMismatch as u32,
            AddressVerdict::Unsupported as u32,
            AddressVerdict::WrongNetwork as u32,
            AddressVerdict::UnavailableNetwork as u32
        ],
        [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    );
    assert_eq!([ORCHARD, P2PKH, SAPLING, P2SH, OTHER], [1, 2, 4, 8, 16]);
}
#[test]
fn transparent_receive_change_edges_and_actual_work_counts() {
    for f in fixtures() {
        for scope in [0, 1] {
            for index in [0, 255, 256] {
                let encoded = f.t(scope, index);
                let mut last = CheckProgress {
                    branch_derivations: 0,
                    child_derivations: 0,
                };
                let result = verify_address(&f.account, &encoded, |p| {
                    last = p;
                    true
                })
                .unwrap();
                let expected = if index == 256 {
                    AddressVerdict::Inconclusive
                } else if scope == 0 {
                    AddressVerdict::OwnedReceive
                } else {
                    AddressVerdict::OwnedChange
                };
                assert_eq!(result.verdict(), expected);
                assert_eq!(result.original_address(), encoded);
                assert_eq!(result.evidence().search_limit, 256);
                assert_eq!(
                    last.child_derivations,
                    if index == 256 {
                        512
                    } else {
                        scope * 256 + index + 1
                    }
                );
                assert_eq!(
                    last.branch_derivations,
                    if index < 256 && scope == 0 { 1 } else { 2 }
                );
            }
        }
    }
}
#[test]
fn tex_matches_public_hash_without_rewriting_original() {
    for f in fixtures() {
        for scope in [0, 1] {
            let text = ZcashAddress::from_tex(f.net, f.hash(scope, 255)).encode();
            let result = f.check(&text);
            assert_eq!(result.original_address(), text);
            assert_eq!(result.evidence().kind, AddressKind::Tex);
            assert_eq!(result.verdict(), f.check(&f.t(scope, 255)).verdict());
        }
    }
}
#[test]
fn wrong_network_and_regtest_do_no_derivation_or_ownership_work() {
    for f in fixtures() {
        let other_net = if f.net == NetworkType::Main {
            NetworkType::Test
        } else {
            NetworkType::Main
        };
        for net in [other_net, NetworkType::Regtest] {
            for address in [
                unified::Address::try_from_items(
                    zcash_address::unified::Revision::R0,
                    vec![f.o(Scope::External)]
                        .into_iter()
                        .map(zcash_address::unified::Uitem::Data)
                        .collect(),
                )
                .unwrap()
                .encode(&net),
                ZcashAddress::from_tex(net, f.hash(0, 0)).encode(),
            ] {
                let recognized = recognize_address(&address).unwrap();
                assert_eq!(recognized.detected_network, Some(net.into()));
                let result = verify_address(&f.account, &address, |p| {
                    assert_eq!(p.child_derivations, 0);
                    assert_eq!(p.branch_derivations, 0);
                    true
                })
                .unwrap();
                assert_eq!(
                    result.verdict(),
                    if net == NetworkType::Regtest {
                        AddressVerdict::UnavailableNetwork
                    } else {
                        AddressVerdict::WrongNetwork
                    }
                );
                assert_eq!(result.evidence().search_limit, 0);
                assert!(matches!(
                    result.evidence().orchard_state,
                    ComponentState::Absent | ComponentState::NotChecked
                ));
                assert!(matches!(
                    result.evidence().transparent_state,
                    ComponentState::Absent | ComponentState::NotChecked
                ));
            }
        }
    }
}
#[test]
fn orchard_receive_change_foreign_and_transparent_foreign_is_inconclusive() {
    for f in fixtures() {
        for (scope, expected) in [
            (Scope::External, AddressVerdict::OwnedReceive),
            (Scope::Internal, AddressVerdict::OwnedChange),
        ] {
            assert_eq!(f.check(&f.ua(vec![f.o(scope)])).verdict(), expected);
        }
        let foreign = Fixture::new(f.account.network(), "foreign-address");
        assert_eq!(
            f.check(&foreign.ua(vec![foreign.o(Scope::External)]))
                .verdict(),
            AddressVerdict::Foreign
        );
        assert_eq!(
            f.check(&foreign.t(0, 0)).verdict(),
            AddressVerdict::Inconclusive
        );
        let ephemeral = f
            .full
            .p2pkh()
            .unwrap()
            .derive_ephemeral_ivk()
            .unwrap()
            .derive_ephemeral_address(NonHardenedChildIndex::ZERO)
            .unwrap()
            .to_zcash_address(f.net)
            .encode();
        assert_eq!(f.check(&ephemeral).verdict(), AddressVerdict::Inconclusive);
    }
}

#[test]
fn sapling_receive_change_and_foreign_are_exact() {
    for f in fixtures() {
        for start in [0, 4096, 65_535] {
            for (scope, expected) in [
                (Scope::External, AddressVerdict::OwnedReceive),
                (Scope::Internal, AddressVerdict::OwnedChange),
            ] {
                let receiver = f.s_at(scope, start);
                let bytes = match receiver {
                    Receiver::Sapling(bytes) => bytes,
                    _ => unreachable!(),
                };
                let standalone = ZcashAddress::from_sapling(f.net, bytes).encode();
                let result = f.check(&standalone);
                assert_eq!(result.verdict(), expected);
                assert_eq!(
                    result.evidence().sapling_state,
                    match scope {
                        Scope::External => ComponentState::OwnedReceive,
                        Scope::Internal => ComponentState::OwnedChange,
                    }
                );
                assert_eq!(result.evidence().unsupported_mask, 0);
            }
        }
        let foreign = Fixture::new(f.account.network(), "foreign-address");
        let address = foreign.ua(vec![foreign.s(Scope::External)]);
        let result = f.check(&address);
        assert_eq!(result.verdict(), AddressVerdict::Foreign);
        assert_eq!(result.evidence().sapling_state, ComponentState::Foreign);
    }
}
#[test]
fn multi_receiver_truth_matrix_preserves_all_coverage() {
    for f in fixtures() {
        let foreign = Fixture::new(f.account.network(), "foreign-address");
        let t = |scope, index| Receiver::P2pkh(f.hash(scope, index));
        let cases = vec![
            (
                vec![f.o(Scope::External), t(0, 255)],
                AddressVerdict::OwnedReceive,
            ),
            (
                vec![f.o(Scope::Internal), t(1, 0)],
                AddressVerdict::OwnedChange,
            ),
            (
                vec![f.o(Scope::External), t(1, 0)],
                AddressVerdict::OwnedMixed,
            ),
            (
                vec![f.o(Scope::External), t(0, 256)],
                AddressVerdict::Inconclusive,
            ),
            (
                vec![foreign.o(Scope::External), t(0, 0)],
                AddressVerdict::MixedMismatch,
            ),
            (
                vec![foreign.o(Scope::External), t(0, 256)],
                AddressVerdict::MixedMismatch,
            ),
            (
                vec![f.o(Scope::External), f.s(Scope::External), t(0, 0)],
                AddressVerdict::OwnedReceive,
            ),
            (
                vec![f.o(Scope::External), f.s(Scope::External), t(0, 256)],
                AddressVerdict::Inconclusive,
            ),
            (
                vec![foreign.o(Scope::External), f.s(Scope::External), t(0, 0)],
                AddressVerdict::MixedMismatch,
            ),
            (
                vec![f.o(Scope::External), f.s(Scope::Internal)],
                AddressVerdict::OwnedMixed,
            ),
            (
                vec![f.s(Scope::External), t(0, 0)],
                AddressVerdict::OwnedReceive,
            ),
            (
                vec![f.s(Scope::Internal), t(0, 0)],
                AddressVerdict::OwnedMixed,
            ),
            (
                vec![f.s(Scope::External), t(0, 256)],
                AddressVerdict::Inconclusive,
            ),
            (
                vec![f.o(Scope::External), other(16, 32), other(17, 32)],
                AddressVerdict::Partial,
            ),
            (
                vec![f.o(Scope::External), t(0, 0), other(16, 32), other(17, 32)],
                AddressVerdict::Partial,
            ),
            (
                vec![other(16, 32), other(17, 32), other(18, 32)],
                AddressVerdict::Unsupported,
            ),
            (
                vec![f.o(Scope::External), Receiver::P2sh([7; 20])],
                AddressVerdict::Partial,
            ),
        ];
        for (items, expected) in cases {
            let address = f.ua(items);
            let result = f.check(&address);
            assert_eq!(result.verdict(), expected);
            assert_eq!(result.original_address(), address);
            assert_eq!(
                result.evidence().unsupported_mask,
                result.evidence().receiver_mask & UNSUPPORTED
            );
        }
    }
}
#[test]
fn recognized_address_formats_are_not_generic_unknown() {
    for f in fixtures() {
        let s = match f.s(Scope::External) {
            Receiver::Sapling(bytes) => bytes,
            _ => unreachable!(),
        };
        for address in [
            ZcashAddress::from_sapling(f.net, s).encode(),
            ZcashAddress::from_sprout(f.net, [8; 64]).encode(),
            ZcashAddress::from_transparent_p2sh(f.net, [7; 20]).encode(),
        ] {
            assert_eq!(
                recognize_address(&address).unwrap().category,
                RecognitionCategory::Valid
            );
            assert_eq!(
                f.check(&address).verdict(),
                if address.starts_with("zs") || address.starts_with("ztestsapling") {
                    AddressVerdict::OwnedReceive
                } else {
                    AddressVerdict::Unsupported
                }
            );
        }
    }
}
#[test]
fn syntax_failure_does_not_retain_network_or_receiver_metadata() {
    let f = Fixture::new(NetworkId::Mainnet, "address");
    let address = f.ua(vec![f.o(Scope::External)]);
    let mut bad = address.clone().into_bytes();
    let last = bad.last_mut().unwrap();
    *last = if *last == b'q' { b'p' } else { b'q' };
    for malformed in [
        String::from_utf8(bad).unwrap(),
        address.to_uppercase(),
        format!(" {address}"),
        format!("{address}\n"),
        "tex1bad".to_owned(),
        format!("t1{}", "a".repeat(33)),
    ] {
        let recognized = recognize_address(&malformed).unwrap();
        assert_eq!(recognized.category, RecognitionCategory::Malformed);
        assert_eq!(
            (
                recognized.detected_network,
                recognized.kind,
                recognized.receiver_mask
            ),
            (None, None, 0)
        );
        assert!(matches!(
            verify_address(&f.account, &malformed, |_| true),
            Err(AddressCheckError::NotAdmitted)
        ));
    }
    for unrelated in [
        "not a wallet QR".to_owned(),
        format!("zcash:{address}?amount=1"),
        "https://example.invalid".to_owned(),
    ] {
        assert_eq!(
            recognize_address(&unrelated).unwrap().category,
            RecognitionCategory::NotAddress
        );
    }
    assert_eq!(recognize_address(""), Err(AddressCheckError::InvalidInput));
    assert_eq!(
        recognize_address("한글"),
        Err(AddressCheckError::InvalidInput)
    );
}
#[test]
fn raw_input_edges_and_nearest_valid_size_boundaries_are_separate() {
    for length in [128, 129, 512, 513, 4096] {
        assert_eq!(
            recognize_address(&"x".repeat(length)).unwrap().category,
            RecognitionCategory::NotAddress
        );
    }
    assert_eq!(
        recognize_address(&"x".repeat(4097)),
        Err(AddressCheckError::ResourceLimit)
    );
    let f = Fixture::new(NetworkId::Mainnet, "address");
    let mut below = None;
    let mut above = None;
    let mut recognition_below = None;
    let mut recognition_above = None;
    // This fixed public UA family crosses CompactSize at the retained bound;
    // do not claim every byte length can be checksum-valid in this family.
    for bytes in 0..2600 {
        let address = f.ua(vec![f.o(Scope::External), other(16, bytes)]);
        if address.len() > 4096 {
            recognition_above = Some(address);
            break;
        }
        if address.len() <= 512 {
            below = Some(address.clone());
        } else if above.is_none() {
            above = Some(address.clone());
        }
        recognition_below = Some(address);
    }
    let below = below.unwrap();
    let above = above.unwrap();
    assert!(
        below.len() >= 507 && above.len() <= 518,
        "actual valid lengths: {} / {}",
        below.len(),
        above.len()
    );
    eprintln!(
        "public size boundary: {} / {} bytes",
        below.len(),
        above.len()
    );
    assert_eq!(
        recognize_address(&below).unwrap().category,
        RecognitionCategory::Valid
    );
    assert_eq!(f.check(&below).verdict(), AddressVerdict::Partial);
    assert_eq!(
        recognize_address(&above).unwrap().category,
        RecognitionCategory::TooLong
    );
    assert!(matches!(
        verify_address(&f.account, &above, |_| true),
        Err(AddressCheckError::ResourceLimit)
    ));
    let recognition_below = recognition_below.unwrap();
    let recognition_above = recognition_above.unwrap();
    assert!(recognition_below.len() <= 4096 && recognition_above.len() > 4096);
    assert_eq!(
        recognize_address(&recognition_below).unwrap().category,
        RecognitionCategory::TooLong
    );
    assert_eq!(
        recognize_address(&recognition_above),
        Err(AddressCheckError::ResourceLimit)
    );
    eprintln!(
        "public recognition boundary: {} / {} bytes",
        recognition_below.len(),
        recognition_above.len()
    );
}
#[test]
fn cancellation_before_work_each_chunk_and_before_completion_returns_no_result() {
    let f = Fixture::new(NetworkId::Mainnet, "address");
    let full_miss = f.t(0, 256);
    for boundary in [0, 8, 16, 256, 264, 512] {
        let mut observed = 0;
        let result = verify_address(&f.account, &full_miss, |p| {
            observed = p.child_derivations;
            p.child_derivations < boundary
        });
        assert!(matches!(result, Err(AddressCheckError::Cancelled)));
        assert_eq!(observed, boundary);
    }
    let mut observed = 0;
    let result = verify_address(&f.account, &f.t(0, 0), |p| {
        observed = p.child_derivations;
        observed == 0
    });
    assert!(matches!(result, Err(AddressCheckError::Cancelled)));
    assert_eq!(observed, 1);
    let mut calls = 0;
    let result = verify_address(&f.account, &f.ua(vec![f.o(Scope::External)]), |_| {
        calls += 1;
        calls == 1
    });
    assert!(matches!(result, Err(AddressCheckError::Cancelled)));
    assert_eq!(calls, 2);
}
fn check_transparent_only_ua(f: &Fixture, receiver: Receiver, mask: u32, verdict: AddressVerdict) {
    use unified::{Revision, Uitem};

    let item = Uitem::Data(receiver);
    assert!(unified::Address::try_from_items(Revision::R0, vec![item.clone()]).is_err());
    let ua = unified::Address::try_from_items(Revision::R2, vec![item]).unwrap();
    for net in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        let address = ua.encode(&net);
        let recognized = recognize_address(&address).unwrap();
        assert_eq!(recognized.category, RecognitionCategory::Valid);
        assert_eq!(recognized.kind, Some(AddressKind::Ua));
        assert_eq!(recognized.detected_network, Some(net.into()));
        assert_eq!(recognized.receiver_mask, mask);
        let search = net == f.net && mask == P2PKH;
        let result = verify_address(&f.account, &address, |progress| {
            if !search {
                assert_eq!(progress.branch_derivations, 0);
                assert_eq!(progress.child_derivations, 0);
            }
            true
        })
        .unwrap();
        let evidence = result.evidence();
        assert_eq!(evidence.kind, AddressKind::Ua);
        assert_eq!(evidence.receiver_mask, mask);
        assert_eq!(evidence.unsupported_mask, mask & P2SH);
        assert_eq!(
            evidence.search_limit,
            if search { TRANSPARENT_SEARCH_LIMIT } else { 0 }
        );
        assert_eq!(
            result.verdict(),
            if net == f.net {
                verdict
            } else if net == NetworkType::Regtest {
                AddressVerdict::UnavailableNetwork
            } else {
                AddressVerdict::WrongNetwork
            }
        );
    }
}

#[test]
fn r2_lone_p2pkh_checks_both_scopes_and_keeps_a_bounded_miss_inconclusive() {
    for f in fixtures() {
        for (scope, index, verdict) in [
            (0, 0, AddressVerdict::OwnedReceive),
            (1, 0, AddressVerdict::OwnedChange),
            (0, TRANSPARENT_SEARCH_LIMIT, AddressVerdict::Inconclusive),
        ] {
            check_transparent_only_ua(&f, Receiver::P2pkh(f.hash(scope, index)), P2PKH, verdict);
        }
    }
}

#[test]
fn r2_lone_p2sh_never_establishes_ownership_even_with_an_owned_key_hash() {
    for f in fixtures() {
        check_transparent_only_ua(
            &f,
            Receiver::P2sh(f.hash(0, 0)),
            P2SH,
            AddressVerdict::Unsupported,
        );
    }
}

#[test]
fn newly_recognized_pq_receivers_and_metadata_do_not_establish_ordinary_ownership() {
    use unified::{MetadataItem, PqReceiver, PqScheme, Revision, Uitem};

    for f in fixtures() {
        for extra in [
            Uitem::Data(Receiver::PqTransparent(PqReceiver::new(
                PqScheme::Bonsai,
                [0x42; 32],
            ))),
            Uitem::Metadata(MetadataItem::ExpiryHeight(3_685_000)),
        ] {
            let address = unified::Address::try_from_items(
                Revision::R2,
                vec![Uitem::Data(f.o(Scope::External)), extra],
            )
            .unwrap()
            .encode(&f.net);
            let checked = f.check(&address);
            // The Orchard receiver is owned, but unsupported coverage prevents
            // a whole-address ownership result under the existing policy.
            assert_eq!(checked.verdict(), AddressVerdict::Partial);
            assert_eq!(checked.evidence().unsupported_mask & OTHER, OTHER);
        }
    }
}

#[test]
fn a_revision_two_ufvk_cannot_change_the_canonical_account_identity() {
    let f = Fixture::new(NetworkId::Mainnet, "address");
    let encoded = f
        .full
        .encode_revision(&network_params(NetworkId::Mainnet), unified::Revision::R2)
        .unwrap();
    let commitment =
        vizor_vault_protocol::compute_account_commitment(NetworkId::Mainnet, 0, &encoded).unwrap();
    assert!(AccountContext::from_ufvk(NetworkId::Mainnet, &encoded, commitment).is_err());
}

#[test]
fn orchard_only_account_context_is_rejected_before_address_checks() {
    let f = Fixture::new(NetworkId::Mainnet, "address");
    let o = Ufvk::try_from_items(
        zcash_address::unified::Revision::R0,
        vec![Fvk::Orchard(f.full.orchard().unwrap().to_bytes())]
            .into_iter()
            .map(zcash_address::unified::Uitem::Data)
            .collect(),
    )
    .unwrap()
    .encode(&f.net);
    let commitment =
        vizor_vault_protocol::compute_account_commitment(NetworkId::Mainnet, 0, &o).unwrap();
    assert!(AccountContext::from_ufvk(NetworkId::Mainnet, &o, commitment).is_err());
}
#[test]
fn evidence_rejects_impossible_states_and_never_verifies_unsupported_coverage() {
    let states = [
        ComponentState::Absent,
        ComponentState::OwnedReceive,
        ComponentState::OwnedChange,
        ComponentState::Foreign,
        ComponentState::NotFoundInWindow,
        ComponentState::NotChecked,
    ];
    for mask in 0..64 {
        for o in states {
            for s in states {
                for t in states {
                    for bound in [0, 1, 255, 256] {
                        let e = AddressEvidence {
                            kind: AddressKind::Ua,
                            active_network: AddressNetwork::Mainnet,
                            detected_network: AddressNetwork::Mainnet,
                            receiver_mask: mask,
                            orchard_state: o,
                            sapling_state: s,
                            transparent_state: t,
                            unsupported_mask: mask & UNSUPPORTED,
                            search_limit: bound,
                        };
                        if let Ok(v) = e.verdict() {
                            assert_ne!(mask & (P2PKH | P2SH), P2PKH | P2SH);
                            assert_ne!(t, ComponentState::Foreign);
                            assert_ne!(o, ComponentState::NotFoundInWindow);
                            assert_eq!(bound, if mask & P2PKH != 0 { 256 } else { 0 });
                            if matches!(
                                v,
                                AddressVerdict::OwnedReceive
                                    | AddressVerdict::OwnedChange
                                    | AddressVerdict::OwnedMixed
                            ) {
                                assert_eq!(e.unsupported_mask, 0);
                                assert!(states_match_presence(mask, o, s, t));
                            }
                            if v == AddressVerdict::Foreign {
                                assert!(mask == ORCHARD || mask == SAPLING);
                            }
                        }
                    }
                }
            }
        }
    }
    let f = Fixture::new(NetworkId::Mainnet, "address");
    let mut e = *f.check(&f.ua(vec![f.o(Scope::External)])).evidence();
    e.unsupported_mask = OTHER;
    assert_eq!(e.verdict(), Err(AddressCheckError::InvalidEvidence));
    e.unsupported_mask = 0;
    e.active_network = AddressNetwork::Regtest;
    assert_eq!(e.verdict(), Err(AddressCheckError::InvalidEvidence));
    e.active_network = AddressNetwork::Mainnet;
    e.detected_network = AddressNetwork::Testnet;
    assert_eq!(e.verdict(), Err(AddressCheckError::InvalidEvidence));
    e.orchard_state = ComponentState::NotChecked;
    assert_eq!(e.verdict().unwrap(), AddressVerdict::WrongNetwork);
    e.search_limit = 256;
    assert_eq!(e.verdict(), Err(AddressCheckError::InvalidEvidence));
}
fn states_match_presence(
    mask: u32,
    o: ComponentState,
    s: ComponentState,
    t: ComponentState,
) -> bool {
    (mask & ORCHARD == 0 || o.owned())
        && (mask & SAPLING == 0 || s.owned())
        && (mask & P2PKH == 0 || t.owned())
}

#[test]
fn active_public_passphrase_context_is_not_replaced_by_base_context() {
    let base = Fixture::new(NetworkId::Mainnet, "passphrase-base");
    let hidden = Fixture::new(NetworkId::Mainnet, "passphrase-hidden");
    assert_eq!(
        hidden.check(&hidden.t(0, 0)).verdict(),
        AddressVerdict::OwnedReceive
    );
    assert_eq!(
        base.check(&hidden.t(0, 0)).verdict(),
        AddressVerdict::Inconclusive
    );
    assert_eq!(
        hidden.check(&base.t(0, 0)).verdict(),
        AddressVerdict::Inconclusive
    );
}

#[test]
fn standard_ua_lengths_are_from_real_encodings_on_both_networks() {
    for f in fixtures() {
        let offset = if f.net == NetworkType::Main { 0 } else { 4 };
        for (items, length) in [
            (vec![f.o(Scope::External)], 106),
            (
                vec![f.o(Scope::External), Receiver::P2pkh(f.hash(0, 0))],
                141,
            ),
            (vec![f.o(Scope::External), f.s(Scope::External)], 178),
            (
                vec![
                    f.o(Scope::External),
                    f.s(Scope::External),
                    Receiver::P2pkh(f.hash(0, 0)),
                ],
                213,
            ),
        ] {
            let address = f.ua(items);
            assert_eq!(address.len(), length + offset);
            assert_eq!(
                recognize_address(&address).unwrap().category,
                RecognitionCategory::Valid
            );
        }
    }
}

#[test]
fn invalid_public_key_is_unavailable_not_partial_or_foreign() {
    let mut f = Fixture::new(NetworkId::Mainnet, "address");
    let address = f.ua(vec![f.o(Scope::External), Receiver::P2pkh(f.hash(0, 0))]);
    f.account.transparent_account_pubkey = [0; 65];
    assert!(matches!(
        verify_address(&f.account, &address, |_| true),
        Err(AddressCheckError::Unavailable)
    ));
}

#[test]
fn invalid_known_receiver_payloads_do_not_become_foreign_or_supported() {
    let f = Fixture::new(NetworkId::Mainnet, "address");
    for receiver in [Receiver::Orchard([255; 43]), Receiver::Sapling([255; 43])] {
        let address = f.ua(vec![receiver]);
        let recognized = recognize_address(&address).unwrap();
        assert_eq!(recognized.category, RecognitionCategory::Malformed);
        assert_eq!(
            (
                recognized.kind,
                recognized.detected_network,
                recognized.receiver_mask
            ),
            (None, None, 0)
        );
        assert!(matches!(
            verify_address(&f.account, &address, |_| true),
            Err(AddressCheckError::NotAdmitted)
        ));
    }
}

#[test]
fn public_points_stop_at_cancellation_and_rehash_in_branch_order() {
    let f = Fixture::new(NetworkId::Testnet, "address");
    let boundary_hit = f.t(0, 7);
    let result = verify_address(&f.account, &boundary_hit, |p| p.child_derivations < 8);
    assert!(matches!(result, Err(AddressCheckError::Cancelled)));
    let [outside, inside] = &f.account.transparent_children;
    let keys = outside.0.get().unwrap();
    assert!(keys[..8].iter().all(|k| k.get().is_some()));
    assert!(keys[8..].iter().all(|k| k.get().is_none()));
    assert!(inside.0.get().is_none());

    for address in [f.t(1, 7), boundary_hit, f.t(0, 0), f.t(1, 7)] {
        let mut trace = Vec::new();
        let verified = verify_address(&f.account, &address, |p| {
            trace.push((p.branch_derivations, p.child_derivations));
            true
        })
        .unwrap();
        let (branch, last, verdict) = if address == f.t(1, 7) {
            (2, 264, AddressVerdict::OwnedChange)
        } else if address == f.t(0, 7) {
            (1, 8, AddressVerdict::OwnedReceive)
        } else {
            (1, 1, AddressVerdict::OwnedReceive)
        };
        let mut expected = vec![(0, 0)];
        expected.extend(
            (8..=last)
                .step_by(8)
                .map(|n| (if n <= 256 { 1 } else { 2 }, n)),
        );
        expected.push((branch, last));
        assert_eq!(trace, expected);
        assert_eq!(verified.verdict(), verdict);
        assert_eq!(verified.original_address(), address);
    }
}

#[test]
fn every_cached_public_point_matches_pinned_derivation_in_both_windows_and_networks() {
    for f in fixtures() {
        let miss = f.t(0, TRANSPARENT_SEARCH_LIMIT);
        let mut expected = vec![(0, 0)];
        expected.extend(
            (CHECK_INTERVAL..=2 * TRANSPARENT_SEARCH_LIMIT)
                .step_by(CHECK_INTERVAL as usize)
                .map(|n| (if n <= TRANSPARENT_SEARCH_LIMIT { 1 } else { 2 }, n)),
        );
        expected.push((2, 2 * TRANSPARENT_SEARCH_LIMIT));
        for _ in 0..2 {
            let mut trace = Vec::new();
            let verified = verify_address(&f.account, &miss, |p| {
                trace.push((p.branch_derivations, p.child_derivations));
                true
            })
            .unwrap();
            assert_eq!(verified.verdict(), AddressVerdict::Inconclusive);
            assert_eq!(trace, expected);
        }
        for (scope, children) in f.account.transparent_children.iter().enumerate() {
            let window = children.0.get().unwrap();
            for (index, slot) in window.iter().enumerate() {
                let point = secp256k1::PublicKey::from_slice(slot.get().unwrap().as_slice())
                    .expect("cached compressed public key");
                assert_eq!(
                    TransparentAddress::from_pubkey(&point),
                    TransparentAddress::PublicKeyHash(f.hash(scope as u32, index as u32))
                );
            }
        }
        // A warmed hit in any position must still end at its exact child index.
        for scope in 0..2 {
            for lane in 0..CHECK_INTERVAL {
                let index = TRANSPARENT_SEARCH_LIMIT - CHECK_INTERVAL + lane;
                let address = f.t(scope, index);
                let mut trace = Vec::new();
                verify_address(&f.account, &address, |p| {
                    trace.push((p.branch_derivations, p.child_derivations));
                    true
                })
                .unwrap();
                let visited = scope * TRANSPARENT_SEARCH_LIMIT + index + 1;
                let mut prefix = expected[..1 + (visited / CHECK_INTERVAL) as usize].to_vec();
                prefix.push((scope + 1, visited));
                assert_eq!(trace, prefix);
            }
        }
    }
}
