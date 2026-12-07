//! Conformance property tests for ZIP section
//! "Transaction construction and PCZT signing" (`transaction-1`..`transaction-11`)
//! plus Vizor's hardware-device refusal boundaries (`device-*` omission gates).

use proptest::prelude::*;
use secrecy::{ExposeSecret, SecretVec};
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use transparent::{
    bundle::OutPoint,
    pq::{output::PqOutput, single_key, ParameterSet},
};
use uuid::Uuid;
use zakura_pq_keys::{
    PqKeyIndex, PqKeyPolicy, PqPublicKeyRecord, PqSignRequest, PqSigner, SeedPqSigner,
};
use zcash_client_backend::pq_transparent::{
    payment::{self, Destination, PaymentAmount, PaymentError, SelectedCoin},
    PqTransparentReceiver as BonsaiReceiver,
};
use zcash_client_sqlite::AccountUuid;
use zcash_primitives::transaction::{
    builder::PcztParts,
    fees::zip317::FeeRule,
    pq::pczt::{self as pq_pczt, KeyOrigin},
    v7::{PqParts, PqTxOut, V7Fields},
    Authorized, Transaction, TransactionData, TxVersion,
};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkType},
    value::Zatoshis,
};
use zip32::{fingerprint::SeedFingerprint, AccountId};

use super::super::{signing_checks, Request};
use super::oracle::{
    assert_negative_control_fails, independent_single_key_commitment,
    init_regtest_activations_on_thread,
};
use crate::wallet::{keystone, ledger, network::WalletNetwork, sync::pczt as sync_pczt};

fn standard_fee_rule() -> FeeRule {
    FeeRule::non_standard(Zatoshis::const_from_u64(5_000), 2, 150, 34).unwrap()
}

fn clone_pczt(p: &::pczt::v3::Pczt, target: BlockHeight) -> ::pczt::v3::Pczt {
    ::pczt::v3::Pczt::parse(&p.serialize(), &WalletNetwork::Regtest, target).unwrap()
}

fn make_pczt_with_pq(
    base: &::pczt::v3::Pczt,
    pq_inputs: Vec<pq_pczt::Input>,
    pq_outputs: Vec<pq_pczt::Output>,
    target: BlockHeight,
) -> ::pczt::v3::Pczt {
    let pq_bundle = pq_pczt::Bundle::parse(pq_inputs, pq_outputs).unwrap();
    let parts = PcztParts {
        params: WalletNetwork::Regtest,
        version: TxVersion::V7,
        consensus_branch_id: BranchId::Nu8,
        lock_time: 0,
        expiry_height: base.expiry_height(),
        transparent: None,
        sapling: None,
        orchard: None,
        ironwood: None,
        pq_transparent: Some(pq_bundle),
    };
    ::pczt::v3::Pczt::from_parts(parts, target).unwrap()
}

/// Builds a synthetic v7 funding tx paying `value` to `commitment`, returning
/// `(funding_tx, outpoint, pq_txout)`.
fn make_funding_tx(
    nonce: u8,
    commitment: [u8; 32],
    value: u64,
) -> (Transaction, OutPoint, PqTxOut) {
    let txout = PqTxOut::new(
        Zatoshis::from_u64(value).unwrap(),
        ParameterSet::Bonsai,
        commitment,
    );
    let tx = TransactionData::<Authorized>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        BlockHeight::from_u32(0),
        Some(transparent::bundle::Bundle {
            vin: vec![transparent::bundle::TxIn::from_parts(
                OutPoint::new([nonce; 32], u32::from(nonce)),
                transparent::address::Script::default(),
                u32::MAX,
            )],
            vout: vec![],
            authorization: transparent::bundle::Authorized,
        }),
        None,
        None,
        None,
        V7Fields::default(),
        Some(PqParts::from_parts(vec![], vec![txout.clone()])),
    )
    .unwrap()
    .freeze()
    .unwrap();
    let outpoint = OutPoint::new(*tx.txid().as_ref(), 0);
    (tx, outpoint, txout)
}

