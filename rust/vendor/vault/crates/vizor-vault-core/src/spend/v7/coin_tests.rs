use super::*;
use crate::{
    signing_account::SigningAccountContext,
    signing_member::SigningMemberRef,
    signing_round_verification::{
        SigningRoundLimits, SigningRoundPrepareError, SigningRoundReviewBinding,
        compute_candidate_review, prepare_request,
    },
};
use vizor_vault_protocol::{
    ActionSignature, logical_manifest::LogicalOperationId, signing_round::*,
};
use vizor_vault_test_host::pq_wallet::{COIN_VALUE, Output, Payment, PqWallet, Receiver};

fn fixture() -> (
    PqWallet,
    SigningAccountContext,
    SpendPolicy,
    SigningRoundLimits,
) {
    fixture_on(NetworkId::Testnet)
}

fn fixture_on(
    network: NetworkId,
) -> (
    PqWallet,
    SigningAccountContext,
    SpendPolicy,
    SigningRoundLimits,
) {
    let w = PqWallet::public_on(network, "").unwrap();
    let export =
        vizor_vault_test_host::round_fixture::account_from_seed(network, w.seed()).unwrap();
    (
        w,
        SigningAccountContext::from_account_export(&export).unwrap(),
        SpendPolicy::provisional_exact(network, crate::SupportedConsensusBranch::Nu8),
        SigningRoundLimits::for_signing_request().unwrap(),
    )
}
fn round(c: &SigningAccountContext, bytes: &[&[u8]]) -> SigningRoundRequest {
    let account = c.account_context().account_commitment();
    let network = c.account_context().network();
    let children = bytes
        .iter()
        .enumerate()
        .map(|(i, b)| {
            SigningRoundRequestChild::new(
                i as u32,
                SigningRequest::new(
                    RequestId::new([i as u8 + 1; 32]),
                    network,
                    account,
                    b.to_vec(),
                )
                .unwrap(),
            )
        })
        .collect();
    SigningRoundRequest::new(LogicalOperationId::new([9; 32]), network, account, children).unwrap()
}
#[test]
fn every_bonsai_field_and_order_bind_the_independent_review() {
    let (w, c, p, l) = fixture();
    let mut payment = w.payment().unwrap();
    payment.inputs.push(w.input(1).unwrap());
    let r = round(&c, &[&w.build(&payment).unwrap().pczt]);
    let member = || {
        c.validate_member(p, r.children()[0].request(), SpendScope::Single)
            .unwrap()
    };
    let binding = |m: &ValidatedSpend| -> SigningRoundReviewBinding {
        compute_candidate_review(&r, &[(0, SigningMemberRef::Payment(m))], &l)
            .unwrap()
            .binding()
    };
    let approved = prepare_request(&c, p, r.clone(), l).unwrap();
    let original = binding(&member());
    for field in 0..9 {
        let mut m = member();
        assert_eq!(m.review.shielded_sighash, [0; 32]);
        let inputs = &mut m.review.quantum_safe_inputs;
        let row = &mut inputs[0];
        match field {
            0 => row.receiver_kind = ReceiverKind::Transparent,
            1 => row.action_index += 1,
            2 => row.prevout_txid[0] ^= 1,
            3 => row.prevout_index += 20,
            4 => row.value_zat += 1,
            5 => row.commitment[0] ^= 1,
            6 => row.key_index += 1,
            7 => row.digest[0] ^= 1,
            _ => inputs.swap(0, 1),
        }
        // Keep Hreq, the verified graph and every other review fact fixed.
        m.review_hash = ReviewHash::new(hash_review(&m.review).unwrap());
        if field == 4 {
            // Altering a value also invalidates conservation. Hold the aggregate
            // constant to isolate the member hash in the independent binding.
            m.review.quantum_safe_inputs[0].value_zat -= 1;
        }
        assert_ne!(original, binding(&m), "{field}");
        if field == 4 {
            m.review.quantum_safe_inputs[0].value_zat += 1;
        }
        assert!(
            bonsai::sign_coin_member(
                m,
                approved
                    .review()
                    .approved_payment_member(original, 0)
                    .unwrap(),
                w.seed()
            )
            .is_err()
        );
    }
}
#[test]
fn coin_payments_refuse_a_sealed_memo_on_an_external_zero_output() {
    let (w, c, p, l) = fixture();
    let mut payment = w.shield().unwrap();
    payment.outputs.push(Output {
        to: Receiver::Ironwood,
        value: Some(0),
        origin: None,
    });
    payment.memo = b"hello".to_vec();
    let bytes = w.build(&payment).unwrap().pczt;
    assert!(matches!(
        prepare_request(&c, p, round(&c, &[&bytes]), l),
        Err(SigningRoundPrepareError::InvalidTransaction(
            SpendError::UnreviewableMemo
        ))
    ));
}

