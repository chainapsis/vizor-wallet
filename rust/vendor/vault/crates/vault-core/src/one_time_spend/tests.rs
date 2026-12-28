use super::*;
use crate::AccountContext;

#[test]
fn descriptor_is_exact_and_keeps_the_full_index() {
    for purpose in [0, 1] {
        for index in [0, 1, u64::MAX - 1, u64::MAX] {
            let mut bytes = [purpose, 0, 0, 0, 0, 0, 0, 0, 0];
            bytes[1..].copy_from_slice(&index.to_le_bytes());
            let hint = InputHint::decode(&bytes).unwrap();
            assert_eq!(hint.key.index(), index);
            assert_eq!(
                hint.source(),
                if purpose == 0 {
                    AddressSource::Refund
                } else {
                    AddressSource::OneTime
                }
            );
            assert!(InputHint::decode(&bytes[..8]).is_err());
            assert!(InputHint::decode(&[bytes.as_slice(), &[0]].concat()).is_err());
        }
    }
    for purpose in [2, 255] {
        assert!(InputHint::decode(&[purpose, 0, 0, 0, 0, 0, 0, 0, 0]).is_err());
    }
}
fn account_context() -> AccountContext {
    crate::public_test_contexts::account(vault_protocol::NetworkId::Testnet, "payment")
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
) -> vault_protocol::SigningRequest {
    let wire: pczt::v2::Pczt = serde_json::from_value(value).unwrap();
    vault_protocol::SigningRequest::new(
        vault_protocol::RequestId::new([0x61; 32]),
        account.network,
        account.account_commitment,
        wire.serialize(),
    )
    .unwrap()
}

fn mixed_request() -> (
    vault_protocol::SigningRequest,
    AccountContext,
    serde_json::Value,
) {
    use orchard::note::{NoteVersion, RandomSeed, Rho};
    let account = account_context();
    let bytes =
        include_bytes!("../../../../fixtures/producer-contract/ordinary-multi-input/signer.pczt");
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
        .derive(&account.orchard_fvk)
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
        spend["fvk"] = serde_json::json!(fvk.to_bytes().to_vec());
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
) -> Result<crate::spend::ValidatedSpend, SpendError> {
    crate::spend::validate_fixture_member(
        crate::spend::SpendPolicy::provisional(account.network),
        &request_from_json(value, account),
        account,
        crate::spend::SpendScope::Single,
    )
}

#[test]
fn malformed_or_substituted_descriptors_never_reach_a_signable_review() {
    use serde_json::{Value, json};
    let (_, account, original) = mixed_request();
    let metadata = format!("/ironwood/actions/0/spend/proprietary/{}", key());
    for (path, replacement) in [
        (format!("{metadata}/0"), json!(2)),
        (format!("{metadata}/1"), json!(2)),
        (format!("{metadata}/0"), json!(1)),
        (format!("{metadata}/2"), json!(6)),
        (
            "/ironwood/actions/0/spend/fvk".to_owned(),
            json!(account.orchard_fvk.to_bytes().to_vec()),
        ),
        ("/ironwood/actions/0/spend/fvk".to_owned(), Value::Null),
        (
            "/ironwood/actions/0/spend/rk".to_owned(),
            original["ironwood"]["actions"][2]["spend"]["rk"].clone(),
        ),
        (
            "/ironwood/actions/0/output/cmx".to_owned(),
            json!(vec![0; 32]),
        ),
    ] {
        let mut value = original.clone();
        *value.pointer_mut(&path).unwrap() = replacement;
        assert!(
            validate(value, &account).is_err(),
            "accepted mutation {path}"
        );
    }
    for length in [8, 10] {
        let mut value = original.clone();
        let tag = value["ironwood"]["actions"][0]["spend"]["proprietary"][key()]
            .as_array_mut()
            .unwrap();
        tag.resize(length, json!(0));
        assert!(validate(value, &account).is_err());
    }
    let mut missing = original.clone();
    missing["ironwood"]["actions"][0]["spend"]["proprietary"]
        .as_object_mut()
        .unwrap()
        .clear();
    assert!(validate(missing, &account).is_err());
    for location in [
        "/ironwood/actions/0/output/proprietary",
        "/global/proprietary",
    ] {
        let mut value = original.clone();
        value.pointer_mut(location).unwrap()[key()] =
            original["ironwood"]["actions"][0]["spend"]["proprietary"][key()].clone();
        assert!(validate(value, &account).is_err());
    }
    let mut extra = original.clone();
    extra["ironwood"]["actions"][0]["spend"]["proprietary"]["vendor:extra"] = json!([0]);
    let mut extra_review = validate(extra, &account).unwrap().review().clone();
    let original_review = validate(original.clone(), &account)
        .unwrap()
        .review()
        .clone();
    assert_ne!(extra_review.request_digest, original_review.request_digest);
    assert_ne!(
        extra_review.resource_usage.signer_pczt_bytes,
        original_review.resource_usage.signer_pczt_bytes
    );
    extra_review.request_digest = original_review.request_digest;
    extra_review.resource_usage.signer_pczt_bytes =
        original_review.resource_usage.signer_pczt_bytes;
    assert_eq!(extra_review, original_review);
    let derived = KeyId::new(Purpose::Refund, 5)
        .derive(&account.orchard_fvk)
        .unwrap();
    let mut recipient = original.clone();
    recipient["ironwood"]["actions"][0]["spend"]["recipient"] = json!(
        derived
            .address_at(1u64, orchard::keys::Scope::External)
            .to_raw_address_bytes()
            .to_vec()
    );
    assert!(validate(recipient, &account).is_err());
    let mut nullifier = original.clone();
    let first = nullifier["ironwood"]["actions"][0]["spend"]["nullifier"][0]
        .as_u64()
        .unwrap();
    nullifier["ironwood"]["actions"][0]["spend"]["nullifier"][0] = json!(first ^ 1);
    refresh_outputs(&mut nullifier);
    assert!(validate(nullifier, &account).is_err());
    let request = request_from_json(original.clone(), &account);
    let mut foreign = account.clone();
    foreign.account_commitment.0[0] ^= 1;
    let policy = crate::spend::SpendPolicy::provisional(account.network);
    assert!(
        crate::spend::validate_fixture_member(
            policy,
            &request,
            &foreign,
            crate::spend::SpendScope::Single
        )
        .is_err()
    );
    let wrong_network = crate::spend::SpendPolicy::provisional(vault_protocol::NetworkId::Mainnet);
    assert!(
        crate::spend::validate_fixture_member(
            wrong_network,
            &request,
            &account,
            crate::spend::SpendScope::Single
        )
        .is_err()
    );
    let mut bounded = policy;
    bounded.max_signer_pczt_bytes = 1;
    assert!(
        crate::spend::validate_fixture_member(
            bounded,
            &request,
            &account,
            crate::spend::SpendScope::Single
        )
        .is_err()
    );
}