fn derive_keys_for_seed(
    seed: &SecretVec<u8>,
    count: u32,
) -> (SeedFingerprint, Vec<PqPublicKeyRecord>) {
    init_regtest_activations_on_thread();
    let fp = SeedFingerprint::from_seed(seed.expose_secret()).unwrap();
    let mut signer = SeedPqSigner::new(seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    let recs = signer
        .keygen_public(
            AccountId::ZERO,
            PqKeyPolicy::first_slice(),
            PqKeyIndex::ZERO..PqKeyIndex::new(count).unwrap(),
        )
        .unwrap();
    (fp, recs)
}

fn origin_for(fp: &SeedFingerprint, rec: &PqPublicKeyRecord) -> KeyOrigin {
    KeyOrigin::new(
        fp.to_bytes(),
        u32::from(rec.origin.account),
        rec.origin.index.index(),
        rec.origin.policy.profile.code(),
        1,
    )
}

fn selected_coin_for(
    fp: &SeedFingerprint,
    rec: &PqPublicKeyRecord,
    nonce: u8,
    value: u64,
) -> (Transaction, SelectedCoin) {
    let commitment = single_key::commitment(ParameterSet::Bonsai, &rec.public_key).unwrap();
    let (funding, outpoint, coin) = make_funding_tx(nonce, commitment, value);
    let sel = SelectedCoin::PqTransparent {
        outpoint,
        coin,
        public_key: rec.public_key,
        origin: origin_for(fp, rec),
    };
    (funding, sel)
}

fn sign_pczt_with_seed(
    pczt: &mut ::pczt::v3::Pczt,
    funding: &[Transaction],
    seed: &SecretVec<u8>,
    keys: &[PqPublicKeyRecord],
    call_counter: &AtomicUsize,
) -> Result<(), String> {
    let mut signer =
        SeedPqSigner::new(seed, &WalletNetwork::Regtest, 21.into()).map_err(|e| e.to_string())?;
    pczt.sign_bonsai(funding, |req| {
        call_counter.fetch_add(1, Ordering::SeqCst);
        let key = keys
            .iter()
            .find(|k| k.public_key == *req.public_key())
            .ok_or(zakura_pq_keys::PqSignerError::InvalidRange)?;
        let sig = signer.sign(&[PqSignRequest {
            origin: key.origin,
            message: req.digest().to_vec(),
            ctx: req.signing_context().into(),
        }])?;
        Ok::<_, zakura_pq_keys::PqSignerError>(Some(sig.into_iter().next().unwrap().0))
    })
    .map_err(|e| format!("{e:?}"))
}

// ---------------------------------------------------------------------------
// transaction-1: The signer computes every digest from transaction data
// ---------------------------------------------------------------------------

#[test]
fn transaction_1_signer_computes_exact_v7_pq_sighash_and_effecting_changes_alter_it() {
    let seed = SecretVec::new(vec![0x11u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 3);
    let (funding, sel) = selected_coin_for(&fp, &keys[0], 1, 2_000_000);
    let target = BlockHeight::from_u32(21);
    let recipient1 = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        [0xAA; 32],
    ));
    let recipient2 = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        [0xBB; 32],
    ));
    let mut q1 = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel.clone()],
        &recipient1,
        PaymentAmount::Exact(Zatoshis::const_from_u64(500_000)),
        None,
        &standard_fee_rule(),
    )
    .unwrap();
    let mut q2 = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel],
        &recipient2,
        PaymentAmount::Exact(Zatoshis::const_from_u64(500_000)),
        None,
        &standard_fee_rule(),
    )
    .unwrap();

    // Sign q1 and extract tx1 to independently compute V7SignatureHashes
    let mut q1_probe = clone_pczt(&q1.pczt, target);
    let calls = AtomicUsize::new(0);
    sign_pczt_with_seed(&mut q1.pczt, &[funding.clone()], &seed, &keys, &calls).unwrap();
    let pq_coins = q1.pczt.pq_transparent().coins();
    let mut digest1 = None;
    let mut digest2 = None;
    q1_probe
        .sign_bonsai(&[funding.clone()], |req| {
            digest1 = Some(*req.digest());
            Ok::<_, ()>(None)
        })
        .unwrap();
    q2.pczt
        .sign_bonsai(&[funding.clone()], |req| {
            digest2 = Some(*req.digest());
            Ok::<_, ()>(None)
        })
        .unwrap();

    // Extract tx1 and verify both via consensus `prepare_pq_inputs` AND via our independent
    // BLAKE2 oracle over `M = len || ctx || digest1`!
    let observed_sig = q1.pczt.pq_transparent().inputs()[0].signature().map(|s| s.to_vec());
    let finalized1 = q1.pczt.finalize().unwrap();
    let tx1 = finalized1.extract(&[funding.clone()]).unwrap();
    let prepared = tx1.prepare_pq_inputs(&[], &pq_coins).unwrap();
    prepared.verify(NetworkType::Regtest, 0).unwrap();
    assert!(super::oracle::independent_verify_framed(
        &keys[0].public_key,
        NetworkType::Regtest,
        &digest1.unwrap(),
        &observed_sig.unwrap(),
    ));
    assert_ne!(
        digest1.unwrap(),
        digest2.unwrap(),
        "changing recipient must change computed PQ sighash digest"
    );

    // Foreign-digest signature must be rejected BOTH by sign_bonsai AND if injected before extract
    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, target).unwrap();
    let foreign_sig = signer
        .sign(&[PqSignRequest {
            origin: keys[0].origin,
            message: digest2.unwrap().to_vec(),
            ctx: transparent::pq::output::signing_context(NetworkType::Regtest, ParameterSet::Bonsai)
                .to_vec(),
        }])
        .unwrap()
        .pop()
        .unwrap()
        .0;
    let mut wrong = clone_pczt(&q1_probe, target);
    assert!(
        wrong
            .sign_bonsai(&[funding.clone()], |_| Ok::<_, ()>(Some(foreign_sig.clone())))
            .is_err(),
        "sign_bonsai must reject a signature computed over a foreign digest"
    );
    let mut injected_inputs = q1_probe.pq_transparent().inputs().to_vec();
    let i0 = &injected_inputs[0];
    injected_inputs[0] = pq_pczt::Input::parse(
        (*i0.prevout_txid()).into(),
        i0.prevout_index(),
        i0.sequence(),
        i0.coin().value().into_u64(),
        i0.coin().format(),
        i0.coin().scheme(),
        *i0.coin().commitment(),
        i0.body().to_vec(),
        i0.key_origin().cloned(),
        Some(foreign_sig),
        None,
        BTreeMap::new(),
    )
    .unwrap();
    let injected = make_pczt_with_pq(
        &q1_probe,
        injected_inputs,
        q1_probe.pq_transparent().outputs().to_vec(),
        target,
    );
    let fin = injected.finalize().unwrap();
    assert!(
        matches!(fin.extract(&[funding]), Err(::pczt::v3::Error::InvalidSignature)),
        "extract must reject a finalized PCZT carrying a foreign-digest signature"
    );
}