#[test]
fn a_transparent_only_unified_address_must_match_the_paid_script() {
    use zcash_address::unified::{Address as Unified, Encoding, Receiver as Item, Revision, Uitem};
    let (w, c, p, l) = fixture();
    let mut payment = w.payment().unwrap();
    payment.outputs[0].to = Receiver::PublicKeyHash([7; 20]);
    for hash in [[7; 20], [8; 20]] {
        let address = Unified::try_from_items(Revision::R2, vec![Uitem::Data(Item::P2pkh(hash))])
            .unwrap()
            .encode(&crate::network_params(NetworkId::Testnet).network_type());
        let payment = w
            .build_with_transparent_address(&payment, address.clone())
            .unwrap();
        let checked = prepare_request(&c, p, round(&c, &[&payment.pczt]), l);
        if hash == [7; 20] {
            assert_eq!(
                checked
                    .unwrap()
                    .member_reviews()
                    .next()
                    .unwrap()
                    .1
                    .payment()
                    .unwrap()
                    .outputs[0]
                    .address,
                address
            );
        } else {
            assert!(checked.is_err());
        }
    }
}

#[test]
fn sixteen_coins_preserve_the_entered_ironwood_address_and_require_the_paid_receiver() {
    use zcash_address::unified::{Address as Unified, Encoding, Receiver as Item, Revision, Uitem};
    for network in [NetworkId::Testnet, NetworkId::Mainnet] {
        let (w, c, p, l) = fixture_on(network);
        let mut payment = w.shield().unwrap();
        payment.inputs = vec![w.input(0).unwrap(); 16];
        payment.outputs[0].to = Receiver::Ironwood;
        let bytes = w.build(&payment).unwrap().pczt;
        let entered = w.ironwood_recipient().unwrap();
        let tag = postcard::to_allocvec(&Some(&entered)).unwrap();
        let offset = bytes.windows(tag.len()).position(|w| w == tag).unwrap();
        let restate = |address: Option<&str>| {
            let mut bytes = bytes.clone();
            bytes.splice(
                offset..offset + tag.len(),
                postcard::to_allocvec(&address).unwrap(),
            );
            bytes
        };
        let net = crate::network_params(network).network_type();
        let original = c
            .validate_member(p, &request_for(&c, &bytes), SpendScope::Single)
            .unwrap();
        let row = &original.review().outputs[0];
        assert_eq!(row.address, entered);
        let receiver = Item::Orchard(row.receiver.as_slice().try_into().unwrap());
        for revision in [Revision::R0, Revision::R2] {
            for multiple in [false, true] {
                let mut items = vec![Uitem::Data(receiver.clone())];
                if multiple {
                    items.push(Uitem::Data(Item::P2pkh([7; 20])));
                    items.push(Uitem::Data(Item::Sapling(
                        c.account_context()
                            .sapling_dfvk()
                            .default_address()
                            .1
                            .to_bytes(),
                    )));
                }
                let address = Unified::try_from_items(revision, items)
                    .unwrap()
                    .encode(&net);
                let bytes = restate(Some(&address));
                let checked = prepare_request(&c, p, round(&c, &[&bytes]), l).unwrap();
                assert_eq!(
                    checked
                        .member_reviews()
                        .next()
                        .unwrap()
                        .1
                        .payment()
                        .unwrap()
                        .outputs[0]
                        .address,
                    address
                );
            }
        }
        let wrong = crate::orchard_only_address(
            network,
            &c.account_context()
                .orchard_fvk
                .address_at(0u32, Scope::External),
        );
        for bad in [None, Some(wrong.as_str()), Some("invalid")] {
            assert!(prepare_request(&c, p, round(&c, &[&restate(bad)]), l).is_err());
        }
    }
}

#[test]
fn shielding_signs_the_same_effects_with_both_dummy_paths_or_neither() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let (w, c, p, l) = fixture_on(network);
        let original = w.build(&w.shield().unwrap()).unwrap().pczt;
        let parsed = V3Pczt::parse_on_device(
            &original,
            crate::consensus_parameters::network_parameters(network).network_type(),
        )
        .unwrap();
        let bundle = parsed.ironwood_bundle().unwrap().unwrap();
        let mut compact = original.clone();
        for (i, action) in bundle.actions().iter().enumerate() {
            let path = action.spend().witness().as_ref().unwrap();
            let mut encoded = vec![1];
            encoded.extend(postcard::to_allocvec(&path.position()).unwrap());
            for node in path.auth_path() {
                encoded.extend(node.to_bytes());
            }
            let at = compact
                .windows(encoded.len())
                .position(|b| b == encoded)
                .unwrap();
            compact.splice(at..at + encoded.len(), [0]);
            if i == 0 {
                assert!(prepare_request(&c, p, round(&c, &[&compact]), l).is_err());
            }
        }
        assert!((2050..=2058).contains(&(original.len() - compact.len())));
        let sign = |bytes: &[u8]| {
            let request = round(&c, &[bytes]);
            let checked = prepare_request(&c, p, request.clone(), l).unwrap();
            let member = c
                .validate_member(p, request.children()[0].request(), SpendScope::Single)
                .unwrap();
            let approval = checked
                .review()
                .approved_payment_member(checked.review().binding(), 0)
                .unwrap();
            let signatures = bonsai::sign_coin_member(member, approval, w.seed()).unwrap();
            (checked.review().binding(), signatures)
        };
        let (full_binding, full_signatures) = sign(&original);
        let (compact_binding, compact_signatures) = sign(&compact);
        assert_ne!(full_binding, compact_binding);
        assert_eq!(full_signatures, compact_signatures);
    }
}

