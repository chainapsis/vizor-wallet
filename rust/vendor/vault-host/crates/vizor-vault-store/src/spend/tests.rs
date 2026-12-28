use super::*;
use serde_json::Value;
use vizor_vault_core::{AccountContext, NetworkId, SigningRequest, spend::*};

const SEED: [u8; 32] = [0; 32];
fn viewing(account: &AccountContext) -> orchard::keys::FullViewingKey {
    orchard::keys::FullViewingKey::from_bytes(&account.orchard_fvk_bytes()).unwrap()
}

fn fixture_request(name: &str) -> (SigningRequest, AccountContext) {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/producer-contract")
        .join(name)
        .join("signer.pczt");
    let bytes = std::fs::read(path).unwrap();
    let account = crate::public_test_contexts::account(NetworkId::Testnet, "payment");
    let request = SigningRequest::new(
        RequestId::new([0x42; 32]),
        NetworkId::Testnet,
        account.account_commitment(),
        bytes,
    )
    .unwrap();
    (request, account)
}

fn fixture(name: &str) -> ValidatedSpend {
    let (request, account) = fixture_request(name);
    validate_fixture_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &request,
        &account,
        SpendScope::Single,
    )
    .unwrap()
}

fn zero_output_with_memo(memo: Value, omit_address: bool) -> (SigningRequest, AccountContext) {
    zero_output(memo, omit_address, None)
}

fn zero_output(
    memo: Value,
    omit_address: bool,
    sealed: Option<[u8; 512]>,
) -> (SigningRequest, AccountContext) {
    // Three real inputs, so changing an output does not invalidate any
    // preauthorized dummy signature in the public producer fixture.
    let (request, account) = fixture_request("ordinary-multi-input");
    let reviewed = validate_fixture_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &request,
        &account,
        SpendScope::Single,
    )
    .unwrap();
    assert!(
        reviewed
            .review()
            .inputs
            .iter()
            .all(|input| input.authorization == InputAuthorization::Required)
    );
    let external = reviewed
        .review()
        .outputs
        .iter()
        .find(|output| output.role == OutputRole::ExternalPayment)
        .unwrap();
    let pool = match external.pool {
        ReviewPool::Orchard => "orchard",
        ReviewPool::Ironwood => "ironwood",
        _ => panic!("shielded fixture"),
    };
    let mut wire = serde_json::to_value(
        pczt::v2::Pczt::try_from(Pczt::parse(request.pczt()).unwrap()).unwrap(),
    )
    .unwrap();
    let magnitude = wire[pool]["value_sum"][0].as_u64().unwrap();
    let net = if wire[pool]["value_sum"][1].as_bool().unwrap() {
        -i128::from(magnitude)
    } else {
        i128::from(magnitude)
    } + i128::from(external.amount_zat);
    wire[pool]["value_sum"] = serde_json::json!([net.unsigned_abs() as u64, net < 0]);
    let action = &mut wire[pool]["actions"][external.action_index as usize];
    action["cv_net"] = Value::Null;
    let output = &mut action["output"];
    if omit_address {
        output["user_address"] = Value::Null;
    }
    output["value"] = serde_json::json!(0);
    output["cmx"] = Value::Null;
    output["enc_ciphertext"] = memo;
    if let Some(bytes) = sealed {
        fn fixed<const N: usize>(value: &Value) -> [u8; N] {
            serde_json::from_value::<Vec<u8>>(value.clone())
                .unwrap()
                .try_into()
                .unwrap()
        }
        let rho = orchard::note::Rho::from_bytes(&fixed(&action["spend"]["nullifier"])).unwrap();
        let output = &mut action["output"];
        let note = orchard::Note::from_parts(
            orchard::Address::from_raw_address_bytes(&fixed(&output["recipient"])).unwrap(),
            orchard::value::NoteValue::from_raw(0),
            rho,
            orchard::note::RandomSeed::from_bytes(fixed(&output["rseed"]), &rho).unwrap(),
            if pool == "ironwood" {
                orchard::NoteVersion::V3
            } else {
                orchard::NoteVersion::V2
            },
        )
        .unwrap();
        let enc = orchard::note_encryption::OrchardNoteEncryption::new(None, note, bytes);
        output["enc_ciphertext"] =
            serde_json::json!({"Encrypted":enc.encrypt_note_plaintext().to_vec()});
    }
    let encoded = serde_json::from_value::<pczt::v2::Pczt>(wire)
        .unwrap()
        .serialize();
    (
        SigningRequest::new(
            request.request_id,
            request.network,
            request.account_commitment,
            encoded,
        )
        .unwrap(),
        account,
    )
}