// ---------------------------------------------------------------------------
// transaction-2: Repeated and null outpoints are refused
// ---------------------------------------------------------------------------

#[test]
fn transaction_2_duplicate_outpoints_refused_by_builder_and_pczt_parser() {
    let seed = SecretVec::new(vec![0x22u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 2);
    let (_funding, sel) = selected_coin_for(&fp, &keys[0], 2, 1_500_000);
    let target = BlockHeight::from_u32(21);
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        [0xCC; 32],
    ));

    // Two PQ inputs at the same outpoint must be rejected by builder
    let res = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel.clone(), sel.clone()],
        &recipient,
        PaymentAmount::Max,
        None,
        &standard_fee_rule(),
    );
    assert!(matches!(res, Err(PaymentError::DuplicateInput)));

    // Hostile PCZT with duplicate PQ outpoints must also be rejected by PCZT v3 validation
    let valid_q = payment::propose(
        &WalletNetwork::Regtest,
        target,
        std::slice::from_ref(&sel),
        &recipient,
        PaymentAmount::Max,
        None,
        &standard_fee_rule(),
    )
    .unwrap();
    let dup_in = valid_q.pczt.pq_transparent().inputs()[0].clone();
    let dup_bundle = pq_pczt::Bundle::parse(
        vec![dup_in.clone(), dup_in],
        valid_q.pczt.pq_transparent().outputs().to_vec(),
    )
    .unwrap();
    let dup_parts = PcztParts {
        params: WalletNetwork::Regtest,
        version: TxVersion::V7,
        consensus_branch_id: BranchId::Nu8,
        lock_time: 0,
        expiry_height: valid_q.pczt.expiry_height(),
        transparent: None,
        sapling: None,
        orchard: None,
        ironwood: None,
        pq_transparent: Some(dup_bundle),
    };
    assert!(
        matches!(
            ::pczt::v3::Pczt::from_parts(dup_parts, target),
            Err(::pczt::v3::Error::DuplicateInput)
        ),
        "PCZT v3 validation must refuse duplicate PQ outpoints"
    );

    // PQ input sharing a legacy input's outpoint must also be rejected
    let sk = secp256k1::SecretKey::from_secret_bytes([0x33; 32]).unwrap();
    let pk = secp256k1::PublicKey::from_secret_key(&sk);
    let SelectedCoin::PqTransparent { outpoint, .. } = &sel else {
        unreachable!()
    };
    let legacy_dup = SelectedCoin::Legacy {
        outpoint: outpoint.clone(),
        coin: transparent::bundle::TxOut::new(
            Zatoshis::const_from_u64(500_000),
            transparent::address::TransparentAddress::from_pubkey(&pk)
                .script()
                .into(),
        ),
        public_key: pk,
    };
    let res_cross = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel, legacy_dup],
        &recipient,
        PaymentAmount::Max,
        None,
        &standard_fee_rule(),
    );
    assert!(
        matches!(res_cross, Err(PaymentError::DuplicateInput)),
        "PQ + legacy duplicate outpoint must be refused"
    );
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (transaction-2): common @ f5805b7c pq::pczt::Input::parse predates common#828 and accepts the null outpoint (txid = 0, index = u32::MAX)"
)]
fn transaction_2_strict_pq_pczt_parser_refuses_null_outpoint() {
    let seed = SecretVec::new(vec![0x22u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 1);
    let body = single_key::body(ParameterSet::Bonsai, &keys[0].public_key).unwrap();
    let commitment = single_key::commitment(ParameterSet::Bonsai, &keys[0].public_key).unwrap();
    let null_input = pq_pczt::Input::parse(
        [0u8; 32],
        u32::MAX,
        Some(u32::MAX),
        1_000_000,
        0,
        1,
        commitment,
        body.0,
        Some(origin_for(&fp, &keys[0])),
        None,
        None,
        BTreeMap::new(),
    );
    assert!(
        null_input.is_err(),
        "PQ PCZT parser MUST refuse the null outpoint"
    );
}

// ---------------------------------------------------------------------------
// transaction-3: Claimed values match committed delta & fee accuracy
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(16))]

    #[test]
    fn transaction_3_proptest_fee_matches_inputs_minus_outputs_and_mismatched_funding_rejected(
        seed_byte in any::<u8>(),
        coin_val in 400_000u64..5_000_000u64,
        send_val in 10_000u64..200_000u64,
    ) {
        let seed = SecretVec::new(vec![seed_byte; 64]);
        let (fp, keys) = derive_keys_for_seed(&seed, 2);
        let (funding, sel) = selected_coin_for(&fp, &keys[0], 3, coin_val);
        let target = BlockHeight::from_u32(21);
        let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
            NetworkType::Regtest,
            zcash_address::unified::PqScheme::Bonsai,
            [0xDD; 32],
        ));
        let mut quoted = payment::propose(
            &WalletNetwork::Regtest,
            target,
            &[sel],
            &recipient,
            PaymentAmount::Exact(Zatoshis::from_u64(send_val).unwrap()),
            None,
            &standard_fee_rule(),
        )
        .unwrap();

        // Independent fee = inputs - outputs
        let outputs_sum: u64 = quoted
            .pczt
            .pq_transparent()
            .outputs()
            .iter()
            .map(|o| o.txout().value().into_u64())
            .sum();
        let expected_fee = coin_val - outputs_sum;
        prop_assert_eq!(quoted.fee.into_u64(), expected_fee);
        prop_assert_eq!(quoted.pczt.fee().unwrap().into_u64(), expected_fee);

        // PCZT declaring +1 zatoshi for the SAME funding outpoint MUST be rejected before any signer call
        let commitment = single_key::commitment(ParameterSet::Bonsai, &keys[0].public_key).unwrap();
        let tampered_sel = SelectedCoin::PqTransparent {
            outpoint: OutPoint::new(*funding.txid().as_ref(), 0),
            coin: PqTxOut::new(
                Zatoshis::from_u64(coin_val + 1).unwrap(),
                ParameterSet::Bonsai,
                commitment,
            ),
            public_key: keys[0].public_key,
            origin: origin_for(&fp, &keys[0]),
        };
        let mut tampered_quoted = payment::propose(
            &WalletNetwork::Regtest,
            target,
            &[tampered_sel],
            &recipient,
            PaymentAmount::Exact(Zatoshis::from_u64(send_val).unwrap()),
            None,
            &standard_fee_rule(),
        )
        .unwrap();
        prop_assert_eq!(
            tampered_quoted.pczt.pq_transparent().inputs()[0].prevout_txid(),
            quoted.pczt.pq_transparent().inputs()[0].prevout_txid()
        );
        prop_assert_eq!(
            tampered_quoted.pczt.pq_transparent().inputs()[0].prevout_index(),
            quoted.pczt.pq_transparent().inputs()[0].prevout_index()
        );
        let calls = AtomicUsize::new(0);
        let err = tampered_quoted
            .pczt
            .sign_bonsai(std::slice::from_ref(&funding), |_| {
                calls.fetch_add(1, Ordering::SeqCst);
                Ok::<_, ()>(None)
            });
        prop_assert!(matches!(
            err,
            Err(::pczt::v3::BonsaiSigningError::Proposal(::pczt::v3::Error::EffectsMismatch))
        ));
        prop_assert_eq!(calls.load(Ordering::SeqCst), 0);

        // Positive control: untampered PCZT reaches the signer callback once with the original funding tx
        let ok_calls = AtomicUsize::new(0);
        quoted
            .pczt
            .sign_bonsai(std::slice::from_ref(&funding), |_| {
                ok_calls.fetch_add(1, Ordering::SeqCst);
                Ok::<_, ()>(None)
            })
            .unwrap();
        prop_assert_eq!(ok_calls.load(Ordering::SeqCst), 1);
    }
}