#[test]
fn ironwood_binding_only_with_a_bundle() {
    let (w, c, p, l) = fixture();
    let mut hashes = vec![];
    for (plan, shielded) in [(w.shield().unwrap(), true), (w.payment().unwrap(), false)] {
        let r = round(&c, &[&w.build(&plan).unwrap().pczt]);
        let prepared = prepare_request(&c, p, r, l).unwrap();
        let review = prepared
            .member_reviews()
            .next()
            .unwrap()
            .1
            .payment()
            .unwrap();
        assert_eq!(review.shielded_sighash != [0; 32], shielded);
        hashes.push(prepared.review().binding());
    }
    assert_ne!(hashes[0], hashes[1]);
}
#[test]
fn sixteen_coin_round_verifies_and_selects_the_large_response_budget() {
    let (w, c, p, l) = fixture();
    let (_, signed, original) = vizor_vault_test_host::pq_wallet::pq16_fixture().unwrap();
    let r = round(&c, &[&original.pczt]);
    let checked = prepare_request(&c, p, r.clone(), l).unwrap();
    let projected = checked.response_projection(882).unwrap();
    assert_eq!(projected.fragment_count(), 142);
    let signatures = signed.children()[0].signatures().to_vec();
    let member = || {
        c.validate_member(p, r.children()[0].request(), SpendScope::Single)
            .unwrap()
    };
    let approval = || {
        checked
            .review()
            .approved_payment_member(checked.review().binding(), 0)
            .unwrap()
    };
    let account = PqAccount {
        account_index: c.account_context().account_index(),
        network: c.account_context().network(),
        commitment: c.account_context().account_commitment(),
        seed_fingerprint: c.transparent_context().seed_fingerprint(),
        transparent_account: c.account_context().transparent_account_pubkey(),
        orchard_viewing_key: c.account_context().orchard_fvk_bytes(),
    };
    let absent = bonsai::ProvenPqOwnKeys::prove(w.seed(), account, &[]).unwrap();
    assert_eq!(
        absent.sign_coin_member(member(), approval()),
        Err(PqError::NotOwned)
    );
    let validated = member();
    let proof =
        bonsai::ProvenPqOwnKeys::prove(w.seed(), account, validated.pq_own_key_claims()).unwrap();
    // The host fixture signs independently and sequentially. Compare bytes and ordinals.
    assert_eq!(
        proof.sign_coin_member(member(), approval()).unwrap(),
        signatures
    );
    let response = SigningRoundResponse::new_for_pending(
        &r,
        ReviewHash::new(*checked.review().binding().as_bytes()),
        vec![SigningRoundResponseItem::new(signatures)],
        Vec::new(),
        true,
    )
    .unwrap();
    let mut body = response.encode().unwrap();
    assert_eq!(body.len(), projected.canonical_bytes());
    let encoder =
        vizor_vault_protocol::QrFrameEncoder::for_signing_round_response(&response, 882).unwrap();
    let mut ordinary = SigningRoundResponseReassembler::for_pending_untimed(false);
    let mut wide = SigningRoundResponseReassembler::for_pending_untimed(true);
    let now = std::time::Duration::ZERO;
    for n in 1..=142 {
        let frame = Zeroizing::new(encoder.frame_with_sequence(n).unwrap());
        if n == 1 {
            assert!(ordinary.receive(&frame, now).is_err());
        }
        let result = wide.receive(&frame, now).unwrap();
        if n == 142 {
            assert!(matches!(result,SigningRoundResponseReceiveStatus::Complete(r) if *r==response))
        }
    }
    checked.verify_response(&body).unwrap();
    *body.last_mut().unwrap() ^= 1;
    assert!(
        prepare_request(&c, p, r, l)
            .unwrap()
            .verify_response(&body)
            .is_err()
    );
    let mut plan = w.payment().unwrap();
    plan.inputs[0].claimed_outpoint = Some(([42; 32], 0));
    let other = w.build(&plan).unwrap();
    assert!(matches!(
        prepare_request(&c, p, round(&c, &[&original.pczt, &other.pczt]), l),
        Err(SigningRoundPrepareError::ResourceLimit)
    ));
}
/// What a producer knows before it shields this many coins.
fn shielding_plan(coins: usize) -> (SpendShape, CompactSignerView) {
    (
        SpendShape {
            ironwood_actions: 2,
            quantum_safe_inputs: coins,
            transparent_actions: coins,
            required_signatures: coins,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 1,
            },
            ..SpendShape::default()
        },
        CompactSignerView {
            version_7_actions: 2,
            quantum_safe_inputs: coins,
            ..CompactSignerView::default()
        },
    )
}

