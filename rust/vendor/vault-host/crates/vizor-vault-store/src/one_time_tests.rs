use one_time_ivk::{KeyId, Purpose};
use orchard::keys::FullViewingKey;
use vizor_vault_core::signing_round_verification::SigningRoundLimits;
use vizor_vault_core::{
    AccountContext,
    spend::{AddressSource, SpendError},
};
fn key() -> &'static str {
    vizor_vault_protocol::one_time_ivk_key()
}
fn viewing(account: &AccountContext) -> FullViewingKey {
    FullViewingKey::from_bytes(&account.orchard_fvk_bytes()).unwrap()
}
fn account_context() -> AccountContext {
    crate::public_test_contexts::account(vizor_vault_protocol::NetworkId::Testnet, "payment")
}

fn fixed<const N: usize>(value: &serde_json::Value) -> [u8; N] {
    serde_json::from_value::<Vec<u8>>(value.clone())
        .unwrap()
        .try_into()
        .unwrap()
}

fn request_from_json(
    value: serde_json::Value,
    account: &AccountContext,
) -> vizor_vault_protocol::SigningRequest {
    let wire: pczt::v2::Pczt = serde_json::from_value(value).unwrap();
    vizor_vault_protocol::SigningRequest::new(
        vizor_vault_protocol::RequestId::new([0x61; 32]),
        account.network(),
        account.account_commitment(),
        wire.serialize(),
    )
    .unwrap()
}

fn mixed_request() -> (
    vizor_vault_protocol::SigningRequest,
    AccountContext,
    serde_json::Value,
) {
    use orchard::note::{NoteVersion, RandomSeed, Rho};
    let account = account_context();
    let bytes =
        include_bytes!("../../../fixtures/producer-contract/ordinary-multi-input/signer.pczt");
    let wire: pczt::v2::Pczt = postcard::from_bytes(&bytes[8..]).unwrap();
    let mut value = serde_json::to_value(wire).unwrap();
    let actions = value["ironwood"]["actions"].as_array_mut().unwrap();
    assert_eq!(actions.len(), 3);
    for (action, purpose, index) in [(0, 0, 5u64), (1, 1, u64::MAX)] {
        let fvk = KeyId::new(
            if purpose == 0 {
                Purpose::Refund
            } else {
                Purpose::Receive
            },
            index,
        )
        .derive(&viewing(&account))
        .unwrap();
        let recipient = fvk.address_at(0u64, orchard::keys::Scope::External);
        let spend = &mut actions[action]["spend"];
        assert!(spend["spend_auth_sig"].is_null());
        let rho = Rho::from_bytes(&fixed(&spend["rho"])).unwrap();
        let seed = RandomSeed::from_bytes(fixed(&spend["rseed"]), &rho).unwrap();
        let note = orchard::Note::from_parts(
            recipient,
            orchard::value::NoteValue::from_raw(spend["value"].as_u64().unwrap()),
            rho,
            seed,
            NoteVersion::V3,
        )
        .unwrap();
        spend["recipient"] = serde_json::json!(recipient.to_raw_address_bytes().to_vec());
        spend["fvk"] = serde_json::Value::Null;
        spend["nullifier"] = serde_json::json!(note.nullifier(&fvk).to_bytes());
        let mut tag = vec![purpose];
        tag.extend_from_slice(&index.to_le_bytes());
        spend["proprietary"][key()] = serde_json::json!(tag);
    }
    refresh_outputs(&mut value);
    (request_from_json(value.clone(), &account), account, value)
}

fn refresh_outputs(value: &mut serde_json::Value) {
    use orchard::note::{NoteVersion, RandomSeed, Rho};
    use zcash_note_encryption::Domain;
    for action in value["ironwood"]["actions"].as_array_mut().unwrap() {
        let rho = Rho::from_bytes(&fixed(&action["spend"]["nullifier"])).unwrap();
        let output = &mut action["output"];
        let seed = RandomSeed::from_bytes(fixed(&output["rseed"]), &rho).unwrap();
        let note = orchard::Note::from_parts(
            orchard::Address::from_raw_address_bytes(&fixed(&output["recipient"])).unwrap(),
            orchard::value::NoteValue::from_raw(output["value"].as_u64().unwrap()),
            rho,
            seed,
            NoteVersion::V3,
        )
        .unwrap();
        let ciphertext: pczt::orchard::EncCiphertext =
            serde_json::from_value(output["enc_ciphertext"].clone()).unwrap();
        let pczt::orchard::EncCiphertext::MemoPlaintext(memo) = ciphertext else {
            panic!("compact memo fixture");
        };
        let encryption =
            orchard::note_encryption::OrchardNoteEncryption::new(None, note, memo.to_memo());
        output["ephemeral_key"] = serde_json::json!(
            orchard::note_encryption::OrchardDomain::epk_bytes(encryption.epk()).0
        );
        output["cmx"] = serde_json::Value::Null;
        action["cv_net"] = serde_json::Value::Null;
    }
}

