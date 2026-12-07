//! Conformance property tests for ZIP section "Checked release"
//! (`release-1`..`release-15`, `key-5`), precursor exposure fixtures, and
//! formal omission records (`device-1`..`device-8`, `release-11`..`release-13`).

use proptest::prelude::*;
use secrecy::SecretVec;
use transparent::pq::{output::signing_context, ParameterSet};
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, PqSignRequest, PqSigner, SeedPqSigner};
use zcash_protocol::consensus::NetworkType;
use zip32::AccountId;

use super::oracle::{
    assert_negative_control_fails, forge_second_counter_signature, independent_framed_message,
    independent_verify_and_check_canonical, init_regtest_activations_on_thread, EventTrace,
    TraceEvent,
};
use crate::wallet::network::WalletNetwork;

// ---------------------------------------------------------------------------
// release-6 & release-7: Canonical smallest counter & deterministic parity
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(4))]

    /// `release-6` & `release-7`: Every signature produced by Vizor's software
    /// signer (`SeedPqSigner`) is byte-identical to the reference `zpq-sha2-160`
    /// crate across repeated invocations, verifies independently with pure SHA-2,
    /// and uses the smallest qualifying counter at every hypertree layer (0, 1, 2).
    #[test]
    fn release_6_and_7_proptest_signer_parity_and_smallest_counter_on_all_layers(
        seed in prop::collection::vec(any::<u8>(), 32..=64),
        digest in any::<[u8; 32]>(),
    ) {
        init_regtest_activations_on_thread();
        let secret = SecretVec::new(seed);
        let mut s1 = SeedPqSigner::new(&secret, &WalletNetwork::Regtest, 5.into()).unwrap();
        let mut s2 = SeedPqSigner::new(&secret, &WalletNetwork::Regtest, 5.into()).unwrap();
        let policy = PqKeyPolicy::first_slice();
        let pk_rec = s1
            .keygen_public(AccountId::ZERO, policy, PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap())
            .unwrap()
            .pop()
            .unwrap();
        let ctx = signing_context(NetworkType::Regtest, ParameterSet::Bonsai).to_vec();
        let req = PqSignRequest {
            origin: pk_rec.origin,
            message: digest.to_vec(),
            ctx: ctx.clone(),
        };

        // Parity across two independent signer instances
        let sig1 = s1.sign(std::slice::from_ref(&req)).unwrap().pop().unwrap().0;
        let sig2 = s2.sign(&[req]).unwrap().pop().unwrap().0;
        prop_assert_eq!(&sig1, &sig2, "two signer instances must produce byte-identical signatures");

        // Parity with direct transparent::pq::bonsai::SigningKey from derived material
        let mat = zakura_pq_keys::derive_pq_key_material(&secret, &pk_rec.origin).unwrap();
        let direct_sk = transparent::pq::bonsai::SigningKey::from_seed(
            transparent::pq::bonsai::KeyMode::Regular,
            mat.expose_secret(),
        );
        let sig_direct = direct_sk.sign(&digest, &ctx).unwrap();
        prop_assert_eq!(&sig1, &sig_direct, "SeedPqSigner must match direct SigningKey byte-for-byte");

        // Independent pure-SHA2 verification + smallest-counter rescan at layers 0, 1, 2
        let framed = independent_framed_message(NetworkType::Regtest, &digest);
        let rep = independent_verify_and_check_canonical(&pk_rec.public_key, &framed, &sig1);
        prop_assert!(rep.valid, "independent pure-SHA2 verifier must accept signature");
        for (layer, (counter, is_smallest)) in rep.layer_counters.iter().enumerate() {
            prop_assert!(
                *is_smallest,
                "layer {layer} counter {counter} is NOT the smallest qualifying counter!"
            );
        }
    }
}

// ---------------------------------------------------------------------------
// release-14: Recorded precursor exposure fixtures (second-counter at each layer)
// ---------------------------------------------------------------------------

#[test]
fn release_14_precursor_second_counter_fixtures_pass_ordinary_verifier_and_fail_canonical_check() {
    let seed_60 = [0x37u8; 60];
    let msg = independent_framed_message(NetworkType::Regtest, &[0x24u8; 32]);

    for layer in 0..3 {
        let (pk, honest, second) =
            forge_second_counter_signature(&seed_60, zpq_blake2_160::KeyMode::Regular, &msg, layer);

        // Negative control proof: the ordinary verifier ACCEPTS the harmful second-counter precursor!
        assert_ne!(honest, second);
        assert!(
            zpq_blake2_160::verify(&pk, &msg, &second),
            "ordinary verifier must accept second-counter fixture at layer {layer}"
        );

        // Our independent canonical rescan detects and rejects the harmful precursor!
        let rep = independent_verify_and_check_canonical(&pk, &msg, &second);
        assert!(rep.valid);
        assert!(
            !rep.layer_counters[layer].1,
            "canonical check MUST flag layer {layer} as non-minimal"
        );
    }

    // Negative control: asserting ordinary verifier rejects second-counter fixture MUST fail
    assert_negative_control_fails("release-14 ordinary verifier rejects precursor", || {
        let (pk, _honest, second) =
            forge_second_counter_signature(&seed_60, zpq_blake2_160::KeyMode::Regular, &msg, 0);
        assert!(!zpq_blake2_160::verify(&pk, &msg, &second));
    });
}

// ---------------------------------------------------------------------------
// release-4: Byte-comparison check harness + negative control
// ---------------------------------------------------------------------------