#[test]
fn sixteen_shielded_coins_plan_and_sign_and_seventeen_are_refused() {
    let (w, c, p, l) = fixture();
    let most = vizor_vault_protocol::signing_limits::MAX_PQ_INPUTS;
    assert_eq!(most, 16);
    let shield = |coins| {
        let mut payment = w.shield().unwrap();
        payment.inputs = vec![w.input(0).unwrap(); coins];
        w.build(&payment).unwrap()
    };
    let plans = |coins| CompactSignerView::fit_one_request(&p, &[shielding_plan(coins)]);

    assert!(plans(most));
    let unsigned = shield(most);
    let bound = shielding_plan(most).1.upper_bound_bytes().unwrap();
    assert!(unsigned.pczt.len() <= bound);
    let r = round(&c, &[&unsigned.pczt]);
    let checked = prepare_request(&c, p, r.clone(), l).unwrap();
    let started = std::time::Instant::now();
    let signatures = bonsai::sign_coin_member(
        c.validate_member(p, r.children()[0].request(), SpendScope::Single)
            .unwrap(),
        checked
            .review()
            .approved_payment_member(checked.review().binding(), 0)
            .unwrap(),
        w.seed(),
    )
    .unwrap();
    eprintln!("pq16_sign_us={}", started.elapsed().as_micros());
    assert_eq!(signatures.len(), most);
    let response = SigningRoundResponse::new_for_pending(
        &r,
        ReviewHash::new(*checked.review().binding().as_bytes()),
        vec![SigningRoundResponseItem::new(signatures)],
        Vec::new(),
        true,
    )
    .unwrap();
    checked
        .verify_response(&response.encode().unwrap())
        .unwrap();

    assert!(!plans(most + 1));
    let over = shield(most + 1);
    assert!(prepare_request(&c, p, round(&c, &[&over.pczt]), l).is_err());
}

/// The plan of a payment that shields to one Ironwood output beside other
/// transparent and Quantum-Safe ones, from what the wallet chose and the fee.
fn planned_beside_ironwood(payment: &Payment, fee: u64) -> (SpendShape, CompactSignerView) {
    let coins = payment.inputs.len();
    let spent: Vec<u64> = payment
        .inputs
        .iter()
        .map(|input| input.claimed_value.unwrap_or(COIN_VALUE))
        .collect();
    let beside = &payment.outputs[..payment.outputs.len() - 1];
    let paid: Vec<u64> = beside.iter().map(|output| output.value.unwrap()).collect();
    let shielded = spent.iter().sum::<u64>() - paid.iter().sum::<u64>() - fee;
    let quantum_safe = beside
        .iter()
        .filter(|output| matches!(output.to, Receiver::PqTransparent(_)))
        .count();
    let shape = SpendShape {
        ironwood_actions: 2,
        quantum_safe_inputs: coins,
        transparent_outputs: beside.len() - quantum_safe,
        quantum_safe_outputs: quantum_safe,
        transparent_actions: coins.max(beside.len()),
        required_signatures: coins,
        review_items: ReviewItemRule::Version7 {
            valued_ironwood_outputs: 1,
        },
        ..SpendShape::default()
    };
    let view = CompactSignerView {
        version_7_actions: 2,
        quantum_safe_inputs: coins,
        transparent_outputs: shape.transparent_outputs,
        quantum_safe_outputs: quantum_safe,
        external_outputs: beside.iter().filter(|o| o.origin.is_none()).count(),
        // Both spends and the padding output are zero.
        amounts: VarintBytes::of(spent.into_iter().chain(paid).chain([shielded, 0, 0, 0])),
        coin_output_indices: VarintBytes::of(
            payment
                .inputs
                .iter()
                .enumerate()
                .map(|(i, input)| input.claimed_outpoint.map_or(i as u64 + 1, |o| o.1.into())),
        ),
        ..CompactSignerView::default()
    };
    (shape, view)
}