// ---------------------------------------------------------------------------
// transaction-5: Change is recomputed, never trusted
// (Includes LIVE reproducer of Vizor-local bug in signing_checks::change!)
// ---------------------------------------------------------------------------

#[test]
fn transaction_5_vizor_signing_checks_accepts_genuine_and_rejects_replaced_single_change() {
    let seed = SecretVec::new(vec![0x51u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 3);
    let (_funding, sel) = selected_coin_for(&fp, &keys[0], 5, 2_000_000);
    let target = BlockHeight::from_u32(21);
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        [0xEE; 32],
    ));
    let quoted = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel],
        &recipient,
        PaymentAmount::Exact(Zatoshis::const_from_u64(500_000)),
        None,
        &standard_fee_rule(),
    )
    .unwrap();

    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, target).unwrap();
    let req_good = Request {
        path: String::new(),
        account: AccountUuid::from_uuid(Uuid::nil()),
        flow: "flow".into(),
        durable_id: Uuid::nil(),
        envelope: quoted.pczt.serialize(),
        funding: vec![],
        legacy: vec![],
        pq_keys: vec![keys[0]],
        change_index: Some(0),
    };
    assert!(
        signing_checks::change(&req_good, &quoted.pczt, &mut signer, AccountId::ZERO, target)
            .is_ok(),
        "genuine change at index 0 must pass signing_checks::change"
    );

    // Hostile: tamper the PCZT's change output commitment directly while keeping its key_origin
    let mut tampered_outputs: Vec<pq_pczt::Output> =
        quoted.pczt.pq_transparent().outputs().to_vec();
    let change_pos = tampered_outputs
        .iter()
        .position(|o| o.key_origin().is_some())
        .expect("find change output");
    let orig_change = &tampered_outputs[change_pos];
    tampered_outputs[change_pos] = pq_pczt::Output::parse(
        orig_change.txout().value().into_u64(),
        orig_change.txout().format(),
        orig_change.txout().scheme(),
        [0xBB; 32],
        orig_change.key_origin().cloned(),
        BTreeMap::new(),
    )
    .unwrap();
    let tampered_pczt = make_pczt_with_pq(
        &quoted.pczt,
        quoted.pczt.pq_transparent().inputs().to_vec(),
        tampered_outputs,
        target,
    );
    assert!(
        signing_checks::change(&req_good, &tampered_pczt, &mut signer, AccountId::ZERO, target)
            .is_err(),
        "replaced change commitment in PCZT must fail signing_checks::change"
    );
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (transaction-5, VIZOR-LOCAL): signing_checks::change uses outputs().iter().any(...) so a split-change PCZT carrying genuine change PLUS a second attacker-owned output labelled with a key_origin passes check"
)]
fn transaction_5_strict_vizor_signing_checks_must_reject_split_hostile_labelled_change() {
    let seed = SecretVec::new(vec![0x52u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 3);
    let (_funding, sel) = selected_coin_for(&fp, &keys[0], 5, 2_000_000);
    let target = BlockHeight::from_u32(21);
    let attacker_commitment = [0xFA; 32];
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        attacker_commitment,
    ));
    let quoted = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel],
        &recipient,
        PaymentAmount::Exact(Zatoshis::const_from_u64(500_000)),
        None,
        &standard_fee_rule(),
    )
    .unwrap();

    // Attack: label the attacker's output with a valid key_origin of the signer (keys[2]),
    // keeping the genuine change output at keys[0] untouched!
    let mut pq_outputs: Vec<pq_pczt::Output> = quoted.pczt.pq_transparent().outputs().to_vec();
    let hostile_idx = pq_outputs
        .iter()
        .position(|o| o.txout().commitment() == &attacker_commitment)
        .expect("find attacker output");
    pq_outputs[hostile_idx].set_key_origin(origin_for(&fp, &keys[2]));
    let hostile_pczt = make_pczt_with_pq(
        &quoted.pczt,
        quoted.pczt.pq_transparent().inputs().to_vec(),
        pq_outputs,
        target,
    );

    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, target).unwrap();
    let req = Request {
        path: String::new(),
        account: AccountUuid::from_uuid(Uuid::nil()),
        flow: "flow".into(),
        durable_id: Uuid::nil(),
        envelope: hostile_pczt.serialize(),
        funding: vec![],
        legacy: vec![],
        pq_keys: vec![keys[0]],
        change_index: Some(0),
    };
    assert!(
        signing_checks::change(&req, &hostile_pczt, &mut signer, AccountId::ZERO, target).is_err(),
        "signing_checks::change MUST refuse a PCZT containing ANY output with a mismatched key_origin"
    );
}