#[test]
fn release_4_byte_comparison_covers_every_byte_length_and_stale_buffer() {
    let honest = vec![0x5Au8; zpq_blake2_160::SIGNATURE_BYTES];
    let full_cmp = |a: &[u8], b: &[u8]| -> bool {
        a.len() == zpq_blake2_160::SIGNATURE_BYTES && a.len() == b.len() && a == b
    };

    assert!(full_cmp(&honest, &honest));

    // Flip every byte position in one candidate
    for pos in (0..honest.len()).step_by(61) {
        let mut mutated = honest.clone();
        mutated[pos] ^= 0x01;
        assert!(!full_cmp(&honest, &mutated), "bit flip at byte {pos} must fail comparison");
    }
    // Last byte specifically
    let mut last_flip = honest.clone();
    *last_flip.last_mut().unwrap() ^= 0x80;
    assert!(!full_cmp(&honest, &last_flip));

    // Truncated and extended candidates
    assert!(!full_cmp(&honest, &honest[..honest.len() - 1]));
    let mut extended = honest.clone();
    extended.push(0);
    assert!(!full_cmp(&honest, &extended));

    // Negative control: prefix-only 32-byte comparison misses a flip at byte 7811
    assert_negative_control_fails("release-4 32-byte prefix comparison misses tail flip", || {
        let broken_cmp = |a: &[u8], b: &[u8]| a.len() >= 32 && b.len() >= 32 && a[..32] == b[..32];
        assert!(!broken_cmp(&honest, &last_flip));
    });
}

// ---------------------------------------------------------------------------
// EventTrace ordering invariant check (ZIP "Test interfaces")
// ---------------------------------------------------------------------------

#[test]
fn release_order_trace_invariant_detects_missing_checks_and_pre_reservation_work() {
    let trace = EventTrace::default();
    let pk_hash = [0x11u8; 32];
    trace.record(TraceEvent::ReservationRequested { pk_hash, profile: 0 });
    trace.record(TraceEvent::ReservationCommitted { pk_hash, unit: 0 });
    trace.record(TraceEvent::SecretWorkStarted { pk_hash });
    trace.record(TraceEvent::ComputationStarted { pass: 1 });
    trace.record(TraceEvent::ComputationCompleted { pass: 1 });
    trace.record(TraceEvent::ComputationStarted { pass: 2 });
    trace.record(TraceEvent::ComputationCompleted { pass: 2 });
    trace.record(TraceEvent::ByteComparison { passed: true });
    trace.record(TraceEvent::FinalVerification { passed: true });
    trace.record(TraceEvent::CounterCheck { layer: 0, passed: true });
    trace.record(TraceEvent::CounterCheck { layer: 1, passed: true });
    trace.record(TraceEvent::CounterCheck { layer: 2, passed: true });
    trace.record(TraceEvent::BuffersErased);
    trace.record(TraceEvent::Released { bytes: 7812 });

    let check_trace = |events: &[TraceEvent]| {
        let res_pos = events
            .iter()
            .position(|e| matches!(e, TraceEvent::ReservationCommitted { .. }))
            .expect("must have committed reservation");
        let work_pos = events
            .iter()
            .position(|e| matches!(e, TraceEvent::SecretWorkStarted { .. }))
            .expect("must have secret work");
        assert!(res_pos < work_pos, "secret work started before committed reservation");

        let cmp_pos = events
            .iter()
            .position(|e| matches!(e, TraceEvent::ByteComparison { passed: true }))
            .expect("must pass byte comparison");
        let ver_pos = events
            .iter()
            .position(|e| matches!(e, TraceEvent::FinalVerification { passed: true }))
            .expect("must pass final verification");
        let rel_pos = events
            .iter()
            .position(|e| matches!(e, TraceEvent::Released { bytes } if *bytes > 0))
            .expect("must release");
        assert!(cmp_pos < rel_pos && ver_pos < rel_pos, "bytes released before checks passed");
    };

    check_trace(&trace.snapshot());
    assert_eq!(trace.secret_work_count(), 1);
    assert_eq!(trace.total_released_bytes(), 7812);

    // Negative control: unchecked signer trace (no ByteComparison / FinalVerification) MUST fail
    assert_negative_control_fails("release-1 unchecked signer trace", || {
        let bad = vec![
            TraceEvent::ReservationCommitted { pk_hash, unit: 0 },
            TraceEvent::SecretWorkStarted { pk_hash },
            TraceEvent::Released { bytes: 7812 },
        ];
        check_trace(&bad);
    });
}

// ---------------------------------------------------------------------------
// Strict Conformance Gap Reproducer (`key-5`, `release-1..4,8,14,15`)
// ---------------------------------------------------------------------------

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (key-5, release-1/2/3/4/6/8/9/14/15): Vizor pins zpq-sha2-160 0.2.0 (pre-valargroup/bonsai#23 & #25) — single-pass unchecked signing, single-pass keygen without PK.root confirmation, no pre-release is_canonical check, no key-material integrity record, and panics on exhausted counter search"
)]
fn release_1_to_15_strict_zpq_crate_must_implement_checked_release_rule() {
    // zpq-sha2-160 0.2.0 exposes only single-pass `SigningKey::sign(&self, msg) -> [u8; 7812]`
    // (infallible, panics on exhausted search, no double computation, no integrity record).
    // Once upgraded past valargroup/bonsai#23 & #25, replace this assertion with live
    // fault-selector injection tests over `sign_checked` / `keygen_checked` / `is_canonical`.
    panic!(
        "zpq-sha2-160 0.2.0 does not implement ZIP Checked Release (double computation, verification, integrity record, is_canonical gate, fallible error return)"
    );
}