/// Sixteen coins to a P2PKH recipient with Quantum-Safe change and an Ironwood
/// output nearly fill the limit of a coin-funded PCZT.
#[test]
fn sixteen_coins_beside_two_outputs_plan_and_sign_and_a_larger_one_is_refused() {
    let limit = vizor_vault_protocol::signing_limits::MAX_PQ_PCZT_BYTES;
    for network in [NetworkId::Testnet, NetworkId::Mainnet] {
        let (w, c, p, l) = fixture_on(network);
        let change = Output {
            to: Receiver::PqTransparent(w.commitment(0).unwrap()),
            value: Some(300_000),
            origin: Some(w.origin(0).unwrap()),
        };
        let mut payment = w.shield().unwrap();
        payment.inputs = vec![w.input(0).unwrap(); 16];
        payment.outputs.insert(0, change.clone());
        payment.outputs.insert(
            0,
            Output {
                to: Receiver::P2pkh,
                value: Some(300_000),
                origin: None,
            },
        );
        let measure = |payment: &Payment| {
            let built = w.build(payment).unwrap();
            let (shape, view) = planned_beside_ironwood(payment, built.fee);
            let bound = view.upper_bound_bytes().unwrap();
            let plans = CompactSignerView::fit_one_request(&p, &[(shape, view)]);
            println!(
                "{network:?} 16 coins, {} outputs beside Ironwood: PCZT {}, bound {bound}",
                shape.transparent_outputs + shape.quantum_safe_outputs,
                built.pczt.len()
            );
            assert!(built.pczt.len() <= bound);
            let request = round(&c, &[&built.pczt]);
            let checked = prepare_request(&c, p, request.clone(), l);
            assert_eq!(checked.is_ok(), built.pczt.len() <= limit);
            (plans, request, checked)
        };
        let (plans, request, checked) = measure(&payment);
        assert!(plans);
        let checked = checked.unwrap();
        let signatures = bonsai::sign_coin_member(
            c.validate_member(p, request.children()[0].request(), SpendScope::Single)
                .unwrap(),
            checked
                .review()
                .approved_payment_member(checked.review().binding(), 0)
                .unwrap(),
            w.seed(),
        )
        .unwrap();
        assert_eq!(signatures.len(), 16);

        // Fill the new address allowance with additional change outputs.
        // The first member beyond the byte cap must also fail planning.
        loop {
            payment.outputs.insert(1, change.clone());
            let (plans, _, checked) = measure(&payment);
            if checked.is_err() {
                assert!(!plans);
                break;
            }
        }
    }
}

#[test]
fn distant_ephemeral_hops_do_not_warn_when_the_child_pays_only_others() {
    let (w, c, p, l) = fixture();
    let pair = w.linked_tex_from(0, 1001, true, 1).unwrap();
    for child in [&pair.child.pczt, &w.v5_tex_child(&pair.payment).unwrap()] {
        let verified = prepare_request(&c, p, round(&c, &[&pair.parent.pczt, child]), l).unwrap();
        assert!(!verified.review().change_index_unusual());
    }
}

#[test]
fn shielded_coin_returns_distinguish_receiving_and_change_addresses() {
    let (w, c, p, l) = fixture();
    for (scope, role) in [
        (Scope::External, OutputRole::OwnedExternalPayment),
        (Scope::Internal, OutputRole::OwnedInternal),
    ] {
        let mut payment = w.shield().unwrap();
        payment.outputs[0].to = w.own_shielded(scope, 0).unwrap();
        let built = w.build(&payment).unwrap();
        let checked = prepare_request(&c, p, round(&c, &[&built.pczt]), l).unwrap();
        assert_eq!(
            checked
                .member_reviews()
                .next()
                .unwrap()
                .1
                .payment()
                .unwrap()
                .outputs[0]
                .role,
            role
        );
    }
}

#[test]
fn ordinary_tex_child_must_be_the_only_payment_and_match_expiry() {
    let (w, c, p, l) = fixture();
    let pair = w.linked_tex(false).unwrap();
    let validate = |payment: &Payment| {
        let child = w.v5_tex_child(payment).unwrap();
        prepare_request(&c, p, round(&c, &[&pair.parent.pczt, &child]), l)
    };
    let checked = validate(&pair.payment).unwrap();
    assert_eq!(
        checked
            .member_reviews()
            .nth(1)
            .unwrap()
            .1
            .payment()
            .unwrap()
            .transaction_version,
        V5_TX_VERSION
    );
    let mut changed = pair.payment.clone();
    changed.expiry_height += 1;
    assert!(matches!(
        validate(&changed),
        Err(SigningRoundPrepareError::Graph)
    ));
    changed = pair.payment.clone();
    changed.outputs.push(Output {
        to: Receiver::PublicKeyHash([0x62; 20]),
        value: Some(30_000),
        origin: None,
    });
    assert!(matches!(
        validate(&changed),
        Err(SigningRoundPrepareError::Graph)
    ));
}