// ---------------------------------------------------------------------------
// transaction-7 & transaction-8: Existing signatures & check-all-before-sign
// ---------------------------------------------------------------------------

#[test]
fn transaction_7_valid_existing_sig_needs_no_new_call_and_invalid_sig_rejected_at_extract() {
    let seed = SecretVec::new(vec![0x71u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 2);
    let (f0, sel0) = selected_coin_for(&fp, &keys[0], 10, 1_000_000);
    let (f1, sel1) = selected_coin_for(&fp, &keys[1], 11, 1_000_000);
    let target = BlockHeight::from_u32(21);
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        [0x99; 32],
    ));

    let mut q = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel0, sel1],
        &recipient,
        PaymentAmount::Max,
        None,
        &standard_fee_rule(),
    )
    .unwrap();

    // Sign ONLY input 0 first
    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, target).unwrap();
    let calls1 = AtomicUsize::new(0);
    q.pczt
        .sign_bonsai(&[f0.clone(), f1.clone()], |req| {
            if req.pq_input() == 0 {
                calls1.fetch_add(1, Ordering::SeqCst);
                let sig = signer
                    .sign(&[PqSignRequest {
                        origin: keys[0].origin,
                        message: req.digest().to_vec(),
                        ctx: req.signing_context().into(),
                    }])
                    .unwrap();
                Ok::<_, ()>(Some(sig[0].0.clone()))
            } else {
                Ok(None)
            }
        })
        .unwrap();
    assert_eq!(calls1.load(Ordering::SeqCst), 1);

    // Calling sign_bonsai again must only ask for input 1 (valid sig on input 0 is skipped)
    let mut asked_inputs = Vec::new();
    q.pczt
        .sign_bonsai(&[f0.clone(), f1.clone()], |req| {
            asked_inputs.push(req.pq_input());
            let sig = signer
                .sign(&[PqSignRequest {
                    origin: keys[1].origin,
                    message: req.digest().to_vec(),
                    ctx: req.signing_context().into(),
                }])
                .unwrap();
            Ok::<_, ()>(Some(sig[0].0.clone()))
        })
        .unwrap();
    assert_eq!(asked_inputs, vec![1], "already-signed input 0 must not be re-signed");

    // Extract succeeds when both valid
    let fin = clone_pczt(&q.pczt, target).finalize().unwrap();
    assert!(fin.extract(&[f0.clone(), f1.clone()]).is_ok());

    // Corrupted signature on finalized PCZT MUST be rejected at extract
    let mut bad_inputs = q.pczt.pq_transparent().inputs().to_vec();
    let i0 = &bad_inputs[0];
    let mut flipped_sig = i0.signature().unwrap().to_vec();
    flipped_sig[0] ^= 0xFF;
    bad_inputs[0] = pq_pczt::Input::parse(
        (*i0.prevout_txid()).into(),
        i0.prevout_index(),
        i0.sequence(),
        i0.coin().value().into_u64(),
        i0.coin().format(),
        i0.coin().scheme(),
        *i0.coin().commitment(),
        i0.body().to_vec(),
        i0.key_origin().cloned(),
        Some(flipped_sig),
        None,
        BTreeMap::new(),
    )
    .unwrap();
    let bad_pczt = make_pczt_with_pq(
        &q.pczt,
        bad_inputs,
        q.pczt.pq_transparent().outputs().to_vec(),
        target,
    );
    let bad_fin = bad_pczt.finalize().unwrap();
    assert!(
        matches!(bad_fin.extract(&[f0, f1]), Err(::pczt::v3::Error::InvalidSignature)),
        "corrupted signature must be rejected at extract"
    );
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (transaction-7/8): common @ f5805b7c predates common#828 — pq::pczt::Bundle::sign skips inputs carrying bogus pre-existing signatures/script_sigs instead of verifying them before signing"
)]
fn transaction_7_8_strict_invalid_existing_sig_stops_signing_other_inputs_with_zero_calls() {
    let seed = SecretVec::new(vec![0x72u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 2);
    let (f0, sel0) = selected_coin_for(&fp, &keys[0], 12, 1_000_000);
    let (f1, sel1) = selected_coin_for(&fp, &keys[1], 13, 1_000_000);
    let target = BlockHeight::from_u32(21);
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        [0x88; 32],
    ));

    let q = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel0, sel1],
        &recipient,
        PaymentAmount::Max,
        None,
        &standard_fee_rule(),
    )
    .unwrap();

    // Inject a bogus signature on input 1 (valid length 7812, random bytes)
    let mut inputs = q.pczt.pq_transparent().inputs().to_vec();
    let i1 = &inputs[1];
    inputs[1] = pq_pczt::Input::parse(
        (*i1.prevout_txid()).into(),
        i1.prevout_index(),
        i1.sequence(),
        i1.coin().value().into_u64(),
        i1.coin().format(),
        i1.coin().scheme(),
        *i1.coin().commitment(),
        i1.body().to_vec(),
        i1.key_origin().cloned(),
        Some(vec![0xEE; 7812]),
        None,
        BTreeMap::new(),
    )
    .unwrap();
    let mut bad_pczt = make_pczt_with_pq(
        &q.pczt,
        inputs,
        q.pczt.pq_transparent().outputs().to_vec(),
        target,
    );

    let calls = AtomicUsize::new(0);
    let res = bad_pczt.sign_bonsai(&[f0, f1], |_| {
        calls.fetch_add(1, Ordering::SeqCst);
        Ok::<_, ()>(None)
    });
    assert!(res.is_err(), "bogus existing signature on input 1 must refuse signing");
    assert_eq!(
        calls.load(Ordering::SeqCst),
        0,
        "zero signer calls must occur before all inputs pass verification"
    );
}

