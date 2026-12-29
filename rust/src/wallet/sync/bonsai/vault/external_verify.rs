fn rebuild_with_pq_outputs(
    unsigned: &Pczt,
    height: BlockHeight,
    outputs: Vec<zcash_primitives::transaction::pq::pczt::Output>,
    finalize: bool,
) -> Pczt {
    use zcash_primitives::transaction::{builder::PcztParts, pq::pczt::Bundle, TxVersion};
    let pq = Bundle::parse(unsigned.pq_transparent().inputs().to_vec(), outputs).unwrap();
    // Keep the legacy transparent outputs, such as a TEX ephemeral address.
    let legacy = unsigned.transparent();
    assert!(legacy.inputs().is_empty(), "legacy inputs are not carried");
    let transparent = (!legacy.outputs().is_empty()).then(|| {
        transparent::pczt::Bundle::parse(
            vec![],
            legacy
                .outputs()
                .iter()
                .map(|output| {
                    let script = transparent::address::Script::from(output.script_pubkey());
                    transparent::pczt::Output::parse(
                        output.value().into_u64(),
                        script.0 .0,
                        None,
                        Default::default(),
                        output.user_address().clone(),
                        Default::default(),
                    )
                    .unwrap()
                })
                .collect(),
        )
        .unwrap()
    });
    let mut edited = Pczt::from_parts(
        PcztParts {
            params: bonsai_network(),
            version: TxVersion::V7,
            consensus_branch_id: BranchId::Nu8,
            lock_time: 0,
            expiry_height: unsigned.expiry_height(),
            fee: unsigned.fee().unwrap(),
            zip233_amount: Zatoshis::ZERO,
            transparent,
            sapling: None,
            orchard: None,
            ironwood: unsigned.ironwood_bundle().unwrap(),
            pq_transparent: Some(pq),
        },
        height,
    )
    .unwrap();
    if finalize {
        edited.finalize_io().unwrap();
    }
    edited
}

/// Replaces `unsigned`'s spent-key change with foreign Quantum-Safe outputs,
/// one per commitment, splitting its value, and finalizes the IO again.
pub(crate) fn foreign_change(unsigned: Pczt, height: BlockHeight, to: &[[u8; 32]]) -> Pczt {
    use zcash_primitives::transaction::pq::pczt::Output;
    let pq = unsigned.pq_transparent();
    // The change is the one output that names the account's key.
    let owned: Vec<_> = (0..pq.outputs().len())
        .filter(|&i| !pq.outputs()[i].key_origins().is_empty())
        .collect();
    let [change] = owned.as_slice() else {
        panic!("expected one spent-key change, found {owned:?}")
    };
    let value = pq.outputs()[*change].txout().value().into_u64();
    let piece = value / to.len() as u64;
    let foreign = |value: u64, commitment: [u8; 32]| {
        Output::parse(
            value,
            0,
            1,
            commitment,
            None,
            Default::default(),
            None,
            Default::default(),
        )
        .unwrap()
    };
    let mut outputs = pq.outputs().to_vec();
    outputs[*change] = foreign(value - piece * (to.len() as u64 - 1), to[0]);
    outputs.extend(to[1..].iter().map(|commitment| foreign(piece, *commitment)));
    rebuild_with_pq_outputs(&unsigned, height, outputs, true)
}

/// Carves `extra` external Quantum-Safe outputs out of `unsigned`'s spent-key
/// change while preserving the remaining spent-key change output and its origin.
pub(crate) fn split_change_with_external_pq(
    unsigned: &Pczt,
    height: BlockHeight,
    extra: &[(u64, [u8; 32])],
    finalize: bool,
) -> Pczt {
    use zcash_primitives::transaction::pq::pczt::Output;
    let pq = unsigned.pq_transparent();
    let owned: Vec<_> = (0..pq.outputs().len())
        .filter(|&i| !pq.outputs()[i].key_origins().is_empty())
        .collect();
    let [change] = owned.as_slice() else {
        panic!("expected one spent-key change, found {owned:?}")
    };
    let existing = &pq.outputs()[*change];
    let spent_extra: u64 = extra.iter().map(|(v, _)| *v).sum();
    let remaining = existing
        .txout()
        .value()
        .into_u64()
        .checked_sub(spent_extra)
        .filter(|&v| v > 0)
        .expect("change must cover extra external outputs");
    let updated_change = Output::parse(
        remaining,
        0,
        1,
        *existing.txout().commitment(),
        None,
        existing.key_origins().clone(),
        existing.user_address().map(str::to_owned),
        Default::default(),
    )
    .unwrap();
    let mut outputs = Vec::with_capacity(pq.outputs().len() + extra.len());
    for (i, output) in pq.outputs().iter().enumerate() {
        if i == *change {
            outputs.extend(extra.iter().map(|&(value, commitment)| {
                Output::parse(
                    value,
                    0,
                    1,
                    commitment,
                    None,
                    Default::default(),
                    None,
                    Default::default(),
                )
                .unwrap()
            }));
            outputs.push(updated_change.clone());
        } else {
            outputs.push(output.clone());
        }
    }
    rebuild_with_pq_outputs(unsigned, height, outputs, finalize)
}