#[test]
fn tex_needs_both_legs_and_only_the_ordinary_output_is_intermediate() {
    let (w, c, p, l) = fixture();
    for count in [1, 16] {
        let pair = w.linked_tex_with_inputs(true, count).unwrap();
        let a = &pair.parent.pczt;
        let b = &pair.child.pczt;
        for bytes in [a, b] {
            assert!(matches!(
                prepare_request(&c, p, round(&c, &[bytes]), l),
                Err(SigningRoundPrepareError::Graph)
            ))
        }
        let r = round(&c, &[a, b]);
        let checked = prepare_request(&c, p, r, l).unwrap();
        assert_eq!(
            checked.response_projection(882).unwrap().canonical_bytes(),
            if count == 1 { 8036 } else { 125292 }
        );
        assert_eq!(
            checked.review().verified_intermediates()[0].action_index(),
            0
        );
        assert!(
            checked
                .review()
                .approved_payment_member(SigningRoundReviewBinding([0; 32]), 0)
                .is_err()
        );
        let b_member = c
            .validate_member(
                p,
                round(&c, &[a, b]).children()[1].request(),
                SpendScope::Single,
            )
            .unwrap();
        let wrong_slot = checked
            .review()
            .approved_payment_member(checked.review().binding(), 0)
            .unwrap();
        assert!(matches!(
            bonsai::sign_coin_member(b_member, wrong_slot, w.seed()),
            Err(bonsai::PqError::ReviewChanged)
        ));
        let parent = checked
            .member_reviews()
            .next()
            .unwrap()
            .1
            .payment()
            .unwrap();
        assert_eq!(parent.outputs[1].action_index, 1);
        assert_eq!(parent.outputs[1].role, OutputRole::ClaimedOwnPayment);
        assert_eq!(parent.outputs[1].receiver_kind, ReceiverKind::QuantumSafe);
        assert_eq!(
            checked.review().total_leaving_zat(),
            COIN_VALUE * count as u64
        );
        if count == 16 {
            assert_eq!(
                checked.response_projection(882).unwrap().fragment_count(),
                143
            );
        }
        let r = round(&c, &[a, b]);
        let children = r
            .children()
            .iter()
            .map(|child| {
                let member = c
                    .validate_member(p, child.request(), SpendScope::Single)
                    .unwrap();
                SigningRoundResponseItem::new(
                    bonsai::sign_coin_member(
                        member,
                        checked
                            .review()
                            .approved_payment_member(
                                checked.review().binding(),
                                child.ordinal() as usize,
                            )
                            .unwrap(),
                        w.seed(),
                    )
                    .unwrap(),
                )
            })
            .collect();
        let response = SigningRoundResponse::new_for_pending(
            &r,
            ReviewHash::new(*checked.review().binding().as_bytes()),
            children,
            Vec::new(),
            true,
        )
        .unwrap();
        let verified = checked
            .verify_response(&response.encode().unwrap())
            .unwrap();
        let sig = verified.response().children()[1].signatures()[0]
            .compact()
            .unwrap();
        pair.child.complete_coins(&[sig]).unwrap();
        let mut altered = sig;
        altered[3] ^= 1;
        assert!(pair.child.complete_coins(&[altered]).is_err());
    }
}
#[test]
fn move_in_signatures_verify_only_for_the_original_request() {
    let (w, c, p, l) = fixture();
    let unsigned = w.build(&w.move_in(2).unwrap()).unwrap();
    let r = round(&c, &[&unsigned.pczt]);
    let checked = prepare_request(&c, p, r.clone(), l).unwrap();
    let hash = checked.member_review_hashes().next().unwrap().1;
    // Frozen schema-1 hash includes two ordinary nine-field Transparent rows.
    assert_eq!(
        hash.as_bytes(),
        &[
            163, 17, 51, 51, 200, 3, 100, 133, 14, 141, 117, 132, 4, 74, 47, 202, 18, 145, 244,
            146, 106, 129, 131, 35, 43, 98, 240, 193, 70, 113, 105, 0
        ]
    );
    let (signed, _) = w.sign_coins_itself(&unsigned).unwrap();
    let signatures = signed
        .into_iter()
        .enumerate()
        .map(|(i, s)| ActionSignature {
            pool: PoolId::Transparent,
            action_index: i as u32,
            signature: s.into(),
        })
        .collect();
    let response = SigningRoundResponse::new(
        &r,
        ReviewHash::new(*checked.review().binding().as_bytes()),
        vec![SigningRoundResponseItem::new(signatures)],
    )
    .unwrap();
    let mut body = response.encode().unwrap();
    assert_eq!(
        body.len(),
        checked.response_projection(882).unwrap().canonical_bytes()
    );
    assert_eq!(
        response.limit(),
        vizor_vault_protocol::signing_limits::ORDINARY_RESPONSE
    );
    checked.verify_response(&body).unwrap();
    *body.last_mut().unwrap() ^= 1;
    assert!(
        prepare_request(&c, p, r, l)
            .unwrap()
            .verify_response(&body)
            .is_err()
    );
}