// ---------------------------------------------------------------------------
// transaction-9: Key origins stay in the hardened range (< 2^31)
// ---------------------------------------------------------------------------

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (transaction-9): common @ f5805b7c pq::pczt::Output::parse predates common#828 and accepts key_origin account >= 2^31"
)]
fn transaction_9_strict_pczt_parser_refuses_non_hardened_account() {
    let commitment = [0x44u8; 32];
    let bad_acc = KeyOrigin::new([0u8; 32], 1u32 << 31, 0, 0, 1);
    assert!(
        pq_pczt::Output::parse(100_000, 0, 1, commitment, Some(bad_acc), BTreeMap::new()).is_err(),
        "account 2^31 must be refused"
    );
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (transaction-9): common @ f5805b7c pq::pczt::Output::parse predates common#828 and accepts key_origin index >= 2^31"
)]
fn transaction_9_strict_pczt_parser_refuses_non_hardened_index() {
    let commitment = [0x44u8; 32];
    let bad_idx = KeyOrigin::new([0u8; 32], 0, 1u32 << 31, 0, 1);
    assert!(
        pq_pczt::Output::parse(100_000, 0, 1, commitment, Some(bad_idx), BTreeMap::new()).is_err(),
        "index 2^31 must be refused"
    );
}

// ---------------------------------------------------------------------------
// transaction-10: Single-key body commitment & unspendable bodies refused
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn transaction_10_proptest_single_key_commitment_matches_sha256_oracle(
        pk in any::<[u8; 40]>(),
    ) {
        let got = single_key::commitment(ParameterSet::Bonsai, &pk).unwrap();
        let expected = independent_single_key_commitment(&pk);
        prop_assert_eq!(got, expected);

        let body = single_key::body(ParameterSet::Bonsai, &pk).unwrap();
        prop_assert_eq!(body.0.len(), 42);
        prop_assert_eq!(body.0[0], 0x28);
        prop_assert_eq!(&body.0[1..41], &pk[..]);
        prop_assert_eq!(body.0[41], 0xba);
    }
}

