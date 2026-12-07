//! Conformance property tests for ZIP section "Checked release"
//! (`release-6`, `release-7`, `release-14`).
//!
//! Note: `zpq-blake2-160 0.4.0-rc.1` does not yet expose the checked-release
//! API (`sign_checked`, `keygen_checked`, `is_canonical`, fault-injection
//! hooks). Those unimplemented-API gaps (`key-5`, `release-1..4,8,15`) are
//! tracked in `docs/bonsai-conformance-report.md` rather than asserted via
//! non-behavioural placeholders.

use proptest::prelude::*;
use secrecy::SecretVec;
use transparent::pq::{output::signing_context, ParameterSet};
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, PqSignRequest, PqSigner, SeedPqSigner};
use zcash_protocol::consensus::NetworkType;
use zip32::AccountId;

use super::oracle::{
    assert_negative_control_fails, forge_second_counter_signature, independent_framed_message,
    independent_verify_and_check_canonical, init_regtest_activations_on_thread,
};
use crate::wallet::network::WalletNetwork;

// ---------------------------------------------------------------------------
// release-6 & release-7: Canonical smallest counter & deterministic parity
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(4))]

    /// `release-6` & `release-7`: Every signature produced by Vizor's software
    /// signer (`SeedPqSigner`) is byte-identical to `transparent::pq::bonsai::SigningKey`
    /// across repeated invocations, verifies independently with our BLAKE2
    /// oracle, and uses the smallest qualifying counter at every hypertree
    /// layer (0, 1, 2).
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

        // Independent BLAKE2 verification + smallest-counter rescan at layers 0, 1, 2
        let framed = independent_framed_message(NetworkType::Regtest, &digest);
        let rep = independent_verify_and_check_canonical(&pk_rec.public_key, &framed, &sig1);
        prop_assert!(rep.valid, "independent BLAKE2 verifier must accept signature");
        for (layer, (counter, is_smallest)) in rep.layer_counters.iter().enumerate() {
            prop_assert!(
                *is_smallest,
                "layer {layer} counter {counter} is NOT the smallest qualifying counter!"
            );
        }
    }
}

// ---------------------------------------------------------------------------
// release-14: Second-counter precursor fixtures (verifier design vs canonical check)
// ---------------------------------------------------------------------------

#[test]
fn release_14_precursor_second_counter_fixtures_pass_ordinary_verifier_and_fail_canonical_check() {
    let seed_60 = [0x37u8; 60];
    let msg = independent_framed_message(NetworkType::Regtest, &[0x24u8; 32]);

    for layer in 0..3 {
        let (pk, honest, second) =
            forge_second_counter_signature(&seed_60, zpq_blake2_160::KeyMode::Regular, &msg, layer);

        // By spec design, the ordinary stateless verifier accepts any qualifying counter
        // (it cannot know whether a smaller qualifying counter exists without rescanning).
        assert_ne!(honest, second);
        assert!(
            zpq_blake2_160::verify(&pk, &msg, &second),
            "ordinary verifier must accept second-counter fixture at layer {layer}"
        );

        // A signer-side canonical rescan detects and rejects the non-minimal counter.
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