/// Builds a Quantum-Safe payment to another wallet's `to` alongside a second
/// external Quantum-Safe output and spent-key change, verifies Vault's bounded
/// multi-recipient review (including the `MAX_PQ_OUTPUTS` cap), and returns the
/// 2-external-recipient round request.
pub(crate) fn review_two_external_pq_recipients(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    to: &str,
) -> SigningRoundRequest {
    use vizor_vault_core::spend::{OutputRole, ReceiverKind};
    let id = keys::parse_account_uuid(uuid).unwrap();
    let db = open_wallet_db_for_read(path, network).unwrap();
    let height = target(&db).unwrap();
    let source = inputs_with_source(path, &db, id, height, true, false, false).unwrap();
    let unsigned = payment::propose(
        &network,
        height,
        &source.selected,
        &shielded::destination(&db, id, to, height).unwrap(),
        PaymentAmount::Exact(Zatoshis::const_from_u64(100_000)),
        None,
        &shielded::rule(height).unwrap(),
    )
    .unwrap()
    .pczt;
    let second_address = BonsaiReceiver::from_commitment(
        network.network_type(),
        zcash_address::unified::PqScheme::Bonsai,
        [0x75; 32],
    )
    .address();
    let two_with_change =
        split_change_with_external_pq(&unsigned, height, &[(150_000, [0x75; 32])], true);
    let account = require_vault(path, network, id).unwrap();
    let request = round::payment_round(&account, &two_with_change.serialize(), None).unwrap();
    let verified = round::review(&account, request.signing_request()).unwrap();
    let review = verified
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .unwrap();
    assert_eq!(review.outputs.len(), 3);
    assert_eq!(review.fee_zat, unsigned.fee().unwrap().into_u64());
    let external: Vec<_> = review
        .outputs
        .iter()
        .filter(|o| o.role == OutputRole::ExternalPayment)
        .collect();
    assert_eq!(external.len(), 2);
    assert!(external
        .iter()
        .any(|o| o.address == to && o.amount_zat == 100_000));
    assert!(external.iter().any(|o| {
        o.receiver_kind == ReceiverKind::QuantumSafe
            && o.address == second_address
            && o.amount_zat == 150_000
    }));
    assert_eq!(
        review
            .outputs
            .iter()
            .filter(|o| o.role == OutputRole::ClaimedOwnPayment)
            .count(),
        1
    );

    // Check the exact `MAX_PQ_OUTPUTS` (16) boundary: padded Ironwood actions
    // count toward the same version 7 output cap.
    let ironwood_actions = unsigned
        .ironwood_bundle()
        .unwrap()
        .map_or(0, |b| b.actions().len());
    let base_pq = unsigned.pq_transparent().outputs().len();
    let max_extra =
        vizor_vault_protocol::signing_limits::MAX_PQ_OUTPUTS - ironwood_actions - base_pq;
    let at_cap_extra: Vec<_> = (0..max_extra)
        .map(|i| (10_000, [0x80 + i as u8; 32]))
        .collect();
    let at_cap = split_change_with_external_pq(&unsigned, height, &at_cap_extra, true);
    let at_cap_req = round::payment_round(&account, &at_cap.serialize(), None).unwrap();
    let at_cap_verified = round::review(&account, at_cap_req.signing_request()).unwrap();
    assert_eq!(
        at_cap_verified
            .member_reviews()
            .next()
            .unwrap()
            .1
            .payment()
            .unwrap()
            .outputs
            .iter()
            .filter(|o| o.role == OutputRole::ExternalPayment)
            .count(),
        1 + max_extra
    );

    let over_cap_extra: Vec<_> = (0..=max_extra)
        .map(|i| (10_000, [0x80 + i as u8; 32]))
        .collect();
    let over_cap = split_change_with_external_pq(&unsigned, height, &over_cap_extra, true);
    let over_cap_req = round::payment_round(&account, &over_cap.serialize(), None).unwrap();
    let refusal = round::review(&account, over_cap_req.signing_request())
        .err()
        .expect("expected refusal past MAX_PQ_OUTPUTS");
    assert_eq!(refusal, "Invalid v7 payment");

    request.signing_request().clone()
}