#[test]
fn transaction_10_worked_vector_and_unspendable_bodies_rejected() {
    // Exact worked example from PQ transparent protocol ZIP & wallet ZIP transaction-10
    let pk: [u8; 40] = hex::decode(
        "c7dafd90b356690c2fc2e5f89bbe5174172acde077a719deace0852d8a65eec1bbb72d4c40759d07",
    )
    .unwrap()
    .try_into()
    .unwrap();
    let expected: [u8; 32] =
        hex::decode("28e3c0184c4c19c99ba71f135629cc9be25f4ecd0dc8429265e1c6e6cb70012e")
            .unwrap()
            .try_into()
            .unwrap();
    assert_eq!(single_key::commitment(ParameterSet::Bonsai, &pk).unwrap(), expected);
    assert_eq!(independent_single_key_commitment(&pk), expected);

    // 39-byte public key refused
    assert!(single_key::body(ParameterSet::Bonsai, &[0x11; 39]).is_err());
    assert!(single_key::commitment(ParameterSet::Bonsai, &[0x11; 39]).is_err());

    // Negative control: wrong-length 39-byte pubkey accepted would fail
    assert_negative_control_fails("transaction-10 39-byte pubkey accepted", || {
        assert!(single_key::body(ParameterSet::Bonsai, &[0x11; 39]).is_ok());
    });
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (transaction-10): common @ f5805b7c PqOutput::committing_to accepts bodies containing legacy OP_CHECKSIG (0xac) without rejecting unspendable bodies at output creation"
)]
fn transaction_10_strict_pq_output_committing_to_refuses_legacy_opcode_body() {
    let legacy_opcode_body = zcash_script::script::Code(vec![0xac]);
    assert!(
        PqOutput::committing_to(ParameterSet::Bonsai, &legacy_opcode_body).is_err(),
        "legacy OP_CHECKSIG body must be rejected before committing"
    );
}

// ---------------------------------------------------------------------------
// transaction-11: Combiner algebraic laws & conflict refusal
// ---------------------------------------------------------------------------