#[test]
fn duplicate_and_in_round_quantum_safe_outpoints_fail_closed() {
    let (w, c, p, l) = fixture();
    let first = w.build(&w.payment().unwrap()).unwrap();
    let a = c
        .validate_member(p, &request_for(&c, &first.pczt), SpendScope::Single)
        .unwrap();
    let i = &a.review.quantum_safe_inputs[0];
    for point in [(i.prevout_txid, i.prevout_index), (*a.effect_hash(), 1)] {
        for mut plan in [w.move_in(1).unwrap(), w.payment().unwrap()] {
            if plan.inputs.is_empty() {
                plan.coins[0].claimed_outpoint = Some(point)
            } else {
                plan.inputs[0].claimed_outpoint = Some(point)
            }
            let second = w.build(&plan).unwrap();
            assert!(matches!(
                prepare_request(&c, p, round(&c, &[&first.pczt, &second.pczt]), l),
                Err(SigningRoundPrepareError::Graph)
            ));
        }
    }
    let mut plan = w.payment().unwrap();
    plan.inputs[0].claimed_outpoint = Some(([77; 32], 1));
    let second = w.build(&plan).unwrap();
    prepare_request(&c, p, round(&c, &[&first.pczt, &second.pczt]), l).unwrap();
}
fn request_for(c: &SigningAccountContext, bytes: &[u8]) -> SigningRequest {
    round(c, &[bytes]).children()[0].request().clone()
}
#[test]
fn false_spent_value_signs_only_the_claimed_digest_and_fails_wallet_verification() {
    let (w, c, p, _) = fixture();
    let mut plan = w.payment().unwrap();
    plan.inputs[0].claimed_value = Some(COIN_VALUE - 1);
    let unsigned = w.build(&plan).unwrap();
    let m = c
        .validate_member(p, &request_for(&c, &unsigned.pczt), SpendScope::Single)
        .unwrap();
    let approved = prepare_request(
        &c,
        p,
        round(&c, &[&unsigned.pczt]),
        SigningRoundLimits::for_signing_request().unwrap(),
    )
    .unwrap();
    let signatures = bonsai::sign_coin_member(
        m,
        approved
            .review()
            .approved_payment_member(approved.review().binding(), 0)
            .unwrap(),
        w.seed(),
    )
    .unwrap();
    assert!(unsigned.complete(&[(0, &signatures[0].signature)]).is_err());

    // Hold the transaction fixed. Only replace the claimed coin with the
    // actual spent output as a consensus verifier would.
    let params = crate::consensus_parameters::network_parameters(p.network);
    let mut pczt = V3Pczt::parse(
        &unsigned.pczt,
        &params,
        params.activation_height(NetworkUpgrade::Nu8).unwrap(),
    )
    .unwrap();
    let mut fields = V7Fields::default();
    fields.value_deltas.transparent = ZatBalance::from(pczt.fee().unwrap());
    fields.value_deltas.fee = -fields.value_deltas.transparent;
    let effects = TransactionData::<Effects>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        pczt.expiry_height(),
        pczt.transparent().extract_effects().unwrap(),
        None,
        None,
        None,
        fields,
        pczt.pq_transparent().extract_effects(),
    )
    .unwrap();
    let real = zcash_primitives::transaction::v7::PqTxOut::new(
        zcash_protocol::value::Zatoshis::from_u64(COIN_VALUE).unwrap(),
        transparent::pq::ParameterSet::Bonsai,
        w.commitment(0).unwrap(),
    );
    let digest = V7SignatureHashes::new(&effects, &[real])
        .unwrap()
        .pq_signature_hash(0)
        .unwrap();
    let mut checked = false;
    pczt.sign_bonsai(|request| {
        let verifies = |d: &[u8; 32]| {
            transparent::pq::bonsai::is_canonical(
                request.public_key(),
                d,
                request.signing_context(),
                &signatures[0].signature,
            )
        };
        assert!(verifies(request.digest()));
        assert!(!verifies(digest.as_ref()));
        checked = true;
        Ok::<_, PqError>(None)
    })
    .unwrap();
    assert!(checked);
}

#[test]
fn ordinary_pending_review_rejects_a_forged_wide_response_before_verification() {
    let (w, c, p, l) = fixture();
    let r = round(&c, &[&w.build(&w.move_in(1).unwrap()).unwrap().pczt]);
    let checked = prepare_request(&c, p, r.clone(), l).unwrap();
    let hash = ReviewHash::new(*checked.review().binding().as_bytes());
    let items = || {
        vec![SigningRoundResponseItem::new(
            (0..8)
                .map(|i| ActionSignature {
                    pool: PoolId::QuantumSafe,
                    action_index: i,
                    signature: vec![0; vizor_vault_protocol::signing_limits::PQ_SIGNATURE_BYTES]
                        .into(),
                })
                .collect(),
        )]
    };
    assert!(SigningRoundResponse::new(&r, hash, items()).is_err());
    let raw = SigningRoundResponse::new_for_pending(&r, hash, items(), vec![], true)
        .unwrap()
        .encode()
        .unwrap();
    assert!(raw.len() > vizor_vault_protocol::signing_limits::ORDINARY_RESPONSE.bytes);
    assert!(matches!(
        SigningRoundResponse::decode(&raw),
        Err(vizor_vault_protocol::Error::EnvelopeTooLarge(_))
    ));
    assert!(matches!(
        checked.verify_response(&raw),
        Err(crate::signing_round_verification::SigningRoundVerificationError::Protocol)
    ));
}