pub(crate) fn verify_signed_round(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    request: &SigningRoundRequest,
    response: &[u8],
) {
    let id = keys::parse_account_uuid(uuid).unwrap();
    let account = require_vault(path, network, id).unwrap();
    round::review(&account, request)
        .unwrap()
        .verify_response(response)
        .unwrap();
}

/// Splits a real Ironwood payment to Quantum-Safe addresses into two foreign
/// Quantum-Safe outputs before IO finalization, checks Wallet builds and
/// reviews the bounded multi-output Vault round, and checks outputs past
/// `MAX_PQ_OUTPUTS` are refused.
pub(crate) fn review_two_external_ironwood_recipients(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
) -> SigningRoundRequest {
    use vizor_vault_core::spend::{OutputRole, ReceiverKind};
    use zcash_primitives::transaction::{
        builder::PcztParts,
        pq::pczt::{Bundle, Output},
        TxVersion,
    };
    let id = keys::parse_account_uuid(uuid).unwrap();
    let mut db = open_wallet_db_for_read(path, network).unwrap();
    let height = target(&db).unwrap();
    let addr_a = BonsaiReceiver::from_commitment(
        network.network_type(),
        zcash_address::unified::PqScheme::Bonsai,
        [0x74; 32],
    )
    .address();
    let addr_b = BonsaiReceiver::from_commitment(
        network.network_type(),
        zcash_address::unified::PqScheme::Bonsai,
        [0x75; 32],
    )
    .address();
    let recipient = shielded::destination(&db, id, &addr_a, height).unwrap();
    let (_, quote) = db
        .propose_ironwood_payment(
            id,
            &shielded::tip(path, id).unwrap(),
            &recipient,
            PaymentAmount::Exact(Zatoshis::const_from_u64(200_000)),
            crate::wallet::confirmations_policy(),
            &shielded::rule(height).unwrap(),
        )
        .unwrap();
    let build_split = |entries: &[(u64, [u8; 32])]| {
        let outputs: Vec<_> = entries
            .iter()
            .map(|&(amount, commitment)| {
                Output::parse(
                    amount,
                    0,
                    1,
                    commitment,
                    None,
                    Default::default(),
                    None,
                    Default::default(),
                )
                .unwrap()
            })
            .collect();
        Pczt::from_parts(
            PcztParts {
                params: network,
                version: TxVersion::V7,
                consensus_branch_id: BranchId::Nu8,
                lock_time: 0,
                expiry_height: quote.pczt.expiry_height(),
                fee: quote.fee,
                zip233_amount: Zatoshis::ZERO,
                transparent: None,
                sapling: None,
                orchard: None,
                ironwood: quote.pczt.ironwood_bundle().unwrap(),
                pq_transparent: Some(Bundle::parse(vec![], outputs).unwrap()),
            },
            height,
        )
        .unwrap()
    };
    let mut two = build_split(&[(120_000, [0x74; 32]), (80_000, [0x75; 32])]);
    let account = require_vault(path, network, id).unwrap();
    let request = round::request(path, &db, id, &account, &mut two, false).unwrap();
    let verified = round::review(&account, request.signing_request()).unwrap();
    let review = verified
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .unwrap();
    let external: Vec<_> = review
        .outputs
        .iter()
        .filter(|o| {
            o.role == OutputRole::ExternalPayment && o.receiver_kind == ReceiverKind::QuantumSafe
        })
        .collect();
    assert_eq!(external.len(), 2);
    assert!(external
        .iter()
        .any(|o| o.address == addr_a && o.amount_zat == 120_000));
    assert!(external
        .iter()
        .any(|o| o.address == addr_b && o.amount_zat == 80_000));

    let max = vizor_vault_protocol::signing_limits::MAX_PQ_OUTPUTS;
    let over_entries: Vec<_> = (0..=max)
        .map(|i| {
            let value = if i == 0 {
                200_000 - (max as u64) * 10_000
            } else {
                10_000
            };
            (value, [0x90 + i as u8; 32])
        })
        .collect();
    let mut over_cap = build_split(&over_entries);
    let refusal = round::request(path, &db, id, &account, &mut over_cap, false).unwrap_err();
    assert_eq!(refusal, "Invalid v7 payment");

    request.signing_request().clone()
}