#[test]
fn transaction_11_pczt_combiner_commutative_associative_idempotent_and_refuses_conflicts() {
    let seed = SecretVec::new(vec![0x91u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 2);
    let (f0, sel0) = selected_coin_for(&fp, &keys[0], 20, 1_000_000);
    let (f1, sel1) = selected_coin_for(&fp, &keys[1], 21, 1_000_000);
    let target = BlockHeight::from_u32(21);
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        [0x55; 32],
    ));

    let base = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel0.clone(), sel1.clone()],
        &recipient,
        PaymentAmount::Max,
        None,
        &standard_fee_rule(),
    )
    .unwrap()
    .pczt;

    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, target).unwrap();
    let mut sign_only = |pczt: &mut ::pczt::v3::Pczt, idx: usize| {
        pczt.sign_bonsai(&[f0.clone(), f1.clone()], |req| {
            if req.pq_input() == idx {
                let sig = signer
                    .sign(&[PqSignRequest {
                        origin: keys[idx].origin,
                        message: req.digest().to_vec(),
                        ctx: req.signing_context().into(),
                    }])
                    .unwrap();
                Ok::<_, ()>(Some(sig[0].0.clone()))
            } else {
                Ok(None)
            }
        })
        .unwrap();
    };

    let mut p0 = clone_pczt(&base, target);
    sign_only(&mut p0, 0);
    let mut p1 = clone_pczt(&base, target);
    sign_only(&mut p1, 1);

    // Commutativity: combine(p0, p1) == combine(p1, p0)
    let ab = clone_pczt(&p0, target).combine(clone_pczt(&p1, target)).unwrap();
    let ba = clone_pczt(&p1, target).combine(clone_pczt(&p0, target)).unwrap();
    let tx_ab = clone_pczt(&ab, target)
        .finalize()
        .unwrap()
        .extract(&[f0.clone(), f1.clone()])
        .unwrap();
    let tx_ba = clone_pczt(&ba, target)
        .finalize()
        .unwrap()
        .extract(&[f0.clone(), f1.clone()])
        .unwrap();
    let mut raw_ab = Vec::new();
    let mut raw_ba = Vec::new();
    tx_ab.write(&mut raw_ab).unwrap();
    tx_ba.write(&mut raw_ba).unwrap();
    assert_eq!(raw_ab, raw_ba, "combiner must be commutative");

    // Idempotence: combine(ab, ab) == ab
    let ab_idem = clone_pczt(&ab, target)
        .combine(clone_pczt(&ab, target))
        .unwrap();
    assert_eq!(ab.serialize(), ab_idem.serialize(), "combiner must be idempotent");

    // Associativity: combine(combine(base, p0), p1) == combine(base, combine(p0, p1))
    let left_assoc = clone_pczt(&base, target)
        .combine(clone_pczt(&p0, target))
        .unwrap()
        .combine(clone_pczt(&p1, target))
        .unwrap();
    let right_assoc = clone_pczt(&base, target)
        .combine(clone_pczt(&p0, target).combine(clone_pczt(&p1, target)).unwrap())
        .unwrap();
    assert_eq!(
        left_assoc.serialize(),
        right_assoc.serialize(),
        "combiner must be associative"
    );

    // Effecting-data conflict MUST be refused
    let other_recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        [0x66; 32],
    ));
    let diff_effects = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel0, sel1],
        &other_recipient,
        PaymentAmount::Max,
        None,
        &standard_fee_rule(),
    )
    .unwrap()
    .pczt;
    assert!(
        clone_pczt(&p0, target).combine(diff_effects).is_err(),
        "combining PCZTs with differing effecting data must fail"
    );

    // Two different signatures for the same input & key MUST be refused
    let mut p0_conflict_inputs = p0.pq_transparent().inputs().to_vec();
    let orig_sig = p0_conflict_inputs[0].signature().unwrap().to_vec();
    let mut flipped_sig = orig_sig.clone();
    flipped_sig[0] ^= 0xFF;
    let i0 = &p0_conflict_inputs[0];
    p0_conflict_inputs[0] = pq_pczt::Input::parse(
        (*i0.prevout_txid()).into(),
        i0.prevout_index(),
        i0.sequence(),
        i0.coin().value().into_u64(),
        i0.coin().format(),
        i0.coin().scheme(),
        *i0.coin().commitment(),
        i0.body().to_vec(),
        i0.key_origin().cloned(),
        Some(flipped_sig),
        None,
        BTreeMap::new(),
    )
    .unwrap();
    let p0_conflict = make_pczt_with_pq(
        &p0,
        p0_conflict_inputs,
        p0.pq_transparent().outputs().to_vec(),
        target,
    );
    assert!(
        p0.combine(p0_conflict).is_err(),
        "combiner MUST refuse two different signatures for the same PQ input"
    );
}

// ---------------------------------------------------------------------------
// Hardware Device Refusal Boundary Tests (`device-1..8` omission gates)
// ---------------------------------------------------------------------------

#[test]
fn device_boundary_real_valid_pczt_v3_rejected_by_all_hardware_entrypoints() {
    let seed = SecretVec::new(vec![0xD1u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 1);
    let (_funding, sel) = selected_coin_for(&fp, &keys[0], 30, 1_500_000);
    let target = BlockHeight::from_u32(21);
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        zcash_address::unified::PqScheme::Bonsai,
        [0x77; 32],
    ));
    let valid_v3 = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel],
        &recipient,
        PaymentAmount::Max,
        None,
        &standard_fee_rule(),
    )
    .unwrap()
    .pczt
    .serialize();
    assert!(valid_v3.starts_with(b"PCZT\x03\x00\x00\x00"));

    assert!(keystone::ensure_supported_pczt(&valid_v3).is_err());
    assert!(keystone::encode_pczt_to_ur(&valid_v3).is_err());
    assert!(sync_pczt::prepare_pczt_for_keystone_batch(&valid_v3).is_err());
    assert!(ledger::finalize_pczt_signing(&valid_v3, &[]).is_err());
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(16))]

    /// Vizor omits hardware Bonsai signing (`device-1..8`).
    /// Any payload with PCZT v3 magic is rejected by Keystone and Ledger entrypoints
    /// before building any device command or UR.
    #[test]
    fn device_boundary_proptest_keystone_and_ledger_refuse_all_pczt_v3_payloads(
        tail in prop::collection::vec(any::<u8>(), 0..512),
    ) {
        let mut payload = b"PCZT\x03\x00\x00\x00".to_vec();
        payload.extend_from_slice(&tail);

        prop_assert!(keystone::ensure_supported_pczt(&payload).is_err());
        prop_assert!(keystone::encode_pczt_to_ur(&payload).is_err());
        prop_assert!(sync_pczt::prepare_pczt_for_keystone_batch(&payload).is_err());
        prop_assert!(ledger::finalize_pczt_signing(&payload, &[]).is_err());
    }
}