fn decode_hash(value: &str) -> [u8; 32] {
    assert_eq!(value.len(), 64);
    let mut decoded = [0; 32];
    for (index, byte) in decoded.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16).unwrap();
    }
    decoded
}

fn verify_resolved_signer_binding(name: &str, validated: &ValidatedSpend) {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/producer-contract")
        .join(name)
        .join("resolved-signer.pczt");
    let mut pczt = Pczt::parse(&std::fs::read(path).unwrap()).unwrap();
    pczt.resolve_fields().unwrap();
    let signer = Signer::new(pczt).unwrap();
    assert_eq!(signer.shielded_sighash(), *validated.shielded_sighash());
}

#[test]
fn shielded_signing_requires_the_reviewed_sighash() {
    let reviewed = fixture("ordinary-positive-change");
    let other = fixture("v6-both-input-pools");
    assert_ne!(reviewed.shielded_sighash(), other.shielded_sighash());
    let mut pczt = Pczt::parse(other.pczt()).unwrap();
    pczt.resolve_fields().unwrap();
    let ask = {
        let sk = derive_matching_spending_key(reviewed.account_context(), &SEED).unwrap();
        InlineKeySlot::new(SpendAuthorizingKey::from(sk.as_ref()))
    };
    assert!(matches!(
        finish_revalidated_spend(reviewed, pczt, ask.as_ref(), Vec::new(), Vec::new()),
        Err(SpendError::ReviewBinding)
    ));
}

#[test]
fn spend_signing_still_rejects_an_invalid_seed() {
    let validated = fixture("ordinary-zero-change");
    assert!(sign_fixture_member(validated, &[0]).is_err());
}

#[test]
fn spend_fresh_revalidation_and_signing_still_succeed() {
    let validated = fixture("ordinary-zero-change");
    let result = sign_fixture_member(validated, &SEED).unwrap();
    assert!(!result.signatures.is_empty());
    assert_eq!(result.signatures.capacity(), result.signatures.len());
}

#[test]
fn fully_verified_zero_output_is_reviewed_without_blocking_signing() {
    let validated = fixture("ordinary-zero-change");
    assert!(
        validated
            .review()
            .outputs
            .iter()
            .any(|output| output.amount_zat == 0)
    );
    assert!(validated.review().opaque_zero_outputs.is_empty());
    assert!(
        validated
            .verified_facts()
            .shielded_outputs()
            .iter()
            .any(|output| output.value_zat() == 0
                && output.receiver().is_none()
                && output.role().is_none())
    );
    let result = sign_fixture_member(validated, &SEED).unwrap();
    assert!(!result.signatures.is_empty());
}

#[test]
fn sealed_zero_output_requires_a_verified_recipient_for_a_message() {
    let policy = SpendPolicy::provisional(NetworkId::Testnet);
    let mut memo = [0; 512];
    memo[..5].copy_from_slice(b"hello");
    let (request, account) = zero_output(Value::Null, false, Some(memo));
    let validate = |r| validate_fixture_member(policy, r, &account, SpendScope::Single);
    let reviewed = validate(&request).unwrap();
    let output = reviewed
        .review()
        .outputs
        .iter()
        .find(|o| o.amount_zat == 0 && o.memo.as_deref() == Some(memo.as_slice()))
        .unwrap();
    assert_eq!(output.role, OutputRole::ExternalPayment);
    let mut bytes = request.pczt().to_vec();
    let start = bytes
        .windows(output.address.len())
        .position(|b| b == output.address.as_bytes())
        .unwrap();
    bytes[start] = b'x';
    let wrong = SigningRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        bytes,
    )
    .unwrap();
    let (missing, _) = zero_output(Value::Null, true, Some(memo));
    for bad in [&wrong, &missing] {
        assert!(matches!(validate(bad), Err(SpendError::UnreviewableMemo)));
    }
    let mut empty = [0; 512];
    empty[0] = 0xf6;
    let (allowed, _) = zero_output(Value::Null, true, Some(empty));
    validate(&allowed).unwrap();
}

