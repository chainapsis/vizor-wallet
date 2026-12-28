use super::*;
use vizor_vault_core::transparent_inputs::classify_transparent_outputs;
const PAYMENT: &[u8] = include_bytes!("../../../../fixtures/pczt-validation/tex-payment.pczt");
fn fixture() -> (NetworkId, Pczt, AccountContext, TransparentAccountContext) {
    let export = crate::public_test_contexts::export(NetworkId::Testnet, "native-payment");
    let signing =
        vizor_vault_core::signing_account::SigningAccountContext::from_account_export(&export)
            .unwrap();
    (
        export.network,
        Pczt::parse(PAYMENT).unwrap(),
        signing.account_context().clone(),
        signing.transparent_context().clone(),
    )
}

fn signature_wire_bytes(two: bool) -> Vec<u8> {
    let (_, pczt, _, _) = fixture();
    let mut wire = transparent_wire(&pczt).unwrap();
    wire.inputs[0].partial_signatures.clear();
    wire.inputs[0]
        .partial_signatures
        .insert([2; 33], vec![0x5a; 127].into());
    if two {
        wire.inputs[0]
            .partial_signatures
            .insert([3; 33], vec![0x6c; 129].into());
    }
    postcard::to_allocvec(&wire).unwrap()
}

#[test]
fn transparent_wire_owners_clear_on_success() {
    let bytes = signature_wire_bytes(false);
    let probe = crate::zeroize_probe::Probe::begin(false);
    let wire = decode_transparent_wire(bytes).unwrap();
    assert_eq!(wire.inputs[0].partial_signatures.len(), 1);
    drop(wire);
    let observed = probe.finish();
    observed.assert_cleared(crate::zeroize_probe::Kind::Signature, 1);
    observed.assert_cleared(crate::zeroize_probe::Kind::Postcard, 1);
}

#[test]
fn transparent_wire_owners_clear_on_partial_map_decode_error() {
    let mut bytes = signature_wire_bytes(true);
    let second = bytes
        .windows(129)
        .position(|value| value == [0x6c; 129])
        .unwrap();
    bytes.truncate(second + 64);
    let probe = crate::zeroize_probe::Probe::begin(false);
    assert!(decode_transparent_wire(bytes).is_err());
    let observed = probe.finish();
    observed.assert_cleared(crate::zeroize_probe::Kind::Signature, 1);
    observed.assert_cleared(crate::zeroize_probe::Kind::Postcard, 1);
}

#[test]
fn high_internal_change_index_keeps_verified_change_and_signs_once() {
    let (network, payment, ordinary, context) = fixture();
    let pczt = Pczt::parse(
        &crate::test_support::with_public_fixture_internal_change_output(&payment, &context, 1_001),
    )
    .unwrap();
    let outputs = classify_transparent_outputs(network, &pczt, &context, 1).unwrap();
    assert_eq!(outputs.len(), 1);
    // The private warning threshold is covered in core's exact 999/1000/1001
    // predicate test; this signing fixture preserves its verified index/scope.
    assert!(matches!(
        outputs[0].classification,
        vizor_vault_core::transparent_inputs::TransparentOutputClassification::VerifiedChange {
            scope: TransparentInputScope::Internal,
            child_index: 1_001,
            ..
        }
    ));

    let reviewed = validate_transparent_inputs(network, &pczt, &context, 1).unwrap();
    let seed = bip39::Mnemonic::from_entropy(&[0_u8; 32])
        .unwrap()
        .to_seed_normalized("");
    let signatures =
        sign_transparent_inputs(network, &pczt, &context, &ordinary, &reviewed, &seed).unwrap();
    assert_eq!(signatures.len(), 1);
}

#[test]
fn selected_seed_verification_covers_both_networks_and_rejects_a_foreign_t_context() {
    use crate::native_vault::VaultDraft;
    use zeroize::Zeroizing;

    let seed = bip39::Mnemonic::from_entropy(&[0u8; 32])
        .unwrap()
        .to_seed_normalized("");
    let foreign_seed = bip39::Mnemonic::from_entropy(&[1u8; 32])
        .unwrap()
        .to_seed_normalized("");
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let vault =
            VaultDraft::from_entropy_for_network(Zeroizing::new([0u8; 32]), network).unwrap();
        let words = vault.word_indices().unwrap();

        let vault = VaultDraft::restore_for_network(words.as_slice(), network).unwrap();
        let vault = vault.complete_restore().unwrap();
        let account = vault.account_export().unwrap();
        let ordinary = AccountContext::from_account_export(&account).unwrap();
        let context = TransparentAccountContext::new(
            &ordinary,
            account.account_index,
            *account.seed_fingerprint.as_bytes(),
            ordinary.transparent_account_pubkey(),
        )
        .unwrap();
        verify_selected_seed(&context, &ordinary, &seed).unwrap();

        let foreign_vault =
            VaultDraft::from_entropy_for_network(Zeroizing::new([1u8; 32]), network).unwrap();
        let foreign_words = foreign_vault.word_indices().unwrap();
        let foreign_vault = VaultDraft::restore_for_network(foreign_words.as_slice(), network)
            .unwrap()
            .complete_restore()
            .unwrap();
        let foreign_account = foreign_vault.account_export().unwrap();
        let foreign_ordinary = AccountContext::from_account_export(&foreign_account).unwrap();
        // A valid key from another account must fail even with our fingerprint.
        assert!(matches!(
            TransparentAccountContext::new(
                &ordinary,
                account.account_index,
                *account.seed_fingerprint.as_bytes(),
                foreign_ordinary.transparent_account_pubkey(),
            ),
            Err(TransparentInputError::AccountMismatch)
        ));
        // A fingerprint is a derivation hint. Only the seed can confirm it.
        let wrong_origin = TransparentAccountContext::new(
            &ordinary,
            account.account_index,
            *foreign_account.seed_fingerprint.as_bytes(),
            ordinary.transparent_account_pubkey(),
        )
        .unwrap();
        assert_eq!(
            verify_selected_seed(&wrong_origin, &ordinary, &seed),
            Err(TransparentInputError::SeedMismatch)
        );
        assert_eq!(
            verify_selected_seed(&context, &ordinary, &foreign_seed),
            Err(TransparentInputError::SeedMismatch)
        );
    }
}

#[test]
fn signs_reviewed_input_as_verified_compact_ecdsa() {
    let (network, pczt, ordinary, context) = fixture();
    let reviewed = validate_transparent_inputs(network, &pczt, &context, 1).unwrap();
    let seed = bip39::Mnemonic::from_entropy(&[0; 32])
        .unwrap()
        .to_seed_normalized("");
    let signatures =
        sign_transparent_inputs(network, &pczt, &context, &ordinary, &reviewed, &seed).unwrap();

    assert_eq!(signatures.len(), 1);
    assert_eq!(signatures.capacity(), reviewed.len());
    assert_eq!(signatures[0].action_index, 0);
    let signature = secp256k1::ecdsa::Signature::from_compact(&signatures[0].signature).unwrap();
    let message = secp256k1::Message::from_digest(reviewed[0].sighash);
    let pubkey = secp256k1::PublicKey::from_slice(&reviewed[0].pubkey).unwrap();
    secp256k1::ecdsa::verify(&signature, message, &pubkey).unwrap();
}