#[test]
fn original_coin_and_consistent_response_binding_are_both_required() {
    let (w, c, p, l) = fixture();
    let mut plan = w.payment().unwrap();
    let original = w.build(&plan).unwrap();
    let r = round(&c, &[&original.pczt]);
    let checked = prepare_request(&c, p, r.clone(), l).unwrap();
    let member = || {
        c.validate_member(p, r.children()[0].request(), SpendScope::Single)
            .unwrap()
    };
    let approve = || {
        checked
            .review()
            .approved_payment_member(checked.review().binding(), 0)
            .unwrap()
    };
    let signatures = bonsai::sign_coin_member(member(), approve(), w.seed()).unwrap();
    let verify = |m: &ValidatedSpend| {
        let response = vizor_vault_protocol::SigningResponse::new(
            *m.request_id(),
            m.account_commitment(),
            *m.request_digest(),
            *m.review_hash(),
            signatures.clone(),
        )
        .unwrap();
        crate::spend::verify_spend_response(m, &response)
    };
    verify(&member()).unwrap();
    for field in 0..3 {
        let mut m = member();
        let row = &mut m.review.quantum_safe_inputs[0];
        match field {
            0 => row.digest[0] ^= 1,
            1 => row.commitment[0] ^= 1,
            _ => row.value_zat += 1,
        }
        m.review_hash = ReviewHash::new(hash_review(&m.review).unwrap());
        assert!(verify(&m).is_err());
    }
    plan.inputs[0].claimed_value = Some(COIN_VALUE - 1);
    let changed = w.build(&plan).unwrap();
    let other = round(&c, &[&changed.pczt]);
    let m = c
        .validate_member(p, other.children()[0].request(), SpendScope::Single)
        .unwrap();
    let pending = prepare_request(&c, p, other, l).unwrap();
    assert_ne!(checked.review().binding(), pending.review().binding());
    assert_ne!(m.review_hash(), member().review_hash());
    assert!(verify(&m).is_err());
    assert!(matches!(
        bonsai::sign_coin_member(m, approve(), w.seed()),
        Err(bonsai::PqError::ReviewChanged)
    ));
}

#[test]
fn bonsai_multi_output_round_trips_through_binary_protobuf_frames() {
    use vizor_vault_protocol::{
        QrFrameEncoder,
        signing_round::{
            SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus, SigningRoundResponse,
            SigningRoundResponseItem, SigningRoundResponseReassembler,
            SigningRoundResponseReceiveStatus,
        },
    };
    let (w, c, p, l) = fixture();
    let other_b = PqWallet::public("bonsai-multi-b").unwrap();
    let mut plan = w.payment().unwrap();
    plan.outputs[0].value = Some(400_000);
    plan.outputs.insert(
        1,
        Output {
            to: Receiver::PqTransparent(other_b.commitment(0).unwrap()),
            value: Some(300_000),
            origin: None,
        },
    );
    let built = w.build(&plan).unwrap();
    let original_req = round(&c, &[&built.pczt]);

    // Encode request into multi-part binary QR frames and reassemble via Cauchy RS.
    let req_enc = QrFrameEncoder::for_signing_round_request(&original_req, 360).unwrap();
    assert!(req_enc.fragment_count() >= 2);
    let mut req_rx = SigningRoundRequestReassembler::new_untimed();
    let mut decoded_req = None;
    for seq in (1..=req_enc.fragment_count() as u32).rev() {
        let frame = req_enc.frame_with_sequence(seq).unwrap();
        if let SigningRoundRequestReceiveStatus::Complete(req) =
            req_rx.receive(&frame, std::time::Duration::ZERO).unwrap()
        {
            decoded_req = Some(*req);
        }
    }
    let decoded_req = decoded_req.expect("multi-output Bonsai request must reassemble");
    assert_eq!(decoded_req.round_digest(), original_req.round_digest());

    let checked = prepare_request(&c, p, decoded_req.clone(), l).unwrap();
    let member = c
        .validate_member(p, decoded_req.children()[0].request(), SpendScope::Single)
        .unwrap();
    assert!(member.review.resource_usage.review_protobuf_bytes > 0);
    let external_count = member
        .review
        .outputs
        .iter()
        .filter(|o| o.role == OutputRole::ExternalPayment)
        .count();
    assert_eq!(external_count, 2);

    let approved = checked
        .review()
        .approved_payment_member(checked.review().binding(), 0)
        .unwrap();
    let signatures = bonsai::sign_coin_member(member, approved, w.seed()).unwrap();
    let response = SigningRoundResponse::new_for_pending(
        &decoded_req,
        ReviewHash::new(*checked.review().binding().as_bytes()),
        vec![SigningRoundResponseItem::new(signatures)],
        vec![],
        true,
    )
    .unwrap();

    // Encode 7,812-byte Bonsai response into binary QR frames and reassemble using parity+primary.
    let resp_enc = QrFrameEncoder::for_signing_round_response(
        &response,
        vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
    )
    .unwrap();
    assert!(resp_enc.fragment_count() >= 2);
    let mut resp_rx = SigningRoundResponseReassembler::for_pending_untimed(true);
    let mut decoded_resp = None;
    for seq in 2..=(resp_enc.fragment_count() as u32 + 1) {
        let frame = resp_enc.frame_with_sequence(seq).unwrap();
        if let SigningRoundResponseReceiveStatus::Complete(r) =
            resp_rx.receive(&frame, std::time::Duration::ZERO).unwrap()
        {
            decoded_resp = Some(*r);
            break;
        }
    }
    let decoded_resp = decoded_resp.expect("Bonsai response must recover with parity frame");
    checked
        .verify_response(&decoded_resp.encode().unwrap())
        .unwrap();
}