#[test]
fn zero_output_plaintext_without_user_address_is_rejected() {
    let message = b"Public test memo on a zero-valued output";
    let (request, account) = zero_output_with_memo(
        serde_json::json!({"MemoPlaintext": message.as_slice()}),
        true,
    );
    assert!(matches!(
        validate_fixture_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScope::Single
        ),
        Err(SpendError::UnreviewableMemo)
    ));

    // The same non-empty memo with a verified address remains signable and
    // available to the existing zero-output recipient/memo renderer.
    let (request, account) = zero_output_with_memo(
        serde_json::json!({"MemoPlaintext": message.as_slice()}),
        false,
    );
    let validated = validate_fixture_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &request,
        &account,
        SpendScope::Single,
    )
    .unwrap();
    let output = validated
        .review()
        .outputs
        .iter()
        .find(|o| {
            o.amount_zat == 0
                && o.role == OutputRole::ExternalPayment
                && o.memo
                    .as_ref()
                    .is_some_and(|memo| memo.starts_with(message))
        })
        .unwrap();
    assert_eq!(output.memo_kind, SpendMemoKind::Text);
    let recipient =
        orchard::Address::from_raw_address_bytes(output.receiver.as_slice().try_into().unwrap())
            .unwrap();
    assert!(viewing(&account).scope_for_address(&recipient).is_none());
    assert!(matches!(
        zcash_keys::address::Address::decode(&crate::network_params(request.network), &output.address),
        Some(zcash_keys::address::Address::Unified(ua)) if ua.orchard() == Some(&recipient)
    ));
    assert_eq!(
        sign_fixture_member(validated, &SEED)
            .unwrap()
            .signatures
            .len(),
        3
    );
}

#[test]
fn a_zero_value_memo_change_binds_a_different_request_and_review() {
    let reviewed = |memo: &[u8]| {
        let (request, account) =
            zero_output_with_memo(serde_json::json!({"MemoPlaintext": memo}), false);
        validate_fixture_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScope::Single,
        )
        .unwrap()
    };
    let first = reviewed(b"Public memo A");
    let second = reviewed(b"Public memo B");
    assert_eq!(first.request_id(), second.request_id());
    assert_eq!(first.pczt().len(), second.pczt().len());
    assert_eq!(
        first
            .pczt()
            .iter()
            .zip(second.pczt())
            .filter(|(a, b)| a != b)
            .count(),
        1
    );
    assert_ne!(first.request_digest(), second.request_digest());
    assert_ne!(first.review_hash(), second.review_hash());
}

#[test]
fn zero_output_host_ciphertext_keeps_explicit_opaque_review() {
    let (request, account) =
        zero_output_with_memo(serde_json::json!({"Encrypted": vec![0x42u8; 580]}), true);
    let validated = validate_fixture_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &request,
        &account,
        SpendScope::Single,
    )
    .unwrap();
    assert_eq!(
        validated
            .review()
            .opaque_zero_outputs
            .iter()
            .map(|v| v.count)
            .sum::<u32>(),
        2
    );
    // Actual compact signer input, not a post-signing/proven PCZT or a
    // fabricated review DTO, independently covers encrypted padding.
    let padding = fixture("preparation-fanout-0");
    assert_eq!(
        padding
            .review()
            .opaque_zero_outputs
            .iter()
            .map(|v| v.count)
            .sum::<u32>(),
        1
    );
    assert!(
        !sign_fixture_member(padding, &SEED)
            .unwrap()
            .signatures
            .is_empty()
    );
    assert!(
        !sign_fixture_member(validated, &SEED)
            .unwrap()
            .signatures
            .is_empty()
    );
}