fn validate(
    value: serde_json::Value,
    account: &AccountContext,
) -> Result<vizor_vault_core::spend::ValidatedSpend, SpendError> {
    crate::spend::validate_fixture_member(
        vizor_vault_core::spend::SpendPolicy::provisional(account.network()),
        &request_from_json(value, account),
        account,
        vizor_vault_core::spend::SpendScope::Single,
    )
}

fn public_material() -> crate::native_vault::VaultMaterial {
    let mut words = [0; 24];
    words[23] = 102;
    let draft = crate::native_vault::VaultDraft::restore_for_network(
        &words,
        vizor_vault_protocol::NetworkId::Testnet,
    )
    .unwrap();

    draft.complete_restore().unwrap()
}

// Retarget the existing public pre-proof fixture with SDK note/key primitives.
// This exercises signing and original-PCZT verification, not proving or consensus.
fn selected_request(
    identity: &crate::native_vault::VaultProcessViewingIdentity,
    purposes: [Option<u8>; 3],
) -> vizor_vault_protocol::SigningRequest {
    use orchard::note::{NoteVersion, RandomSeed, Rho};
    use orchard::primitives::redpallas::{SpendAuth, VerificationKey};
    let (_, old_account, mut value) = mixed_request();
    let account = identity.signing_account().account_context();
    for (i, action) in value["ironwood"]["actions"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .enumerate()
    {
        let (fvk, recipient) = match purposes[i] {
            Some(purpose) => {
                let mut tag = vec![purpose];
                tag.extend_from_slice(&(i as u64).to_le_bytes());
                let derived = KeyId::new(
                    if purpose == 0 {
                        Purpose::Refund
                    } else {
                        Purpose::Receive
                    },
                    i as u64,
                )
                .derive(&viewing(account))
                .unwrap();
                let recipient = derived.address_at(0u64, orchard::keys::Scope::External);
                action["spend"]["proprietary"][key()] = serde_json::json!(tag);
                (derived, recipient)
            }
            None => {
                action["spend"]["proprietary"]
                    .as_object_mut()
                    .unwrap()
                    .clear();
                (
                    viewing(account).clone(),
                    viewing(account).address_at(i as u64, orchard::keys::Scope::External),
                )
            }
        };
        let spend = &mut action["spend"];
        let rho = Rho::from_bytes(&fixed(&spend["rho"])).unwrap();
        let rseed = RandomSeed::from_bytes(fixed(&spend["rseed"]), &rho).unwrap();
        let note = orchard::Note::from_parts(
            recipient,
            orchard::value::NoteValue::from_raw(spend["value"].as_u64().unwrap()),
            rho,
            rseed,
            NoteVersion::V3,
        )
        .unwrap();
        let ak: [u8; 32] = fvk.to_bytes()[..32].try_into().unwrap();
        let alpha =
            orchard::primitives::redpallas::SpendAuthRandomizer::from_bytes(fixed(&spend["alpha"]))
                .unwrap();
        let rk: [u8; 32] = VerificationKey::<SpendAuth>::try_from(ak)
            .unwrap()
            .randomize(&alpha)
            .into();
        spend["rk"] = serde_json::json!(rk);
        spend["recipient"] = serde_json::json!(recipient.to_raw_address_bytes().to_vec());
        spend["fvk"] = serde_json::Value::Null;
        spend["nullifier"] = serde_json::json!(note.nullifier(&fvk).to_bytes());
        let output = &mut action["output"];
        let address =
            orchard::Address::from_raw_address_bytes(&fixed(&output["recipient"])).unwrap();
        if viewing(&old_account).scope_for_address(&address) == Some(orchard::keys::Scope::Internal)
        {
            output["recipient"] = serde_json::json!(
                viewing(account)
                    .address_at(0u64, orchard::keys::Scope::Internal)
                    .to_raw_address_bytes()
                    .to_vec()
            );
            output["fvk"] = serde_json::json!(viewing(account).to_bytes().to_vec());
        }
    }
    refresh_outputs(&mut value);
    request_from_json(value, account)
}

fn selected_round(
    requests: Vec<vizor_vault_protocol::SigningRequest>,
) -> vizor_vault_protocol::signing_round::SigningRoundRequest {
    use vizor_vault_protocol::logical_manifest::LogicalOperationId;
    use vizor_vault_protocol::signing_round::{SigningRoundRequest, SigningRoundRequestChild};
    let first = &requests[0];
    SigningRoundRequest::new(
        LogicalOperationId::new([0x63; 32]),
        first.network,
        first.account_commitment,
        requests
            .into_iter()
            .enumerate()
            .map(|(i, r)| SigningRoundRequestChild::new(i as u32, r))
            .collect(),
    )
    .unwrap()
}

#[test]
fn mixed_inputs_are_verified_and_sign_the_exact_original_with_the_base_ask() {
    use crate::spend::{sign_fixture_member, validate_fixture_member};
    use vizor_vault_core::spend::{SpendPolicy, SpendScope};
    let (request, account, _) = mixed_request();
    let validated = validate_fixture_member(
        SpendPolicy::provisional(account.network()),
        &request,
        &account,
        SpendScope::Single,
    )
    .unwrap();
    let sources: Vec<_> = validated
        .review()
        .inputs
        .iter()
        .map(|input| input.address_source)
        .collect();
    assert_eq!(
        sources,
        [
            AddressSource::Refund,
            AddressSource::OneTime,
            AddressSource::Standard
        ]
    );
    let wrong_seed = validate_fixture_member(
        SpendPolicy::provisional(account.network()),
        &request,
        &account,
        SpendScope::Single,
    )
    .unwrap();
    assert!(sign_fixture_member(wrong_seed, &[1; 32]).is_err());
    let expected_sighash = validated.review().shielded_sighash;
    let response = sign_fixture_member(validated, &[0; 32]).unwrap();
    assert_eq!(response.signatures.len(), 3);
    let mut original = pczt::Pczt::parse(request.pczt()).unwrap();
    original.resolve_fields().unwrap();
    let original_sighash = pczt::roles::signer::Signer::new(original.clone())
        .unwrap()
        .shielded_sighash();
    assert_eq!(original_sighash, expected_sighash);
    pczt::roles::verifier::Verifier::new(original)
        .with_ironwood::<String, _>(|bundle| {
            for signature in &response.signatures {
                bundle.actions()[signature.action_index as usize]
                    .spend()
                    .rk()
                    .verify(
                        &original_sighash,
                        &orchard::primitives::redpallas::Signature::from(
                            signature.compact().unwrap(),
                        ),
                    )
                    .unwrap();
            }
            Ok(())
        })
        .unwrap();
}

#[test]
fn exact_max_keeps_a_base_internal_zero_marker_and_never_promotes_derived_change() {
    use serde_json::json;
    let (_, account, mut value) = mixed_request();
    let actions = value["ironwood"]["actions"].as_array().unwrap();
    let internal = actions
        .iter()
        .position(|a| {
            viewing(&account).scope_for_address(
                &orchard::Address::from_raw_address_bytes(&fixed(&a["output"]["recipient"]))
                    .unwrap(),
            ) == Some(orchard::keys::Scope::Internal)
        })
        .unwrap();
    let external = actions
        .iter()
        .position(|a| {
            a["output"]["value"].as_u64().unwrap() > 0
                && viewing(&account)
                    .scope_for_address(
                        &orchard::Address::from_raw_address_bytes(&fixed(
                            &a["output"]["recipient"],
                        ))
                        .unwrap(),
                    )
                    .is_none()
        })
        .unwrap();
    let change = value["ironwood"]["actions"][internal]["output"]["value"]
        .as_u64()
        .unwrap();
    let payment = value["ironwood"]["actions"][external]["output"]["value"]
        .as_u64()
        .unwrap();
    value["ironwood"]["actions"][internal]["output"]["value"] = json!(0);
    value["ironwood"]["actions"][external]["output"]["value"] = json!(payment + change);
    refresh_outputs(&mut value);
    let validated = validate(value.clone(), &account).unwrap();
    assert_eq!(
        validated.review().external_debit_zat,
        validated.review().external_payment_zat + validated.review().fee_zat
    );
    assert_eq!(
        crate::spend::sign_fixture_member(validated, &[0; 32])
            .unwrap()
            .signatures
            .len(),
        3
    );
    let derived = KeyId::new(Purpose::Receive, u64::MAX)
        .derive(&viewing(&account))
        .unwrap();
    value["ironwood"]["actions"][internal]["output"]["recipient"] = json!(
        derived
            .address_at(0u64, orchard::keys::Scope::External)
            .to_raw_address_bytes()
            .to_vec()
    );
    refresh_outputs(&mut value);
    assert!(
        matches!(validate(value, &account), Err(SpendError::InvalidCommitment(message)) if message.contains("marker"))
    );
}

#[test]
fn zero_valued_real_derived_inputs_still_require_the_exact_descriptor() {
    use orchard::note::{NoteVersion, RandomSeed, Rho};
    use serde_json::json;
    let (_, account, mut value) = mixed_request();
    let fvk = KeyId::new(Purpose::Refund, 5)
        .derive(&viewing(&account))
        .unwrap();
    let spend = &mut value["ironwood"]["actions"][0]["spend"];
    let removed = spend["value"].as_u64().unwrap();
    let rho = Rho::from_bytes(&fixed(&spend["rho"])).unwrap();
    let seed = RandomSeed::from_bytes(fixed(&spend["rseed"]), &rho).unwrap();
    let note = orchard::Note::from_parts(
        fvk.address_at(0u64, orchard::keys::Scope::External),
        orchard::value::NoteValue::from_raw(0),
        rho,
        seed,
        NoteVersion::V3,
    )
    .unwrap();
    spend["value"] = json!(0);
    spend["nullifier"] = json!(note.nullifier(&fvk).to_bytes());
    let mut remainder = removed;
    for action in value["ironwood"]["actions"].as_array_mut().unwrap() {
        let amount = action["output"]["value"].as_u64().unwrap();
        let reduction = amount.min(remainder);
        action["output"]["value"] = json!(amount - reduction);
        remainder -= reduction;
    }
    assert_eq!(remainder, 0);
    refresh_outputs(&mut value);
    let validated = validate(value.clone(), &account).unwrap();
    assert_eq!(
        validated.review().inputs[0].authorization,
        vizor_vault_core::spend::InputAuthorization::Required
    );
    assert_eq!(
        validated.review().inputs[0].address_source,
        AddressSource::Refund
    );
    assert_eq!(
        crate::spend::sign_fixture_member(validated, &[0; 32])
            .unwrap()
            .signatures
            .len(),
        3
    );
    value["ironwood"]["actions"][0]["spend"]["proprietary"]
        .as_object_mut()
        .unwrap()
        .clear();
    assert!(validate(value, &account).is_err());
}

#[test]
fn native_one_time_direct_requests_keep_real_transparent_input() {
    for (purposes, suffix) in [
        ([Some(1); 3], "receive"),
        ([Some(0); 3], "refund"),
        ([Some(0), Some(1), None], "mixed"),
    ] {
        let material = public_material();
        let identity = material.process_viewing_identity().unwrap();
        let child = selected_request(&identity, purposes);
        let original = pczt::Pczt::parse(child.pczt()).unwrap();
        let template = pczt::Pczt::parse(include_bytes!(
            "../../../fixtures/pczt-validation/tex-payment-original.pczt"
        ))
        .unwrap();
        // An additional public owned input pays the extra ZIP-317 action.
        let pczt =
            crate::test_support::with_public_fixture_transparent_input(&original, &template, 5_000);
        let request = vizor_vault_protocol::SigningRequest::new(
            child.request_id,
            child.network,
            child.account_commitment,
            pczt,
        )
        .unwrap();
        let limits = SigningRoundLimits::for_signing_request().unwrap();
        identity
            .prepare_signing_request(
                vizor_vault_core::spend::SpendPolicy::provisional(child.network),
                selected_round(vec![request]),
                limits,
            )
            .unwrap_or_else(|error| panic!("{suffix} round must validate: {error:?}"));
    }
}

#[test]
fn native_one_time_round_signs_selected_base_and_hidden_accounts() {
    use vizor_vault_core::signing_round_verification::{SigningRoundLimits, prepare_request};
    use vizor_vault_core::spend::{AddressSource, SpendPolicy};
    for (purposes, hidden) in [
        ([Some(1); 3], false),
        ([Some(0); 3], false),
        ([Some(0), Some(1), None], false),
        ([Some(0), Some(1), None], true),
    ] {
        let material = public_material();
        let passphrase = crate::passphrase::NativePassphrase::from_utf8(zeroize::Zeroizing::new(
            b"OTIVK public fixture".to_vec(),
        ))
        .unwrap();
        let identity = if hidden {
            material.process_viewing_identity_with_passphrase(&passphrase)
        } else {
            material.process_viewing_identity()
        }
        .unwrap();
        let request = selected_request(&identity, purposes);
        let round = selected_round(vec![request.clone()]);
        let policy = SpendPolicy::provisional(request.network);
        let limits = SigningRoundLimits::for_signing_request().unwrap();
        let peer =
            prepare_request(identity.signing_account(), policy, round.clone(), limits).unwrap();
        let prepared = identity
            .prepare_signing_request(policy, round.clone(), limits)
            .unwrap();
        let (_, review, _) = prepared.member_reviews_with_hashes().next().unwrap();
        let review = review.payment().unwrap();
        assert_eq!(review.schema_version, 1);
        assert_eq!(
            review
                .inputs
                .iter()
                .map(|i| i.address_source)
                .collect::<Vec<_>>(),
            purposes
                .iter()
                .map(|p| match p {
                    Some(0) => AddressSource::Refund,
                    Some(1) => AddressSource::OneTime,
                    None => AddressSource::Standard,
                    _ => unreachable!(),
                })
                .collect::<Vec<_>>()
        );
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let completed = if hidden {
            material.finish_signing_round_with_passphrase_authorized(
                operation,
                &lease,
                &passphrase,
                &identity,
            )
        } else {
            material.finish_signing_round_authorized(operation, &lease, &identity)
        }
        .unwrap();
        assert_eq!(completed.response().children()[0].signatures().len(), 3);
        peer.verify_response(completed.canonical_response())
            .unwrap();
        if !hidden && let Some(path) = std::env::var_os("VAULT_OTIVK_REQUEST_EXPORT_PATH") {
            let path = std::path::PathBuf::from(path);
            let path = match purposes {
                [Some(1), Some(1), Some(1)] => path.with_extension("receive.pb"),
                [Some(0), Some(0), Some(0)] => path.with_extension("refund.pb"),
                _ => path,
            };
            std::fs::write(path, round.encode().unwrap()).unwrap();
        }
    }
}

#[test]
fn native_one_time_round_rejects_changed_identity_and_invalid_later_member() {
    use crate::spend::{bundle_sign_observer, reset_bundle_sign_observer};
    use vizor_vault_core::signing_round_verification::{
        SigningRoundLimits, SigningRoundPrepareError,
    };
    use vizor_vault_core::spend::SpendPolicy;
    let material = public_material();
    let identity = material.process_viewing_identity().unwrap();
    let request = selected_request(&identity, [Some(0), Some(1), None]);
    let policy = SpendPolicy::provisional(request.network);
    let limits = SigningRoundLimits::for_signing_request().unwrap();
    let prepared = identity
        .prepare_signing_request(policy, selected_round(vec![request.clone()]), limits)
        .unwrap();
    let binding = prepared.review().binding();
    let operation = prepared.approve(binding).unwrap();
    let lease = *operation.lease_bytes();
    let passphrase = crate::passphrase::NativePassphrase::from_utf8(zeroize::Zeroizing::new(
        b"OTIVK public fixture".to_vec(),
    ))
    .unwrap();
    reset_bundle_sign_observer();
    assert!(
        material
            .finish_signing_round_with_passphrase_authorized(
                operation,
                &lease,
                &passphrase,
                &identity
            )
            .is_err()
    );
    assert_eq!(bundle_sign_observer(), 0);
    let wire: pczt::v2::Pczt = postcard::from_bytes(&request.pczt()[8..]).unwrap();
    let mut bad = serde_json::to_value(wire).unwrap();
    bad["ironwood"]["actions"][0]["spend"]["proprietary"][key()][0] = serde_json::json!(2);
    let invalid = request_from_json(bad, identity.signing_account().account_context());
    let invalid = vizor_vault_protocol::SigningRequest::new(
        vizor_vault_protocol::RequestId::new([0x64; 32]),
        invalid.network,
        invalid.account_commitment,
        invalid.pczt().to_vec(),
    )
    .unwrap();
    assert!(matches!(
        identity.prepare_signing_request(policy, selected_round(vec![request, invalid]), limits),
        Err(SigningRoundPrepareError::Validation)
    ));
    assert_eq!(bundle_sign_observer(), 0);
}