#[test]
fn raw_duplicate_tags_fail_before_map_collapse() {
    let (request, _, value) = mixed_request();
    assert!(
        crate::bounded::preflight_spend(request.pczt(), vault_protocol::MAX_PCZT_BYTES).is_ok()
    );
    let tag: Vec<u8> = serde_json::from_value(
        value["ironwood"]["actions"][0]["spend"]["proprietary"][key()].clone(),
    )
    .unwrap();
    let one = postcard::to_allocvec(&vec![(key(), tag.clone())]).unwrap();
    let two = postcard::to_allocvec(&vec![(key(), tag.clone()), (key(), tag)]).unwrap();
    let mut bytes = request.pczt().to_vec();
    let positions: Vec<_> = bytes
        .windows(one.len())
        .enumerate()
        .filter_map(|(i, v)| (v == one).then_some(i))
        .collect();
    assert_eq!(positions.len(), 1);
    bytes.splice(positions[0]..positions[0] + one.len(), two);
    assert!(pczt::Pczt::parse(&bytes).is_ok());
    assert!(crate::bounded::preflight_spend(&bytes, vault_protocol::MAX_PCZT_BYTES).is_err());
}

#[test]
fn dummy_orchard_and_governance_inputs_cannot_use_the_descriptor() {
    use serde_json::json;
    let account = account_context();
    let tag = json!([1, 9, 0, 0, 0, 0, 0, 0, 0]);
    for (name, pool, dummy) in [
        ("ordinary-positive-change", "ironwood", true),
        ("v5-orchard-to-transparent", "orchard", false),
    ] {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/producer-contract")
            .join(name)
            .join("signer.pczt");
        let bytes = std::fs::read(path).unwrap();
        let wire: pczt::v2::Pczt = postcard::from_bytes(&bytes[8..]).unwrap();
        let mut value = serde_json::to_value(wire).unwrap();
        let action = value[pool]["actions"]
            .as_array()
            .unwrap()
            .iter()
            .position(|a| {
                !dummy
                    || (a["spend"]["value"] == json!(0) && !a["spend"]["spend_auth_sig"].is_null())
            })
            .unwrap();
        value[pool]["actions"][action]["spend"]["proprietary"][key()] = tag.clone();
        assert!(validate(value, &account).is_err());
    }
    use crate::governance::{GovernanceContext, PaddingOpening, RealNoteOpening};
    let context = GovernanceContext {
        round_id: [1; 32],
        round_name: "Public metadata exclusion".into(),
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
    .unwrap();
    let (_, _, mut value) = mixed_request();
    value["global"]["proprietary"][crate::governance::context_key()] = json!(context);
    let request = request_from_json(value, &account);
    assert!(
        matches!(crate::bounded::inspect_purpose(request.pczt(), vault_protocol::MAX_PCZT_BYTES), Err(crate::Error::Preflight(reason)) if reason.contains("one-time governance"))
    );
}