#[test]
fn empty_memo_without_user_address_keeps_padding_behavior() {
    let (request, account) =
        zero_output_with_memo(serde_json::json!({"MemoPlaintext": [0xf6]}), true);
    let validated = validate_fixture_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &request,
        &account,
        SpendScope::Single,
    )
    .unwrap();
    assert_eq!(
        validated
            .review()
            .opaque_zero_outputs
            .iter()
            .map(|v| v.count)
            .sum::<u32>(),
        2
    );
    assert_eq!(
        sign_fixture_member(validated, &SEED)
            .unwrap()
            .signatures
            .len(),
        3
    );
}

#[test]
fn normal_payment_without_expiry_remains_signable() {
    let (request, account) = fixture_request("ordinary-multi-input");
    let mut wire = serde_json::to_value(
        pczt::v2::Pczt::try_from(Pczt::parse(request.pczt()).unwrap()).unwrap(),
    )
    .unwrap();
    wire["global"]["expiry_height"] = serde_json::json!(0);
    let bytes = serde_json::from_value::<pczt::v2::Pczt>(wire)
        .unwrap()
        .serialize();
    let request = SigningRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        bytes,
    )
    .unwrap();
    let validated = validate_fixture_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &request,
        &account,
        SpendScope::Single,
    )
    .unwrap();
    assert_eq!(validated.review().expiry_height, 0);
    assert_eq!(
        sign_fixture_member(validated, &SEED)
            .unwrap()
            .signatures
            .len(),
        3
    );
}

#[test]
fn validates_and_signs_all_producer_member_shapes() {
    let root =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/producer-contract");
    let mut directories = std::fs::read_dir(root)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.is_dir())
        .collect::<Vec<_>>();
    directories.sort();
    assert_eq!(directories.len(), 98);

    let mut final_txids = 0;
    let mut rejected_sapling = 0;
    for directory in directories {
        let name = directory.file_name().unwrap().to_str().unwrap();
        let manifest_bytes = std::fs::read(directory.join("manifest.json")).unwrap();
        let manifest: Value = serde_json::from_slice(&manifest_bytes).unwrap();
        let (request, account) = fixture_request(name);
        let preview = match validate_fixture_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScope::Single,
        ) {
            Ok(preview) => preview,
            Err(SpendError::SaplingNewFunds) => {
                rejected_sapling += 1;
                continue;
            }
            Err(error) => panic!("{name}: keyless preview failed: {error}"),
        };
        let scope = SpendScope::Single;
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        let validated = validate_fixture_member(policy, &request, &account, scope)
            .unwrap_or_else(|error| panic!("{name}: validation failed: {error}"));
        assert_eq!(preview.review_hash(), validated.review_hash(), "{name}");
        assert_eq!(
            validated.required_signatures().len() as u64,
            manifest["total_required_signatures"].as_u64().unwrap(),
            "{name}"
        );
        verify_resolved_signer_binding(name, &validated);
        let response = sign_fixture_member(validated, &SEED)
            .unwrap_or_else(|error| panic!("{name}: signing failed: {error}"));
        assert_eq!(
            response.signatures.len() as u64,
            manifest["total_required_signatures"].as_u64().unwrap(),
            "{name}"
        );

        if let Some(expected) = manifest["final_txid"].as_str() {
            final_txids += 1;
            let expected = decode_hash(expected);
            let preview = fixture(name);
            assert!(
                expected == *preview.effect_hash()
                    || expected
                        .into_iter()
                        .rev()
                        .eq(preview.effect_hash().iter().copied()),
                "{name}: effect hash differs from final txid"
            );
        }
    }
    assert_eq!(final_txids, 19);
    assert_eq!(rejected_sapling, 2);
}

#[test]
fn signs_both_pools_with_the_exact_required_set() {
    let validated = fixture("v6-both-input-pools");
    assert_eq!(validated.required_signatures().len(), 3);
    let response = sign_fixture_member(validated, &SEED).unwrap();
    assert_eq!(response.signatures.len(), 3);
    assert!(
        response
            .signatures
            .iter()
            .any(|sig| sig.pool == PoolId::Orchard)
    );
    assert!(
        response
            .signatures
            .iter()
            .any(|sig| sig.pool == PoolId::Ironwood)
    );
}
